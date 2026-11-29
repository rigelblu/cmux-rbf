import CmuxAgentJournal
import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A clock the test moves by hand, as `AgentUnattendedNudgeTests` does for the nudge's scheduler.
final class CacheClockManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        let continuation: UnsafeContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var sleepers: [Sleeper] = []
    private var preCancelledIDs: Set<UUID> = []

    var now: Instant { lock.lock(); defer { lock.unlock() }; return current }
    var minimumResolution: Duration { .zero }
    var sleeperCount: Int { lock.lock(); defer { lock.unlock() }; return sleepers.count }

    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withUnsafeThrowingContinuation { (continuation: UnsafeContinuation<Void, any Error>) in
                lock.lock()
                if preCancelledIDs.remove(id) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if deadline <= current {
                    lock.unlock()
                    continuation.resume()
                } else {
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            cancel(id)
        }
    }

    func advance(by duration: Duration) {
        lock.lock()
        current = current.advanced(by: duration)
        let due = sleepers.filter { $0.deadline <= current }.sorted { $0.deadline < $1.deadline }
        sleepers.removeAll { $0.deadline <= current }
        lock.unlock()
        for sleeper in due { sleeper.continuation.resume() }
    }

    private func cancel(_ id: UUID) {
        lock.lock()
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else {
            preCancelledIDs.insert(id)
            lock.unlock()
            return
        }
        let sleeper = sleepers.remove(at: index)
        lock.unlock()
        sleeper.continuation.resume(throwing: CancellationError())
    }
}

/// cm-128.21 (Scenario 232): one wake at the next moment over every entry, a read again at every threshold (fix pass M), no polling.
@MainActor
@Suite("Agent cache clock scheduler")
struct AgentCacheClockSchedulerTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    private final class Harness {
        let clock = CacheClockManualClock()
        let start: Date
        var elapsed: TimeInterval = 0
        var store: [AgentCacheClockEntry] = []
        var rereadPanels: [UUID] = []
        var rereadResult: (AgentCacheClockEntry) -> AgentCacheRequest? = { _ in nil }
        /// Holds a read until the test lets it go.
        var rereadHold: (() async -> Void)?
        var releaseReread: (() -> Void)?
        /// Every write the scheduler tried, landed or not.
        var writeAttempts = 0
        var scheduler: AgentCacheClockScheduler!

        init(start: Date) { self.start = start }

        func move(by seconds: TimeInterval) async {
            elapsed += seconds
            clock.advance(by: .milliseconds(Int(seconds * 1000)))
            await settle()
        }

