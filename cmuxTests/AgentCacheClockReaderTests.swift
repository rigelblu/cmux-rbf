import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.21 (Scenario 227): the transcript reader, the clock's only input. It finds the last `"type":"api-request"` line in
/// the transcript's last 2 MiB and takes its start and its `cacheControl` lifetime; anything it can't read gives no clock.
extension AgentCacheClockReader.Result {
    var request: AgentCacheRequest? { if case .request(let request) = self { return request } else { return nil } }
}

@Suite("Agent cache clock reader")
struct AgentCacheClockReaderTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)
    private let whole = "2026-05-28T20:26:40Z" // 1_780_000_000

    private func request(_ timestamp: String, ttl: String?, padding: Int = 0) -> String {
        let control = ttl.map { #","cacheControl":[{"path":["messages",0],"value":{"type":"ephemeral","ttl":"\#($0)"}}]"# } ?? ""
        let pad = padding > 0 ? #","pad":"\#(String(repeating: "y", count: padding))""# : ""
        return #"{"type":"api-request","timestamp":"\#(timestamp)"\#(control)\#(pad)}"# + "\n"
    }

    private let other = #"{"type":"user","message":"hello"}"# + "\n"

    private func filler(kilobytes: Int) -> String {
        String(repeating: String(repeating: "x", count: 1023) + "\n", count: kilobytes)
    }

    private func read(_ text: String, chunkBytes: Int = AgentCacheClockReader.chunkBytes) throws -> AgentCacheRequest? {
        try readResult(text, chunkBytes: chunkBytes).request
    }

    private func readResult(_ text: String, chunkBytes: Int = AgentCacheClockReader.chunkBytes) throws -> AgentCacheClockReader.Result {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cache-clock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("t.jsonl").path
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return AgentCacheClockReader.lastRequestResult(atPath: path, chunkBytes: chunkBytes)
    }

    @Test func anHourLifetimeGivesItsTimestampAndThreeThousandSixHundredSeconds() throws {
        let result = try #require(try read(other + request(whole, ttl: "1h") + other))
        #expect(result.startedAt == start)
        #expect(result.lifetime == 3600)
    }

    @Test func fractionalSecondsAreKept() throws {
        let result = try #require(try read(request("2026-05-28T20:26:40.547Z", ttl: "1h")))
        #expect(abs(result.startedAt.timeIntervalSince(start) - 0.547) < 0.001)
    }

    @Test(arguments: [nil, "5m", "2h"] as [String?])
    func aRequestWithoutAnHourTtlIsAFiveMinuteCache(ttl: String?) throws {
        #expect(try #require(try read(request(whole, ttl: ttl))).lifetime == 300)
    }

    @Test func theLastOfTwoRequestsWins() throws {
        let result = try #require(try read(request(whole, ttl: "1h") + request("2026-05-28T21:00:00Z", ttl: nil)))
        #expect(result.startedAt == start.addingTimeInterval(2_000))
        #expect(result.lifetime == 300)
    }

    @Test func aRequestLineLongerThanAChunkIsFound() throws {
        let result = try #require(try read(other + request(whole, ttl: "1h", padding: 200_000) + other))
        #expect(result.lifetime == 3600)
        #expect(result.startedAt == start)
    }

    @Test func aRequestFollowedByOneAndAHalfMebibytesIsFound() throws {
        #expect(try read(request(whole, ttl: "1h") + filler(kilobytes: 1_536)) != nil)
    }

    @Test func aRequestFollowedByTwoAndAHalfMebibytesIsNot() throws {
        #expect(try read(request(whole, ttl: "1h") + filler(kilobytes: 2_560)) == nil)
    }

    /// The marker is 20 bytes. The request sits at the very end of its line with the padding after it, so at some chunk size and some
    /// padding the marker straddles each boundary position; at every one the request is found whole. Chunks shorter than the marker
    /// are in the sweep, so the overlap has to span several of them.
    @Test func aMarkerAcrossAChunkBoundaryIsStillFound() throws {
        for chunkBytes in [4, 7, 16, 19, 20, 21, 33] {
            for padding in 0..<(chunkBytes + 24) {
                let text = request(whole, ttl: "1h") + String(repeating: "z", count: padding)
                let found = try #require(try read(text, chunkBytes: chunkBytes), "chunk \(chunkBytes), padding \(padding): the request was missed")
                #expect(found.startedAt == start && found.lifetime == 3600, "chunk \(chunkBytes), padding \(padding)")
            }
        }
    }

    /// A record with another top-level type, or none, that holds the marker inside it is skipped for the real request before it.
    @Test func aRecordWithNoTopLevelTypeHoldingTheMarkerIsSkippedToo() throws {
        let inside = #"{"data":{"type":"api-request","timestamp":"2099-01-01T00:00:00Z"}}"# + "\n"
        let result = try #require(try read(request(whole, ttl: "1h") + inside))
        #expect(result.startedAt == start, "a record with no type was taken for the request")
    }

    @Test func aRecordOfAnotherTypeHoldingTheMarkerIsSkippedForTheRealRequestBeforeIt() throws {
        let inside = #"{"type":"progress","data":{"type":"api-request","timestamp":"2099-01-01T00:00:00Z"}}"# + "\n"
        let result = try #require(try read(request(whole, ttl: "1h") + inside + other))
        #expect(result.startedAt == start, "the nested marker was taken for the request")
    }

    @Test func noRequestAtAllSaysSoAndAnUnreadableFileSaysThat() throws {
        #expect(try readResult(other) == .noRequest)
        #expect(try readResult("") == .noRequest)
        #expect(AgentCacheClockReader.lastRequestResult(atPath: "/nonexistent/\(UUID().uuidString).jsonl") == .unreadable)
        #expect(try readResult(request(whole, ttl: "1h") + #"{"type":"api-request","timestamp":"nope"}"# + "\n") == .unreadable)
    }

    @Test func noRequestLineAnEmptyFileAndAMissingFileGiveNil() throws {
        #expect(try read(other) == nil)
        #expect(try read("") == nil)
        #expect(AgentCacheClockReader.lastRequest(atPath: "/nonexistent/\(UUID().uuidString).jsonl") == nil)
    }

    @Test func aRequestLineThatWontDecodeGivesNilAndNeverAnEarlierRequest() throws {
        #expect(try read(request(whole, ttl: "1h") + #"{"type":"api-request","timestamp":"not a time"}"# + "\n") == nil)
        #expect(try read(request(whole, ttl: "1h") + #"{"type":"api-request","timestamp":"2026-05-28T20:26:40Z""# + "\n") == nil)
    }
}
