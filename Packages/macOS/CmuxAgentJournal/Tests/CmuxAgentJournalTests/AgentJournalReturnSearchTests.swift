import Testing
@testable import CmuxAgentJournal

/// Exhaustive sequence searches proving that the notification reconciler and lifecycle reducer
/// agree across resumed, interrupted, chained, moved, and late Claude session events (cm-128.26).
@Suite("Agent journal return search")
struct AgentJournalReturnSearchTests {
    private static let pane1 = "5E7A11AA-0000-4000-8000-000000000001"
    private static let pane2 = "5E7A11AA-0000-4000-8000-000000000002"

    private struct EventSpec {
        var kind: AgentJournalEventKind
        var session: String
        var occurredAtMs: Int64
        var surfaceId: String = pane1
        var declaredPhase: AgentLifecyclePhase? = nil
        var detail: String? = nil

        var label: String {
            "\(kind)(\(session),t\(occurredAtMs)\(surfaceId == pane2 ? ",P2" : "")\(detail != nil ? ",\(detail!)" : ""))"
        }
    }

    private struct FoldState {
        var reconciler = AgentNotificationReconciler()
        var reducerState = AgentLifecycleReducerState()
        var sequence: Int64 = 0
        var acceptedStarts: [(session: String, pane: String, occurredAtMs: Int64)] = []
        var lateStartTookPane = false
    }

    private func makeEvent(_ sequence: Int64, _ spec: EventSpec) -> AgentJournalEvent {
        AgentJournalEvent(
            sequence: sequence,
            committedAtMs: sequence,
            draft: AgentJournalEventDraft(
                eventId: "e\(sequence)",
                kind: spec.kind,
                occurredAtMs: spec.occurredAtMs,
                source: "claude",
                agentKey: "claude_code",
                sessionId: spec.session,
                workspaceId: "W",
                surfaceId: spec.surfaceId,
                isSubagent: false,
                pendingWork: false,
                declaredPhase: spec.declaredPhase,
                detail: spec.detail
            )
        )
    }

    private func step(_ state: inout FoldState, _ spec: EventSpec) -> Bool {
        state.sequence += 1
        let event = makeEvent(state.sequence, spec)
        let decision = state.reconciler.apply(event)
        if decision.disposition != .stale, decision.projectsLifecycle {
            AgentLifecycleReducer().apply(state.reconciler.lifecycleEvent(event), to: &state.reducerState)
        }
        return decision.disposition != .stale
    }

