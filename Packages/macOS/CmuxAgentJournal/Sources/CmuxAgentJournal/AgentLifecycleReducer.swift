/// Deterministic fold from semantic agent events to lifecycle state.
///
/// Determinism contract (unit-tested): the fold's result is a pure function
/// of the *set* of events, independent of delivery order or re-delivery —
/// each session keeps only its newest event by journal sequence, duplicates
/// and stale arrivals are dropped, and the surface-level phase is the
/// newest live session's (cm-128.6).
///
/// ```swift
/// var state = AgentLifecycleReducerState()
/// let reducer = AgentLifecycleReducer()
/// for event in events { reducer.apply(event, to: &state) }
/// let snapshot = state.snapshot()
/// ```
public struct AgentLifecycleReducer: Sendable {
    /// Creates a reducer.
    public init() {}

    /// Folds one event into `state`.
    ///
    /// - Parameters:
    ///   - event: The committed journal event.
    ///   - state: The accumulated state to mutate.
    /// - Returns: `true` when the event changed lifecycle state (as opposed
    ///   to being a duplicate, stale, diagnostic-only, or non-lifecycle
    ///   event).
    @discardableResult
    public func apply(
        _ event: AgentJournalEvent,
        to state: inout AgentLifecycleReducerState
    ) -> Bool {
        state.advanceHead(to: event.sequence)
        guard event.draft.unattributedReason == nil else {
            state.recordUnattributed(event)
            return false
        }
        guard let surfaceId = event.draft.surfaceId else {
            // Attribution requires a surface: a workspace-only target would
            // make the sidebar guess a pane. Preserve as a diagnostic.
            state.recordUnattributed(event)
            return false
        }
        guard !event.draft.isSubagent else {
            // Subagent sessions never drive the hosting pane's badge.
            return false
        }
        let agentKey = event.agentKey
        let sessionKey = AgentLifecycleReducerState.sessionKey(for: event.draft)
        if event.draft.kind == .sessionEnded, // (cm-128.26)
           state.isInterrupted(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey) {
            state.endInterruption(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey)
            return false
        }
        if let boundary = state.sessionBoundary(surfaceId: surfaceId, agentKey: agentKey),
           boundary.sessionKey != sessionKey {
            if event.draft.kind == .sessionStarted ? event.sequence <= boundary.sequence : !boundary.ended { // (cm-128.26)
                return false
            }
        }
        if let retiredAt = state.retiredAt(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey),
           event.sequence <= retiredAt {
            return false
        }
        if event.draft.kind == .sessionStarted,
           state.isRetired(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey),
           !event.draft.sessionStartOwnsSurface { // (cm-128.26)
            // For non-Claude agents whose starts don't own the pane, a retired
            // projection cannot reopen on this surface unless it still has a
            // recoverable projection elsewhere (move-back). Claude skips this
            // gate because `AgentNotificationReconciler` is the authority that
            // refuses late Claude starts before the reducer sees them. (cm-128.26)
            let hasRecoverableProjectionElsewhere = state.sessionLocations(
                agentKey: agentKey,
                sessionKey: sessionKey
            ).contains { location in
                guard location.surfaceId != surfaceId else { return false }
                guard location.state.ended else { return true }
                guard state.retiredAt(
                    surfaceId: location.surfaceId,
                    agentKey: agentKey,
                    sessionKey: sessionKey
                ) != nil else {
                    return false
                }
                let boundary = state.sessionBoundary(
                    surfaceId: location.surfaceId,
                    agentKey: agentKey
                )
                return boundary == nil || boundary?.sessionKey == sessionKey
            }
            if !hasRecoverableProjectionElsewhere { return false }
        }
        if event.draft.kind != .sessionStarted,
           state.isRetired(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey) {
            return false
        }
        let previous = state.session(
            surfaceId: surfaceId,
            agentKey: agentKey,
            sessionKey: sessionKey
        )
        guard let transition = transition(for: event.draft, previous: previous) else {
            // Non-lifecycle kind: a pure observation. It deliberately does
            // not touch the session watermark, so a lifecycle event that
            // arrives after a higher-sequence observation still applies —
            // the fold stays a function of the highest-sequence
            // lifecycle-bearing event alone, independent of delivery order.
            return false
        }
        if let previous, event.sequence <= previous.lastSequence {
            // Duplicate or out-of-order stale arrival: the newest
            // lifecycle-bearing event by journal sequence already governs
            // this session.
            return false
        }
        if let previous, event.draft.kind != .stateChanged,
           event.draft.occurredAtMs < previous.lastOccurredAtMs {
            // A raw lifecycle event that happened before the session's newest
            // applied event is a late arrival, not a transition. An explicit
            // phase assertion is exempt: corrections restore a known-good
            // phase by journal order, so clock skew between the producer and
            // the app cannot strand a session behind a skewed timestamp.
            return false
        }
        if event.draft.kind == .sessionStarted {
            if event.draft.sessionStartOwnsSurface {
                // A new authoritative session owns the pane. Retire every
                // older session there so a StopFailure cannot outlive a
                // restart.
                for existingSessionKey in state.sessionKeys(surfaceId: surfaceId, agentKey: agentKey)
                    where existingSessionKey != sessionKey {
                    state.noteInterruption(surfaceId: surfaceId, agentKey: agentKey, sessionKey: existingSessionKey) // (cm-128.26)
                    state.retire(
                        surfaceId: surfaceId,
                        agentKey: agentKey,
                        sessionKey: existingSessionKey,
                        at: event.sequence
                    )
                }
                state.recordSessionBoundary(
                    surfaceId: surfaceId,
                    agentKey: agentKey,
                    sessionKey: sessionKey,
                    sequence: event.sequence
                )
            }
            // Any accepted SessionStart reclaims this session's retired
            // projection. Non-Claude adapters can have multiple live sessions
            // on one pane, but a moved session must still be able to move back
            // and receive later lifecycle events.
            state.unretire(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey)
        }
        // A session may be rebound to another pane. Retire its old projection
        // as soon as the new pane reports activity.
        for location in state.sessionLocations(agentKey: agentKey, sessionKey: sessionKey)
            where location.surfaceId != surfaceId
                && !location.state.ended
                && event.sequence > location.state.lastSequence
                && event.draft.occurredAtMs >= location.state.lastOccurredAtMs {
            state.retire(
                surfaceId: location.surfaceId,
                agentKey: agentKey,
                sessionKey: sessionKey,
                at: event.sequence
            )
        }
        let returning = state.isInterrupted(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey) // (cm-128.26)
        state.endInterruption(surfaceId: surfaceId, agentKey: agentKey, sessionKey: sessionKey) // (cm-128.26)
        let next = AgentSessionLifecycleState(
            phase: transition.phase,
            ended: transition.ended && !returning, // (cm-128.26)
            lastSequence: event.sequence,
            lastOccurredAtMs: max(previous?.lastOccurredAtMs ?? 0, event.draft.occurredAtMs),
            // A signal that leaves an error standing (a helper's stop, an idle observation) keeps the usage limit it
            // already had; only a new `errorReported` decides it afresh. (cm-128.5, whole-diff review F4)
            usageLimit: transition.phase == .error && (Self.isUsageLimit(event.draft)
                || (event.draft.kind != .errorReported && previous?.phase == .error && previous?.usageLimit == true))
        )
        let combinedBefore = state.combinedPhase(surfaceId: surfaceId, agentKey: agentKey)
        state.updateSession(
            surfaceId: surfaceId,
            agentKey: agentKey,
            sessionKey: sessionKey,
            state: next
        )
        if event.draft.kind == .sessionEnded { // (cm-128.26)
            state.releaseBoundary(surfaceId: surfaceId, agentKey: agentKey, owner: sessionKey)
        }
        let combinedAfter = state.combinedPhase(surfaceId: surfaceId, agentKey: agentKey)
        return combinedBefore != combinedAfter
    }

