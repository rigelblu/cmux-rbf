import AppKit
import Foundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// cmux-rbf #cm-153.1: the All posts row's bridge. A click on it sends `{action: "openHistory", page}`, and cmux opens a saved page in the
// browser only when every gate holds. One named test per gate, over a real folder in the temp directory and an opener that launches nothing.

@MainActor
private final class RecordingOpener {
    var opens: [URL] = []
    var succeeds = true
    func open(_ url: URL) -> Bool {
        opens.append(url)
        return succeeds
    }
}

@MainActor
private final class QuietOwner: AgentPaneRecordHost {
    func ownerState() -> AgentPaneRecordOwner { .ready }
    func paste(_ text: String) -> Bool { true }
    func focusOwner() {}
}

/// A history folder: the marker, `index.html`, and `open/<id>.html`, in a folder that is removed with it.
private struct HistoryFolder {
    let root: URL
    let folder: URL
    let forwarding: URL
    let index: URL

    init(marker: Bool = true, index hasIndex: Bool = true, forwarding hasForwarding: Bool = true) throws {
        let fm = FileManager.default
        // /var is a link to /private/var: resolve the temp folder so a test compares what the code compares
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        root = temp.appendingPathComponent("cm-153-\(UUID().uuidString)")
        folder = root.appendingPathComponent("agents-outie")
        let open = folder.appendingPathComponent("open")
        try fm.createDirectory(at: open, withIntermediateDirectories: true)
        index = folder.appendingPathComponent("index.html")
        forwarding = open.appendingPathComponent("0123456789ab.html")
        if marker { try Data().write(to: folder.appendingPathComponent(".outie-history")) }
        if hasIndex { try "<html>contents</html>".write(to: index, atomically: true, encoding: .utf8) }
        if hasForwarding { try "<html>forward</html>".write(to: forwarding, atomically: true, encoding: .utf8) }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@MainActor
@Suite("AgentPaneHistoryCore", .serialized)
struct AgentPaneHistoryCoreTests {

    private func message(
        page: Any? = nil,
        action: String = "openHistory",
        mainFrame: Bool = true,
        file: Bool = true
    ) -> AgentPaneRecordMessage {
        var body: [String: Any] = ["action": action]
        if let page { body["page"] = page }
        return AgentPaneRecordMessage(body: body, isMainFrame: mainFrame, isFileURL: file)
    }

    private func core(
        _ opener: RecordingOpener,
        clock: AgentPaneAnswerClock? = nil,
        look: AgentPaneHistoryCore.Look? = nil
    ) -> AgentPaneHistoryCore {
        AgentPaneHistoryCore(clock: clock, look: look, opener: { opener.open($0) })
    }

    /// One message at time `now`, with a click `age` seconds before it (`nil`: no click). Each test that makes more than one asks at least a second apart.
    private func reply(
        _ core: AgentPaneHistoryCore,
        page: String?,
        at now: TimeInterval = 1_000,
        age: TimeInterval? = 0.5,
        mainFrame: Bool = true,
        file: Bool = true
    ) async -> AgentPaneHistoryReply {
        await core.reply(to: message(page: page, mainFrame: mainFrame, file: file), lastInputAt: age.map { now - $0 }, now: now)
    }

    @Test("opensAMarkedForwardingPageAndAnswersOpened: the saved page of a part opens in the browser")
    func opensAMarkedForwardingPageAndAnswersOpened() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString) == .opened)
        #expect(opener.opens == [h.forwarding])
    }

    @Test("aMissingForwardingPageOpensTheIndexAndAnswersNotSaved: the part isn't saved yet, so the contents page opens")
    func aMissingForwardingPageOpensTheIndexAndAnswersNotSaved() async throws {
        let h = try HistoryFolder(forwarding: false)
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString) == .notSaved)
        #expect(opener.opens == [h.index])
    }

    @Test("neitherPageOpensNothingAndAnswersNotSaved: no forwarding page and no index, nothing opens")
    func neitherPageOpensNothingAndAnswersNotSaved() async throws {
        let h = try HistoryFolder(index: false, forwarding: false)
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString) == .notSaved)
        #expect(opener.opens.isEmpty)
    }

    @Test("theIndexItselfOpensWhenNamed: a page named index.html opens and answers opened")
    func theIndexItselfOpensWhenNamed() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.index.absoluteString) == .opened)
        #expect(opener.opens == [h.index])
    }

    @Test("noBrowserAnswersNotSaved: when nothing can open the page the page is told so")
    func noBrowserAnswersNotSaved() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        opener.succeeds = false
        #expect(await reply(core(opener), page: h.forwarding.absoluteString) == .notSaved)
    }

    @Test("refusesWithNoClickInTheLastSecond: no click, a click a second old, and a click that is later than the message")
    func refusesWithNoClickInTheLastSecond() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let c = core(opener)
        let page = h.forwarding.absoluteString
        #expect(await reply(c, page: page, age: nil) == .refused)
        #expect(await reply(c, page: page, age: 1) == .refused)
        #expect(await reply(c, page: page, age: -0.001) == .refused)
        #expect(opener.opens.isEmpty)
        #expect(await reply(c, page: page, age: 0.99) == .opened)
    }

    @Test("refusesASecondMessageOnOneClick: an answer in the last second refuses the next, and the next second answers")
    func refusesASecondMessageOnOneClick() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let c = core(opener)
        let page = h.forwarding.absoluteString
        #expect(await reply(c, page: page, at: 1_000, age: 0.2) == .opened)
        #expect(await reply(c, page: page, at: 1_000.5, age: 0.3) == .refused)
        #expect(await reply(c, page: page, at: 1_001.1, age: 0.2) == .opened)
        #expect(opener.opens.count == 2)
    }

    @Test("sharesItsSecondWithFillRecord: a fill and an open in one second can't both answer, either way round")
    func sharesItsSecondWithFillRecord() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let clock = AgentPaneAnswerClock()
        let history = core(opener, clock: clock)
        let record = AgentPaneRecordCore(clock: clock)
        let owner = QuietOwner()
        let fill = AgentPaneRecordMessage(body: ["action": "fillRecord", "part": "p"], isMainFrame: true, isFileURL: true)
        let page = h.forwarding.absoluteString
        #expect(await reply(history, page: page, at: 1_000, age: 0.1) == .opened)
        #expect(record.reply(to: fill, lastInputAt: 1_000.3, now: 1_000.5, host: owner) == .refused)
        #expect(record.reply(to: fill, lastInputAt: 1_001.1, now: 1_001.2, host: owner) == .filled)
        #expect(await reply(history, page: page, at: 1_001.5, age: 0.2) == .refused)
    }

    @Test("refusesFromASubframe: a frame inside the page can't open anything")
    func refusesFromASubframe() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString, mainFrame: false) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("refusesANonFilePage: a page that came from the web can't open anything")
    func refusesANonFilePage() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString, file: false) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("refusesAPageThatIsNotAFileAddress: https, a relative path, a missing or non-string page, a body that isn't a dictionary")
    func refusesAPageThatIsNotAFileAddress() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: "https://example.com/index.html") == .refused)
        #expect(await reply(c, page: "open/0123456789ab.html") == .refused)
        #expect(await reply(c, page: nil) == .refused)
        #expect(await c.reply(to: message(page: 7), lastInputAt: 999.5, now: 1_000) == .refused)
        #expect(await c.reply(to: AgentPaneRecordMessage(body: "openHistory", isMainFrame: true, isFileURL: true), lastInputAt: 999.5, now: 1_000) == .refused)
        #expect(await c.reply(to: message(page: h.forwarding.absoluteString, action: "fillRecord"), lastInputAt: 999.5, now: 1_000) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("refusesAPageThatIsNeitherIndexNorInOpen: an html file elsewhere in a marked history folder, and one outside any")
    func refusesAPageThatIsNeitherIndexNorInOpen() async throws {
        let marked = try HistoryFolder()
        defer { marked.remove() }
        let posts = marked.folder.appendingPathComponent("posts")
        try FileManager.default.createDirectory(at: posts, withIntermediateDirectories: true)
        let post = posts.appendingPathComponent("a.html")
        try "<html>a post</html>".write(to: post, atomically: true, encoding: .utf8)
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: post.absoluteString, at: 1_000) == .refused)
        #expect(await reply(c, page: "file:///etc/hosts", at: 1_002) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("answersNotFoundForAFolderWithNoMarker: an unmarked folder, whether or not it exists, and nothing opens")
    func answersNotFoundForAFolderWithNoMarker() async throws {
        let unmarked = try HistoryFolder(marker: false)
        defer { unmarked.remove() }
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-153-nope-\(UUID().uuidString)/agents-outie/open/0123456789ab.html")
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: unmarked.forwarding.absoluteString, at: 1_000) == .notFound)
        #expect(await reply(c, page: unmarked.index.absoluteString, at: 1_002) == .notFound)
        #expect(await reply(c, page: missing.absoluteString, at: 1_004) == .notFound)
        #expect(opener.opens.isEmpty)
    }

    @Test("answersNotFoundWhenALinkOrDotDotLeadsToAnUnmarkedFolder: the same words, so a page can't tell the two apart")
    func answersNotFoundWhenALinkOrDotDotLeadsToAnUnmarkedFolder() async throws {
        let h = try HistoryFolder(forwarding: false)
        let outside = try HistoryFolder(marker: false)
        defer { h.remove(); outside.remove() }
        try FileManager.default.createSymbolicLink(at: h.forwarding, withDestinationURL: outside.index)
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: h.forwarding.absoluteString, at: 1_000) == .notFound)
        let up = "file://" + h.folder.path + "/open/../../../\(outside.root.lastPathComponent)/agents-outie/index.html"
        #expect(await reply(c, page: up, at: 1_002) == .notFound)
        #expect(opener.opens.isEmpty)
    }

    @Test("refusesANonHtmlFile: a file in open that isn't .html is never opened, even a script")
    func refusesANonHtmlFile() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let script = h.folder.appendingPathComponent("open/run.command")
        try "#!/bin/sh\necho x\n".write(to: script, atomically: true, encoding: .utf8)
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: script.absoluteString) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("opensThroughALinkThatStaysInsideTheHistory: a link to a page in the same marked folder opens that page")
    func opensThroughALinkThatStaysInsideTheHistory() async throws {
        let h = try HistoryFolder(forwarding: false)
        defer { h.remove() }
        let real = h.folder.appendingPathComponent("open/real.html")
        try "<html>real</html>".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: h.forwarding, withDestinationURL: real)
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: h.forwarding.absoluteString) == .opened)
        #expect(opener.opens == [real])
    }

    @Test("dotDotIsCollapsedBeforeLinksAreFollowed: with open linked elsewhere, open/../index.html still names this folder's own index")
    func dotDotIsCollapsedBeforeLinksAreFollowed() async throws {
        let h = try HistoryFolder()
        let outside = try HistoryFolder(marker: false)
        defer { h.remove(); outside.remove() }
        let fm = FileManager.default
        try fm.removeItem(at: h.folder.appendingPathComponent("open"))
        try fm.createSymbolicLink(at: h.folder.appendingPathComponent("open"), withDestinationURL: outside.folder.appendingPathComponent("open"))
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: "file://" + h.folder.path + "/open/../index.html") == .opened)
        #expect(opener.opens == [h.index])
    }

    @Test("aPathThatWandersAndReturnsOpensThePageItNames: posts/../index.html opens the index, exactly")
    func aPathThatWandersAndReturnsOpensThePageItNames() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        #expect(await reply(core(opener), page: "file://" + h.folder.path + "/posts/../index.html") == .opened)
        #expect(opener.opens == [h.index])
    }

    @Test("theDefaultLookRunsOffTheMainThread: the look at a folder on Drive is not made on the main thread")
    func theDefaultLookRunsOffTheMainThread() async throws {
        let log = ThreadLog()
        let url = URL(fileURLWithPath: "/tmp/cm-153-nowhere/index.html")
        let c = AgentPaneHistoryCore(opener: { _ in true }, outcome: { _ in
            log.note(Thread.isMainThread)
            return .open(url, exact: true)
        })
        #expect(await reply(c, page: "file:///x/index.html", at: 1_000, age: 0.2) == .opened)
        #expect(log.values == [false])
    }

    @Test("aClickWhileALookIsStillOutIsRefused: five clicks on a stuck Drive open one tab at most, however long the look takes")
    func aClickWhileALookIsStillOutIsRefused() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let gate = LookGate()
        let url = h.forwarding
        let opener = RecordingOpener()
        let c = core(opener, look: { _ in
            await gate.wait()
            return .open(url, exact: true)
        })
        let first = Task { @MainActor in
            await self.reply(c, page: url.absoluteString, at: 1_000, age: 0.2)
        }
        await gate.waitUntilHeld()
        // a click far past the one-second interval, still while the first look is out
        #expect(await reply(c, page: url.absoluteString, at: 1_010, age: 0.2) == .refused)
        await gate.release()
        #expect(await first.value == .opened)
        #expect(await reply(c, page: url.absoluteString, at: 1_020, age: 0.2) == .opened)
        #expect(opener.opens == [url, url])
    }

    @Test("theClickIsUsedUpAtOnce: admitted, it is used up before any look; refused, it is left for the page's next message")
    func theClickIsUsedUpAtOnce() throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let c = core(RecordingOpener())
        var used = 0
        let page = h.forwarding.absoluteString
        #expect(c.admit(to: message(page: page), lastInputAt: nil, now: 1_000, useUpClick: { used += 1 }) == nil)
        #expect(c.admit(to: message(page: page, mainFrame: false), lastInputAt: 999.5, now: 1_000, useUpClick: { used += 1 }) == nil)
        #expect(used == 0)
        #expect(c.admit(to: message(page: page), lastInputAt: 999.5, now: 1_000, useUpClick: { used += 1 }) != nil)
        #expect(used == 1)
    }

    @Test("aPaneThatMovedOnDuringTheLookOpensNothing: the page that asked is no longer the one shown")
    func aPaneThatMovedOnDuringTheLookOpensNothing() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let c = core(opener)
        let answer = await c.reply(to: message(page: h.forwarding.absoluteString), lastInputAt: 999.5, now: 1_000, stillShowing: { false })
        #expect(answer == .refused)
        #expect(opener.opens.isEmpty)
        #expect(await c.reply(to: message(page: h.forwarding.absoluteString), lastInputAt: 1_001.5, now: 1_002, stillShowing: { true }) == .opened)
    }

    @Test("theDefaultOpenerDoesNotAskTheDiskAgain: a file the look found is handed to the browser as it is")
    func theDefaultOpenerDoesNotAskTheDiskAgain() async throws {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cm-153-gone-\(UUID().uuidString).html")
        var handed: [URL] = []
        let c = AgentPaneHistoryCore(look: { _ in .open(missing, exact: true) }, openFile: { file, _ in handed.append(file) })
        #expect(await c.reply(to: message(page: "file:///x/index.html"), lastInputAt: 999.5, now: 1_000) == .opened)
        #expect(handed == [missing])
    }

    @Test("aFallbackIndexThatIsALinkOutOfTheFolderIsRefused: and so is one that links to another file of the folder, since only the folder's own index.html opens")
    func aFallbackIndexThatIsALinkOutOfTheFolderIsRefused() async throws {
        let h = try HistoryFolder(index: false, forwarding: false)
        let outside = try HistoryFolder()
        defer { h.remove(); outside.remove() }
        try FileManager.default.createSymbolicLink(at: h.index, withDestinationURL: outside.index)
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: h.forwarding.absoluteString, at: 1_000) == .refused)
        #expect(opener.opens.isEmpty)
        try FileManager.default.removeItem(at: h.index)
        let real = h.folder.appendingPathComponent("real-index.html")
        try "<html>real</html>".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: h.index, withDestinationURL: real)
        #expect(await reply(c, page: h.forwarding.absoluteString, at: 1_002) == .refused)
        #expect(opener.opens.isEmpty)
    }

    @Test("aRefusedLookGivesTheSecondBack: a page the rules refuse doesn't use up the pane's second")
    func aRefusedLookGivesTheSecondBack() async throws {
        let h = try HistoryFolder()
        defer { h.remove() }
        let opener = RecordingOpener()
        let c = core(opener)
        #expect(await reply(c, page: "file:///etc/hosts", at: 1_000, age: 0.1) == .refused)
        #expect(await reply(c, page: h.forwarding.absoluteString, at: 1_000.2, age: 0.1) == .opened)
    }

    @Test("actionsListsFillRecordAndOpenHistory: the page learns this cmux handles both; a subframe or a web page is told refused")
    func actionsListsFillRecordAndOpenHistory() {
        let c = core(RecordingOpener())
        let ask = message(action: "actions")
        #expect(c.actionsReply(to: ask) as? [String] == ["fillRecord", "openHistory"])
        #expect(c.actionsReply(to: message(action: "actions", mainFrame: false)) as? String == "refused")
        #expect(c.actionsReply(to: message(action: "actions", file: false)) as? String == "refused")
    }

    @Test("theWordsAreWhatThePageReads: the four replies")
    func theWordsAreWhatThePageReads() {
        #expect(AgentPaneHistoryReply.opened.rawValue == "opened")
        #expect(AgentPaneHistoryReply.notSaved.rawValue == "not saved")
        #expect(AgentPaneHistoryReply.notFound.rawValue == "not found")
        #expect(AgentPaneHistoryReply.refused.rawValue == "refused")
    }

    @Test("theBridgeRoutesByAction: each word the page sends reaches its own decision")
    func theBridgeRoutesByAction() {
        #expect(AgentPaneBridgeAction(body: ["action": "fillRecord"]) == .fillRecord)
        #expect(AgentPaneBridgeAction(body: ["action": "openHistory"]) == .openHistory)
        #expect(AgentPaneBridgeAction(body: ["action": "actions"]) == .actions)
        #expect(AgentPaneBridgeAction(body: ["action": "other"]) == .unknown)
        #expect(AgentPaneBridgeAction(body: "openHistory") == .unknown)
        #expect(AgentPaneBridgeAction(body: nil) == .unknown)
    }
}