    private func runInvariantSearch(
        label: String,
        sessions: [String],
        panes: [String],
        kinds: [AgentJournalEventKind],
        lateOffsets: [Int64],
        maxLength: Int,
        probeAllPanes: Bool
    ) {
        var alphabet: [(AgentJournalEventKind, String, String, Int64)] = []
        for kind in kinds {
            for session in sessions {
                for pane in panes {
                    for offset in lateOffsets {
                        alphabet.append((kind, session, pane, offset))
                    }
                }
            }
        }
        var layerDisagreements = 0
        var liveOnTwoPanes = 0
        var lateStartsAccepted = 0
        var endedButLive = 0
        var sequencesChecked = 0
        var sampleDisagreements: [String] = []
        var sampleTwins: [String] = []
        var sampleLate: [String] = []
        var sampleGhosts: [String] = []

        let probePanes = probeAllPanes ? panes : [Self.pane1]

        func explore(_ current: FoldState, _ history: [EventSpec]) {
            if !history.isEmpty {
                sequencesChecked += 1
                var foundDisagreement = false
                probeLoop: for pane in probePanes {
                    for session in sessions {
                        var probe = current
                        let accepted = step(&probe, EventSpec(kind: .turnStarted, session: session, occurredAtMs: 10_000, surfaceId: pane))
                        let projected = probe.reducerState.session(surfaceId: pane, agentKey: "claude_code", sessionKey: session)
                        let rowRunning = projected.map { !$0.ended && $0.phase == .running } ?? false
                        if accepted != rowRunning {
                            layerDisagreements += 1
                            if sampleDisagreements.count < 5 {
                                sampleDisagreements.append(history.map(\.label).joined(separator: " ") + " | \(session) on \(pane == Self.pane1 ? "P1" : "P2"): notif=\(accepted) row=\(rowRunning)")
                            }
                            foundDisagreement = true
                            break probeLoop
                        }
                    }
                }
                if !probeAllPanes, foundDisagreement { return }

                for session in sessions {
                    let liveCount = panes.filter { pane in
                        current.reducerState.session(surfaceId: pane, agentKey: "claude_code", sessionKey: session).map { !$0.ended } ?? false
                    }.count
                    if liveCount > 1 {
                        liveOnTwoPanes += 1
                        if sampleTwins.count < 5 { sampleTwins.append(history.map(\.label).joined(separator: " ")) }
                        if !probeAllPanes { return }
                        break
                    }
                }

                if current.lateStartTookPane {
                    lateStartsAccepted += 1
                    if sampleLate.count < 5 { sampleLate.append(history.map(\.label).joined(separator: " ")) }
                    if !probeAllPanes { return }
                }

                for session in sessions {
                    let ownEvents = history.filter { $0.session == session }
                    if let last = ownEvents.last,
                       last.kind == .sessionEnded,
                       ownEvents.allSatisfy({ $0.occurredAtMs <= last.occurredAtMs }),
                       panes.contains(where: { pane in
                           current.reducerState.session(surfaceId: pane, agentKey: "claude_code", sessionKey: session).map { !$0.ended } ?? false
                       }) {
                        endedButLive += 1
                        if sampleGhosts.count < 5 { sampleGhosts.append(history.map(\.label).joined(separator: " ") + " | \(session) still live") }
                        if !probeAllPanes { return }
                        break
                    }
                }
            }
            if history.count == maxLength { return }
            for candidate in alphabet where !(history.isEmpty && (candidate.1 != sessions[0] || candidate.0 != .sessionStarted)) {
                var next = current
                let spec = EventSpec(
                    kind: candidate.0,
                    session: candidate.1,
                    occurredAtMs: Int64(history.count + 1) * 10 - candidate.3,
                    surfaceId: candidate.2,
                    declaredPhase: candidate.0 == .stateChanged ? .running : nil
                )
                let accepted = step(&next, spec)
                if spec.kind == .sessionStarted, accepted {
                    if next.acceptedStarts.contains(where: { $0.session != spec.session && $0.pane == spec.surfaceId && $0.occurredAtMs >= spec.occurredAtMs }) {
                        next.lateStartTookPane = true
                    }
                    next.acceptedStarts.append((spec.session, spec.surfaceId, spec.occurredAtMs))
                }
                explore(next, history + [spec])
            }
        }

        explore(FoldState(), [])
        #expect(layerDisagreements == 0, "\(label): \(layerDisagreements)/\(sequencesChecked) layer disagreements: \(sampleDisagreements)")
        #expect(liveOnTwoPanes == 0, "\(label): \(liveOnTwoPanes)/\(sequencesChecked) live on two panes: \(sampleTwins)")
        #expect(lateStartsAccepted == 0, "\(label): \(lateStartsAccepted)/\(sequencesChecked) late starts accepted: \(sampleLate)")
        if panes.count == 1 {
            #expect(endedButLive == 0, "\(label): \(endedButLive)/\(sequencesChecked) ended-but-live: \(sampleGhosts)")
        }
    }

