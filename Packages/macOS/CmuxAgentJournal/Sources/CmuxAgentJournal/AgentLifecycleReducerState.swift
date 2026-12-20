/// Accumulated reducer state: per-surface, per-agent, per-session lifecycle.
///
/// Keys are the identity strings recorded on the events themselves (the
/// runtime UUIDs at emit time); alias resolution to the current runtime
/// identity happens in the projection layer, not here, so the fold stays a
/// pure function of the event stream.
public struct AgentLifecycleReducerState: Sendable, Equatable {
    struct SessionBoundary: Sendable, Equatable {
        let sessionKey: String
        let sequence: Int64
        var ended = false // (cm-128.26)
    }
    /// `surfaceId → agentKey → sessionKey → state`.
    public private(set) var sessions: [String: [String: [String: AgentSessionLifecycleState]]]
    /// Unattributed diagnostic events seen by the fold (bounded).
    public private(set) var unattributedEvents: [AgentJournalEvent]
    /// Highest sequence this state has folded.
    public private(set) var headSequence: Int64
    /// Session identities retired by a newer session boundary. Late events
    /// from these sessions cannot resurrect an old error after recovery.
    public private(set) var retiredSessions: [String: [String: [String: Int64]]]
    var sessionBoundaries: [String: [String: SessionBoundary]]
    /// Claude sessions another session's start replaced while they hadn't ended: each comes back with its next event once the
    /// pane's owner ends. `surfaceId → agentKey → sessionKeys`. (cm-128.26)
    var interruptedSessions: [String: [String: Set<String>]] = [:]

    /// Bound on retained unattributed diagnostics.
    public static let maximumRetainedUnattributedEvents = 256

    /// Creates an empty state.
    public init() {
        self.sessions = [:]
        self.unattributedEvents = []
        self.headSequence = 0
        self.retiredSessions = [:]
        self.sessionBoundaries = [:]
    }

    /// The session key an event folds into: the native session id when the
    /// adapter provides one, otherwise a per-source singleton bucket.
    ///
    /// - Parameter draft: The event's draft.
    /// - Returns: The session key.
    public static func sessionKey(for draft: AgentJournalEventDraft) -> String {
        if let sessionId = draft.sessionId, !sessionId.isEmpty {
            return sessionId
        }
        return "@\(draft.source)"
    }

    /// The newest live session of one agent (cm-128.6): the greater `lastOccurredAtMs`, and on a tie the greater
    /// `lastSequence`. Older live sessions of the same agent draw nothing, and a running one no longer outranks a newer
    /// waiting one. `nil` when every session has ended.
    private static func newestLiveSession(
        in bySession: [String: AgentSessionLifecycleState]
    ) -> AgentSessionLifecycleState? {
        newestLiveEntry(in: bySession)?.value
    }

    /// The same session with its key (cm-128.21).
    private static func newestLiveEntry(
        in bySession: [String: AgentSessionLifecycleState]
    ) -> (key: String, value: AgentSessionLifecycleState)? {
        bySession.filter { !$0.value.ended }.max { lhs, rhs in
            if lhs.value.lastOccurredAtMs != rhs.value.lastOccurredAtMs { return lhs.value.lastOccurredAtMs < rhs.value.lastOccurredAtMs }
            return lhs.value.lastSequence < rhs.value.lastSequence
        }
    }

    /// Combined phase for one surface/agent pair: the newest live session's phase (cm-128.6), or `nil` when every
    /// session has ended (the sidebar entry clears).
    ///
    /// - Parameters:
    ///   - surfaceId: The surface UUID string as recorded on events.
    ///   - agentKey: The sidebar lifecycle status key.
    /// - Returns: The combined phase, or `nil`.
    public func combinedPhase(surfaceId: String, agentKey: String) -> AgentLifecyclePhase? { // (cm-128.6)
        guard let bySession = sessions[surfaceId]?[agentKey] else { return nil }
        return Self.newestLiveSession(in: bySession)?.phase
    }

    /// The newest live session of one surface/agent pair with its key: the session whose phase `combinedPhase` reads, so a
    /// caller that needs the session itself (its id, to find its transcript) never picks across agents or ages. (cm-128.21)
    ///
    /// - Parameters:
    ///   - surfaceId: The surface UUID string as recorded on events.
    ///   - agentKey: The sidebar lifecycle status key.
    /// - Returns: The session key and state, or `nil` when every session has ended.
    public func newestLiveSession(surfaceId: String, agentKey: String) -> (sessionKey: String, state: AgentSessionLifecycleState)? { // (cm-128.21)
        guard let bySession = sessions[surfaceId]?[agentKey] else { return nil }
        return Self.newestLiveEntry(in: bySession).map { (sessionKey: $0.key, state: $0.value) }
    }

    /// Whether the agent's error on `surfaceId` is a typed usage limit (cm-128.5): the newest live session is at `.error`
    /// and carries the flag. cm-128.6: the winning session's own flag, not the newest error session's.
    public func hasUsageLimit(surfaceId: String, agentKey: String) -> Bool { // (cm-128.6)
        guard let bySession = sessions[surfaceId]?[agentKey],
              let newest = Self.newestLiveSession(in: bySession), newest.phase == .error else { return false }
        return newest.usageLimit
    }

