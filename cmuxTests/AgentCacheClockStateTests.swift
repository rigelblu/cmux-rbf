import CmuxAgentJournal
import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.21 (Scenario 228): the clock's four states and the moments between them. Orange 15 minutes before it goes cold, red
/// for the last 5 (Tom); a 5-minute cache is orange from its start and red for its last minute (the lead's call).
@Suite("Agent cache clock state")
struct AgentCacheClockStateTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    private func entry(lifetime: TimeInterval) -> AgentCacheClockEntry {
        AgentCacheClockEntry(panelId: UUID(), agentKey: "claude_code", sessionId: "s", transcriptPath: "/t.jsonl", phase: .idle, requestStartedAt: start,
                             lifetime: lifetime, state: .warm)
    }

    @Test func anHourCacheMovesAtFifteenFiveAndZeroMinutesLeft() {
        let clock = entry(lifetime: 3600)
        let expiry = clock.expiresAt
        #expect(clock.state(at: start) == .warm)
        #expect(clock.state(at: expiry.addingTimeInterval(-15 * 60 - 1)) == .warm)
        #expect(clock.state(at: expiry.addingTimeInterval(-15 * 60)) == .orange)
        #expect(clock.state(at: expiry.addingTimeInterval(-5 * 60 - 1)) == .orange)
        #expect(clock.state(at: expiry.addingTimeInterval(-5 * 60)) == .red)
        #expect(clock.state(at: expiry.addingTimeInterval(-1)) == .red)
        #expect(clock.state(at: expiry) == .cold)
        #expect(clock.state(at: expiry.addingTimeInterval(3600)) == .cold)
    }

    @Test func aFiveMinuteCacheIsOrangeFromItsStartAndRedForTheLastMinute() {
        let clock = entry(lifetime: 300)
        let expiry = clock.expiresAt
        #expect(clock.state(at: start) == .orange)
        #expect(clock.state(at: expiry.addingTimeInterval(-61)) == .orange)
        #expect(clock.state(at: expiry.addingTimeInterval(-60)) == .red)
        #expect(clock.state(at: expiry) == .cold)
    }

    @Test func theNextMomentIsTheNextThresholdAndNoneAfterCold() {
        let clock = entry(lifetime: 3600)
        let expiry = clock.expiresAt
        #expect(clock.nextMoment(after: start) == expiry.addingTimeInterval(-15 * 60))
        #expect(clock.nextMoment(after: expiry.addingTimeInterval(-15 * 60)) == expiry.addingTimeInterval(-5 * 60))
        #expect(clock.nextMoment(after: expiry.addingTimeInterval(-5 * 60)) == expiry)
        #expect(clock.nextMoment(after: expiry) == nil)
        let short = entry(lifetime: 300)
        #expect(short.nextMoment(after: start) == short.expiresAt.addingTimeInterval(-60))
        #expect(short.nextMoment(after: short.expiresAt.addingTimeInterval(-60)) == short.expiresAt)
    }
}
