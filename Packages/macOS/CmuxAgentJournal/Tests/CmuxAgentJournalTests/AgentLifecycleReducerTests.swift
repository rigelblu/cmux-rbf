import Testing
@testable import CmuxAgentJournal

@Suite("Agent lifecycle reducer")
struct AgentLifecycleReducerTests {
    private let reducer = AgentLifecycleReducer()
    private let surface = "5E7A11AA-0000-4000-8000-000000000001"
    private let workspace = "5E7A11AA-0000-4000-8000-0000000000AA"

    private func event(
        _ sequence: Int64,
        _ kind: AgentJournalEventKind,
        session: String = "s1",
        agentKey: String = "claude_code",
        source: String = "claude",
        surfaceId: String? = nil,
        pendingWork: Bool = false,
        isSubagent: Bool = false,
        unattributedReason: String? = nil,
        declaredPhase: AgentLifecyclePhase? = nil,
        detail: String? = nil,
        occurredAtMs: Int64? = nil
    ) -> AgentJournalEvent {
        let attributed = unattributedReason == nil
        let draft = AgentJournalEventDraft(
            eventId: "event-\(sequence)",
            kind: kind,
            occurredAtMs: occurredAtMs ?? 1_000 + sequence,
            source: source,
            agentKey: agentKey,
            sessionId: session,
            workspaceId: attributed ? workspace : nil,
            surfaceId: attributed ? (surfaceId ?? surface) : nil,
            unattributedReason: unattributedReason,
            isSubagent: isSubagent,
            pendingWork: pendingWork,
            declaredPhase: declaredPhase,
            detail: detail
        )
        return AgentJournalEvent(sequence: sequence, committedAtMs: 2_000 + sequence, draft: draft)
    }

    private func fold(_ events: [AgentJournalEvent]) -> AgentLifecycleReducerState {
        var state = AgentLifecycleReducerState()
        for event in events {
            reducer.apply(event, to: &state)
        }
        return state
    }

    @Test func basicTurnLifecycle() {
        let state = fold([
            event(1, .sessionStarted),
            event(2, .turnStarted),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)

        let idle = fold([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .turnCompleted),
        ])
        #expect(idle.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func needsInputKinds() {
        for kind in [AgentJournalEventKind.approvalRequested, .questionRequested, .planReviewRequested] {
            let state = fold([event(1, .turnStarted), event(2, kind)])
            #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .needsInput)
        }
    }

