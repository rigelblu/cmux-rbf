import CmuxAgentJournal
import Foundation

/// The Claude cache clocks a workspace holds (cm-128.21): one per pane whose newest Claude session is live, in any phase,
/// derived from that session's transcript, in memory only. A read is asked for, runs off the main actor, and writes only if it is
/// still the newest ask for its pane, so a slow, older read never overwrites a newer one or writes to a pane that has gone.

/// What a finished read did to the pane's clock. Only `written` and `removed` change the row and re-arm the scheduler.
enum AgentCacheClockReadOutcome: Equatable, Sendable {
    /// A newer read was asked for, or the pane is gone: nothing written.
    case stale
    /// The read changed nothing worth writing (or found no request where no clock was): the stored state stays.
    case coalesced
    case written
    /// The read found no request, and the pane's clock is gone.
    case removed
}

extension Workspace {
    /// Asks for a read of `panelId`'s transcript; any earlier ask for the pane is stale from now on.
    func beginAgentCacheClockRead(panelId: UUID) -> Int {
        sidebarAgentRuntimeObservation.nextAgentCacheClockRequest(panelId: panelId)
    }

    /// Writes a finished read, when it is still the newest ask for its pane, and only when it changes the stored entry enough
    /// (``AgentCacheClockEntry/isWorthWriting(over:)``); otherwise the stored entry stays. A read that found no request removes the
    /// clock: no mark rather than a wrong one.
    @discardableResult
    func finishAgentCacheClockRead(
        panelId: UUID, number: Int, sessionId: String, transcriptPath: String, phase: AgentLifecyclePhase,
        request: AgentCacheRequest?, now: Date
    ) -> AgentCacheClockReadOutcome {
        guard sidebarAgentRuntimeObservation.isLatestAgentCacheClockRequest(number, panelId: panelId),
              panels[panelId] != nil else { return .stale }
        guard let request else {
            return agentCacheClocksByPanelId.removeValue(forKey: panelId) != nil ? .removed : .coalesced
        }
        var entry = AgentCacheClockEntry(
            panelId: panelId, agentKey: AgentCacheClockEntry.claudeAgentKey, sessionId: sessionId, transcriptPath: transcriptPath,
            phase: phase, requestStartedAt: request.startedAt, lifetime: request.lifetime, state: .warm)
        entry.state = entry.state(at: now)
        if let stored = agentCacheClocksByPanelId[panelId], !entry.isWorthWriting(over: stored) { return .coalesced }
        agentCacheClocksByPanelId[panelId] = entry
        return .written
    }

    /// Removes a pane's clock, and makes any read in flight for it write nothing.
    func removeAgentCacheClock(panelId: UUID) {
        _ = sidebarAgentRuntimeObservation.nextAgentCacheClockRequest(panelId: panelId)
        guard agentCacheClocksByPanelId[panelId] != nil else { return }
        agentCacheClocksByPanelId.removeValue(forKey: panelId)
    }

    /// Writes the scheduler's result for a clock it was handed, unless a newer read replaced that clock meanwhile.
    /// - Returns: Whether it landed.
    @discardableResult
    func updateAgentCacheClock(_ entry: AgentCacheClockEntry, replacing old: AgentCacheClockEntry) -> Bool {
        guard agentCacheClocksByPanelId[entry.panelId] == old else { return false }
        agentCacheClocksByPanelId[entry.panelId] = entry
        return true
    }

    /// Whether ⌘⇧U puts the pane first: its clock is orange or red while it waits for him or holds a finished turn. A working or
    /// errored pane warns on its row but never goes first, since only his answer renews the panes this keeps. (cm-128.22)
    func cacheWarns(panelId: UUID) -> Bool {
        guard let clock = waitingAgentCacheClocks().first(where: { $0.panelId == panelId }) else { return false }
        return clock.state == .orange || clock.state == .red
    }

    /// The clocks of panes whose Claude agent waits for input or holds a finished turn now (`countsAsWaiting`): ⌘⇧U's set.
    func waitingAgentCacheClocks() -> [AgentCacheClockEntry] {
        agentCacheClocks { $0.countsAsWaiting($1) }
    }

    /// The clocks the row shows and the scheduler moves (`countsForCacheMark`): every pane with a live Claude state, and a
    /// replayed finished turn.
    func liveAgentCacheClocks() -> [AgentCacheClockEntry] {
        agentCacheClocks { $0.countsForCacheMark($1) }
    }

    private func agentCacheClocks(where counts: (WorkspaceAgentPaneStates, AgentCacheClockEntry) -> Bool) -> [AgentCacheClockEntry] {
        let clocks = agentCacheClocksByPanelId
        guard !clocks.isEmpty else { return [] }
        let panelIds = Array(clocks.keys)
        let states = agentPaneStates(panelIds: panelIds)
        return panelIds.compactMap { panelId in
            guard let clock = clocks[panelId], counts(states, clock) else { return nil }
            return clock
        }
    }
}