        func settle() async { for _ in 0..<400 { await Task.yield() } }
    }

    private func harness(_ entries: [AgentCacheClockEntry], now seconds: TimeInterval = 60) -> Harness {
        let harness = Harness(start: start)
        harness.elapsed = seconds
        harness.store = entries
        harness.scheduler = AgentCacheClockScheduler(
            clock: harness.clock,
            now: { [unowned harness] in harness.start.addingTimeInterval(harness.elapsed) },
            entries: { [unowned harness] in harness.store },
            reread: { [unowned harness] entry in
                harness.rereadPanels.append(entry.panelId)
                await harness.rereadHold?()
                return harness.rereadResult(entry)
            },
            write: { [unowned harness] new, old in
                harness.writeAttempts += 1
                guard let index = harness.store.firstIndex(of: old) else { return }
                harness.store[index] = new
            })
        return harness
    }

    private func entry(_ panel: UUID, startedAfter seconds: TimeInterval, lifetime: TimeInterval = 3600) -> AgentCacheClockEntry {
        AgentCacheClockEntry(panelId: panel, agentKey: "claude_code", sessionId: "s-\(panel.uuidString.prefix(4))",
                             transcriptPath: "/t.jsonl", phase: .idle, requestStartedAt: start.addingTimeInterval(seconds),
                             lifetime: lifetime, state: .warm)
    }

    @Test func twoEntriesShareOneTaskAndOneSleeper() async {
        let harness = harness([entry(UUID(), startedAfter: 0), entry(UUID(), startedAfter: 600)])
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.scheduler.pendingCount == 1)
        #expect(harness.clock.sleeperCount == 1)
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.clock.sleeperCount == 1, "a second arm with the same moment keeps one wake, never adds one")
    }

    @Test func itSleepsUntilFifteenMinutesBeforeTheEarliestExpiryThenReadsAgainAndWritesOrange() async {
        let first = UUID(), second = UUID()
        let harness = harness([entry(first, startedAfter: 0), entry(second, startedAfter: 600)])
        harness.rereadResult = { $0.requestStartedAt == self.start ? AgentCacheRequest(startedAt: self.start, lifetime: 3600) : nil }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60 - 1) // one second before the first clock's 15 minutes
        #expect(harness.rereadPanels.isEmpty)
        #expect(harness.store.allSatisfy { $0.state == .warm })
        await harness.move(by: 1)
        #expect(harness.rereadPanels == [first], "the first pane is read again once, the second not at all")
        #expect(harness.store.first { $0.panelId == first }?.state == .orange)
        #expect(harness.store.first { $0.panelId == second }?.state == .warm)
        #expect(harness.clock.sleeperCount == 1, "re-armed to the next moment over both clocks")
    }

    @Test func aReadAgainThatFindsALaterRequestKeepsTheClockWarmAndMovesTheWake() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        let later = start.addingTimeInterval(600)
        harness.rereadResult = { _ in AgentCacheRequest(startedAt: later, lifetime: 3600) }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.rereadPanels == [panel])
        #expect(harness.store[0].state == .warm)
        #expect(harness.store[0].requestStartedAt == later)
        #expect(harness.clock.sleeperCount == 1)
        await harness.move(by: 599)
        #expect(harness.store[0].state == .warm, "the old orange moment passes with nothing written")
        await harness.move(by: 1)
        #expect(harness.rereadPanels == [panel, panel])
    }

    /// Fix pass M: the transcript is read again at every threshold, orange, red and cold, so a cache renewed between them never
    /// steps on. With nothing renewed, each state is written in turn and no moment is left after cold.
    @Test func everyThresholdReadsAgainAndAnUnrenewedClockStepsOn() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        harness.rereadResult = { AgentCacheRequest(startedAt: $0.requestStartedAt, lifetime: $0.lifetime) }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.store[0].state == .orange)
        await harness.move(by: 10 * 60)
        #expect(harness.store[0].state == .red)
        await harness.move(by: 5 * 60)
        #expect(harness.store[0].state == .cold)
        #expect(harness.rereadPanels == [panel, panel, panel], "a threshold was crossed without reading the transcript again")
        #expect(harness.scheduler.pendingCount == 0)
        #expect(harness.clock.sleeperCount == 0, "no moment is left after cold")
    }

    /// A working turn renewed an orange cache after its read at orange: the read at red finds the new request, and the clock goes
    /// warm instead of red.
    @Test func anOrangeClockAWorkingTurnRenewedIsReadAtRedAndGoesWarm() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        let renewed = start.addingTimeInterval(3600 - 6 * 60) // a request during orange
        var reads = 0
        harness.rereadResult = { entry in
            reads += 1
            return AgentCacheRequest(startedAt: reads == 1 ? entry.requestStartedAt : renewed, lifetime: 3600)
        }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.store[0].state == .orange)
        await harness.move(by: 10 * 60)
        #expect(harness.rereadPanels == [panel, panel], "the red moment was not read again")
        #expect(harness.store[0].state == .warm, "a renewed cache stepped on to red")
        #expect(harness.store[0].requestStartedAt == renewed)
    }

    /// The same at cold: a red clock whose cache a working turn renewed is read at the cold moment and goes warm, never cold.
    @Test func aRedClockAWorkingTurnRenewedIsReadAtColdAndGoesWarm() async {
        let panel = UUID()
        var red = entry(panel, startedAfter: 0)
        red.state = .red
        let harness = harness([red], now: 3600 - 2 * 60)
        let renewed = start.addingTimeInterval(3600 - 60)
        harness.rereadResult = { _ in AgentCacheRequest(startedAt: renewed, lifetime: 3600) }
        harness.scheduler.rearm()
        await harness.move(by: 2 * 60)
        #expect(harness.rereadPanels == [panel], "the cold moment was not read again")
        #expect(harness.store[0].state == .warm, "a renewed cache went cold")
        #expect(harness.store[0].requestStartedAt == renewed)
    }

    /// An entry due earlier than the pending wake replaces it: one sleeper, and the earlier entry steps on time.
    @Test func anEarlierEntryReplacesALaterPendingWake() async {
        let later = UUID(), earlier = UUID()
        let harness = harness([entry(later, startedAfter: 0)]) // orange 44 minutes from now
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.clock.sleeperCount == 1)
        harness.store.append(entry(earlier, startedAfter: -2400)) // orange 4 minutes from now
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.clock.sleeperCount == 1, "the later wake was left sleeping beside the earlier one")
        await harness.move(by: 240)
        #expect(harness.store.first { $0.panelId == earlier }?.state == .orange, "the earlier entry waited for the later wake")
        #expect(harness.store.first { $0.panelId == later }?.state == .warm)
    }

    /// A re-arm never moves an armed wake later: an overdue entry's wake is a second away, and re-arms under a second apart
    /// (every working pane's hook reads) must not push it on, or the entry never steps.
    @Test func reArmsUnderASecondApartNeverStarveAnOverdueWake() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: -3000)]) // 51 minutes in, stored warm: orange is overdue
        harness.scheduler.rearm()
        await harness.settle()
        for _ in 0..<4 {
            await harness.move(by: 0.6)
            harness.scheduler.rearm()
            await harness.settle()
        }
        #expect(harness.store[0].state == .orange, "the overdue entry never stepped: each re-arm pushed its wake a second on")
    }

    @Test func removingEveryEntryLeavesNoTask() async {
        let harness = harness([entry(UUID(), startedAfter: 0)])
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.scheduler.pendingCount == 1)
        harness.store = []
        harness.scheduler.rearm()
        await harness.settle()
        #expect(harness.scheduler.pendingCount == 0)
        #expect(harness.clock.sleeperCount == 0)
    }

    @Test func aReArmWhileAReadIsHeldNeverMakesASecondWake() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        harness.rereadResult = { AgentCacheRequest(startedAt: $0.requestStartedAt, lifetime: $0.lifetime) }
        harness.rereadHold = { [unowned harness] in
            await withCheckedContinuation { continuation in harness.releaseReread = { continuation.resume() } }
        }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.rereadPanels == [panel], "the wake is waiting on its read")
        harness.scheduler.rearm() // every write elsewhere re-arms; this one lands while the read is held
        harness.scheduler.rearm()
        await harness.move(by: 5)
        #expect(harness.rereadPanels == [panel], "a re-arm during the read started a second wake and a second read")
        harness.releaseReread?()
        await harness.settle()
        #expect(harness.store[0].state == .orange)
        #expect(harness.rereadPanels == [panel])
        #expect(harness.clock.sleeperCount == 1, "one wake pending again, at the next moment")
    }

    /// An entry removed while its read again is awaited is not written, whatever the read found.
    @Test(arguments: [true, false])
    func anEntryRemovedWhileItsReReadAwaitsIsNeverWritten(_ readFindsARequest: Bool) async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        harness.rereadResult = { readFindsARequest ? AgentCacheRequest(startedAt: $0.requestStartedAt, lifetime: $0.lifetime) : nil }
        harness.rereadHold = { [unowned harness] in
            await withCheckedContinuation { continuation in harness.releaseReread = { continuation.resume() } }
        }
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.rereadPanels == [panel])
        harness.store = [] // the pane's wait ended while the read was out
        harness.releaseReread?()
        await harness.settle()
        #expect(harness.writeAttempts == 0, "the scheduler wrote an entry that was gone when its read came back")
    }

    @Test func aReadThatFindsNothingKeepsTheEarlierReadAndStillMovesTheState() async {
        let panel = UUID()
        let harness = harness([entry(panel, startedAfter: 0)])
        harness.scheduler.rearm()
        await harness.move(by: 3600 - 15 * 60 - 60)
        #expect(harness.rereadPanels == [panel])
        #expect(harness.store[0].state == .orange)
    }
}