    /// Full combined snapshot across all surfaces and agents.
    ///
    /// - Returns: The snapshot the projection layer diffs and applies.
    public func snapshot() -> AgentLifecycleSnapshot { // (cm-128.6)
        var phases: [String: [String: AgentLifecyclePhase]] = [:]
        var newestOccurredAtMs: [String: [String: Int64]] = [:]
        var usageLimitAgentKeys: [String: Set<String>] = [:]
        for (surfaceId, byAgent) in sessions {
            for (agentKey, bySession) in byAgent {
                guard let newest = Self.newestLiveSession(in: bySession) else { continue }
                phases[surfaceId, default: [:]][agentKey] = newest.phase
                // The newest live session's own time, which is also the largest (cm-128.6).
                newestOccurredAtMs[surfaceId, default: [:]][agentKey] = newest.lastOccurredAtMs
                if hasUsageLimit(surfaceId: surfaceId, agentKey: agentKey) {
                    usageLimitAgentKeys[surfaceId, default: []].insert(agentKey)
                }
            }
        }
        return AgentLifecycleSnapshot(
            phases: phases, newestOccurredAtMs: newestOccurredAtMs, usageLimitAgentKeys: usageLimitAgentKeys)
    }

    mutating func recordUnattributed(_ event: AgentJournalEvent) {
        unattributedEvents.append(event)
        if unattributedEvents.count > Self.maximumRetainedUnattributedEvents {
            unattributedEvents.removeFirst(
                unattributedEvents.count - Self.maximumRetainedUnattributedEvents
            )
        }
    }

    mutating func advanceHead(to sequence: Int64) {
        headSequence = max(headSequence, sequence)
    }

    mutating func updateSession(
        surfaceId: String,
        agentKey: String,
        sessionKey: String,
        state: AgentSessionLifecycleState
    ) {
        sessions[surfaceId, default: [:]][agentKey, default: [:]][sessionKey] = state
    }

    /// One session's projection on a surface, or `nil` if it never reduced there.
    public func session(
        surfaceId: String,
        agentKey: String,
        sessionKey: String
    ) -> AgentSessionLifecycleState? {
        sessions[surfaceId]?[agentKey]?[sessionKey]
    }

    func isRetired(surfaceId: String, agentKey: String, sessionKey: String) -> Bool {
        retiredSessions[surfaceId]?[agentKey]?[sessionKey] != nil
    }

    func retiredAt(surfaceId: String, agentKey: String, sessionKey: String) -> Int64? {
        retiredSessions[surfaceId]?[agentKey]?[sessionKey]
    }

    mutating func retire(surfaceId: String, agentKey: String, sessionKey: String, at sequence: Int64) {
        let previous = retiredSessions[surfaceId]?[agentKey]?[sessionKey] ?? 0
        retiredSessions[surfaceId, default: [:]][agentKey, default: [:]][sessionKey] = max(previous, sequence)
        if var session = sessions[surfaceId]?[agentKey]?[sessionKey] {
            session.ended = true
            session.lastSequence = max(session.lastSequence, sequence)
            sessions[surfaceId]?[agentKey]?[sessionKey] = session
        }
    }

    mutating func unretire(surfaceId: String, agentKey: String, sessionKey: String) {
        retiredSessions[surfaceId]?[agentKey]?.removeValue(forKey: sessionKey)
    }

    // (cm-128.26)
    mutating func noteInterruption(surfaceId: String, agentKey: String, sessionKey: String) {
        guard sessions[surfaceId]?[agentKey]?[sessionKey]?.ended == false else { return }
        interruptedSessions[surfaceId, default: [:]][agentKey, default: []].insert(sessionKey)
    }

    func isInterrupted(surfaceId: String, agentKey: String, sessionKey: String) -> Bool {
        interruptedSessions[surfaceId]?[agentKey]?.contains(sessionKey) == true
    }

    mutating func endInterruption(surfaceId: String, agentKey: String, sessionKey: String) {
        interruptedSessions[surfaceId]?[agentKey]?.remove(sessionKey)
    }

    mutating func releaseBoundary(surfaceId: String, agentKey: String, owner: String) {
        guard sessionBoundaries[surfaceId]?[agentKey]?.sessionKey == owner else { return }
        sessionBoundaries[surfaceId]?[agentKey]?.ended = true
        retiredSessions[surfaceId]?.removeValue(forKey: agentKey)
    }

    func sessionLocations(agentKey: String, sessionKey: String) -> [(surfaceId: String, state: AgentSessionLifecycleState)] {
        sessions.compactMap { surfaceId, byAgent in
            guard let state = byAgent[agentKey]?[sessionKey] else { return nil }
            return (surfaceId, state)
        }
    }

    func sessionKeys(surfaceId: String, agentKey: String) -> [String] {
        sessions[surfaceId]?[agentKey].map { Array($0.keys) } ?? []
    }

    func sessionBoundary(surfaceId: String, agentKey: String) -> SessionBoundary? {
        sessionBoundaries[surfaceId]?[agentKey]
    }

    mutating func recordSessionBoundary(
        surfaceId: String,
        agentKey: String,
        sessionKey: String,
        sequence: Int64
    ) {
        guard sessionBoundaries[surfaceId]?[agentKey].map({ sequence >= $0.sequence }) ?? true else { return }
        sessionBoundaries[surfaceId, default: [:]][agentKey] = SessionBoundary(
            sessionKey: sessionKey,
            sequence: sequence
        )
    }
}