    @Test func layersAgreeAndInvariantsHoldAcrossOneAndTwoPanes() {
        let kinds: [AgentJournalEventKind] = [.sessionStarted, .turnStarted, .stateChanged, .sessionEnded]
        runInvariantSearch(label: "one pane, in order, 3 sessions", sessions: ["A", "B", "C"], panes: [Self.pane1], kinds: kinds, lateOffsets: [0], maxLength: 5, probeAllPanes: false)
        runInvariantSearch(label: "one pane, late, 3 sessions", sessions: ["A", "B", "C"], panes: [Self.pane1], kinds: kinds, lateOffsets: [0, 15], maxLength: 4, probeAllPanes: false)
        runInvariantSearch(label: "one pane, late, 2 sessions", sessions: ["A", "B"], panes: [Self.pane1], kinds: kinds, lateOffsets: [0, 15], maxLength: 5, probeAllPanes: false)
        runInvariantSearch(label: "two panes, in order, 2 sessions", sessions: ["A", "B"], panes: [Self.pane1, Self.pane2], kinds: kinds, lateOffsets: [0], maxLength: 5, probeAllPanes: true)
        runInvariantSearch(label: "two panes, late, 2 sessions", sessions: ["A", "B"], panes: [Self.pane1, Self.pane2], kinds: kinds, lateOffsets: [0, 15], maxLength: 4, probeAllPanes: true)
        runInvariantSearch(label: "two panes, in order, 3 sessions", sessions: ["A", "B", "C"], panes: [Self.pane1, Self.pane2], kinds: kinds, lateOffsets: [0], maxLength: 4, probeAllPanes: true)
    }

    /// Reference model written directly from the rules, independent of reducer/reconciler internals.
    private struct RuleModel {
        enum Status { case live(Bool), hidden, ended }
        var sessions: [String: (status: Status, order: Int)] = [:]
        var owner: String?
        var ownerEnded = false
        var clock = 0

        mutating func apply(_ kind: AgentJournalEventKind, session: String, isFakeEnd: Bool) {
            clock += 1
            let heard = owner == nil || owner == session || ownerEnded
            if kind == .sessionStarted {
                for (other, entry) in sessions where other != session {
                    if case .live = entry.status { sessions[other]!.status = .hidden }
                }
                var keepsRunning = false
                if case .live(let running)? = sessions[session]?.status { keepsRunning = running }
                sessions[session] = (.live(keepsRunning), clock)
                owner = session
                ownerEnded = false
                return
            }
            if kind == .sessionEnded {
                if !heard {
                    if !isFakeEnd, case .hidden? = sessions[session]?.status {
                        sessions[session]!.status = .ended
                    }
                    return
                }
                sessions[session] = (.ended, clock)
                if owner == session { ownerEnded = true }
                return
            }
            guard heard else { return }
            if kind == .turnStarted {
                sessions[session] = (.live(true), clock)
                return
            }
            if case .ended? = sessions[session]?.status { return }
            sessions[session] = (.live(true), clock)
        }

        var visibleRow: String {
            sessions.compactMap { (key, entry) -> (String, Bool, Int)? in
                guard case .live(let running) = entry.status else { return nil }
                return (key, running, entry.order)
            }
            .max { $0.2 < $1.2 }
            .map { "\($0.0):\($0.1 ? "running" : "unknown")" } ?? "nil"
        }
    }