    @Test func errorReportedBecomesErrorPhase() {
        let state = fold([event(1, .turnStarted), event(2, .errorReported)])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .error)
    }

    @Test func pendingWorkUsesBackgroundPhase() {
        let state = fold([event(1, .turnStarted), event(2, .turnCompleted, pendingWork: true)])
        // cmux-rbf: changed on purpose (#cm-142.1): a raw pending stop stays `.running` (cm-128.3/cm-128.6 sync rule).
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
    }

    @Test func toolActivityReopensASettledTurnAndLateStopIsIgnored() {
        let state = fold([
            event(1, .turnCompleted, occurredAtMs: 10),
            event(2, .stateChanged, declaredPhase: .running, occurredAtMs: 20),
            event(3, .turnCompleted, occurredAtMs: 10),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
    }

    @Test func newTurnRemainsRunningWhileBackgroundWorkIsPending() {
        let state = fold([
            event(1, .turnStarted),
            event(2, .turnCompleted, pendingWork: true),
            event(3, .turnStarted, pendingWork: true),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
    }

    @Test func idleAttentionResolutionUsesDeclaredPhase() {
        let state = fold([
            event(1, .turnStarted),
            event(2, .questionRequested),
            event(3, .attentionResolved, declaredPhase: .idle),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    /// Folds every event through the notification reconciler and then into the reducer,
    /// without the app's `.stale` / `projectsLifecycle` gate (cm-128.26: use `foldLikeTheApp`
    /// when verifying that both layers agree).
    private func foldThroughReconciler(_ events: [AgentJournalEvent]) -> AgentLifecycleReducerState {
        var notifications = AgentNotificationReconciler()
        var state = AgentLifecycleReducerState()
        for event in events {
            _ = notifications.apply(event)
            reducer.apply(notifications.lifecycleEvent(event), to: &state)
        }
        return state
    }

    /// Folds events the way the app's `AgentJournalLifecycleCenter` does: through the
    /// notification reconciler first, then into the reducer only when the decision isn't
    /// `.stale` and `projectsLifecycle` is true. (cm-128.26)
    private func foldLikeTheApp(
        _ events: [AgentJournalEvent]
    ) -> (state: AgentLifecycleReducerState, decisions: [AgentNotificationDecision]) {
        var notifications = AgentNotificationReconciler()
        var state = AgentLifecycleReducerState()
        var decisions: [AgentNotificationDecision] = []
        for event in events {
            let decision = notifications.apply(event)
            decisions.append(decision)
            if decision.disposition != .stale, decision.projectsLifecycle {
                reducer.apply(notifications.lifecycleEvent(event), to: &state)
            }
        }
        return (state, decisions)
    }

    // MARK: - Resumed and interrupted Claude sessions (cm-128.26)

    private static let secondSurface = "5E7A11AA-0000-4000-8000-000000000002"

    private func claudeEvent(
        _ sequence: Int64,
        _ kind: AgentJournalEventKind,
        session: String,
        occurredAtMs: Int64,
        surfaceId: String? = nil,
        turn: String? = nil,
        request: String? = nil,
        child: String? = nil,
        declaredPhase: AgentLifecyclePhase? = nil,
        detail: String? = nil,
        nativeEvent: String? = nil,
        notify: Bool? = nil
    ) -> AgentJournalEvent {
        let shouldNotify = notify ?? [.turnCompleted, .idleObserved, .approvalRequested, .questionRequested, .errorReported].contains(kind)
        let notification = shouldNotify
            ? AgentJournalNotification(
                title: "Claude Code",
                subtitle: "",
                body: "Ready",
                category: kind == .turnCompleted ? "turn-complete" : "needs-permission"
            )
            : nil
        let context: AgentAttentionContext? = (turn != nil || request != nil || child != nil || notification != nil)
            ? AgentAttentionContext(
                turnIdentity: turn,
                requestIdentity: child ?? request,
                notification: notification
            )
            : nil
        let draft = AgentJournalEventDraft(
            eventId: "e\(sequence)",
            kind: kind,
            occurredAtMs: occurredAtMs,
            source: "claude",
            agentKey: "claude_code",
            sessionId: session,
            workspaceId: workspace,
            surfaceId: surfaceId ?? surface,
            isSubagent: false,
            pendingWork: false,
            nativeEvent: nativeEvent,
            declaredPhase: declaredPhase,
            detail: detail,
            attention: context
        )
        return AgentJournalEvent(sequence: sequence, committedAtMs: sequence, draft: draft)
    }

    private func claudePhase(_ state: AgentLifecycleReducerState, surfaceId: String? = nil) -> AgentLifecyclePhase? {
        state.combinedPhase(surfaceId: surfaceId ?? surface, agentKey: "claude_code")
    }

    private func claudeOwner(_ state: AgentLifecycleReducerState, surfaceId: String? = nil) -> String? {
        state.newestLiveSession(surfaceId: surfaceId ?? surface, agentKey: "claude_code")?.sessionKey
    }

    @Test func resumedSessionAfterReplacementEndedShowsMarksAndNotifies() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionEnded, session: "A", occurredAtMs: 12),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 29),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 31, turn: "T1"),
        ])
        #expect(decisions[4].disposition != .stale)
        #expect(decisions[5].disposition != .stale)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)
    }

    @Test func resumedSessionAfterKillWithoutSessionEndShowsMarksAndWait() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(5, .turnStarted, session: "A", occurredAtMs: 31, turn: "T2"),
            claudeEvent(6, .questionRequested, session: "A", occurredAtMs: 32, turn: "T2", request: "q1"),
        ])
        #expect(decisions[3].disposition != .stale)
        #expect(decisions[4].disposition != .stale)
        #expect(decisions[5].disposition == .accepted)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .needsInput)
    }

    @Test func resumedSessionBeforeReplacedSessionEndArrivesStaysOwnedByResumed() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionEnded, session: "A", occurredAtMs: 12),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 31),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 32, turn: "T1"),
        ])
        #expect(decisions[3].disposition != .stale)
        #expect(decisions[5].disposition != .stale)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)

        let (afterEnd, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionEnded, session: "A", occurredAtMs: 12),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 31),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 32, turn: "T1"),
            claudeEvent(7, .sessionEnded, session: "A", occurredAtMs: 50),
        ])
        #expect(claudeOwner(afterEnd) == nil)
    }

    @Test func interruptedSessionReturnsFromNextEventIncludingDoubledAndCompactStarts() {
        let compact = AgentJournalEventDraft.compactSessionStartDetail
        let base = [
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(5, .sessionStarted, session: "B", occurredAtMs: 25, detail: compact),
            claudeEvent(6, .sessionEnded, session: "B", occurredAtMs: 30),
        ]
        let (between, _) = foldLikeTheApp(base)
        #expect(claudeOwner(between) == nil)
        #expect(claudePhase(between) == nil)

        let (afterTool, toolDecisions) = foldLikeTheApp(base + [
            claudeEvent(7, .stateChanged, session: "A", occurredAtMs: 31, declaredPhase: .running),
        ])
        #expect(toolDecisions[6].disposition != .stale)
        #expect(claudeOwner(afterTool) == "A")
        #expect(claudePhase(afterTool) == .running)
    }

    @Test func interruptedSessionThatReturnsWorksAndThenEndsClearsTheRow() {
        let (state, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .turnStarted, session: "A", occurredAtMs: 35, turn: "T2"),
            claudeEvent(6, .sessionEnded, session: "A", occurredAtMs: 40),
        ])
        #expect(claudeOwner(state) == nil)
        #expect(claudePhase(state) == nil)
    }

    @Test func interruptedSessionReturnsThroughAChainOfReplacements() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "C", occurredAtMs: 40),
            claudeEvent(5, .sessionEnded, session: "C", occurredAtMs: 41),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 42, turn: "T2"),
        ])
        #expect(decisions[5].disposition != .stale)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)
    }

    @Test func chainLateStartNeverTakesThePaneFromItsCurrentOwner() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "C", occurredAtMs: 40),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(6, .turnStarted, session: "C", occurredAtMs: 41, turn: "T2"),
        ])
        #expect(decisions[4].disposition == .stale)
        #expect(decisions[5].disposition != .stale)
        #expect(claudeOwner(state) == "C")
        #expect(claudePhase(state) == .running)
    }

    @Test func lateAndEqualStartsStayRefused() {
        for lateMs in [Int64(15), 20] {
            let (state, decisions) = foldLikeTheApp([
                claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
                claudeEvent(2, .sessionStarted, session: "B", occurredAtMs: 20),
                claudeEvent(3, .sessionStarted, session: "A", occurredAtMs: lateMs),
                claudeEvent(4, .turnStarted, session: "B", occurredAtMs: 22, turn: "T1"),
            ])
            #expect(decisions[2].disposition == .stale)
            #expect(decisions[3].disposition != .stale)
            #expect(claudeOwner(state) == "B")
        }
    }

    @Test func neverSeenStartAtOrBeforeOwnersTimeIsRefused() {
        for lateMs in [Int64(10), 20] {
            let (state, decisions) = foldLikeTheApp([
                claudeEvent(1, .sessionStarted, session: "B", occurredAtMs: 20),
                claudeEvent(2, .sessionStarted, session: "D", occurredAtMs: lateMs),
                claudeEvent(3, .turnStarted, session: "B", occurredAtMs: 21, turn: "T1"),
            ])
            #expect(decisions[1].disposition == .stale)
            #expect(decisions[2].disposition != .stale)
            #expect(claudeOwner(state) == "B")
            #expect(claudePhase(state) == .running)
        }
    }

    @Test func lateStartAfterOwnerEndedStaysRefused() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionEnded, session: "A", occurredAtMs: 12),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 15),
        ])
        #expect(decisions[4].disposition == .stale)
        #expect(claudeOwner(state) == nil)

        let (state2, decisions2) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .turnStarted, session: "A", occurredAtMs: 31, turn: "T2"),
            claudeEvent(6, .sessionStarted, session: "X", occurredAtMs: 15),
            claudeEvent(7, .turnStarted, session: "A", occurredAtMs: 40, turn: "T3"),
        ])
        #expect(decisions2[5].disposition == .stale)
        #expect(decisions2[6].disposition != .stale)
        #expect(claudeOwner(state2) == "A")
    }

    @Test func supersededStaleEndFromCLIDoesNotEndWorkingInterruptedSession() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "A", occurredAtMs: 25, detail: "superseded-stale"),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(6, .stateChanged, session: "A", occurredAtMs: 35, declaredPhase: .running),
        ])
        #expect(decisions[3].disposition == .stale)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)
    }

    @Test func interruptedMidTurnCompletionAnnouncesAndSettlesToIdle() {
        let (state1, decisions1) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .turnCompleted, session: "A", occurredAtMs: 40, turn: "T1"),
        ])
        #expect(decisions1.last?.disposition == .accepted)
        #expect(claudeOwner(state1) == "A")
        #expect(claudePhase(state1) == .idle)

        let (state2, decisions2) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .turnStarted, session: "A", occurredAtMs: 25, turn: "T2"),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(6, .turnCompleted, session: "A", occurredAtMs: 40, turn: "T2"),
        ])
        #expect(decisions2.last?.disposition == .accepted)
        #expect(claudeOwner(state2) == "A")
        #expect(claudePhase(state2) == .idle)
    }

    @Test func alreadyAnnouncedTurnKeepsItsCompletionIdentityAfterReturn() {
        let (_, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .turnCompleted, session: "A", occurredAtMs: 15, turn: "T1"),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(6, .turnCompleted, session: "A", occurredAtMs: 40, turn: "T1"),
        ])
        #expect(decisions[5].disposition != .accepted || decisions[5].identity == decisions[2].identity)
    }

    @Test func twoInterruptionsGiveEachReturnItsOwnNotificationIdentity() {
        let (_, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(3, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(4, .turnCompleted, session: "A", occurredAtMs: 40),
            claudeEvent(5, .sessionStarted, session: "C", occurredAtMs: 50),
            claudeEvent(6, .sessionEnded, session: "C", occurredAtMs: 60),
            claudeEvent(7, .turnCompleted, session: "A", occurredAtMs: 70),
        ])
        #expect(decisions[3].identity != nil)
        #expect(decisions[6].identity != nil)
        #expect(decisions[3].identity != decisions[6].identity)
    }

    @Test func resumedMidTurnShowsUnknownUntilNextWorkEvent() {
        let (state, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 40),
        ])
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .unknown)
    }

    @Test func helperFinishedWhileReplacedOrLeftListedDoesNotHoldBackCompletion() {
        let (state1, decisions1) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .childSpawned, session: "A", occurredAtMs: 15, child: "c1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .childCompleted, session: "A", occurredAtMs: 25, child: "c1"),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 31, turn: "T2"),
            claudeEvent(7, .turnCompleted, session: "A", occurredAtMs: 40, turn: "T2"),
        ])
        #expect(decisions1.last?.disposition == .accepted)
        #expect(claudePhase(state1) == .idle)

        let (state2, decisions2) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .childSpawned, session: "A", occurredAtMs: 15, child: "c1"),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(6, .idleObserved, session: "A", occurredAtMs: 40),
        ])
        #expect(decisions2.last?.disposition == .accepted)
        #expect(claudePhase(state2) == .idle)
    }

    @Test func openPermissionBeforeReplacementIsHeardAgainAfterReturn() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 100),
            claudeEvent(2, .approvalRequested, session: "A", occurredAtMs: 1000, request: "r1", declaredPhase: .needsInput, nativeEvent: "PermissionRequest"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 2000),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 4000),
            claudeEvent(5, .approvalRequested, session: "A", occurredAtMs: 7000, declaredPhase: .needsInput, nativeEvent: "Notification"),
        ])
        #expect(decisions.last?.disposition == .accepted)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .needsInput)
    }

    @Test func newTurnFinishedWithDifferentTurnIdAfterReturnIsAccepted() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .stateChanged, session: "A", occurredAtMs: 35, declaredPhase: .running),
            claudeEvent(6, .turnCompleted, session: "A", occurredAtMs: 40, turn: "T3"),
        ])
        #expect(decisions.last?.disposition == .accepted)
        #expect(claudePhase(state) == .idle)
    }

    @Test func answeringWaitAfterPriorFinishedTurnShowsRunning() {
        let (state, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .turnCompleted, session: "A", occurredAtMs: 15, turn: "T1"),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(6, .approvalRequested, session: "A", occurredAtMs: 35, turn: "T2", request: "r2"),
            claudeEvent(7, .attentionResolved, session: "A", occurredAtMs: 40, request: "r2"),
        ])
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)
    }

    @Test func replacedSessionsRealEndIsSupersededEndAndLeavesOwnerUntouched() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .turnStarted, session: "B", occurredAtMs: 25, turn: "T9"),
            claudeEvent(5, .sessionEnded, session: "A", occurredAtMs: 30),
        ])
        #expect(decisions.last?.disposition.rawValue == "supersededEnd")
        #expect(decisions.last?.invalidatedCorrelationKeys.isEmpty == true)
        #expect(claudeOwner(state) == "B")
        #expect(claudePhase(state) == .running)
    }

    @Test func sessionEndedBeforeOrWhileReplacedStaysEndedAndRejectsOlderTurn() {
        let (beforeState, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .sessionEnded, session: "A", occurredAtMs: 12),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "B", occurredAtMs: 30),
            claudeEvent(5, .stateChanged, session: "A", occurredAtMs: 35, declaredPhase: .running),
        ])
        #expect(claudeOwner(beforeState) == nil)

        for doubledEnd in [false, true] {
            let ends = doubledEnd
                ? [claudeEvent(4, .sessionEnded, session: "A", occurredAtMs: 25),
                   claudeEvent(5, .sessionEnded, session: "A", occurredAtMs: 25),
                   claudeEvent(6, .sessionEnded, session: "B", occurredAtMs: 40)]
                : [claudeEvent(4, .sessionEnded, session: "A", occurredAtMs: 25),
                   claudeEvent(6, .sessionEnded, session: "B", occurredAtMs: 40)]
            let (whileState, _) = foldLikeTheApp([
                claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
                claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
                claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            ] + ends + [
                claudeEvent(8, .stateChanged, session: "A", occurredAtMs: 45, declaredPhase: .running),
            ])
            #expect(claudeOwner(whileState) == nil)
        }

        let (lateTurnState, lateTurnDecisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionEnded, session: "A", occurredAtMs: 45),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 50),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 44, turn: "T2"),
        ])
        #expect(claudeOwner(lateTurnState) == nil)
        #expect(lateTurnDecisions.last?.disposition == .stale)
    }

    @Test func endOlderThanSessionsOwnLastEventIsStaleAndSessionStillReturns() {
        let (state, decisions) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 20, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 30),
            claudeEvent(4, .sessionEnded, session: "A", occurredAtMs: 15),
            claudeEvent(5, .sessionEnded, session: "B", occurredAtMs: 40),
            claudeEvent(6, .stateChanged, session: "A", occurredAtMs: 50, declaredPhase: .running),
        ])
        #expect(decisions[3].disposition == .stale)
        #expect(claudeOwner(state) == "A")
        #expect(claudePhase(state) == .running)
    }

    @Test func movedAndReplacedClaudeSessionIsNeverLiveOnTwoPanesAndCanReturn() {
        let other = Self.secondSurface
        let (movedAndReplaced, decisions1) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, surfaceId: other, turn: "T1"),
            claudeEvent(3, .sessionEnded, session: "A", occurredAtMs: 12, surfaceId: other),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 30),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 31, turn: "T2"),
        ])
        #expect(decisions1[4].disposition != .stale)
        #expect(decisions1[5].disposition != .stale)
        #expect(claudeOwner(movedAndReplaced) == "A")
        #expect(claudeOwner(movedAndReplaced, surfaceId: other) == nil)

        let (movedWhileReplaced, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "A", occurredAtMs: 30, surfaceId: other),
            claudeEvent(5, .turnStarted, session: "A", occurredAtMs: 31, surfaceId: other, turn: "T2"),
            claudeEvent(6, .sessionEnded, session: "B", occurredAtMs: 40),
        ])
        #expect(claudeOwner(movedWhileReplaced) == nil)
        #expect(claudeOwner(movedWhileReplaced, surfaceId: other) == "A")

        let (heardElsewhereThenEnded, _) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "B", occurredAtMs: 20),
            claudeEvent(4, .sessionStarted, session: "A", occurredAtMs: 30, surfaceId: other),
            claudeEvent(5, .sessionEnded, session: "A", occurredAtMs: 35, surfaceId: other),
            claudeEvent(6, .sessionEnded, session: "B", occurredAtMs: 40),
            claudeEvent(7, .stateChanged, session: "A", occurredAtMs: 45, declaredPhase: .running),
        ])
        #expect(claudeOwner(heardElsewhereThenEnded) == nil)
        #expect(claudeOwner(heardElsewhereThenEnded, surfaceId: other) == nil)

        let (backToEarlier, decisions2) = foldLikeTheApp([
            claudeEvent(1, .sessionStarted, session: "A", occurredAtMs: 10),
            claudeEvent(2, .turnStarted, session: "A", occurredAtMs: 11, turn: "T1"),
            claudeEvent(3, .sessionStarted, session: "A", occurredAtMs: 20, surfaceId: other),
            claudeEvent(4, .sessionStarted, session: "B", occurredAtMs: 30, surfaceId: other),
            claudeEvent(5, .sessionStarted, session: "A", occurredAtMs: 40),
            claudeEvent(6, .turnStarted, session: "A", occurredAtMs: 41, turn: "T2"),
        ])
        #expect(decisions2[4].disposition != .stale)
        #expect(decisions2[5].disposition != .stale)
        #expect(claudeOwner(backToEarlier) == "A")
        #expect(claudeOwner(backToEarlier, surfaceId: other) == "B")
    }

    @Test func nonClaudeRetiredSessionStartStaysRefusedAfterEndingElsewhere() {
        let other = Self.secondSurface
        let state = fold([
            event(1, .sessionStarted, session: "A", agentKey: "codex", source: "codex", surfaceId: surface, occurredAtMs: 10),
            event(2, .turnStarted, session: "A", agentKey: "codex", source: "codex", surfaceId: other, occurredAtMs: 20),
            event(3, .sessionEnded, session: "A", agentKey: "codex", source: "codex", surfaceId: other, occurredAtMs: 30),
            event(4, .sessionStarted, session: "A", agentKey: "codex", source: "codex", surfaceId: surface, occurredAtMs: 40),
        ])
        #expect(state.newestLiveSession(surfaceId: surface, agentKey: "codex") == nil)
    }

    /// A live session that Claude Code compacts sends SessionStart again (`source: "compact"`)
    /// and returns to the phase it was in, like a statechart's history state, instead of
    /// `unknown`. An `unknown` pane is never hibernated (cmux#39778).
    @Test func compactSessionStartKeepsTheLiveSessionsPhase() {
        let compact = AgentJournalEventDraft.compactSessionStartDetail
        let idle = foldThroughReconciler([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .turnCompleted),
            event(4, .sessionStarted, detail: compact),
        ])
        #expect(idle.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)

        let running = foldThroughReconciler([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .sessionStarted, detail: compact),
        ])
        #expect(running.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)

        let waiting = foldThroughReconciler([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .approvalRequested),
            event(4, .sessionStarted, detail: compact),
        ])
        #expect(waiting.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .needsInput)

        // An ended session that starts again is a new run: nothing to return to.
        let restarted = foldThroughReconciler([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .turnCompleted),
            event(4, .sessionEnded),
            event(5, .sessionStarted, detail: compact),
        ])
        #expect(restarted.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .unknown)
    }

    /// Any other repeat SessionStart (restart, `/clear`, resume) is still a new boundary for receipts and errors, but a live phase carries through. // cmux-rbf: changed on purpose (#cm-148.1): a reused-id SessionStart carries a live phase through (what-to-keep.md, cm-142's ruling; #cm-128.3, #cm-136.9)
    @Test func plainRepeatSessionStartKeepsALivePhase() { // cmux-rbf: changed on purpose (#cm-148.1): a reused-id SessionStart carries a live phase through (what-to-keep.md, cm-142's ruling; #cm-128.3, #cm-136.9)
        let state = foldThroughReconciler([
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .sessionStarted),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running) // cmux-rbf: changed on purpose (#cm-148.1): a reused-id SessionStart carries a live phase through (what-to-keep.md, cm-142's ruling; #cm-128.3, #cm-136.9)
    }

    @Test func sessionEndedClearsEntry() {
        let state = fold([event(1, .turnStarted), event(2, .sessionEnded)])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == nil)
        #expect(state.snapshot().phases[surface] == nil)
    }

    @Test func duplicateEventsAreIdempotent() {
        let events = [event(1, .turnStarted), event(2, .approvalRequested)]
        let once = fold(events)
        let twice = fold(events + events + [events[0]])
        #expect(once == twice)
    }

    @Test func newerSequenceCanApplyAfterTimestampSkew() {
        var state = AgentLifecycleReducerState()
        #expect(reducer.apply(event(1, .turnStarted), to: &state))
        let correction = event(2, .stateChanged, declaredPhase: .idle, occurredAtMs: 1)
        #expect(reducer.apply(correction, to: &state))
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func outOfOrderDeliveryConvergesToSequenceOrder() {
        let events = [
            event(1, .turnStarted),
            event(2, .approvalRequested),
            event(3, .turnStarted),
            event(4, .turnCompleted),
        ]
        let inOrder = fold(events)
        let shuffles: [[AgentJournalEvent]] = [
            [events[3], events[2], events[1], events[0]],
            [events[1], events[3], events[0], events[2]],
            [events[2], events[0], events[3], events[1]],
        ]
        for shuffled in shuffles {
            #expect(fold(shuffled).snapshot() == inOrder.snapshot())
        }
        #expect(inOrder.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func replayFromScratchReproducesState() {
        let events = [
            event(1, .sessionStarted),
            event(2, .turnStarted),
            event(3, .questionRequested),
            event(4, .turnStarted),
            event(5, .turnCompleted),
            event(6, .turnStarted),
        ]
        var incremental = AgentLifecycleReducerState()
        for entry in events {
            reducer.apply(entry, to: &incremental)
        }
        let replayed = fold(events)
        #expect(incremental == replayed)
        #expect(replayed.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
    }

    @Test func multiSessionCombinePrecedence() {
        // Newer session running while an older session is stuck needsInput:
        // running wins (the pane is visibly busy).
        let state = fold([
            event(1, .approvalRequested, session: "old"),
            event(2, .turnStarted, session: "new"),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)

        // Once the newer session completes, it is still the newest, so it decides.
        // cmux-rbf: changed on purpose (#cm-128.6): the stuck old session no longer pins needsInput; within one agent the
        // newest live session's state shows and older sessions draw nothing.
        let stuck = fold([
            event(1, .approvalRequested, session: "old"),
            event(2, .turnStarted, session: "new"),
            event(3, .turnCompleted, session: "new"),
        ])
        #expect(stuck.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)

        let cleaned = fold([
            event(1, .approvalRequested, session: "old"),
            event(2, .turnStarted, session: "new"),
            event(3, .sessionEnded, session: "old"),
            event(4, .turnCompleted, session: "new"),
        ])
        #expect(cleaned.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func sessionBoundaryRetiresARecoveredOlderError() {
        let state = fold([
            event(1, .errorReported, session: "old"),
            event(2, .sessionStarted, session: "new"),
            event(3, .turnCompleted, session: "new"),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func movedSessionRetiresTheOldPaneProjection() {
        let movedSurface = "5E7A11AA-0000-4000-8000-000000000002"
        let state = fold([
            event(1, .errorReported, surfaceId: surface),
            event(2, .sessionStarted, surfaceId: movedSurface),
            event(3, .turnCompleted, surfaceId: movedSurface),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == nil)
        #expect(state.combinedPhase(surfaceId: movedSurface, agentKey: "claude_code") == .idle)
    }

    @Test func outOfOrderPaneMoveDoesNotRetireNewerOldProjection() {
        let movedSurface = "5E7A11AA-0000-4000-8000-000000000002"
        let state = fold([
            event(3, .errorReported, surfaceId: surface),
            event(2, .sessionStarted, surfaceId: movedSurface),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .error)
        #expect(state.combinedPhase(surfaceId: movedSurface, agentKey: "claude_code") == .unknown)
    }

    @Test func lateSupersededSessionEventsCannotResurrectError() {
        let oldError = event(1, .errorReported, session: "old")
        let replacement = event(2, .sessionStarted, session: "new")
        let lateOldStart = event(1, .sessionStarted, session: "old")
        let lateOldError = event(3, .errorReported, session: "old")
        let state = fold([replacement, oldError, lateOldStart, lateOldError])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .unknown)
    }

    @Test func paneMoveWithOlderTimestampKeepsTheNewerOriginProjection() {
        let movedSurface = "5E7A11AA-0000-4000-8000-000000000002"
        let state = fold([
            event(1, .errorReported, surfaceId: surface, occurredAtMs: 100),
            event(2, .sessionStarted, surfaceId: movedSurface, occurredAtMs: 50),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .error)
        #expect(state.combinedPhase(surfaceId: movedSurface, agentKey: "claude_code") == .unknown)
    }

    @Test func movedSessionCanReturnToItsRetiredOriginSurface() {
        let movedSurface = "5E7A11AA-0000-4000-8000-000000000002"
        let state = fold([
            event(1, .turnStarted, surfaceId: surface),
            event(2, .sessionStarted, surfaceId: movedSurface),
            event(3, .sessionStarted, surfaceId: surface),
            event(4, .turnStarted, surfaceId: surface),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
        #expect(state.combinedPhase(surfaceId: movedSurface, agentKey: "claude_code") == nil)
    }

    @Test(arguments: ["codex", "grok", "gemini", "antigravity"])
    func nonClaudeMovedSessionCanReturnToItsRetiredOriginSurface(agentKey: String) {
        let movedSurface = "5E7A11AA-0000-4000-8000-000000000002"
        let state = fold([
            event(1, .turnStarted, session: "agent-session", agentKey: agentKey, source: agentKey, surfaceId: surface),
            event(2, .sessionStarted, session: "agent-session", agentKey: agentKey, source: agentKey, surfaceId: movedSurface),
            event(3, .sessionStarted, session: "agent-session", agentKey: agentKey, source: agentKey, surfaceId: surface),
            event(4, .turnStarted, session: "agent-session", agentKey: agentKey, source: agentKey, surfaceId: surface),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: agentKey) == .running)
        #expect(state.combinedPhase(surfaceId: movedSurface, agentKey: agentKey) == nil)
    }

    @Test func subagentEventsNeverDriveSurfaceLifecycle() {
        let state = fold([event(1, .turnStarted, isSubagent: true)])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == nil)
    }

    @Test func unattributedEventsBecomeDiagnosticsNotState() {
        let state = fold([
            event(1, .approvalRequested, unattributedReason: "target-unresolved"),
        ])
        #expect(state.snapshot().phases.isEmpty)
        #expect(state.unattributedEvents.count == 1)
        #expect(state.unattributedEvents[0].draft.unattributedReason == "target-unresolved")
    }

    @Test func childAndObservationEventsKeepPhase() {
        let state = fold([
            event(1, .turnStarted),
            event(2, .childSpawned),
            event(3, .stateChanged),
            event(4, .childCompleted),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
        // Watermark advanced: replaying event 3 changes nothing.
        var mutated = state
        let changed = reducer.apply(event(3, .stateChanged), to: &mutated)
        #expect(!changed)
        #expect(mutated == state)
    }

    @Test func observationArrivingBeforeLifecycleEventDoesNotMaskIt() {
        // A pure observation carries no watermark: a lifecycle event that
        // arrives after a higher-sequence observation still applies, so the
        // fold converges regardless of delivery order.
        let events = [
            event(1, .turnStarted),
            event(2, .stateChanged),
        ]
        let inOrder = fold(events)
        let reversed = fold([events[1], events[0]])
        #expect(inOrder.snapshot() == reversed.snapshot())
        #expect(reversed.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
    }

    @Test func declaredPhaseCorrectionApplies() {
        let state = fold([
            event(1, .turnStarted),
            event(2, .stateChanged, declaredPhase: .idle),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .idle)
    }

    @Test func snapshotDiffProducesAssignmentsAndClears() {
        let before = fold([event(1, .turnStarted)]).snapshot()
        let after = fold([event(1, .turnStarted), event(2, .sessionEnded)]).snapshot()
        let assignments = after.assignments(since: before)
        #expect(assignments == [
            AgentLifecycleAssignment(surfaceId: surface, agentKey: "claude_code", phase: nil),
        ])

        let changed = fold([event(1, .turnStarted), event(2, .questionRequested)]).snapshot()
        #expect(changed.assignments(since: before) == [
            AgentLifecycleAssignment(surfaceId: surface, agentKey: "claude_code", phase: .needsInput),
        ])
        #expect(changed.assignments(since: changed).isEmpty)
    }

    @Test func distinctAgentsOnOneSurfaceAreIndependent() {
        let state = fold([
            event(1, .turnStarted, agentKey: "claude_code"),
            event(2, .approvalRequested, session: "s2", agentKey: "codex"),
        ])
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "claude_code") == .running)
        #expect(state.combinedPhase(surfaceId: surface, agentKey: "codex") == .needsInput)
    }
}
