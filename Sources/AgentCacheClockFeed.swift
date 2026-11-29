import CmuxAgentJournal
import CmuxMobileHost
import Foundation

/// Where the cache clock gets its two inputs: a Claude session's transcript path, from cmux's hook store, and the last request
/// in that transcript. A test's center is handed its own. (cm-128.21)
struct AgentCacheClockSource: Sendable {
    var transcriptPath: @Sendable (_ sessionId: String) -> String?
    var readRequest: @Sendable (_ path: String) -> AgentCacheClockReader.Result

    /// `~/.cmuxterm/claude-hook-sessions.json`, which `cmux hooks` keeps per session, and the real reader.
    static let live = AgentCacheClockSource(
        transcriptPath: { AgentChatHookSessionStore().entry(agentSource: "claude", sessionID: $0)?.transcriptPath },
        readRequest: { AgentCacheClockReader.lastRequestResult(atPath: $0) })
}

/// What one Claude event says about its pane's clock. (cm-128.21)
enum AgentCacheClockTarget: Equatable, Sendable {
    /// No Claude session on the pane is live any more: no clock.
    case drop(reason: String)
    /// The pane's newest live Claude session, in any phase: read its transcript. `path` is nil when the hook store holds none.
    case watch(sessionId: String, path: String?, phase: AgentLifecyclePhase)
}

/// Feeds the cache clocks from the journal's ordered consumer. The consumer asks on its worker, never awaits a read, and the
/// read runs on one serial queue off the main actor; the result is written on the main actor only if it is still the newest ask
/// for its pane. (cm-128.21)
enum AgentCacheClockFeed {
    private static let readQueue = DispatchQueue(label: "com.cmuxterm.agent-cache-clock.read", qos: .utility)

    /// The phases a relaunch reads a clock for: the ones `AgentJournalReplayPolicy` restores (needs-input, error) and a finished
    /// turn. A session in any other phase when cmux quit gets no clock until its next event.
    static let replayPhases: Set<AgentLifecyclePhase> = [.needsInput, .error, .idle]

    /// Worker side: the pane's newest non-ended **Claude** session, from the reducer state, never `newestSession`, which picks
    /// across every agent so a Codex event on the pane would drop or freeze Claude's clock.
    /// - Parameters:
    ///   - refreshingPathOf: The session whose cached path is dropped first, whatever the pane's phase: only a session start changes
    ///     a session's transcript path, so a later event carrying another path doesn't refresh it.
    ///   - paths: The worker's cache of each session's transcript path. A path not found is never cached.
    /// - Returns: nil for any event that isn't Claude's.
    static func target(
        state: AgentLifecycleReducerState,
        surfaceId: String,
        agentKey: String,
        refreshingPathOf refreshedSessionId: String?,
        source: AgentCacheClockSource,
        paths: inout [String: String]
    ) -> AgentCacheClockTarget? {
        guard agentKey == AgentCacheClockEntry.claudeAgentKey else { return nil }
        if let refreshedSessionId { paths.removeValue(forKey: refreshedSessionId) }
        // Every phase keeps the clock, `unknown` included: the cache runs out whatever the pane is doing. The feed drops it only
        // when no session is live.
        guard let newest = state.newestLiveSession(surfaceId: surfaceId, agentKey: agentKey) else {
            return .drop(reason: "ended")
        }
        let sessionId = newest.sessionKey, phase = newest.state.phase
        // A session with no id of its own sits in the per-source bucket, which names no transcript.
        guard !sessionId.hasPrefix("@") else { return .watch(sessionId: sessionId, path: nil, phase: phase) }
        if paths[sessionId] == nil, let found = source.transcriptPath(sessionId) { paths[sessionId] = found }
        return .watch(sessionId: sessionId, path: paths[sessionId], phase: phase)
    }