    private func runModelSearch(label: String, sessions: [String], maxLength: Int) {
        let alphabet: [(AgentJournalEventKind, Bool)] = [
            (.sessionStarted, false),
            (.turnStarted, false),
            (.stateChanged, false),
            (.sessionEnded, false),
            (.sessionEnded, true),
        ]
        var mismatches = 0
        var sequencesChecked = 0
        var samples: [String] = []

        func explore(_ current: FoldState, _ model: RuleModel, _ trace: [String], _ depth: Int) {
            if depth == maxLength { return }
            for session in sessions {
                for (kind, isFakeEnd) in alphabet where depth > 0 || (session == "A" && kind == .sessionStarted) {
                    var nextState = current
                    var nextModel = model
                    _ = step(&nextState, EventSpec(
                        kind: kind,
                        session: session,
                        occurredAtMs: Int64(depth + 1) * 10,
                        declaredPhase: kind == .stateChanged ? .running : nil,
                        detail: isFakeEnd ? "superseded-stale" : nil
                    ))
                    nextModel.apply(kind, session: session, isFakeEnd: isFakeEnd)
                    sequencesChecked += 1
                    let nextTrace = trace + ["\(isFakeEnd ? "fakeEnd" : "\(kind)")(\(session))"]
                    let actual = nextState.reducerState.newestLiveSession(surfaceId: Self.pane1, agentKey: "claude_code")
                        .map { "\($0.sessionKey):\($0.state.phase)" } ?? "nil"
                    if actual != nextModel.visibleRow {
                        mismatches += 1
                        if samples.count < 5 {
                            samples.append("\(nextTrace.joined(separator: " ")) | actual=\(actual) expected=\(nextModel.visibleRow)")
                        }
                        continue
                    }
                    explore(nextState, nextModel, nextTrace, depth + 1)
                }
            }
        }

        explore(FoldState(), RuleModel(), [], 0)
        #expect(mismatches == 0, "\(label): \(mismatches)/\(sequencesChecked) mismatches: \(samples)")
    }

    @Test func projectedRowMatchesRuleModel() {
        runModelSearch(label: "3 sessions, 5 events", sessions: ["A", "B", "C"], maxLength: 5)
        runModelSearch(label: "2 sessions, 6 events", sessions: ["A", "B"], maxLength: 6)
    }

    private struct RichStep {
        var name: String
        var kind: AgentJournalEventKind
        var turn: String? = nil
        var request: String? = nil
        var child: String? = nil
        var declaredPhase: AgentLifecyclePhase? = nil
        var detail: String? = nil
    }

    private func makeRichEvent(_ sequence: Int64, session: String, step: RichStep, occurredAtMs: Int64) -> AgentJournalEvent {
        let shouldNotify = [.turnCompleted, .idleObserved, .approvalRequested, .errorReported].contains(step.kind)
        let context: AgentAttentionContext
        if let child = step.child {
            context = AgentAttentionContext(turnIdentity: step.turn, requestIdentity: child)
        } else {
            context = AgentAttentionContext(
                turnIdentity: step.turn,
                requestIdentity: step.request,
                notification: shouldNotify
                    ? AgentJournalNotification(
                        title: "Agent",
                        subtitle: "",
                        body: "Ready",
                        category: step.kind == .turnCompleted ? "turn-complete" : "needs-permission"
                    )
                    : nil
            )
        }
        return AgentJournalEvent(
            sequence: sequence,
            committedAtMs: sequence,
            draft: AgentJournalEventDraft(
                eventId: "e\(sequence)",
                kind: step.kind,
                occurredAtMs: occurredAtMs,
                source: "claude",
                agentKey: "claude_code",
                sessionId: session,
                workspaceId: "W",
                surfaceId: Self.pane1,
                isSubagent: false,
                pendingWork: false,
                declaredPhase: step.declaredPhase,
                detail: step.detail,
                attention: context
            )
        )
    }

