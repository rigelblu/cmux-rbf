import Foundation

/// The Claude cache clocks a workspace holds (cm-128.21): one per waiting pane, derived from the pane's newest Claude session's
/// transcript, in memory only. A read is asked for, runs off the main actor, and writes only if it is still the newest ask for
/// its pane, so a slow, older read never overwrites a newer one or writes to a pane that has gone.
extension Workspace {
    /// Asks for a read of `panelId`'s transcript; any earlier ask for the pane is stale from now on.
    func beginAgentCacheClockRead(panelId: UUID) -> Int {
        sidebarAgentRuntimeObservation.nextAgentCacheClockRequest(panelId: panelId)
    }

    /// Writes a finished read, when it is still the newest ask for its pane. A read that found no request removes the clock: no
    /// mark rather than a wrong one.
    /// - Returns: Whether the read was still current.
    @discardableResult
    func finishAgentCacheClockRead(
        panelId: UUID, number: Int, sessionId: String, transcriptPath: String, waitsForInput: Bool,
        request: AgentCacheRequest?, now: Date
    ) -> Bool {
        guard sidebarAgentRuntimeObservation.isLatestAgentCacheClockRequest(number, panelId: panelId),
              panels[panelId] != nil else { return false }
        guard let request else {
            agentCacheClocksByPanelId.removeValue(forKey: panelId)
            return true
        }
        var entry = AgentCacheClockEntry(
            panelId: panelId, agentKey: AgentCacheClockEntry.claudeAgentKey, sessionId: sessionId, transcriptPath: transcriptPath,
            waitsForInput: waitsForInput, requestStartedAt: request.startedAt, lifetime: request.lifetime, state: .warm)
        entry.state = entry.state(at: now)
        agentCacheClocksByPanelId[panelId] = entry
        return true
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

    /// The clocks of panes whose Claude agent waits for input or holds a finished turn now: its live lifecycle state is needs-input
    /// or idle, or it holds none and the clock says idle (a replayed finished turn, which a relaunch restores no state for). A pane
    /// that works, watches, errored or reads unknown shows none, so a clock a late event left behind is never shown or scheduled.
    func waitingAgentCacheClocks() -> [AgentCacheClockEntry] {
        let clocks = agentCacheClocksByPanelId
        guard !clocks.isEmpty else { return [] }
        let panelIds = Array(clocks.keys)
        let states = agentPaneStates(panelIds: panelIds)
        return panelIds.compactMap { panelId in
            guard let clock = clocks[panelId], states.countsAsWaiting(clock) else { return nil }
            return clock
        }
    }
}