/// Where a look ran, noted from whatever thread runs it.
private final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Bool] = []
    var values: [Bool] { lock.lock(); defer { lock.unlock() }; return seen }
    func note(_ onMain: Bool) { lock.lock(); seen.append(onMain); lock.unlock() }
}

/// A look that waits until the test lets it go, so a second click arrives while the first look is still out.
private actor LookGate {
    private var held = false
    private var released = false
    private var look: CheckedContinuation<Void, Never>?
    private var watcher: CheckedContinuation<Void, Never>?

    func wait() async {
        // only the first look is held: a second one that gets this far answers at once, so a gate that fails to refuse it fails the test and doesn't hang it
        if held { return }
        held = true
        watcher?.resume()
        watcher = nil
        if released { return }
        await withCheckedContinuation { look = $0 }
    }

    func waitUntilHeld() async {
        if held { return }
        await withCheckedContinuation { watcher = $0 }
    }

    func release() {
        released = true
        look?.resume()
        look = nil
    }
}

// MARK: - From a real page, through the real handler

@MainActor
@Suite("AgentPaneHistoryWiring", .serialized)
struct AgentPaneHistoryWiringTests {

    private func makeAgentPane() -> BrowserPanel {
        let pane = BrowserPanel(workspaceId: UUID(), renderInitialNavigation: false, websiteDataStore: .nonPersistent())
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        return pane
    }