    /// A typed usage limit (cm-128.5, Tom, grill Q31): the key is source, native event and `detail` together, never the
    /// `detail` string alone, since the generic path writes free text into it for every `errorReported`.
    /// Two producers write such a `detail`: Claude's `StopFailure` of type `rate_limit`, and Codex's `Stop` hook or
    /// `task_complete` monitor carrying `codex_error_info == "usage_limit_exceeded"`.
    static func isUsageLimit(_ draft: AgentJournalEventDraft) -> Bool {
        guard draft.kind == .errorReported else { return false }
        switch (draft.source, draft.nativeEvent, draft.detail) {
        case ("claude", "StopFailure"?, "rate_limit"?): return true
        case ("codex", "Stop"?, "usage_limit_exceeded"?), ("codex", "task_complete"?, "usage_limit_exceeded"?): return true
        default: return false
        }
    }

    private func transition(
        for draft: AgentJournalEventDraft,
        previous: AgentSessionLifecycleState?
    ) -> (phase: AgentLifecyclePhase, ended: Bool)? {
        switch draft.kind {
        case .sessionStarted:
            // cmux-rbf: a start the reconciler carried a live phase through declares it. (#cm-128.3, #cm-142.1)
            return (draft.declaredPhase ?? .unknown, false)
        case .turnStarted:
            // A new turn is active even when the session still reports work
            // from an earlier watcher or background task. Pending work only
            // changes the completed-turn projection below.
            return (.running, false)
        case .attentionResolved:
            // cmux-rbf: fork rule kept over upstream's .backgroundWorkPending (#cm-142.1, cm-128.3/cm-128.6)
            return (draft.declaredPhase ?? (draft.pendingWork ? .running : .idle), false)
        case .turnCompleted, .idleObserved:
            // cmux-rbf: fork rule kept over upstream's .backgroundWorkPending (#cm-142.1, cm-128.3/cm-128.6)
            return (draft.pendingWork ? .running : .idle, false)
        case .approvalRequested, .questionRequested, .planReviewRequested:
            return (.needsInput, false)
        case .errorReported:
            return (.error, false)
        case .sessionEnded:
            return (previous?.phase ?? .unknown, true)
        case .stateChanged:
            // Only an explicit phase assertion moves state; plain
            // state-changed events are observations.
            guard let declared = draft.declaredPhase else { return nil }
            return (declared, previous?.ended ?? false)
        case .childSpawned, .childCompleted, .childFailed, .messagePublished:
            return nil
        }
    }
}

extension AgentJournalEventDraft {
    /// Whether a SessionStart from this adapter makes its session the sole
    /// owner of the pane for its agent key, retiring sibling sessions there.
    ///
    /// Claude Code runs one root session per pane, so a new SessionStart is a
    /// recovery boundary. Other adapters (Antigravity, Grok, …) can keep
    /// several live sessions on one pane, so their starts must not retire or
    /// stale-gate the siblings.
    var sessionStartOwnsSurface: Bool {
        source == "claude"
    }

    /// ``detail`` of a SessionStart that Claude Code sends after compacting a
    /// live conversation (hook `source: "compact"`).
    public static let compactSessionStartDetail = "compact-session-start"

    /// Whether this SessionStart continues the same live conversation after
    /// compaction, rather than marking a restart, `/clear` or resume boundary.
    /// Like a statechart history state, the session returns to the phase it
    /// was in.
    var isCompactSessionStart: Bool {
        kind == .sessionStarted && detail == Self.compactSessionStartDetail
    }
}