    /// Main-actor side: removes the pane's clock, or asks for a read of its transcript.
    @MainActor
    static func apply(
        _ target: AgentCacheClockTarget,
        surfaceId: String,
        workspaceHint: String?,
        appDelegate: AppDelegate?,
        source: AgentCacheClockSource,
        via: String,
        rearm: @escaping @MainActor () -> Void = { scheduler.rearm() }
    ) {
        guard let panelId = UUID(uuidString: surfaceId),
              let workspace = (appDelegate ?? AppDelegate.shared)?.workspaceContainingPanel(
                  panelId: panelId, preferredWorkspaceId: workspaceHint.flatMap(UUID.init(uuidString:)))?.workspace
        else { return }
        switch target {
        case .drop(let reason):
            workspace.removeAgentCacheClock(panelId: panelId)
            log("agentCacheClock.drop surface=\(surfaceId.prefix(8)) phase=\(reason)")
        case .watch(let sessionId, let path, let phase):
            guard let path else {
                workspace.removeAgentCacheClock(panelId: panelId)
                log("agentCacheClock.none surface=\(surfaceId.prefix(8)) session=\(sessionId.prefix(8)) reason=noPath")
                break
            }
            let number = workspace.beginAgentCacheClockRead(panelId: panelId)
            let readRequest = source.readRequest
            Task { @MainActor [weak workspace] in
                let result = await read(path: path, using: readRequest)
                guard let workspace else { return }
                let now = Date()
                var request: AgentCacheRequest?
                if case .request(let found) = result { request = found }
                let outcome = workspace.finishAgentCacheClockRead(
                    panelId: panelId, number: number, sessionId: sessionId, transcriptPath: path, phase: phase,
                    request: request, now: now)
                func logRead() {
                    if let request {
                        log("agentCacheClock.read surface=\(surfaceId.prefix(8)) session=\(sessionId.prefix(8)) "
                            + "ttl=\(request.lifetime == AgentCacheRequest.oneHour ? "1h" : "5m") "
                            + "expires=\(isoString(request.startedAt.addingTimeInterval(request.lifetime))) via=\(via)")
                    } else {
                        let reason = result == .unreadable ? "unreadable" : "noRequest"
                        log("agentCacheClock.none surface=\(surfaceId.prefix(8)) session=\(sessionId.prefix(8)) reason=\(reason)")
                    }
                }
                switch outcome {
                case .stale:
                    return
                case .coalesced:
                    logRead()
                case .written:
                    logRead()
                    let entry = workspace.agentCacheClocksByPanelId[panelId]
                    log("agentCacheClock.state surface=\(surfaceId.prefix(8)) session=\(sessionId.prefix(8)) "
                        + "state=\(entry.map { "\($0.state)" } ?? "none")")
                    rearm()
                case .removed:
                    logRead()
                    rearm()
                }
            }
            return
        }
        rearm()
    }

    /// Reads a transcript on the one serial queue, off the main actor and off the journal's order.
    static func read(
        path: String, using readRequest: @escaping @Sendable (String) -> AgentCacheClockReader.Result
    ) async -> AgentCacheClockReader.Result {
        await withCheckedContinuation { continuation in
            readQueue.async { continuation.resume(returning: readRequest(path)) }
        }
    }

    /// The one scheduler: it moves every clock in the app, from the workspaces of every window. Any write re-arms it.
    @MainActor
    static let scheduler = AgentCacheClockScheduler(
        clock: ContinuousClock(),
        now: { Date() },
        entries: {
            (AppDelegate.shared?.mainWindowContexts.values.flatMap { $0.tabManager.tabs } ?? [])
                .flatMap { $0.liveAgentCacheClocks() }
        },
        reread: { entry in
            let result = await AgentCacheClockFeed.read(path: entry.transcriptPath, using: AgentCacheClockSource.live.readRequest)
            let surface = entry.panelId.uuidString.prefix(8), session = entry.sessionId.prefix(8)
            guard case .request(let request) = result else {
                let reason = result == .unreadable ? "unreadable" : "noRequest"
                AgentCacheClockFeed.log("agentCacheClock.none surface=\(surface) session=\(session) reason=\(reason) via=threshold")
                return nil
            }
            AgentCacheClockFeed.log("agentCacheClock.read surface=\(surface) session=\(session) "
                + "ttl=\(request.lifetime == AgentCacheRequest.oneHour ? "1h" : "5m") "
                + "expires=\(isoString(request.startedAt.addingTimeInterval(request.lifetime))) via=threshold")
            return request
        },
        write: { new, old in
            guard let workspace = AppDelegate.shared?.workspaceContainingPanel(panelId: old.panelId)?.workspace,
                  workspace.updateAgentCacheClock(new, replacing: old) else { return }
            AgentCacheClockFeed.log(
                "agentCacheClock.state surface=\(new.panelId.uuidString.prefix(8)) session=\(new.sessionId.prefix(8)) state=\(new.state)")
        })

    fileprivate static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    fileprivate static func log(_ message: @autoclosure () -> String) {
#if DEBUG
        cmuxDebugLog(message())
#endif
    }
}
