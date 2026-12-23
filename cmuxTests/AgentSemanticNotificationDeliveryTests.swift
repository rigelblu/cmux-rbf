import CMUXAgentLaunch
import CmuxFoundation
import CmuxAgentJournal
import CmuxNotifications
import CmuxSettings
import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Test-only installation control over the shared coordinator's internal state.
extension FeedCoordinator {
    @MainActor var notificationCenterForTesting: (any UserNotificationCenterServing)? { userNotificationCenter }

    @MainActor
    func restoreInstallationForTesting(store: WorkstreamStore?, journal: AgentJournalLifecycleCenter,
                                       center: (any UserNotificationCenterServing)?) {
        waiterRegistry.discardInactive()
        self.store = store
        self.notificationJournal = journal
        self.userNotificationCenter = center
    }

    func waiterCountForTesting(requestId: String) -> Int { waiterRegistry.subscriberCount(requestId) }
}

extension AgentNotificationRegressionTests {
    @Test(arguments: ["claude", "codex"])
    func answeringAnUncorrelatedAgentPromptClearsItsRing(source: String) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        // Same-session prompts are admitted only for the session bound to
        // the surface (AgentJournalLifecycleCenter.notificationRequestIsCurrent).
        bindAgentSession(fixture, source: source)

        #expect(
            AgentNotificationDelivery().enqueue(
                workspaceID: fixture.source.id,
                surfaceID: fixture.panelId,
                title: "agent question",
                subtitle: "",
                body: "Answer needed",
                category: .needsPermission,
                pending: false,
                agentKind: source,
                sessionId: "session"
            )
        )
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.notifications.count == 1)
        fixture.store.setFocusedReadIndicator(forTabId: fixture.source.id, surfaceId: fixture.panelId)

        // A later same-session hook proves that the prompt was answered even
        // when the original terminal notification had no producer key.
        FeedCoordinator.shared.clearSemanticFeedNotification(
            requestId: "answered",
            source: source,
            sessionId: "session",
            workspaceId: fixture.source.id,
            surfaceId: fixture.panelId
        )

        #expect(fixture.store.notifications.isEmpty)
        #expect(!fixture.store.hasVisibleNotificationIndicator(
            forTabId: fixture.source.id,
            surfaceId: fixture.panelId
        ))
    }

    private func bindAgentSession(_ fixture: Fixture, source: String, session: String = "session") {
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
            name: source, kind: source, command: "agent resume", checkpointId: session, source: "agent-hook", updatedAt: 1)
    }

    private func semanticEvent(_ fixture: Fixture, source: String, sequence: Int64 = 1,
                               request: String = "approval", session: String = "session") -> AgentJournalEvent {
        bindAgentSession(fixture, source: source, session: session)
        return AgentJournalEvent(sequence: sequence, committedAtMs: sequence,
            draft: AgentJournalEventDraft(kind: .approvalRequested, occurredAtMs: sequence,
                source: source, agentKey: source == "claude" ? "claude_code" : source,
                sessionId: session, workspaceId: fixture.source.id.uuidString,
                surfaceId: fixture.panelId.uuidString,
                attention: AgentAttentionContext(requestIdentity: request,
                    notification: AgentJournalNotification(title: "Semantic approval", subtitle: "",
                        body: "Approval needed", category: "needs-permission"))))
    }

    @Test(arguments: ["claude", "codex"])
    func semanticReplayAfterReadDoesNotRepeatEffects(source: String) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = try AgentJournalStore(databaseURL: url.appendingPathComponent("journal.sqlite"))
        defer { journal.close() }
        var reconciler = AgentNotificationReconciler()
        var deliveries: [TerminalNotificationPolicyEffects] = []
        fixture.store.configureNotificationDeliveryHandlerForTesting { _, _, effects in deliveries.append(effects) }
        let first = semanticEvent(fixture, source: source)
        let decision = reconciler.apply(first)
        #expect(AgentJournalLifecycleCenter.claimNotification(first, decision: decision, store: journal))
        AgentJournalLifecycleCenter.deliverNotification(first, identity: try #require(decision.identity))
        TerminalMutationBus.shared.drainForTesting()
        #expect(deliveries.count == 1)
        let effects = try #require(deliveries.first)
        #expect(effects.desktop && effects.sound && effects.command)
        #expect(effects.record && effects.markUnread && effects.paneFlash && effects.reorderWorkspace)
        #expect(fixture.store.notifications.count == 1)
        #expect(fixture.store.hasUnreadNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        #expect(fixture.store.hasUnreadNotificationRequiringPaneFlash(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        fixture.store.clearNotifications(forTabId: fixture.source.id, surfaceId: fixture.panelId)
        let replay = semanticEvent(fixture, source: source, sequence: 2)
        #expect(!AgentJournalLifecycleCenter.claimNotification(replay, decision: reconciler.apply(replay), store: journal))
        TerminalMutationBus.shared.drainForTesting()
        #expect(deliveries.count == 1)
        #expect(fixture.store.notifications.isEmpty)
    }

    @Test func codexProgressHookClearsPromptRingAndWorkspaceCount() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let event = semanticEvent(fixture, source: "codex", session: "session")
        var reconciler = AgentNotificationReconciler()
        let decision = reconciler.apply(event)
        AgentJournalLifecycleCenter.deliverNotification(
            event,
            identity: try #require(decision.identity)
        )
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.unreadCount(forTabId: fixture.source.id) == 1)
        #expect(fixture.store.hasVisibleNotificationIndicator(
            forTabId: fixture.source.id,
            surfaceId: fixture.panelId
        ))

        #expect(
            AgentNotificationDelivery().enqueue(
                workspaceID: fixture.source.id,
                surfaceID: fixture.panelId,
                title: "Codex second question",
                subtitle: "",
                body: "Another answer needed",
                category: .needsPermission,
                pending: false,
                agentKind: "codex",
                correlationKey: "later-question",
                sessionId: "session"
            )
        )
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.unreadCount(forTabId: fixture.source.id) == 2)

        let progressed = WorkstreamEvent(
            sessionId: "session",
            hookEventName: .postToolUse,
            source: "codex",
            workspaceId: fixture.source.id.uuidString,
            surfaceId: fixture.panelId.uuidString,
            toolName: "Bash",
            extraFieldsJSON: #"{"_hook_sent_at_ms":9999999999999,"_cmux_ordered_hook":true,"tool_use_id":"next-tool"}"#
        )
        FeedCoordinator.shared.clearAgentPromptNotificationsSuperseded(by: progressed)

        #expect(fixture.store.unreadCount(forTabId: fixture.source.id) == 1)
        #expect(fixture.store.notifications.map(\.title) == ["Codex second question"])
        #expect(fixture.store.hasVisibleNotificationIndicator(
            forTabId: fixture.source.id,
            surfaceId: fixture.panelId
        ))
    }

    @Test func terminalInputClearsCodexPromptRingAndWorkspaceCount() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "codex")
        #expect(AgentNotificationDelivery().enqueue(
            workspaceID: fixture.source.id,
            surfaceID: fixture.panelId,
            title: "Codex approval",
            subtitle: "",
            body: "Answer needed",
            category: .needsPermission,
            pending: false,
            agentKind: "codex",
            sessionId: "session"
        ))
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.unreadCount(forTabId: fixture.source.id) == 1)
        #expect(fixture.source.clearAgentAttentionNotificationOnTerminalInput(panelId: fixture.panelId))
        #expect(fixture.store.unreadCount(forTabId: fixture.source.id) == 0)
        #expect(!fixture.store.hasVisibleNotificationIndicator(
            forTabId: fixture.source.id,
            surfaceId: fixture.panelId
        ))
    }

    @Test(arguments: ["claude", "codex"])
    func semanticNotificationFollowsMovedSurfaceAndRejectsMissingSurface(source: String) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let event = semanticEvent(fixture, source: source)
        try movePanel(fixture)
        #expect(AgentJournalLifecycleCenter.notificationTargetIsCurrent(event.draft))
        AgentJournalLifecycleCenter.deliverNotification(event, identity: "semantic-event")
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.notifications.map(\.tabId) == [fixture.destination.id])
        #expect(!fixture.store.hasUnreadNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        var stale = event.draft
        stale.surfaceId = UUID().uuidString
        #expect(!AgentJournalLifecycleCenter.notificationTargetIsCurrent(stale))
    }

    @Test(arguments: ["claude", "codex"])
    func continuationCancelsQueuedSemanticEffectsWithoutClearingLaterApproval(source: String) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        var reconciler = AgentNotificationReconciler()
        let first = semanticEvent(fixture, source: source)
        let decision = reconciler.apply(first)
        AgentJournalLifecycleCenter.deliverNotification(first, identity: try #require(decision.identity))
        var continuation = first.draft
        continuation.kind = .turnStarted
        continuation.occurredAtMs = 2
        continuation.attention = AgentAttentionContext(turnIdentity: "next-turn")
        let continued = AgentJournalEvent(sequence: 2, committedAtMs: 2, draft: continuation)
        AgentJournalLifecycleCenter.clearInvalidatedNotifications(continued, decision: reconciler.apply(continued))
        let later = semanticEvent(fixture, source: source, sequence: 3, request: "later")
        let next = reconciler.apply(later)
        AgentJournalLifecycleCenter.deliverNotification(later, identity: try #require(next.identity))
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.notifications.count == 1)
        #expect(fixture.store.notifications.first?.correlationKey == next.identity)
    }
    @Test(arguments: ["claude", "codex"])
    func finalDeliveryRejectsReplacedSessionButAcceptsItsResume(source: String) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let event = semanticEvent(fixture, source: source)
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
            name: source, kind: source, command: "agent resume", checkpointId: "replacement",
            source: "agent-hook", updatedAt: 1)
        #expect(!AgentJournalLifecycleCenter.notificationTargetIsCurrent(event.draft))
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId]?.checkpointId = "session"
        #expect(AgentJournalLifecycleCenter.notificationTargetIsCurrent(event.draft))
        let request = TerminalNotificationPolicyRequest(tabId: fixture.source.id,
            surfaceId: fixture.panelId, title: "Agent", subtitle: "", body: "Ready", cwd: nil,
            isAppFocused: false, isFocusedPanel: false,
            agent: TerminalNotificationPolicyAgentContext(kind: source, sessionId: "session"))
        #expect(AgentJournalLifecycleCenter.notificationRequestIsCurrent(request))
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId]?.checkpointId = "replacement"
        #expect(!AgentJournalLifecycleCenter.notificationRequestIsCurrent(request))
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId]?.checkpointId = "session"
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId]?.kind = source == "claude" ? "codex" : "claude"
        #expect(!AgentJournalLifecycleCenter.notificationRequestIsCurrent(request))
        fixture.source.surfaceResumeBindingsByPanelId.removeValue(forKey: fixture.panelId)
        #expect(!AgentJournalLifecycleCenter.notificationRequestIsCurrent(request))
    }

    @MainActor private final class FeedEffectRecorder {
        var banners = 0
        var unreadWhenBannerPosted = false
    }

    @Test(arguments: ["claude", "codex"], [false, true])
    func genuineFeedWaitSharesAdmissionAndRecordedEffects(source: String, duplicate: Bool) async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"))
        let previousStore = FeedCoordinator.shared.store
        let previousJournal = FeedCoordinator.shared.notificationJournal
        let previousObserver = FeedCoordinatorTestHooks.notificationPostObserver
        let previousCenter = FeedCoordinator.shared.notificationCenterForTesting
        defer {
            FeedCoordinatorTestHooks.notificationPostObserver = previousObserver
            FeedCoordinator.shared.restoreInstallationForTesting(store: previousStore,
                journal: previousJournal, center: previousCenter)
        }
        FeedCoordinator.shared.install(store: WorkstreamStore(ringCapacity: 10), notificationJournal: journal)
        let recorder = FeedEffectRecorder()
        let banner = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { banner.continuation.finish() }
        let requestID = UUID().uuidString
        let workspaceID = fixture.source.id
        let surfaceID = fixture.panelId
        fixture.source.surfaceResumeBindingsByPanelId[surfaceID] = SurfaceResumeBindingSnapshot(
            name: source, kind: source, command: "agent resume", checkpointId: "feed-session", source: "agent-hook", updatedAt: 1)
        FeedCoordinatorTestHooks.notificationPostObserver = { _, request in
            MainActor.assumeIsolated {
                guard request == requestID else { return }
                recorder.banners += 1
                recorder.unreadWhenBannerPosted = TerminalNotificationStore.shared
                    .hasUnreadNotification(forTabId: workspaceID, surfaceId: surfaceID)
                banner.continuation.yield(())
            }
        }
        let event = WorkstreamEvent(sessionId: try #require(FeedWorkstreamIdentifier(agentID: source, sessionID: "feed-session")).rawValue,
            hookEventName: .permissionRequest, source: source,
            workspaceId: workspaceID.uuidString, surfaceId: surfaceID.uuidString,
            toolName: "Tool", requestId: requestID)
        let primary = Task.detached {
            let result = FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 15)
            banner.continuation.finish()
            return result
        }
        var iterator = banner.stream.makeAsyncIterator()
        let posted = await iterator.next()
        #expect(posted != nil)
        var secondary: Task<FeedCoordinator.IngestBlockingResult, Never>?
        if duplicate {
            secondary = Task.detached { FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 15) }
            let deadline = ContinuousClock.now + .seconds(5)
            while FeedCoordinator.shared.waiterCountForTesting(requestId: requestID) < 2, ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(FeedCoordinator.shared.waiterCountForTesting(requestId: requestID) == 2)
        }
        FeedCoordinator.shared.deliverReply(requestId: requestID, decision: .permission(.once))
        let result = await primary.value
        guard case .resolved(let itemID, _) = result else {
            Issue.record("A genuine Feed wait must notify and accept its reply: \(result)")
            return
        }
        if let secondary {
            guard case .resolved(let duplicateID, _) = await secondary.value else {
                Issue.record("A duplicate waiter lost the shared reply")
                return
            }
            #expect(duplicateID == itemID)
        }
        #expect(recorder.banners == 1)
        #expect(recorder.unreadWhenBannerPosted)
    }
    /// cm-128.1 (Q22, Scenario 26): his accepted key in the pane cancels the open Feed card. The blocked Feed call ends
    /// `.unavailable` (the waiter registry's terminal result for an invalidated request) instead of waiting out its timeout.
    @Test(arguments: ["claude", "codex"])
    func acceptedPaneInputCancelsTheOpenFeedWait(source: String) async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"))
        let previousStore = FeedCoordinator.shared.store
        let previousJournal = FeedCoordinator.shared.notificationJournal
        let previousObserver = FeedCoordinatorTestHooks.notificationPostObserver
        let previousCenter = FeedCoordinator.shared.notificationCenterForTesting
        defer {
            FeedCoordinatorTestHooks.notificationPostObserver = previousObserver
            FeedCoordinator.shared.restoreInstallationForTesting(store: previousStore,
                journal: previousJournal, center: previousCenter)
        }
        FeedCoordinator.shared.install(store: WorkstreamStore(ringCapacity: 10), notificationJournal: journal)
        let banner = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { banner.continuation.finish() }
        let requestID = UUID().uuidString
        let workspaceID = fixture.source.id
        let surfaceID = fixture.panelId
        fixture.source.surfaceResumeBindingsByPanelId[surfaceID] = SurfaceResumeBindingSnapshot(
            name: source, kind: source, command: "agent resume", checkpointId: "feed-session", source: "agent-hook", updatedAt: 1)
        FeedCoordinatorTestHooks.notificationPostObserver = { _, request in
            MainActor.assumeIsolated {
                guard request == requestID else { return }
                banner.continuation.yield(())
            }
        }
        let event = WorkstreamEvent(sessionId: try #require(FeedWorkstreamIdentifier(agentID: source, sessionID: "feed-session")).rawValue,
            hookEventName: .permissionRequest, source: source,
            workspaceId: workspaceID.uuidString, surfaceId: surfaceID.uuidString,
            toolName: "Tool", requestId: requestID)
        let blocked = Task.detached {
            let result = FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 15)
            banner.continuation.finish()
            return result
        }
        var iterator = banner.stream.makeAsyncIterator()
        #expect(await iterator.next() != nil, "the Feed wait never posted its banner")
        journal.resolvePaneInput(workspaceId: workspaceID, surfaceId: surfaceID, isEscape: false)
        guard case .unavailable = await blocked.value else {
            Issue.record("Accepted pane input must cancel the open Feed wait")
            return
        }
    }

    @Test(arguments: ["claude", "codex"])
    func feedLateToolResultKeepsSettledCompletionIdle(source: String) throws {
        let workspace = UUID().uuidString
        let surface = UUID().uuidString
        var reconciler = AgentNotificationReconciler()
        let completed = AgentJournalEvent(sequence: 1, committedAtMs: 100,
            draft: AgentJournalEventDraft(kind: .turnCompleted, occurredAtMs: 100,
                source: source, agentKey: source, sessionId: "session",
                workspaceId: workspace, surfaceId: surface,
                attention: AgentAttentionContext(turnIdentity: "turn")))
        _ = reconciler.apply(completed)
        let event = WorkstreamEvent(sessionId: "session", hookEventName: .postToolUse,
            source: source, workspaceId: workspace, surfaceId: surface,
            toolName: "Tool", extraFieldsJSON: "{\"tool_use_id\":\"ordinary-tool\",\"turn_id\":\"turn\"}")
        let draft = try #require(AgentFeedSemanticInput(event: event, agentKey: source).draft())
        #expect(!draft.pendingWork)
        let result = AgentJournalEvent(sequence: 2, committedAtMs: 200, draft: draft)
        #expect(reconciler.apply(result).invalidatedCorrelationKeys.isEmpty)
        #expect(reconciler.lifecycleEvent(result).draft.declaredPhase == .idle)
    }

    @Test(arguments: ["claude", "codex"])
    func feedIdentitylessLateToolResultKeepsSettledCompletionIdle(source: String) throws {
        let workspace = UUID().uuidString
        let surface = UUID().uuidString
        var reconciler = AgentNotificationReconciler()
        let completed = AgentJournalEvent(sequence: 1, committedAtMs: 100,
            draft: AgentJournalEventDraft(kind: .turnCompleted, occurredAtMs: 100,
                source: source, agentKey: source, sessionId: "session",
                workspaceId: workspace, surfaceId: surface,
                attention: AgentAttentionContext(turnIdentity: "turn")))
        _ = reconciler.apply(completed)
        let event = WorkstreamEvent(sessionId: "session", hookEventName: .postToolUse,
            source: source, workspaceId: workspace, surfaceId: surface,
            toolName: "Tool", extraFieldsJSON: "{\"turn_id\":\"turn\"}")
        let draft = try #require(AgentFeedSemanticInput(event: event, agentKey: source).draft())
        #expect(draft.kind == .stateChanged)
        #expect(draft.attention?.requestIdentity == nil)
        let result = AgentJournalEvent(sequence: 2, committedAtMs: 200, draft: draft)
        _ = reconciler.apply(result)
        #expect(reconciler.lifecycleEvent(result).draft.declaredPhase == .idle)
    }

    @Test(arguments: ["claude", "codex"])
    func feedToolActivityReopensAContinuation(source: String) throws {
        let workspace = UUID().uuidString
        let surface = UUID().uuidString
        var reconciler = AgentNotificationReconciler()
        let completed = AgentJournalEvent(sequence: 1, committedAtMs: 100,
            draft: AgentJournalEventDraft(kind: .turnCompleted, occurredAtMs: 100,
                source: source, agentKey: source, sessionId: "session",
                workspaceId: workspace, surfaceId: surface,
                attention: AgentAttentionContext(turnIdentity: "turn")))
        _ = reconciler.apply(completed)
        let event = WorkstreamEvent(sessionId: "session", hookEventName: .postToolUse,
            source: source, workspaceId: workspace, surfaceId: surface,
            toolName: "Tool", extraFieldsJSON: "{\"tool_use_id\":\"ordinary-tool\",\"turn_id\":\"continuation\"}")
        let draft = try #require(AgentFeedSemanticInput(event: event, agentKey: source).draft())
        let result = AgentJournalEvent(sequence: 2, committedAtMs: 200, draft: draft)
        _ = reconciler.apply(result)
        #expect(reconciler.lifecycleEvent(result).draft.declaredPhase == .running)
    }

    @Test(arguments: ["claude", "codex"])
    func feedPreToolActivityReopensSettledCompletion(source: String) throws {
        let workspace = UUID().uuidString
        let surface = UUID().uuidString
        var reconciler = AgentNotificationReconciler()
        let completed = AgentJournalEvent(sequence: 1, committedAtMs: 100,
            draft: AgentJournalEventDraft(kind: .turnCompleted, occurredAtMs: 100,
                source: source, agentKey: source, sessionId: "session",
                workspaceId: workspace, surfaceId: surface,
                attention: AgentAttentionContext(turnIdentity: "turn")))
        _ = reconciler.apply(completed)
        let event = WorkstreamEvent(sessionId: "session", hookEventName: .preToolUse,
            source: source, workspaceId: workspace, surfaceId: surface,
            toolName: "Tool", extraFieldsJSON: "{\"turn_id\":\"continuation\"}")
        let draft = try #require(AgentFeedSemanticInput(event: event, agentKey: source).draft())
        #expect(draft.kind == .stateChanged)
        #expect(draft.declaredPhase == .running)
        let result = AgentJournalEvent(sequence: 2, committedAtMs: 200, draft: draft)
        _ = reconciler.apply(result)
        #expect(reconciler.lifecycleEvent(result).draft.declaredPhase == .running)
    }

    @Test(arguments: ["claude", "codex"])
    func observedChildCompletionDeliversTheReleasedCompletion(source: String) async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let center = AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"))
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
            name: source, kind: source, command: "agent resume", checkpointId: "session", source: "agent-hook", updatedAt: 1)
        func draft(_ kind: AgentJournalEventKind, at occurredAt: Int64, request: String? = nil,
                   notify: Bool = false) -> AgentJournalEventDraft {
            AgentJournalEventDraft(kind: kind, occurredAtMs: occurredAt, source: source,
                agentKey: source == "claude" ? "claude_code" : source, sessionId: "session",
                workspaceId: fixture.source.id.uuidString, surfaceId: fixture.panelId.uuidString,
                attention: AgentAttentionContext(turnIdentity: "turn", requestIdentity: request,
                    notification: notify ? AgentJournalNotification(title: "Agent", subtitle: "",
                        body: "Ready", category: "turn-complete") : nil))
        }
        // Nothing awaits an observation, so the completion a child release unlocks
        // must be delivered by the journal worker itself, not just receipted.
        center.observe(draft(.turnStarted, at: 1))
        center.observe(draft(.childSpawned, at: 2, request: "child"))
        center.observe(draft(.turnCompleted, at: 3, notify: true))
        center.observe(draft(.childCompleted, at: 4, request: "child"))
        let deadline = ContinuousClock.now + .seconds(10)
        while fixture.store.notifications.isEmpty, ContinuousClock.now < deadline {
            TerminalMutationBus.shared.drainForTesting()
            try await Task.sleep(for: .milliseconds(20))
        }
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.notifications.map(\.body) == ["Ready"])
        #expect(fixture.store.hasUnreadNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
    }

    /// cm-128.5 (Scenario 71): one Claude StopFailure, through the app's journal path, delivers exactly one
    /// "Claude Code · Stopped on an error" notification that asks for the error sound; the next prompt removes it.
    @Test func claudeStopFailureDeliversOneStoppedOnAnErrorWithTheErrorSoundAndThePromptRemovesIt() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        fixture.source.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
            name: "claude", kind: "claude", command: "agent resume", checkpointId: "session", source: "agent-hook", updatedAt: 1)
        var deliveries: [TerminalNotificationPolicyEffects] = []
        fixture.store.configureNotificationDeliveryHandlerForTesting { _, _, effects in deliveries.append(effects) }
        func draft(_ kind: AgentJournalEventKind, at occurredAt: Int64, turn: String,
                   notification: AgentJournalNotification? = nil) -> AgentJournalEventDraft {
            AgentJournalEventDraft(kind: kind, occurredAtMs: occurredAt, source: "claude", agentKey: "claude_code",
                sessionId: "session", workspaceId: fixture.source.id.uuidString,
                surfaceId: fixture.panelId.uuidString,
                attention: AgentAttentionContext(turnIdentity: turn, notification: notification))
        }
        var reconciler = AgentNotificationReconciler()
        let started = AgentJournalEvent(sequence: 1, committedAtMs: 1, draft: draft(.turnStarted, at: 1, turn: "turn-1"))
        _ = reconciler.apply(started)
        let failed = AgentJournalEvent(sequence: 2, committedAtMs: 2, draft: draft(.errorReported, at: 2, turn: "turn-1",
            notification: AgentJournalNotification(title: "Claude Code · Stopped on an error", subtitle: "",
                body: "Session limit reached", category: "other")))
        let decision = reconciler.apply(failed)
        AgentJournalLifecycleCenter.deliverNotification(failed, identity: try #require(decision.identity))
        TerminalMutationBus.shared.drainForTesting()
        #expect(deliveries.count == 1, "one StopFailure must deliver one notification, delivered \(deliveries.count)")
        #expect(fixture.store.notifications.count == 1)
        let notification = try #require(fixture.store.notifications.first)
        #expect(notification.title == "Claude Code · Stopped on an error", "title \(notification.title)")
        #expect(notification.soundContext?.agentID == "claude", "sound context \(String(describing: notification.soundContext))")
        #expect(notification.soundContext?.alertType == .errorStalled,
                "sound context \(String(describing: notification.soundContext))")
        // The next UserPromptSubmit starts a turn; the error notification leaves the store.
        let next = AgentJournalEvent(sequence: 3, committedAtMs: 3, draft: draft(.turnStarted, at: 3, turn: "turn-2"))
        AgentJournalLifecycleCenter.clearInvalidatedNotifications(next, decision: reconciler.apply(next))
        TerminalMutationBus.shared.drainForTesting()
        #expect(fixture.store.notifications.isEmpty, "the prompt must remove the error notification: \(fixture.store.notifications.map(\.title))")
    }

    // MARK: - An agent inside the tab's owner (cm-132)

    /// Claude holding a request open in this tab, whoever owns it.
    private func expectHeldOpenRequestNotifies(tabOwner: String?) async throws {
        let feed = try installFeed()
        defer { feed.restore() }
        let fixture = feed.fixture
        if let tabOwner { bindAgentSession(fixture, source: tabOwner, session: "owner-session") }
        let recorder = FeedEffectRecorder()
        let banner = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { banner.continuation.finish() }
        let requestID = UUID().uuidString
        let workspaceID = fixture.source.id
        let surfaceID = fixture.panelId
        FeedCoordinatorTestHooks.notificationPostObserver = { _, request in
            MainActor.assumeIsolated {
                guard request == requestID else { return }
                recorder.banners += 1
                recorder.unreadWhenBannerPosted = TerminalNotificationStore.shared
                    .hasUnreadNotification(forTabId: workspaceID, surfaceId: surfaceID)
                banner.continuation.yield(())
            }
        }
        let event = try claudePermissionRequest(fixture, requestID: requestID)
        let wait = Task.detached {
            let result = FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 10)
            banner.continuation.finish()
            return result
        }
        var iterator = banner.stream.makeAsyncIterator()
        let posted = await iterator.next()
        #expect(posted != nil, "the request Claude is waiting on was never notified")
        FeedCoordinator.shared.deliverReply(requestId: requestID, decision: .permission(.once))
        _ = await wait.value
        #expect(recorder.banners == 1)
        #expect(recorder.unreadWhenBannerPosted)
    }

    @Test func heldOpenRequestNotifiesFromAnInnerAgent() async throws {
        try await expectHeldOpenRequestNotifies(tabOwner: "pi")
    }

    @Test func heldOpenRequestNotifiesInATabNobodyOwns() async throws {
        try await expectHeldOpenRequestNotifies(tabOwner: nil)
    }

    @Test func innerAgentFinishStaysQuiet() async throws {
        let feed = try installFeed()
        defer { feed.restore() }
        let fixture = feed.fixture
        bindAgentSession(fixture, source: "pi", session: "owner-session")
        // A key no request is waiting under: carrying one must not be enough to get through.
        feed.journal.observe(innerAgentDraft(fixture, source: "claude", session: "feed-session",
            kind: .turnCompleted, category: "turn-complete", key: UUID().uuidString))
        // The journal handles drafts in order, so the owner's answer also means Claude's was handled.
        let ownerAdmitted = await feed.journal.admitNotification(innerAgentDraft(fixture, source: "pi",
            session: "owner-session", kind: .turnCompleted, category: "turn-complete", key: UUID().uuidString))
        TerminalMutationBus.shared.drainForTesting()
        #expect(ownerAdmitted, "the tab owner's own finish must still be admitted")
        #expect(fixture.store.notifications.isEmpty, "\(fixture.store.notifications.map(\.title))")
    }

    @Test func closedRequestFromAnInnerAgentStaysQuiet() async throws {
        let feed = try installFeed()
        defer { feed.restore() }
        let fixture = feed.fixture
        bindAgentSession(fixture, source: "pi", session: "owner-session")
        let requestID = UUID().uuidString
        // Off while the request is open, so nothing is claimed for it before it closes.
        let permissionPrompt = NotificationsCatalogSection().agentPermissionPrompt
        permissionPrompt.set(false, in: .standard)
        let event = try claudePermissionRequest(fixture, requestID: requestID)
        let wait = Task.detached { FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 10) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FeedCoordinator.shared.isAwaitingDecision(requestId: requestID), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(FeedCoordinator.shared.isAwaitingDecision(requestId: requestID))
        FeedCoordinator.shared.deliverReply(requestId: requestID, decision: .permission(.once))
        _ = await wait.value
        #expect(!FeedCoordinator.shared.isAwaitingDecision(requestId: requestID))
        permissionPrompt.set(true, in: .standard)

        // A journal with no history of the request, so only the tab's owner check can refuse it.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"))
        let lateAdmitted = await journal.admitNotification(innerAgentDraft(fixture, source: "claude",
            session: "feed-session", kind: .approvalRequested, category: "needs-permission", key: requestID))
        let ownerAdmitted = await journal.admitNotification(innerAgentDraft(fixture, source: "pi",
            session: "owner-session", kind: .approvalRequested, category: "needs-permission", key: UUID().uuidString))
        TerminalMutationBus.shared.drainForTesting()
        #expect(!lateAdmitted, "a request nobody is waiting on must not notify from an inner agent")
        #expect(ownerAdmitted, "the tab owner's own request must still be admitted")
        #expect(fixture.store.notifications.isEmpty, "\(fixture.store.notifications.map(\.title))")
    }

    // MARK: - An inner agent coming or going leaves the owner's notification in place (cm-132)

    private func postFinish(_ fixture: Fixture, source: String, session: String) {
        #expect(AgentNotificationDelivery().enqueue(workspaceID: fixture.source.id, surfaceID: fixture.panelId,
            title: source, subtitle: "", body: "Finished", category: .turnComplete, pending: false,
            agentKind: source, correlationKey: "finish-\(session)", sessionId: session))
        TerminalMutationBus.shared.drainForTesting()
    }

    private func reportProcess(_ fixture: Fixture, key: String) {
        TerminalController.shared.controlSidebarScheduleAgentPIDRecord(target: .workspace(fixture.source.id),
            key: key, pid: getpid(), panelID: fixture.panelId)
        TerminalMutationBus.shared.drainForTesting()
    }

    @Test func ownerFinishSurvivesItsOwnAndTheInnerAgentsReports() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "antigravity.inner")
        postFinish(fixture, source: "pi", session: "owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"])
        reportProcess(fixture, key: "pi.owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"], "Pi's own Stop hook cleared Pi's finish")
        reportProcess(fixture, key: "antigravity.inner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"], "a late agy hook cleared Pi's finish")
        #expect(fixture.store.hasUnreadNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
    }

    @Test func ownerFinishSurvivesInADock() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let dock = try #require(fixture.appDelegate.windowDock(for: fixture.manager))
        let transfer = try #require(fixture.source.detachSurface(panelId: fixture.panelId))
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        #expect(dock.attachDetachedSurface(transfer, inPane: pane, focus: false) == fixture.panelId)
        dock.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
            name: "pi", kind: "pi", command: "agent resume", checkpointId: "owner", source: "agent-hook", updatedAt: 1)
        reportProcess(fixture, key: "antigravity.inner")
        #expect(dock.agentRuntimeByPanelId[fixture.panelId]?.agentPIDs.keys.contains("antigravity.inner") == true)
        postFinish(fixture, source: "pi", session: "owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"])
        reportProcess(fixture, key: "pi.owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"])
    }

    @Test func ownerFinishSurvivesWhileItsHookRuns() throws {
        let fixture = try makeFixture(policyHookCommand: "cat")
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "antigravity.inner")
        postFinish(fixture, source: "pi", session: "owner")
        #expect(fixture.store.notifications.isEmpty)
        #expect(fixture.store.hasPendingNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        reportProcess(fixture, key: "pi.owner")
        #expect(fixture.store.hasPendingNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        fixture.store.clearNotifications(forTabId: fixture.source.id, surfaceId: fixture.panelId)
    }

    @Test(arguments: [true, false])
    func ownerFinishSurvivesTheInnerAgentsEnd(sameTab: Bool) async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let workspace = fixture.source
        let live = try AgentJournalLivenessTestFixture(source: "antigravity", workspace: workspace.id, surface: fixture.panelId)
        bindAgentSession(fixture, source: "claude", session: "owner")
        postFinish(fixture, source: "claude", session: "owner")
        let innerPanel = sameTab ? fixture.panelId
            : try #require(workspace.newTerminalSplit(from: fixture.panelId, orientation: .horizontal)).id
        workspace.recordAgentPID(key: "antigravity.inner", pid: 999_999, panelId: innerPanel, refreshPorts: false)
        #expect(workspace.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(fixture.store.notifications.map(\.title) == ["claude"])
        #expect(fixture.store.hasUnreadNotification(forTabId: workspace.id, surfaceId: fixture.panelId))
    }

    @Test(arguments: [true, false])
    func endedClaudeClearsOnlyItsOwnFinish(ownerEnded: Bool) async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let workspace = fixture.source
        let live = try AgentJournalLivenessTestFixture(source: "claude", workspace: workspace.id, surface: fixture.panelId)
        try live.record(pid: 999_999, workspace: workspace.id, surface: fixture.panelId)
        let owner = ownerEnded ? live.session : "owner"
        bindAgentSession(fixture, source: "claude", session: owner)
        postFinish(fixture, source: "claude", session: owner)
        workspace.recordAgentPID(key: "claude_code", pid: 999_999, panelId: fixture.panelId, refreshPorts: false)
        #expect(workspace.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(fixture.store.notifications.map(\.title) == (ownerEnded ? [] : ["claude"]))
    }

    @Test func endedOwnersFinishIsStillCleared() async throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let live = try AgentJournalLivenessTestFixture(source: "pi", workspace: fixture.source.id, surface: fixture.panelId)
        bindAgentSession(fixture, source: "pi", session: "owner")
        postFinish(fixture, source: "pi", session: "owner")
        fixture.source.recordAgentPID(key: "pi.owner", pid: 999_999, panelId: fixture.panelId, refreshPorts: false)
        #expect(fixture.source.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(fixture.store.notifications.isEmpty)
    }

    @Test func deadOwnersFinishIsClearedAfterAnInnerAgentReplacedItsProcess() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let live = try AgentJournalLivenessTestFixture(source: "pi", workspace: fixture.source.id, surface: fixture.panelId)
        try live.record(pid: 999_999, workspace: fixture.source.id, surface: fixture.panelId)
        bindAgentSession(fixture, source: "pi", session: live.session)
        postFinish(fixture, source: "pi", session: live.session)
        fixture.source.recordAgentPID(key: "antigravity.inner", pid: 999_999, panelId: fixture.panelId, refreshPorts: false)
        #expect(fixture.source.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(fixture.store.notifications.isEmpty)
    }

    /// An inner Claude's exit deletes its session record, so the sweep can't tell which Claude the dead process was.
    @Test(arguments: [(true, true, true), (false, true, false), (false, false, true)]
        as [(ownerAlive: Bool, sameTab: Bool, kept: Bool)])
    func unnamedClaudesEnd(_ expected: (ownerAlive: Bool, sameTab: Bool, kept: Bool)) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let workspace = fixture.source
        let live = try AgentJournalLivenessTestFixture(source: "claude", workspace: workspace.id, surface: fixture.panelId)
        if expected.ownerAlive {
            try live.record(pid: Int(getpid()), identity: try #require(AgentPIDProcessIdentity(pid: getpid())),
                            workspace: workspace.id, surface: fixture.panelId)
        }
        bindAgentSession(fixture, source: "claude", session: live.session)
        postFinish(fixture, source: "claude", session: live.session)
        let endedPanel = expected.sameTab ? fixture.panelId
            : try #require(workspace.newTerminalSplit(from: fixture.panelId, orientation: .horizontal)).id
        workspace.recordAgentPID(key: "claude_code", pid: 999_999, panelId: endedPanel, refreshPorts: false)
        #expect(workspace.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(fixture.store.notifications.map(\.title) == (expected.kept ? ["claude"] : []))
    }

    @Test(arguments: [("claude", "alive", true), ("claude", "alive elsewhere", false), ("claude", "dead", false),
                      ("claude", "none", false), ("claude", "alive, owner set by hand", false), ("custom-tool", "alive", false)] as [(owner: String, record: String, dropped: Bool)])
    func programsOwnNotificationAfterTheInnerAgentsEnd(_ expected: (owner: String, record: String, dropped: Bool)) throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        let workspace = fixture.source
        let live = try AgentJournalLivenessTestFixture(source: expected.owner, workspace: workspace.id, surface: fixture.panelId)
        if expected.record != "none" {
            let alive = expected.record.hasPrefix("alive")
            try live.record(pid: alive ? Int(getpid()) : 999_999,
                            identity: alive ? try #require(AgentPIDProcessIdentity(pid: getpid())) : nil,
                            workspace: workspace.id, surface: expected.record == "alive elsewhere" ? UUID() : fixture.panelId)
            #expect(live.resolver.liveness(source: expected.owner, sessionId: live.session) == (alive ? .alive : .dead))
        }
        if expected.record == "alive, owner set by hand" {
            workspace.surfaceResumeBindingsByPanelId[fixture.panelId] = SurfaceResumeBindingSnapshot(
                kind: expected.owner, command: "agent resume", checkpointId: live.session, source: "cli", updatedAt: 1)
        } else {
            bindAgentSession(fixture, source: expected.owner, session: live.session)
        }
        workspace.recordAgentPID(key: "antigravity.inner", pid: 999_999, panelId: fixture.panelId, refreshPorts: false)
        #expect(workspace.suppressesRawTerminalNotification(panelId: fixture.panelId, liveness: live.resolver))
        #expect(workspace.clearStaleAgentPIDs(refreshPorts: false,
            journal: AgentJournalLifecycleCenter(databaseURL: live.databaseURL), liveness: live.resolver))
        #expect(workspace.suppressesRawTerminalNotification(panelId: fixture.panelId, liveness: live.resolver) == expected.dropped)
    }

    @Test func handoverDropsTheLeaversFinishWhileItsHookRuns() throws {
        let fixture = try makeFixture(policyHookCommand: "cat")
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "pi.owner")
        postFinish(fixture, source: "pi", session: "owner")
        #expect(fixture.store.hasPendingNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
        bindAgentSession(fixture, source: "claude", session: "next")
        reportProcess(fixture, key: "claude_code")
        #expect(!fixture.store.hasPendingNotification(forTabId: fixture.source.id, surfaceId: fixture.panelId))
    }

    @Test func handoverStillClearsTheAgentThatLeft() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "pi.owner")
        postFinish(fixture, source: "pi", session: "owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"])
        bindAgentSession(fixture, source: "claude", session: "next")
        reportProcess(fixture, key: "claude_code")
        #expect(fixture.store.notifications.isEmpty)
    }

    @Test func onlyTheOwnersNotificationIsKept() throws {
        let fixture = try makeFixture()
        defer { fixture.restore() }
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "antigravity.inner")
        fixture.store.addNotification(tabId: fixture.source.id, surfaceId: fixture.panelId,
            title: "script", subtitle: "", body: "No agent sent this")
        postFinish(fixture, source: "pi", session: "owner")
        #expect(Set(fixture.store.notifications.map(\.title)) == ["pi", "script"])
        reportProcess(fixture, key: "pi.owner")
        #expect(fixture.store.notifications.map(\.title) == ["pi"])
    }

    @Test func heldOpenRequestSurvivesTheOwnersReport() async throws {
        let feed = try installFeed()
        defer { feed.restore() }
        let fixture = feed.fixture
        bindAgentSession(fixture, source: "pi", session: "owner")
        reportProcess(fixture, key: "claude_code")
        let requestID = UUID().uuidString
        let event = try claudePermissionRequest(fixture, requestID: requestID)
        let wait = Task.detached { FeedCoordinator.shared.ingestBlocking(event: event, waitTimeout: 10) }
        let deadline = ContinuousClock.now + .seconds(5)
        while fixture.store.notifications.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(fixture.store.notifications.count == 1)
        reportProcess(fixture, key: "pi.owner")
        #expect(fixture.store.notifications.count == 1, "Claude is still waiting on an answer")
        FeedCoordinator.shared.deliverReply(requestId: requestID, decision: .permission(.once))
        _ = await wait.value
    }

    /// The setup of `genuineFeedWaitSharesAdmissionAndRecordedEffects`: the real Feed path over a fresh journal.
    private func installFeed() throws -> (fixture: Fixture, journal: AgentJournalLifecycleCenter, restore: () -> Void) {
        let fixture = try makeFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"))
        let previousStore = FeedCoordinator.shared.store
        let previousJournal = FeedCoordinator.shared.notificationJournal
        let previousObserver = FeedCoordinatorTestHooks.notificationPostObserver
        let previousCenter = FeedCoordinator.shared.notificationCenterForTesting
        FeedCoordinator.shared.install(store: WorkstreamStore(ringCapacity: 10), notificationJournal: journal)
        return (fixture, journal, {
            FeedCoordinatorTestHooks.notificationPostObserver = previousObserver
            FeedCoordinator.shared.restoreInstallationForTesting(store: previousStore,
                journal: previousJournal, center: previousCenter)
            try? FileManager.default.removeItem(at: root)
            fixture.restore()
        })
    }

    private func claudePermissionRequest(_ fixture: Fixture, requestID: String) throws -> WorkstreamEvent {
        WorkstreamEvent(sessionId: try #require(FeedWorkstreamIdentifier(agentID: "claude", sessionID: "feed-session")).rawValue,
            hookEventName: .permissionRequest, source: "claude",
            workspaceId: fixture.source.id.uuidString, surfaceId: fixture.panelId.uuidString,
            toolName: "Tool", requestId: requestID)
    }

    private func innerAgentDraft(_ fixture: Fixture, source: String, session: String,
                                 kind: AgentJournalEventKind, category: String, key: String) -> AgentJournalEventDraft {
        AgentJournalEventDraft(kind: kind, occurredAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            source: source, agentKey: source == "claude" ? "claude_code" : source,
            sessionId: session, workspaceId: fixture.source.id.uuidString,
            surfaceId: fixture.panelId.uuidString,
            attention: AgentAttentionContext(requestIdentity: key,
                notification: AgentJournalNotification(title: "Semantic", subtitle: "", body: "Body",
                    category: category, correlationKey: key)))
    }

}