    @Test func returningSessionBehavesLikeAFreshSession() {
        func stepAlphabet(_ tag: Int) -> [RichStep] {
            [
                RichStep(name: "turn", kind: .turnStarted, turn: "T\(tag)"),
                RichStep(name: "turn-noid", kind: .turnStarted),
                RichStep(name: "tool", kind: .stateChanged, declaredPhase: .running),
                RichStep(name: "done", kind: .turnCompleted, turn: "T\(tag)"),
                RichStep(name: "done-noid", kind: .turnCompleted),
                RichStep(name: "idle", kind: .idleObserved),
                RichStep(name: "ask", kind: .approvalRequested, turn: "T\(tag)", request: "r\(tag)"),
                RichStep(name: "answered", kind: .attentionResolved, request: "r\(tag)"),
                RichStep(name: "error", kind: .errorReported, turn: "T\(tag)"),
                RichStep(name: "child+", kind: .childSpawned, child: "c\(tag)"),
                RichStep(name: "child-", kind: .childCompleted, child: "c\(tag)"),
            ]
        }

        let start = RichStep(name: "start", kind: .sessionStarted)
        let end = RichStep(name: "end", kind: .sessionEnded)
        let fakeEnd = RichStep(name: "fakeEnd", kind: .sessionEnded, detail: "superseded-stale")
        let compact = RichStep(name: "compact", kind: .sessionStarted, detail: AgentJournalEventDraft.compactSessionStartDetail)

        struct Pair {
            var reconciler = AgentNotificationReconciler()
            var reducerState = AgentLifecycleReducerState()
        }

        func apply(_ pair: inout Pair, _ event: AgentJournalEvent) -> String {
            let decision = pair.reconciler.apply(event)
            if decision.disposition != .stale, decision.projectsLifecycle {
                AgentLifecycleReducer().apply(pair.reconciler.lifecycleEvent(event), to: &pair.reducerState)
            }
            let row = pair.reducerState.newestLiveSession(surfaceId: Self.pane1, agentKey: "claude_code")
                .map { "\($0.state.phase)" } ?? "blank"
            return "\(decision.disposition.rawValue) row=\(row)"
        }

        for resumed in [false, true] {
            var mismatches = 0
            var samples: [String] = []
            var prefixes: [[RichStep]] = [[]]
            for first in stepAlphabet(1) {
                prefixes.append([first])
                for second in stepAlphabet(1) {
                    prefixes.append([first, second])
                }
            }
            let midSteps: [RichStep?] = [nil, fakeEnd, end] + stepAlphabet(2).map(Optional.some)
            let postFirst = stepAlphabet(3) + [end, compact]
            let postSecond = stepAlphabet(3) + [end]

            for pre in prefixes {
                for mid in midSteps {
                    for ownerEnds in (resumed ? [true, false] : [true]) {
                        var returning = Pair()
                        var seq: Int64 = 1
                        func send(_ session: String, _ step: RichStep) {
                            _ = apply(&returning, makeRichEvent(seq, session: session, step: step, occurredAtMs: seq * 10))
                            seq += 1
                        }
                        send("A", start)
                        for s in pre { send("A", s) }
                        send("B", start)
                        if let mid { send("A", mid) }
                        if ownerEnds { send("B", end) }

                        var fresh = Pair()
                        if mid?.name == "end" {
                            _ = apply(&fresh, makeRichEvent(1, session: "A", step: start, occurredAtMs: 1))
                            _ = apply(&fresh, makeRichEvent(2, session: "A", step: end, occurredAtMs: 2))
                        }
                        if resumed {
                            let got = apply(&returning, makeRichEvent(seq, session: "A", step: start, occurredAtMs: seq * 10))
                            let exp = apply(&fresh, makeRichEvent(seq, session: "A", step: start, occurredAtMs: seq * 10))
                            seq += 1
                            if got != exp {
                                mismatches += 1
                                if samples.count < 5 { samples.append("start: \(got) vs \(exp)") }
                            }
                        }
                        for first in postFirst {
                            for second in postSecond {
                                var rCopy = returning
                                var fCopy = fresh
                                for (offset, step) in [first, second].enumerated() {
                                    let event = makeRichEvent(seq + Int64(offset), session: "A", step: step, occurredAtMs: (seq + Int64(offset)) * 10)
                                    let got = apply(&rCopy, event)
                                    let exp = apply(&fCopy, event)
                                    if got != exp {
                                        mismatches += 1
                                        if samples.count < 5 {
                                            samples.append("\(step.name): \(got) vs \(exp) (pre=\(pre.map(\.name)) mid=\(mid?.name ?? "-"))")
                                        }
                                        break
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(mismatches == 0, "resumed=\(resumed): \(mismatches) mismatches: \(samples)")
        }
    }
}
