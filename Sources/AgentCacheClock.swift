import CmuxAgentJournal
import Foundation

/// A Claude request's start and how long its prompt cache lasts, read from the transcript. (cm-128.21)
struct AgentCacheRequest: Equatable, Sendable {
    let startedAt: Date
    let lifetime: TimeInterval

    /// What the transcript's `cacheControl` `ttl` of `"1h"` gives; a request with no `ttl` is on the 5-minute default
    /// (what usage overage drops to), like Tom's status line (`~/.claude/statusline.sh`).
    static let oneHour: TimeInterval = 3600
    static let fiveMinutes: TimeInterval = 300
}

/// The reader of a Claude transcript's last API request: the clock's only input. Pure and synchronous, so the caller keeps it
/// off the main actor. It keeps a request's start time and lifetime and nothing else: no prompt, reply or token count. (cm-128.21)
enum AgentCacheClockReader {
    /// Covers every case measured: over 385 transcripts in 14 days the last request started at most 887,005 bytes from the end.
    static let maximumBytes = 2 * 1024 * 1024
    static let chunkBytes = 64 * 1024
    private static let marker = Data(#""type":"api-request""#.utf8)
    private static let newline = UInt8(ascii: "\n")

    /// - Returns: The last `"type":"api-request"` line's request, or nil when the file can't be opened or read, holds no such line
    ///   in its last `maximumBytes`, or that line won't decode. Fails quiet: a wrong clock is worse than none. A line that holds
    ///   the marker inside another record (a top-level `type` of something else) is skipped; an `api-request` line that fails to
    ///   decode gives nil and never an earlier request.
    static func lastRequest(
        atPath path: String,
        maximumBytes: Int = AgentCacheClockReader.maximumBytes,
        chunkBytes: Int = AgentCacheClockReader.chunkBytes
    ) -> AgentCacheRequest? {
        switch lastRequestResult(atPath: path, maximumBytes: maximumBytes, chunkBytes: chunkBytes) {
        case .request(let request): return request
        case .unreadable, .noRequest: return nil
        }
    }

    /// What a read of a transcript found. `unreadable` and `noRequest` both give no clock; the log tells them apart.
    enum Result: Equatable {
        case request(AgentCacheRequest)
        /// The file can't be opened or read, or a request line there won't decode.
        case unreadable
        /// The file reads, and its last 2 MiB hold no request line.
        case noRequest
    }

    static func lastRequestResult(
        atPath path: String,
        maximumBytes: Int = AgentCacheClockReader.maximumBytes,
        chunkBytes: Int = AgentCacheClockReader.chunkBytes
    ) -> Result {
        guard let handle = FileHandle(forReadingAtPath: path), let end = try? handle.seekToEnd() else { return .unreadable }
        defer { try? handle.close() }
        let floor = end > UInt64(maximumBytes) ? end - UInt64(maximumBytes) : 0
        var offset = end
        // Chunks are scanned one at a time, each with the marker's length less one of what lies after it, and joined only once
        // a marker has been seen: a transcript with no request line costs one pass over its tail, not a copy per chunk.
        var chunks: [Data] = []
        var carry = Data() // the first marker.count - 1 bytes after the chunk being scanned, taken across as many chunks as it takes
        var buffer: Data?
        var limit = 0 // markers are looked for before this index of `buffer`
        while offset > floor {
            let take = min(UInt64(chunkBytes), offset - floor)
            offset -= take
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let chunk = try? handle.read(upToCount: Int(take)), chunk.count == Int(take) else { return .unreadable }
            if var joined = buffer {
                limit += chunk.count
                joined = chunk + joined
                buffer = joined
            } else {
                let window = chunk + carry
                chunks.insert(chunk, at: 0)
                carry = Data(window.prefix(marker.count - 1))
                guard window.range(of: marker, options: .backwards) != nil else { continue }
                buffer = chunks.reduce(into: Data()) { $0.append($1) }
                limit = buffer?.count ?? 0
            }
            guard let joined = buffer else { continue }
            while let hit = joined[joined.startIndex..<limit].range(of: marker, options: .backwards) {
                // A line cut off at the front of the window can't be decoded: read further back, up to the cap.
                guard let start = lineStart(before: hit.lowerBound, in: joined, atFileStart: offset == 0) else { break }
                let lineEnd = joined[hit.upperBound...].firstIndex(of: newline) ?? joined.endIndex
                switch decode(joined[start..<lineEnd]) {
                case .request(let request): return .request(request)
                case .undecodable: return .unreadable
                case .somethingElse: limit = start
                }
            }
        }
        return .noRequest
    }

    private static func lineStart(before index: Data.Index, in buffer: Data, atFileStart: Bool) -> Data.Index? {
        if let newlineIndex = buffer[buffer.startIndex..<index].lastIndex(of: newline) { return buffer.index(after: newlineIndex) }
        return atFileStart ? buffer.startIndex : nil
    }

    private enum Decoded {
        case request(AgentCacheRequest)
        /// An `api-request` line that won't decode.
        case undecodable
        /// A record of another type that holds the marker inside it.
        case somethingElse
    }

    private static func decode(_ line: Data) -> Decoded {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return .undecodable }
        guard object["type"] as? String == "api-request" else { return .somethingElse }
        guard let timestamp = object["timestamp"] as? String,
              let startedAt = date(fromISO8601: timestamp) else { return .undecodable }
        let controls = object["cacheControl"] as? [[String: Any]]
        let ttl = (controls?.last?["value"] as? [String: Any])?["ttl"] as? String
        return .request(AgentCacheRequest(
            startedAt: startedAt, lifetime: ttl == "1h" ? AgentCacheRequest.oneHour : AgentCacheRequest.fiveMinutes))
    }

