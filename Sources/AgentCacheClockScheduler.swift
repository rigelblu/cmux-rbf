import Foundation

/// The one timer behind every cache clock (cm-128.21): it sleeps until the earliest next moment over all entries (15 minutes
/// left, 5 left, cold), then moves each entry that crossed. Built like `AgentUnattendedNudgeScheduler` (an injected `Clock`, a
/// task sleeping to a deadline), with one task, not one per entry. Every write re-arms it by calling ``rearm()``, so there is no
/// polling between moments.
///
/// When an entry crosses any threshold it reads the transcript again first: a request the last read missed (a working turn that
/// renewed the cache) moves the clock back, so the row never warns early or steps on to red or cold. A read that finds nothing
/// keeps the earlier one, which was good when made.
@MainActor
final class AgentCacheClockScheduler {
    private let deadline: (TimeInterval) -> (@Sendable () async throws -> Void)
    private let now: @MainActor () -> Date
    private let entries: @MainActor () -> [AgentCacheClockEntry]
    private let reread: @MainActor (AgentCacheClockEntry) async -> AgentCacheRequest?
    private let write: @MainActor (_ new: AgentCacheClockEntry, _ old: AgentCacheClockEntry) -> Void
    private var task: Task<Void, Never>?
    /// The moment the pending wake is for.
    private var armedAt: Date?
    /// A wake is awaiting a read. A re-arm then does nothing: the wake re-arms itself at its end, so one wake never becomes two.
    private var isWaking = false

    /// Whether a wake is pending. At most one task exists, whatever the number of entries.
    var pendingCount: Int { task == nil ? 0 : 1 }

    /// - Parameters:
    ///   - clock: The continuous clock, or a test's.
    ///   - now: The wall time the clock thresholds are read against.
    ///   - entries: Every clock to be scheduled.
    ///   - reread: Reads an entry's transcript again, off the main actor.
    ///   - write: Replaces `old` with `new`, unless a newer read replaced `old` meanwhile.
    init<C: Clock>(
        clock: C,
        now: @escaping @MainActor () -> Date,
        entries: @escaping @MainActor () -> [AgentCacheClockEntry],
        reread: @escaping @MainActor (AgentCacheClockEntry) async -> AgentCacheRequest?,
        write: @escaping @MainActor (_ new: AgentCacheClockEntry, _ old: AgentCacheClockEntry) -> Void
    ) where C.Duration == Duration {
        self.deadline = { seconds in
            let target = clock.now.advanced(by: .milliseconds(Int((max(0, seconds) * 1000).rounded(.up))))
            return { try await clock.sleep(until: target, tolerance: nil) }
        }
        self.now = now
        self.entries = entries
        self.reread = reread
        self.write = write
    }

    deinit { task?.cancel() }

    /// Sleeps until the earliest next moment over every entry. An entry whose stored state lags its time is due in a second. A
    /// pending wake at or before that moment stays, so re-arms in quick succession never push a due wake on.
    func rearm() {
        if isWaking { return }
        let current = now()
        let moments = entries().compactMap { entry -> Date? in
            // A second's grace, so a write that can't land (its pane is gone) never spins the task.
            entry.state(at: current) != entry.state ? current.addingTimeInterval(1) : entry.nextMoment(after: current)
        }
        guard let moment = moments.min() else {
            task?.cancel()
            task = nil
            armedAt = nil
            return
        }
        if task != nil, let armedAt, armedAt <= moment { return }
        task?.cancel()
        armedAt = moment
        let sleep = deadline(moment.timeIntervalSince(current))
        task = Task { [weak self] in
            do { try await sleep() } catch { return }
            guard !Task.isCancelled, let self else { return }
            await self.wake()
        }
    }

    private func wake() async {
        isWaking = true
        for entry in entries() {
            guard entry.state(at: now()) != entry.state else { continue }
            var next = entry
            let request = await reread(entry)
            // The read took time, whatever it found: only an entry nobody replaced meanwhile is moved on.
            guard entries().contains(entry) else { continue }
            if let request {
                next = AgentCacheClockEntry(
                    panelId: entry.panelId, agentKey: entry.agentKey, sessionId: entry.sessionId,
                    transcriptPath: entry.transcriptPath, phase: entry.phase,
                    requestStartedAt: request.startedAt, lifetime: request.lifetime, state: entry.state)
            }
            next.state = next.state(at: now())
            write(next, entry)
        }
        isWaking = false
        task = nil
        armedAt = nil
        rearm()
    }
}