    private func load(into pane: BrowserPanel) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-153-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("post.html")
        try "<html><body>outie</body></html>".write(to: url, atomically: true, encoding: .utf8)
        pane.webView.loadFileURL(url, allowingReadAccessTo: folder)
        for _ in 0..<200 {
            if !pane.webView.isLoading, pane.webView.url == url { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("the page never finished loading")
    }

    private func post(_ body: String, in pane: BrowserPanel) async throws -> Any? {
        try await pane.webView.callAsyncJavaScript(
            "return await window.webkit.messageHandlers.cmuxAgentPane.postMessage(\(body))",
            arguments: [:], in: nil, contentWorld: .page
        )
    }

    @Test("aRealPageAsksActionsAndReadsBothWords: the Agent Pane's own handler answers the list of what it handles")
    func aRealPageAsksActionsAndReadsBothWords() async throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        try await load(into: pane)
        let answer = try await post(#"{action: "actions"}"#, in: pane) as? [String]
        #expect(answer == ["fillRecord", "openHistory"])
    }

    @Test("aRealPageWithNoClickIsRefusedOpenHistory: the page's own script can't make the click the handler needs")
    func aRealPageWithNoClickIsRefusedOpenHistory() async throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        try await load(into: pane)
        let answer = try await post(#"{action: "openHistory", page: "file:///tmp/agents-outie/index.html"}"#, in: pane) as? String
        #expect(answer == "refused")
    }
}