    /// ISO 8601 with or without fractional seconds (Tom's status line strips them).
    private static func date(fromISO8601 text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: text)
    }
}

/// How far a Claude pane's prompt cache has run down. (cm-128.21)
enum AgentCacheClockState: Int, Comparable, Sendable {
    case warm, orange, red, cold

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One Claude pane's cache clock: derived from its transcript, kept in memory, never saved. `state` is written only by the
/// scheduler and a fresh read, so the row changes when it is written and not on its own. (cm-128.21)
struct AgentCacheClockEntry: Equatable, Sendable {
    let panelId: UUID
    let agentKey: String
    let sessionId: String
    /// The session's transcript, so the scheduler reads it again at every threshold.
    let transcriptPath: String
    /// The phase of the pane's newest Claude session when the read was asked for. A replayed finished turn has no lifecycle
    /// state to say it is idle, so the entry does. (cm-128.21)
    let phase: AgentLifecyclePhase
    let requestStartedAt: Date
    let lifetime: TimeInterval
    var state: AgentCacheClockState

    /// The lifecycle key of Claude, the only agent with a cache clock until `cm-128.7`.
    static let claudeAgentKey = "claude_code"

    /// Tom's thresholds (`02_decisions.md`, 2026-11-29): orange 15 minutes before the cache goes cold, red for the last 5.
    static let orangeLead: TimeInterval = 15 * 60
    static let redLead: TimeInterval = 5 * 60
    /// A 5-minute cache is orange from its start and red for its last minute (the lead's call, not Tom's).
    static let shortRedLead: TimeInterval = 60

    var expiresAt: Date { requestStartedAt.addingTimeInterval(lifetime) }
    private var isShortCache: Bool { lifetime <= AgentCacheRequest.fiveMinutes }
    private var orangeAt: Date { isShortCache ? requestStartedAt : expiresAt.addingTimeInterval(-Self.orangeLead) }
    private var redAt: Date { expiresAt.addingTimeInterval(-(isShortCache ? Self.shortRedLead : Self.redLead)) }

    /// The state the clock is in at `now`.
    func state(at now: Date) -> AgentCacheClockState {
        if now >= expiresAt { return .cold }
        if now >= redAt { return .red }
        if now >= orangeAt { return .orange }
        return .warm
    }

    /// The next moment the state changes after `now`: none once cold.
    func nextMoment(after now: Date) -> Date? {
        [orangeAt, redAt, expiresAt].filter { $0 > now }.min()
    }

    /// How far a fresh read's expiry must move to be written when nothing else changed, so a working agent's tool calls
    /// rewrite the row at most once a minute.
    static let rewriteLead: TimeInterval = 60

    func isWorthWriting(over stored: AgentCacheClockEntry) -> Bool {
        sessionId != stored.sessionId || transcriptPath != stored.transcriptPath || phase != stored.phase
            || lifetime != stored.lifetime || state != stored.state
            || abs(expiresAt.timeIntervalSince(stored.expiresAt)) >= Self.rewriteLead
    }
}
