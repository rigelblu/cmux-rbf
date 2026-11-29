import CmuxAgentJournal
import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.21 (Scenarios 230 and 231): the journal's ordered consumer feeds one Claude pane's cache clock from the pane's newest
/// non-ended Claude session in every phase, and only the session's end takes it away (fix pass M). The reader and the hook store are injected, so
/// the path the consumer takes to them is what is under test.
@MainActor
@Suite("Agent cache clock, journal center", .serialized)
struct AgentCacheClockCenterTests {
    private final class ReadCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        /// The number of this read, from 1.
        func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var all: [String] { lock.lock(); defer { lock.unlock() }; return paths }
        func record(_ path: String) { lock.lock(); paths.append(path); lock.unlock() }
    }

    @MainActor
    private struct Rig {
        let harness: ClearAgentStateHarness
        let center: AgentJournalLifecycleCenter
        let reads: Reads
        let root: URL
        let source: AgentCacheClockSource
        var workspace: Workspace { harness.workspace }
        /// Another center on the same journal file, as a relaunch builds one.
        func makeCenter() -> AgentJournalLifecycleCenter {
            let host = harness.appDelegate
            return AgentJournalLifecycleCenter(databaseURL: root.appendingPathComponent("journal.sqlite"),
                appDelegate: { [weak host] in host }, cacheClock: source)
        }
        var panel: UUID { harness.panel }
        var clock: AgentCacheClockEntry? { workspace.agentCacheClocksByPanelId[panel] }
    }

    /// `start` is how long ago the fixture transcript's last request began; 48 minutes ago is orange.
    private func withRig(
        path: @escaping @Sendable (String) -> String? = { "/fixture/\($0).jsonl" },
        startedAgo: TimeInterval = 48 * 60,
        request: Bool = true,
        read: (@Sendable (String) -> AgentCacheRequest?)? = nil,
        _ body: @MainActor (Rig) async throws -> Void
    ) async throws {
        try await ClearAgentStateHarness.run { harness in
            let reads = Reads()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let host = harness.appDelegate
            let source = AgentCacheClockSource(
                transcriptPath: path,
                readRequest: { path in
                    reads.record(path)
                    let found = read.map { $0(path) } ?? (request ? AgentCacheRequest(startedAt: Date().addingTimeInterval(-startedAgo), lifetime: 3600) : nil)
                    return found.map { .request($0) } ?? .noRequest
                })
            let center = AgentJournalLifecycleCenter(
                databaseURL: root.appendingPathComponent("journal.sqlite"),
                appDelegate: { [weak host] in host }, cacheClock: source)
            try await body(Rig(harness: harness, center: center, reads: reads, root: root, source: source))
        }
    }

    private func send(
        _ rig: Rig, _ kind: AgentJournalEventKind, session: String = "s1", source: String = "claude", at ms: Int64,
        pending: Bool = false, request: String? = nil, panel: UUID? = nil
    ) async {
        rig.center.observe(AgentJournalEventDraft(
            kind: kind, occurredAtMs: ms, source: source, agentKey: source == "claude" ? "claude_code" : source, sessionId: session,
            workspaceId: rig.workspace.id.uuidString, surfaceId: (panel ?? rig.panel).uuidString, pendingWork: pending,
            attention: AgentAttentionContext(requestIdentity: request, notification: request.map {
                AgentJournalNotification(title: "Agent", subtitle: "", body: "Answer", category: "needs-permission", correlationKey: $0)
            })))
        await settle(rig)
    }

    private func settle(_ rig: Rig) async {
        _ = await rig.center.admitNotification(AgentJournalEventDraft(
            kind: .stateChanged, occurredAtMs: 1, source: "claude", agentKey: "claude_code", sessionId: "barrier",
            workspaceId: UUID().uuidString, surfaceId: UUID().uuidString, nativeEvent: "Barrier"))
        await Task.yield()
    }

    /// The write lands on the main actor after the read queue returns, so wait for it.
    private func waitForClock(_ rig: Rig, panel: UUID? = nil, in workspace: Workspace? = nil) async -> AgentCacheClockEntry? {
        let target = workspace ?? rig.workspace, id = panel ?? rig.panel
        let deadline = ContinuousClock.now + .seconds(5)
        while target.agentCacheClocksByPanelId[id] == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return target.agentCacheClocksByPanelId[id]
    }

    /// A read that must not happen has had time to: the queue returns in microseconds.
    private func expectNoClock(_ rig: Rig, _ message: String) async {
        try? await Task.sleep(for: .milliseconds(300))
        #expect(rig.clock == nil, "\(message)")
    }

    private func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: A wait writes the clock

    @Test func aClaudeStopWritesThePanesClockFromItsSessionsTranscript() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, session: "alpha", at: now())
            let clock = try #require(await waitForClock(rig), "a Claude Stop wrote no clock")
            #expect(clock.phase == .idle)
            #expect(clock.sessionId == "alpha")
            #expect(clock.transcriptPath == "/fixture/alpha.jsonl")
            #expect(clock.lifetime == 3600)
            #expect(clock.state == .orange, "48 minutes into the hour")
            #expect(rig.reads.all == ["/fixture/alpha.jsonl"])
        }
    }

    @Test func aNeedsInputEventWritesItToo() async throws {
        try await withRig { rig in
            await send(rig, .approvalRequested, at: now(), request: "ask-1")
            #expect(await waitForClock(rig)?.phase == .needsInput, "a wait on him wrote no clock, or one that says it doesn't wait")
        }
    }

    // MARK: Every live phase keeps it; only the session's end drops it (fix pass M, Scenario 248)

    /// The lifecycle state each step leaves on the pane, as the projection writes it: the control that the step really ran.
    private func claudeState(_ rig: Rig) -> AgentHibernationLifecycleState? {
        rig.workspace.agentLifecycleStatesByPanelId[rig.panel]?["claude_code"]
    }

    /// A working, watching, errored or unknown pane keeps its clock, and every event reads the transcript again. Clear Agent State,
    /// Esc, a new session and a restart of an ended session write `unknown`; a start of the live session keeps its phase.
    @Test(arguments: ["running", "error", "background", "esc", "resume", "restart", "newSession", "clear"])
    func everyLivePhaseKeepsTheClock(_ how: String) async throws {
        try await withRig { rig in
            // Clear Agent State has something to clear only on a wait, an error or work, never on a finished turn alone.
            if how == "clear" { await send(rig, .approvalRequested, at: now(), request: "ask-clear") } else { await send(rig, .turnCompleted, at: now()) }
            _ = try #require(await waitForClock(rig))
            let readsBefore = rig.reads.all.count
            let expected: Set<AgentHibernationLifecycleState>
            switch how {
            case "running":
                await send(rig, .turnStarted, at: now() + 10)
                expected = [.running]
            case "error":
                await send(rig, .errorReported, at: now() + 10)
                expected = [.error]
            case "background":
                await send(rig, .turnCompleted, at: now() + 10, pending: true)
                expected = [.monitoring, .backgroundWorkPending]
            case "esc":
                await send(rig, .turnStarted, at: now() + 10)
                rig.center.resolvePaneInput(workspaceId: rig.workspace.id, surfaceId: rig.panel, isEscape: true)
                await settle(rig)
                expected = [.unknown]
            case "resume":
                await send(rig, .sessionStarted, at: now() + 10)
                expected = [.idle]
            case "restart":
                await send(rig, .sessionEnded, at: now() + 10)
                await send(rig, .sessionStarted, at: now() + 20)
                expected = [.unknown]
            case "newSession":
                await send(rig, .sessionStarted, session: "s2", at: now() + 10)
                expected = [.unknown]
            default:
                #expect(rig.workspace.clearAgentState(journal: rig.center))
                await settle(rig)
                expected = [.unknown]
            }
            #expect(claudeState(rig).map(expected.contains) == true, "control: \(how) left \(String(describing: claudeState(rig)))")
            if how != "restart" { #expect(rig.clock != nil, "\(how) took the clock off a live session") }
            // The event's own read lands, and the entry stores the phase it was asked in.
            @MainActor func storedState() -> AgentHibernationLifecycleState? {
                rig.clock.map { AgentJournalLifecycleCenter.lifecycle(for: $0.phase) }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while !(storedState().map(expected.contains) ?? false), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(storedState().map(expected.contains) == true, "\(how): the entry stores \(String(describing: rig.clock?.phase))")
            let readDeadline = ContinuousClock.now + .seconds(5)
            while rig.reads.all.count <= readsBefore, ContinuousClock.now < readDeadline { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(rig.reads.all.count > readsBefore, "\(how) read nothing")
            #expect(rig.clock?.sessionId == (how == "newSession" ? "s2" : "s1"), "\(how)'s read left no clock")
            let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true,
                paneStates: rig.workspace.agentPaneStates(panelIds: [rig.panel]))
            #expect(SidebarAgentCacheMark.rowState(of: lists.cacheCandidates) == .orange, "\(how): the row shows no mark")
        }
    }

    /// A read that writes nothing re-arms nothing, so a working pane's tool calls never push the scheduler's wake on.
    @Test func aCoalescedReadReArmsNothingAndAWrittenOneDoes() async throws {
        try await withRig { rig in
            let rearms = ReadCounter()
            @MainActor func apply() {
                AgentCacheClockFeed.apply(.watch(sessionId: "s1", path: "/fixture/s1.jsonl", phase: .idle),
                    surfaceId: rig.panel.uuidString, workspaceHint: rig.workspace.id.uuidString, appDelegate: rig.harness.appDelegate,
                    source: rig.source, via: "test", rearm: { _ = rearms.next() })
            }
            apply()
            _ = try #require(await waitForClock(rig))
            let deadline = ContinuousClock.now + .seconds(5)
            while rearms.count < 1, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(rearms.count == 1, "control: the first read wrote and re-armed")
            apply() // the same request a few milliseconds later: coalesced
            while rig.reads.all.count < 2, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(300))
            #expect(rig.reads.all.count == 2, "control: the second read ran")
            #expect(rearms.count == 1, "a read that wrote nothing re-armed the scheduler")
        }
    }

    /// A read that finds no request removes a pane's clock and re-arms; on a pane with no clock it changes nothing and re-arms
    /// nothing.
    @Test(arguments: [true, false])
    func aReadThatFindsNoRequestReArmsOnlyWhenItRemovedAClock(_ heldAClock: Bool) async throws {
        let reads = ReadCounter()
        try await withRig(read: { _ in
            heldAClock && reads.next() == 1 ? AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600) : nil
        }) { rig in
            let rearms = ReadCounter()
            @MainActor func apply() {
                AgentCacheClockFeed.apply(.watch(sessionId: "s1", path: "/fixture/s1.jsonl", phase: .idle),
                    surfaceId: rig.panel.uuidString, workspaceHint: rig.workspace.id.uuidString, appDelegate: rig.harness.appDelegate,
                    source: rig.source, via: "test", rearm: { _ = rearms.next() })
            }
            let deadline = ContinuousClock.now + .seconds(5)
            if heldAClock {
                apply()
                _ = try #require(await waitForClock(rig), "control: the first read wrote a clock")
                while rearms.count < 1, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            }
            let rearmsBefore = rearms.count
            apply()
            while rig.reads.all.count < (heldAClock ? 2 : 1), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(300))
            #expect(rig.clock == nil)
            #expect(rearms.count == rearmsBefore + (heldAClock ? 1 : 0),
                    heldAClock ? "removing the clock did not re-arm the scheduler" : "a read that removed nothing re-armed the scheduler")
        }
    }

    @Test func aNoRequestReadIsRemovedOnlyWhereAClockWas() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let first = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: first, sessionId: "s", transcriptPath: "/t", phase: .idle,
            request: nil, now: Date()) == .coalesced, "a pane with no clock had one removed")
        let seed = workspace.beginAgentCacheClockRead(panelId: panel)
        workspace.finishAgentCacheClockRead(panelId: panel, number: seed, sessionId: "s", transcriptPath: "/t", phase: .idle,
            request: AgentCacheRequest(startedAt: Date(), lifetime: 3600), now: Date())
        let second = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: second, sessionId: "s", transcriptPath: "/t", phase: .idle,
            request: nil, now: Date()) == .removed)
        #expect(workspace.agentCacheClocksByPanelId[panel] == nil)
    }

    @Test func onlyTheSessionsEndDropsTheClock() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, at: now())
            _ = try #require(await waitForClock(rig))
            await send(rig, .sessionEnded, at: now() + 10)
            #expect(rig.clock == nil, "the session ended and its clock stayed")
            await expectNoClock(rig, "a read after the session ended wrote a clock")
        }
    }

    /// A Claude Stop writes the "Idle" status pill, and any agent pill makes Clear Agent State run: the idle session stays idle (a
    /// clear never writes `idle` or draws a mark for it), and the clock and the row's mark stay, read or not (fix pass M).
    @Test func clearAgentStateOnAFinishedTurnWithItsIdlePillKeepsTheClockAndItsMark() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, at: now())
            let clock = try #require(await waitForClock(rig))
            rig.workspace.setStatusEntry(ClaudeBackgroundWorkDrain.idleStatusEntry(), key: "claude_code", panelId: rig.panel)
            #expect(rig.workspace.hasClearableAgentState, "control: the idle pill makes the clear run")
            #expect(rig.workspace.clearAgentState(journal: rig.center))
            await settle(rig)
            try? await Task.sleep(for: .milliseconds(300))
            #expect(rig.clock?.sessionId == clock.sessionId, "the clear took the clock of a pane whose session stays idle")
            #expect(rig.clock?.requestStartedAt == clock.requestStartedAt)
            let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true,
                paneStates: rig.workspace.agentPaneStates(panelIds: [rig.panel]))
            #expect(lists.cacheCandidates.map(\.panelId) == [rig.panel], "the clock is no candidate after the clear")
            #expect(SidebarAgentCacheMark.rowState(of: lists.cacheCandidates) == .orange, "the clear (which read the turn) took the mark")
        }
    }

    /// The scheduler moves every clock the row shows, in each of the seven lifecycle states; ⌘⇧U's set, and `cacheWarns`, keep only
    /// needs-input and idle (cm-128.22).
    @Test(arguments: AgentHibernationLifecycleState.allCases)
    func theSchedulersSetIsEveryLivePhaseAndCmdShiftUsIsTheWaitingOnes(_ state: AgentHibernationLifecycleState) throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: "s", transcriptPath: "/t",
            phase: .running, request: AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600), now: Date())
        #expect(workspace.agentCacheClocksByPanelId[panel]?.state == .orange, "control: an orange clock")
        workspace.setAgentLifecycle(key: "claude_code", panelId: panel, lifecycle: state)
        let waits = state == .needsInput || state == .idle
        #expect(workspace.liveAgentCacheClocks().map(\.panelId) == [panel], "the scheduler would not move a \(state) pane's clock")
        #expect(workspace.waitingAgentCacheClocks().map(\.panelId) == (waits ? [panel] : []), "⌘⇧U's set is wrong for \(state)")
        #expect(workspace.cacheWarns(panelId: panel) == waits, "⌘⇧U's order is wrong for \(state)")
    }

    /// When the PID sweep finds a Claude process gone it clears Claude's lifecycle key on the pane (`Workspace.clearAgentPID` →
    /// `clearAgentLifecycle(key:panelId:)`), which drops the clock: a dead agent's mark goes with its PID.
    @Test func aClaudePIDClearedOnThePaneDropsItsClockAsFound() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        workspace.setAgentLifecycle(key: "claude_code", panelId: panel, lifecycle: .idle)
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600), now: Date()) == .written)
        _ = workspace.clearAgentPID(key: "claude_code", panelId: panel, clearStatus: true, refreshPorts: false)
        #expect(workspace.agentCacheClocksByPanelId[panel] == nil, "as found: a cleared Claude PID drops the clock")
    }

    /// Clear Agent State has nothing to clear on a pane that holds only a clock: the hourglass is the cache, not agent state.
    @Test func aPaneHoldingOnlyAClockHasNothingToClear() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600), now: Date()) == .written)
        #expect(workspace.agentCacheClocksByPanelId[panel] != nil, "control: the pane holds a clock")
        #expect(!workspace.hasClearableAgentState, "a pane holding only an hourglass enabled Clear Agent State")
    }

    // MARK: Only the pane's newest Claude session counts

    @Test func aCodexStopOnTheSamePaneWritesNoneAndLeavesClaudesAsItWas() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, at: now())
            let before = try #require(await waitForClock(rig))
            await send(rig, .turnCompleted, session: "codex-1", source: "codex", at: now() + 20)
            #expect(rig.clock == before, "a Codex event moved Claude's clock")
            await send(rig, .turnStarted, session: "codex-1", source: "codex", at: now() + 30)
            #expect(rig.clock == before, "a Codex event on the pane dropped Claude's clock")
        }
    }

    @Test func aCodexStopAloneWritesNone() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, session: "codex-1", source: "codex", at: now())
            await expectNoClock(rig, "a Codex Stop wrote a Claude clock")
            #expect(rig.reads.all.isEmpty)
        }
    }

    /// The newest session works: its own transcript is read (fix pass M), never the older session's that stopped.
    @Test func whileTheNewestSessionRunsItsOwnTranscriptIsReadNotAnOlderOnes() async throws {
        try await withRig { rig in
            let base = now()
            await send(rig, .turnStarted, session: "newer", at: base + 200)
            await send(rig, .turnCompleted, session: "older", at: base + 100)
            let clock = try #require(await waitForClock(rig), "the working session's clock was never read")
            #expect(clock.sessionId == "newer", "an older session's Stop wrote its clock while the newest works")
            #expect(!rig.reads.all.contains("/fixture/older.jsonl"))
        }
    }

    @Test func theNewestSessionsTranscriptIsTheOneRead() async throws {
        try await withRig { rig in
            let base = now()
            await send(rig, .turnCompleted, session: "older", at: base)
            _ = await waitForClock(rig)
            await send(rig, .turnCompleted, session: "newer", at: base + 100)
            let deadline = ContinuousClock.now + .seconds(5)
            while rig.clock?.sessionId != "newer", ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(rig.clock?.sessionId == "newer")
            #expect(rig.clock?.transcriptPath == "/fixture/newer.jsonl")
        }
    }

    // MARK: Only a session start changes a session's transcript path

    @Test func aSessionStartForAnIdleSessionReadsItsNewPathAndALaterStopDoesNot() async throws {
        let generation = ReadCounter()
        _ = generation.next() // 1
        try await withRig(path: { _ in "/fixture/g\(generation.count).jsonl" }) { rig in
            await send(rig, .turnCompleted, session: "same", at: now())
            _ = try #require(await waitForClock(rig))
            #expect(rig.clock?.transcriptPath == "/fixture/g1.jsonl")
            _ = generation.next() // the hook store now holds another path for this session
            await send(rig, .turnCompleted, session: "same", at: now() + 10)
            try? await Task.sleep(for: .milliseconds(300))
            #expect(rig.clock?.transcriptPath == "/fixture/g1.jsonl", "a later stop refreshed the path: only a session start does")
            await send(rig, .sessionStarted, session: "same", at: now() + 20) // the live session keeps its idle phase: the refresh must still happen
            await send(rig, .turnCompleted, session: "same", at: now() + 30)
            let deadline = ContinuousClock.now + .seconds(5)
            while rig.clock?.transcriptPath != "/fixture/g2.jsonl", ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(rig.clock?.transcriptPath == "/fixture/g2.jsonl", "a session start did not refresh the cached path")
        }
    }

    // MARK: Fails quiet

    @Test func noTranscriptPathInTheHookStoreWritesNone() async throws {
        try await withRig(path: { _ in nil }) { rig in
            await send(rig, .turnCompleted, at: now())
            await expectNoClock(rig, "no hook-store entry still wrote a clock")
            #expect(rig.reads.all.isEmpty)
        }
    }

    @Test func aTranscriptWithNoRequestWritesNoneAndRemovesAnEarlierClock() async throws {
        let reads = ReadCounter()
        try await withRig(read: { _ in
            // The first turn's transcript holds a request; the next turn's holds none.
            reads.next() == 1 ? AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600) : nil
        }) { rig in
            await send(rig, .turnCompleted, at: now())
            _ = try #require(await waitForClock(rig), "the seeding turn wrote no clock")
            await send(rig, .turnCompleted, at: now() + 20) // a second event on the idle pane: its transcript now holds no request
            let deadline = ContinuousClock.now + .seconds(5)
            while reads.count < 2, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            await expectNoClock(rig, "a transcript with no request line left the earlier clock")
        }
    }

    @Test func aTranscriptWithNoRequestWritesNoneFromTheStart() async throws {
        try await withRig(request: false) { rig in
            await send(rig, .turnCompleted, at: now())
            await expectNoClock(rig, "a transcript with no request line wrote a clock")
        }
    }

    // MARK: Scenario 231 through the feed: a read in flight when the session ends writes nothing

    @Test func aReadStillRunningWhenTheSessionEndsWritesNothing() async throws {
        let gate = DispatchSemaphore(value: 0)
        let reads = ReadCounter()
        try await withRig(read: { _ in
            if reads.next() == 1 { gate.wait() }
            return AgentCacheRequest(startedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600)
        }) { rig in
            await send(rig, .turnCompleted, at: now())
            let started = ContinuousClock.now + .seconds(5)
            while reads.count < 1, ContinuousClock.now < started { try? await Task.sleep(for: .milliseconds(10)) }
            await send(rig, .sessionEnded, at: now() + 10) // the session ends: the clock goes, and the read in flight is stale
            gate.signal()
            await expectNoClock(rig, "a stale read brought back a clock the session's end had removed")
        }
    }

    // MARK: A moved pane keeps its clock

    @Test func aMovedPanesClockMovesWithItIntoAnotherWorkspace() async throws {
        try await withRig { rig in
            let pane = try #require(rig.workspace.bonsplitController.focusedPaneId)
            let moved = try #require(rig.workspace.newTerminalSurface(inPane: pane, focus: false))
            await send(rig, .approvalRequested, at: now(), request: "ask-move", panel: moved.id)
            let clock = try #require(await waitForClock(rig, panel: moved.id), "the pane to move holds no clock")
            let manager = TabManager(autoWelcomeIfNeeded: false)
            let destination = manager.addWorkspace(select: true)
            let destinationPane = try #require(destination.bonsplitController.focusedPaneId)
            let detached = try #require(rig.workspace.detachSurface(panelId: moved.id))
            _ = try #require(destination.attachDetachedSurface(detached, inPane: destinationPane, focus: false))
            #expect(destination.agentCacheClocksByPanelId[moved.id] == clock, "the clock stayed behind")
            #expect(rig.workspace.agentCacheClocksByPanelId[moved.id] == nil)
            let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true,
                paneStates: destination.agentPaneStates(panelIds: [moved.id]))
            #expect(lists.cacheCandidates.map(\.panelId) == [moved.id], "the row at the destination has no candidate")
            withExtendedLifetime(manager) {}
        }
    }

    // MARK: A Dock round trip never brings back a stale clock

    /// Docks a pane holding a clock (idle, orange), runs `whileDocked`, undocks it into another workspace, and returns the clock
    /// the destination holds.
    private func clockAfterADockRoundTrip(whileDocked: (DockSplitStore, UUID) -> Void) throws -> (before: AgentCacheClockEntry, after: AgentCacheClockEntry?) {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let source = harness.workspace
        let pane = try #require(source.bonsplitController.focusedPaneId)
        let moved = try #require(source.newTerminalSurface(inPane: pane, focus: false)).id
        let clock = AgentCacheClockEntry(panelId: moved, agentKey: "claude_code", sessionId: "dock", transcriptPath: "/t",
            phase: .idle, requestStartedAt: Date().addingTimeInterval(-48 * 60), lifetime: 3600, state: .orange)
        source.setAgentLifecycle(key: "claude_code", panelId: moved, lifecycle: .idle)
        source.agentCacheClocksByPanelId[moved] = clock
        let dock = DockSplitStore(workspaceId: source.id, baseDirectoryProvider: { nil })
        dock.hasLoadedConfiguration = true
        defer { dock.closeAllPanels() }
        let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
        let docked = try #require(source.detachSurface(panelId: moved))
        _ = try #require(dock.attachDetachedSurface(docked, inPane: dockPane, focus: false))
        #expect(dock.agentRuntimeByPanelId[moved]?.agentCacheClock == clock, "control: the Dock holds the carried clock")
        whileDocked(dock, moved)
        let back = try #require(dock.detachSurface(panelId: moved))
        let destination = harness.manager.addWorkspace(select: true)
        let destinationPane = try #require(destination.bonsplitController.focusedPaneId)
        _ = try #require(destination.attachDetachedSurface(back, inPane: destinationPane, focus: false))
        return (clock, destination.agentCacheClocksByPanelId[moved])
    }

    @Test func aQuietDockRoundTripKeepsTheSameClock() throws {
        let result = try clockAfterADockRoundTrip { _, _ in }
        #expect(result.after == result.before, "a round trip with no Claude event brought back another clock, or none")
    }

    @Test func aClaudeLifecycleChangeWhileDockedMeansNoClockComesBack() throws {
        let set = try clockAfterADockRoundTrip { dock, panel in dock.setAgentLifecycle(key: "claude_code", panelId: panel, lifecycle: .running) }
        #expect(set.after == nil, "a new turn while docked: the pre-dock clock came back on a renewed cache")
        let cleared = try clockAfterADockRoundTrip { dock, panel in _ = dock.clearAgentLifecycle(key: "claude_code", panelId: panel) }
        #expect(cleared.after == nil, "the session ended while docked: a ghost clock came back")
    }

    // MARK: A relaunch brings a finished unread turn's clock back

    @Test func aRelaunchRestoresTheClockOfAFinishedUnreadPane() async throws {
        try await withRig { rig in
            await send(rig, .turnCompleted, at: now())
            _ = try #require(await waitForClock(rig), "the finished turn wrote no clock")
            // The relaunch: the clock is memory only, and the replay restores no idle lifecycle state.
            rig.workspace.clearAgentLifecycle(key: "claude_code", panelId: rig.panel)
            #expect(rig.clock == nil)
            let relaunched = rig.makeCenter()
            relaunched.noteStartupReplayReady()
            let clock = try #require(await waitForClock(rig), "the replay wrote no clock for a finished-unread pane")
            #expect(clock.phase == .idle, "a finished turn's clock says it waits")
            let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true,
                paneStates: rig.workspace.agentPaneStates(panelIds: [rig.panel]))
            #expect(lists.cacheCandidates.map(\.panelId) == [rig.panel], "the restored clock is no row candidate")
            #expect(rig.workspace.liveAgentCacheClocks().map(\.panelId) == [rig.panel], "the scheduler would not move it")
        }
    }

    // MARK: A relaunch reads only the phases it restores, and a finished turn (fix pass M, Scenario 248)

    /// The replay restores needs-input and error, and a finished turn has its clock as before; a session that was working,
    /// watching or unknown when cmux quit gets no clock until its next event.
    @Test(arguments: ["needsInput", "error", "idle", "running", "background", "unknown"])
    func aRelaunchReadsOnlyWaitingErroredAndFinishedSessions(_ phase: String) async throws {
        let lookups = ReadCounter()
        try await withRig(path: { _ = lookups.next(); return "/fixture/\($0).jsonl" }) { rig in
            switch phase {
            case "needsInput": await send(rig, .approvalRequested, at: now(), request: "ask-relaunch")
            case "error": await send(rig, .errorReported, at: now())
            case "idle": await send(rig, .turnCompleted, at: now())
            case "running": await send(rig, .turnStarted, at: now())
            case "background": await send(rig, .turnCompleted, at: now(), pending: true)
            default: // Esc on a working agent: unknown
                await send(rig, .turnStarted, at: now())
                rig.center.resolvePaneInput(workspaceId: rig.workspace.id, surfaceId: rig.panel, isEscape: true)
                await settle(rig)
                #expect(claudeState(rig) == .unknown, "control: Esc left \(String(describing: claudeState(rig)))")
            }
            _ = try #require(await waitForClock(rig), "control: the \(phase) session wrote no clock before the relaunch")
            // The relaunch: the clock is memory only, and the replay restores only needs-input and error lifecycle states.
            rig.workspace.clearAgentLifecycle(key: "claude_code", panelId: rig.panel)
            #expect(rig.clock == nil)
            let lookupsBefore = lookups.count
            let relaunched = rig.makeCenter()
            relaunched.noteStartupReplayReady()
            if ["needsInput", "error", "idle"].contains(phase) {
                let clock = try #require(await waitForClock(rig), "the replay wrote no clock for a \(phase) session")
                #expect(clock.sessionId == "s1")
                let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true,
                    paneStates: rig.workspace.agentPaneStates(panelIds: [rig.panel]))
                #expect(lists.cacheCandidates.map(\.panelId) == [rig.panel], "the replayed \(phase) clock is no row candidate")
                #expect(rig.workspace.liveAgentCacheClocks().map(\.panelId) == [rig.panel], "the scheduler would not move it")
            } else {
                await expectNoClock(rig, "the replay read a \(phase) session")
                #expect(lookups.count == lookupsBefore, "the replay looked up the transcript of a \(phase) session")
            }
        }
    }

    // MARK: A read writes only what changed (fix pass M, Scenario 248)

    /// Seeds a clock from a request `startedAgo` seconds before `now`, then finishes a second read of a request `movedBy` later.
    private func secondRead(
        movedBy seconds: TimeInterval, startedAgo: TimeInterval = 48 * 60, secondPhase: AgentLifecyclePhase = .idle,
        secondSession: String = "s", secondLifetime: TimeInterval = 3600
    ) throws -> (first: AgentCacheClockEntry, after: AgentCacheClockEntry?, outcome: AgentCacheClockReadOutcome) {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let started = now.addingTimeInterval(-startedAgo)
        let seed = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: seed, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: AgentCacheRequest(startedAt: started, lifetime: 3600), now: now) == .written)
        let first = try #require(workspace.agentCacheClocksByPanelId[panel])
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        let outcome = workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: secondSession, transcriptPath: "/t",
            phase: secondPhase, request: AgentCacheRequest(startedAt: started.addingTimeInterval(seconds), lifetime: secondLifetime), now: now)
        return (first, workspace.agentCacheClocksByPanelId[panel], outcome)
    }

    @Test func aReadThatMovesTheExpiryLessThanAMinuteWritesNothing() throws {
        let result = try secondRead(movedBy: 59)
        #expect(result.outcome == .coalesced, "a read 59 s later is not coalesced")
        #expect(result.after == result.first, "a read 59 s later rewrote the row")
    }

    @Test func aReadThatMovesTheExpiryAMinuteWrites() throws {
        let result = try secondRead(movedBy: 60)
        #expect(result.outcome == .written)
        #expect(result.after?.requestStartedAt == result.first.requestStartedAt.addingTimeInterval(60))
    }

    @Test func aReadThatChangesTheStateWritesWhateverTheExpiry() throws {
        // 45 min 10 s after the first request it is orange; a request 30 s later is still warm at that moment.
        let result = try secondRead(movedBy: 30, startedAgo: 45 * 60 + 10)
        #expect(result.first.state == .orange, "control: the first read is orange")
        #expect(result.after?.state == .warm, "the state moved with an expiry 30 s later and nothing was written")
    }

    @Test func aReadOfAnotherSessionWritesWhateverTheExpiry() throws {
        let result = try secondRead(movedBy: 0, secondSession: "s2")
        #expect(result.after?.sessionId == "s2", "another session's read was not written")
    }

    /// A 1-hour cache 59 min 30 s in and a 5-minute one started 55 min in both expire at 60 min and both read red: only the
    /// lifetime differs, which the tooltip's "(5-minute cache)" reads.
    @Test func aReadThatChangesOnlyTheLifetimeWrites() throws {
        let result = try secondRead(movedBy: 55 * 60, startedAgo: 59 * 60 + 30, secondLifetime: 300)
        #expect(result.first.state == .red, "control: the hour cache is red")
        #expect(result.after?.lifetime == 300, "a lifetime change alone was not written")
        #expect(result.after?.expiresAt == result.first.expiresAt, "control: the same expiry")
        #expect(result.after?.state == .red, "control: the same state")
    }

    @Test func aReadThatChangesWhatThePaneIsDoingWritesWhateverTheExpiry() throws {
        let result = try secondRead(movedBy: 0, secondPhase: .running)
        #expect(result.after != result.first, "a changed phase was not written")
    }

    // MARK: Scenario 231: a stale read never overwrites a newer one

    @Test func aSlowerOlderReadWritesNothingOverANewerOne() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let first = workspace.beginAgentCacheClockRead(panelId: panel)
        let second = workspace.beginAgentCacheClockRead(panelId: panel)
        let now = Date()
        let newer = AgentCacheRequest(startedAt: now.addingTimeInterval(-60), lifetime: 3600)
        let older = AgentCacheRequest(startedAt: now.addingTimeInterval(-3_000), lifetime: 3600)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: second, sessionId: "s", transcriptPath: "/t", phase: .idle, request: newer, now: now) == .written)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: first, sessionId: "s", transcriptPath: "/t", phase: .idle, request: older, now: now) == .stale,
                "the stale read says it was current")
        #expect(workspace.agentCacheClocksByPanelId[panel]?.requestStartedAt == newer.startedAt, "the older read overwrote the newer one")
    }

    @Test func clearingEveryLifecycleStateAlsoRemovesAClockThatHoldsNoState() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let request = AgentCacheRequest(startedAt: Date(), lifetime: 3600)
        let seed = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: seed, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: request, now: Date()) == .written)
        #expect(workspace.agentLifecycleStatesByPanelId.isEmpty, "control: the pane holds a clock and no lifecycle state")
        let inFlight = workspace.beginAgentCacheClockRead(panelId: panel)
        workspace.clearAllAgentLifecycleStates()
        #expect(workspace.agentCacheClocksByPanelId[panel] == nil, "the clock outlived the clear")
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: inFlight, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: request, now: Date()) == .stale, "a read in flight when everything was cleared stayed current")
    }

    @Test func clearingEverythingMakesAReadInFlightStaleEvenWhenNoMapHoldsAnEntryYet() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let inFlight = workspace.beginAgentCacheClockRead(panelId: panel) // the first read of a pane that holds nothing yet
        #expect(workspace.agentLifecycleStatesByPanelId.isEmpty && workspace.agentCacheClocksByPanelId.isEmpty)
        workspace.clearAllAgentLifecycleStates()
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: inFlight, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: AgentCacheRequest(startedAt: Date(), lifetime: 3600), now: Date()) == .stale,
            "a read asked before the clear wrote a clock after it")
    }

    @Test func clearingTheClaudeKeyRemovesAClockThatHoldsNoLifecycleKey() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: "s", transcriptPath: "/t",
            phase: .idle, request: AgentCacheRequest(startedAt: Date(), lifetime: 3600), now: Date()) == .written)
        #expect(workspace.agentLifecycleStatesByPanelId[panel]?["claude_code"] == nil, "control: a replayed pane holds no Claude key")
        workspace.clearAgentLifecycle(key: "claude_code", panelId: panel)
        #expect(workspace.agentCacheClocksByPanelId[panel] == nil, "clearing the Claude key left a clock that holds no key")
    }

    @Test func theSchedulersWriteSaysWhetherItLanded() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let entry = AgentCacheClockEntry(panelId: panel, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t",
            phase: .idle, requestStartedAt: Date(), lifetime: 3600, state: .warm)
        var moved = entry
        moved.state = .orange
        #expect(!workspace.updateAgentCacheClock(moved, replacing: entry), "nothing is held, so nothing to replace")
        workspace.agentCacheClocksByPanelId[panel] = entry
        #expect(workspace.updateAgentCacheClock(moved, replacing: entry))
        #expect(!workspace.updateAgentCacheClock(entry, replacing: entry), "the clock moved on since the scheduler read it")
    }

    @Test func aReadForAPaneWhoseClockWasRemovedMeanwhileWritesNothing() throws {
        let harness = try ClearAgentStateHarnessLess.workspaceWithPanel()
        let workspace = harness.workspace, panel = harness.panel
        withExtendedLifetime(harness.manager) {}
        let number = workspace.beginAgentCacheClockRead(panelId: panel)
        workspace.removeAgentCacheClock(panelId: panel)
        let request = AgentCacheRequest(startedAt: Date(), lifetime: 3600)
        #expect(workspace.finishAgentCacheClockRead(panelId: panel, number: number, sessionId: "s", transcriptPath: "/t", phase: .idle, request: request, now: Date()) == .stale)
        #expect(workspace.agentCacheClocksByPanelId[panel] == nil, "a read in flight brought back a removed clock")
    }
}

/// A bare workspace for the tests that need no journal.
@MainActor
enum ClearAgentStateHarnessLess {
    static func workspaceWithPanel() throws -> (workspace: Workspace, panel: UUID, manager: TabManager) {
        let manager = TabManager(autoWelcomeIfNeeded: false)
        let workspace = manager.addWorkspace(select: true)
        return (workspace, try #require(workspace.focusedPanelId), manager)
    }
}
