import AppKit
import CmuxSidebar
import Foundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// cmux-rbf #cm-126.34: the Record button's bridge, Scenario 153. One named test per clause of its expected results.
// The decisions run over a fake owner terminal; the handler's presence and its path from a real page run on a real
// `BrowserPanel` (kept out of any view, as `AgentPaneThemeWiring` does).

@MainActor
private final class FakeOwner: AgentPaneRecordHost {
    var state: AgentPaneRecordOwner = .ready
    var pasteSucceeds = true
    private(set) var pasted: [String] = []
    private(set) var focusCount = 0

    func ownerState() -> AgentPaneRecordOwner { state }
    func paste(_ text: String) -> Bool {
        guard pasteSucceeds else { return false }
        pasted.append(text)
        return true
    }
    func focusOwner() { focusCount += 1 }
}

@MainActor
@Suite("AgentPaneRecordBridge")
struct AgentPaneRecordBridgeTests {

    private let now: TimeInterval = 1_000

    private func message(
        action: Any? = "fillRecord",
        part: Any? = "outie record",
        mainFrame: Bool = true,
        file: Bool = true
    ) -> AgentPaneRecordMessage {
        var body: [String: Any] = [:]
        if let action { body["action"] = action }
        if let part { body["part"] = part }
        return AgentPaneRecordMessage(body: body, isMainFrame: mainFrame, isFileURL: file)
    }

    private func reply(
        _ message: AgentPaneRecordMessage,
        core: AgentPaneRecordCore? = nil,
        lastInputAt: TimeInterval? = 999.5,
        at time: TimeInterval = 1_000,
        host: FakeOwner
    ) -> AgentPaneRecordReply {
        (core ?? AgentPaneRecordCore()).reply(to: message, lastInputAt: lastInputAt, now: time, host: host)
    }

    // MARK: - The fill

    @Test("(a) fillRecord from a main file frame within 1 s of a click pastes exactly the command, focuses the terminal, replies filled")
    func fillPastesExactlyAndFocuses() {
        let host = FakeOwner()
        #expect(reply(message(), host: host) == .filled)
        #expect(host.pasted == ["record the part \"outie record\""])
        #expect(host.focusCount == 1)
    }

    @Test("(b) with no click or key press recorded it replies refused, pastes nothing and leaves focus where it was")
    func noInputIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(), lastInputAt: nil, host: host) == .refused)
        #expect(host.pasted.isEmpty)
        #expect(host.focusCount == 0)
    }

    @Test("(c) a click more than a second old is refused, and a click in the last second is not")
    func staleInputIsRefused() {
        let stale = FakeOwner()
        #expect(reply(message(), lastInputAt: 998.9, host: stale) == .refused)
        #expect(stale.pasted.isEmpty)
        #expect(stale.focusCount == 0)
        let fresh = FakeOwner()
        #expect(reply(message(), lastInputAt: 999.1, host: fresh) == .filled)
    }

    @Test("(c2) an input time later than the message (a clock that moved) is refused")
    func futureInputIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(), lastInputAt: 1_001, host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    // MARK: - The part

    @Test("(d) a part with a stripped character arrives without it", arguments: [
        "\n", "\r", "\u{1B}", "\t", "\u{7F}", "\"", "`", "$", "\\", "!",
    ])
    func strippedCharacterIsDropped(_ stripped: String) {
        let host = FakeOwner()
        #expect(reply(message(part: "ab\(stripped)cd"), host: host) == .filled)
        #expect(host.pasted == ["record the part \"abcd\""])
    }

    @Test("(d2) a part carrying every stripped character at once arrives clean, with no newline in the paste")
    func everyStrippedCharacterAtOnce() {
        let host = FakeOwner()
        #expect(reply(message(part: "a\nb\u{1B}c\"d`e$f\\g!h\r"), host: host) == .filled)
        #expect(host.pasted == ["record the part \"abcdefgh\""])
        #expect(host.pasted.first?.contains("\n") == false)
    }

    @Test("(e) an empty part is refused and pastes nothing")
    func emptyPartIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(part: ""), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    @Test("(f) a part that is only stripped characters is refused: none is left")
    func onlyStrippedCharactersIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(part: "!`$\"\\\n"), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    @Test("(g) a 41-character part is refused and pastes nothing")
    func part41CharactersIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(part: String(repeating: "a", count: 41)), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    @Test("(h) a 40-character part is filled")
    func part40CharactersIsFilled() {
        let host = FakeOwner()
        let part = String(repeating: "a", count: 40)
        #expect(reply(message(part: part), host: host) == .filled)
        #expect(host.pasted == ["record the part \"\(part)\""])
    }

    @Test("(i) the count is of what is left: 41 characters with one stripped fills as 40")
    func countIsAfterStripping() {
        let host = FakeOwner()
        let part = String(repeating: "a", count: 40)
        #expect(reply(message(part: part + "!"), host: host) == .filled)
        #expect(host.pasted == ["record the part \"\(part)\""])
    }

    @Test("(j) a part that is not a string, or missing, is refused")
    func nonStringPartIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(part: 42), host: host) == .refused)
        #expect(reply(message(part: nil), host: host) == .refused)
        #expect(reply(message(part: ["x"]), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    // MARK: - What it will take

    @Test("(k) another action is refused and pastes nothing")
    func otherActionIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(action: "send"), host: host) == .refused)
        #expect(reply(message(action: nil), host: host) == .refused)
        #expect(reply(message(action: 1), host: host) == .refused)
        #expect(host.pasted.isEmpty)
        #expect(host.focusCount == 0)
    }

    @Test("(l) a subframe is refused and pastes nothing")
    func subframeIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(mainFrame: false), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    @Test("(m) a page that is not file:// is refused and pastes nothing")
    func nonFilePageIsRefused() {
        let host = FakeOwner()
        #expect(reply(message(file: false), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    @Test("(n) a body that is not a dictionary is refused")
    func nonDictionaryBodyIsRefused() {
        let host = FakeOwner()
        let odd = AgentPaneRecordMessage(body: "fillRecord", isMainFrame: true, isFileURL: true)
        #expect(reply(odd, host: host) == .refused)
        #expect(reply(AgentPaneRecordMessage(body: nil, isMainFrame: true, isFileURL: true), host: host) == .refused)
        #expect(host.pasted.isEmpty)
    }

    // MARK: - The owner

    @Test("(o) an owner that is gone replies no terminal, pastes nothing and moves no focus")
    func goneOwnerReplyNoTerminal() {
        let host = FakeOwner()
        host.state = .gone
        #expect(reply(message(), host: host) == .noTerminal)
        #expect(AgentPaneRecordReply.noTerminal.rawValue == "no terminal")
        #expect(host.pasted.isEmpty)
        #expect(host.focusCount == 0)
    }

    @Test("(p) an owner whose agent shows Needs permission or Needs input replies waiting, pastes nothing and moves no focus")
    func waitingOwnerReplyWaiting() {
        let host = FakeOwner()
        host.state = .waiting
        #expect(reply(message(), host: host) == .waiting)
        #expect(host.pasted.isEmpty)
        #expect(host.focusCount == 0)
    }

    @Test("(q) a paste that could not be delivered replies no terminal and moves no focus")
    func undeliveredPasteReplyNoTerminal() {
        let host = FakeOwner()
        host.pasteSucceeds = false
        #expect(reply(message(), host: host) == .noTerminal)
        #expect(host.focusCount == 0)
    }

    @Test("(r) a page with no recent click learns nothing about the terminal: refused wins over no terminal and waiting")
    func inputGateComesBeforeTheOwner() {
        for state in [AgentPaneRecordOwner.gone, .waiting] {
            let host = FakeOwner()
            host.state = state
            #expect(reply(message(), lastInputAt: nil, host: host) == .refused)
        }
    }

    // MARK: - Waiting, from either source

    @Test("(s) the program's own report: a blocked record is waiting, whatever its kind")
    func blockedProgramRecordIsWaiting() {
        for kind in [ProgramStatusKind.permission, .question, .auth, .none] {
            var store = ProgramStatusRecordStore()
            store.apply(ProgramStatusReport(state: .blocked, kind: kind, id: "claude"))
            #expect(AgentPaneRecordRules.isWaiting(programStatus: store, lifecycle: nil), "kind \(kind)")
        }
    }

    @Test("(t) the program's own report: working, done, error and idle records are not waiting")
    func otherProgramRecordsAreNotWaiting() {
        for state in [ProgramStatusState.working, .done, .error, .idle] {
            var store = ProgramStatusRecordStore()
            store.apply(ProgramStatusReport(state: state, id: "claude"))
            #expect(!AgentPaneRecordRules.isWaiting(programStatus: store, lifecycle: nil), "state \(state)")
        }
        #expect(!AgentPaneRecordRules.isWaiting(programStatus: nil, lifecycle: nil))
    }

    @Test("(u) the agent hooks' state: needsInput under any key is waiting")
    func needsInputLifecycleIsWaiting() {
        #expect(AgentPaneRecordRules.isWaiting(programStatus: nil, lifecycle: ["claude": .needsInput]))
        #expect(AgentPaneRecordRules.isWaiting(programStatus: nil, lifecycle: ["claude": .running, "codex": .needsInput]))
    }

    @Test("(v) the agent hooks' state: running, idle, error and unknown are not waiting")
    func otherLifecycleStatesAreNotWaiting() {
        for state in [AgentHibernationLifecycleState.running, .idle, .error, .unknown, .monitoring, .backgroundWorkPending] {
            #expect(!AgentPaneRecordRules.isWaiting(programStatus: nil, lifecycle: ["claude": state]), "state \(state)")
        }
    }

    @Test("(w) either source alone is enough: a quiet program report beside needsInput still waits")
    func eitherSourceAlone() {
        var quiet = ProgramStatusRecordStore()
        quiet.apply(ProgramStatusReport(state: .working, id: "claude"))
        #expect(AgentPaneRecordRules.isWaiting(programStatus: quiet, lifecycle: ["claude": .needsInput]))
        var blocked = ProgramStatusRecordStore()
        blocked.apply(ProgramStatusReport(state: .blocked, kind: .permission, id: "claude"))
        #expect(AgentPaneRecordRules.isWaiting(programStatus: blocked, lifecycle: ["claude": .running]))
    }

    // MARK: - The rate limit

    @Test("(x) a second fill within a second pastes nothing; one a second later does")
    func secondFillWithinASecondIsRefused() {
        let host = FakeOwner()
        let core = AgentPaneRecordCore()
        #expect(reply(message(), core: core, lastInputAt: 999.9, at: 1_000, host: host) == .filled)
        #expect(reply(message(), core: core, lastInputAt: 1_000.4, at: 1_000.5, host: host) == .refused)
        #expect(host.pasted.count == 1)
        #expect(host.focusCount == 1)
        #expect(reply(message(), core: core, lastInputAt: 1_000.9, at: 1_001, host: host) == .filled)
        #expect(host.pasted.count == 2)
    }

    @Test("(y) a refused or waiting message does not start the second: the next click fills")
    func refusedMessageDoesNotStartTheLimit() {
        let host = FakeOwner()
        let core = AgentPaneRecordCore()
        host.state = .waiting
        #expect(reply(message(), core: core, host: host) == .waiting)
        host.state = .ready
        #expect(reply(message(), core: core, at: 1_000.2, host: host) == .filled)
    }

    @Test("(z) the limit is per pane: another pane's fill does not hold this one")
    func limitIsPerPane() {
        let host = FakeOwner()
        let other = FakeOwner()
        let first = AgentPaneRecordCore()
        let second = AgentPaneRecordCore()
        #expect(reply(message(), core: first, host: host) == .filled)
        #expect(reply(message(), core: second, at: 1_000.1, host: other) == .filled)
    }

    // MARK: - The stripped set (Gemini finding 6)

    @Test("(ab) every scalar the brief lists is stripped: C0, C1, U+2028, U+2029 and the five shell characters")
    func everyListedScalarIsStripped() {
        var listed = Array(0x00...0x1F) + Array(0x7F...0x9F) + [0x2028, 0x2029]
        listed += "\"`$\\!".unicodeScalars.map { Int($0.value) }
        for value in listed {
            let scalar = String(UnicodeScalar(UInt32(value))!)
            #expect(AgentPaneRecordRules.sanitized("a\(scalar)b") == "ab", "U+\(String(value, radix: 16, uppercase: true))")
        }
    }

    @Test("(ac) format characters survive: an emoji's joiner, a zero-width space, a byte-order mark, a soft hyphen")
    func formatCharactersSurvive() {
        for part in ["dev \u{1F9D1}\u{200D}\u{1F4BB}", "a\u{200B}b", "a\u{FEFF}b", "a\u{00AD}b", "a\u{200C}b"] {
            #expect(AgentPaneRecordRules.sanitized(part) == part, "\(part.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    @Test("(ad) a part with a ZWJ emoji fills with its joiner, so `record --part` can match it")
    func zwjEmojiPartFillsWhole() {
        let host = FakeOwner()
        let part = "dev \u{1F9D1}\u{200D}\u{1F4BB}"
        #expect(reply(message(part: part), host: host) == .filled)
        #expect(host.pasted == ["record the part \"\(part)\""])
    }

    @Test("(ae) a click exactly a second old is refused, one a hair younger is not")
    func inputExactlyOneSecondOldIsRefused() {
        let edge = FakeOwner()
        #expect(reply(message(), lastInputAt: 999, at: 1_000, host: edge) == .refused)
        #expect(edge.pasted.isEmpty)
        let younger = FakeOwner()
        #expect(reply(message(), lastInputAt: 999.001, at: 1_000, host: younger) == .filled)
    }

    // MARK: - The words the page reads

    @Test("(aa) the four replies are exactly the words the page reads")
    func replyWords() {
        #expect(AgentPaneRecordReply.filled.rawValue == "filled")
        #expect(AgentPaneRecordReply.noTerminal.rawValue == "no terminal")
        #expect(AgentPaneRecordReply.waiting.rawValue == "waiting")
        #expect(AgentPaneRecordReply.refused.rawValue == "refused")
        #expect(AgentPaneRecordRules.handlerName == "cmuxAgentPane")
        #expect(AgentPaneRecordRules.action == "fillRecord")
    }
}

// MARK: - cmux's own record of a click or key press

@MainActor
@Suite("AgentPaneRecordInput", .serialized)
struct AgentPaneRecordInputTests {

    @MainActor
    private final class Rig {
        let window: NSWindow
        let webView: WKWebView
        let cover: NSView
        let monitor: AgentPaneRecordInputMonitor

        init() {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            window.contentView = content
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 300), configuration: WKWebViewConfiguration())
            cover = NSView(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
            content.addSubview(webView)
            content.addSubview(cover)
            monitor = AgentPaneRecordInputMonitor(webView: webView)
        }

        func mouseDown(at point: NSPoint, in target: NSWindow? = nil, timestamp: TimeInterval = 50) -> NSEvent {
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: timestamp,
                windowNumber: (target ?? window).windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }

        func keyDown(timestamp: TimeInterval = 60) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                isARepeat: false, keyCode: 0
            )!
        }

        func close() { window.close() }
    }

    @Test("(1) a click inside the web view is recorded at the event's own time")
    func clickInsideIsRecorded() {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.consider(rig.mouseDown(at: NSPoint(x: 100, y: 100), timestamp: 50))
        #expect(rig.monitor.lastInputAt == 50)
    }

    @Test("(2) a click on a view beside or over the web view is not recorded")
    func clickOutsideIsNotRecorded() {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.consider(rig.mouseDown(at: NSPoint(x: 300, y: 100)))
        #expect(rig.monitor.lastInputAt == nil)
        // A view laid over the web view takes the click, so the page did not get it.
        rig.cover.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        rig.monitor.consider(rig.mouseDown(at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.lastInputAt == nil)
    }

    @Test("(3) a click in another window is not recorded")
    func clickInAnotherWindowIsNotRecorded() {
        let rig = Rig()
        let other = Rig()
        defer { rig.close(); other.close() }
        rig.monitor.consider(other.mouseDown(at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.lastInputAt == nil)
    }

    @Test("(4) a key press while the web view holds the keyboard is recorded")
    func keyWithWebViewFirstIsRecorded() {
        let rig = Rig()
        defer { rig.close() }
        #expect(rig.window.makeFirstResponder(rig.webView))
        rig.monitor.consider(rig.keyDown(timestamp: 60))
        #expect(rig.monitor.lastInputAt == 60)
    }

    @Test("(5) a key press while the keyboard is elsewhere is not recorded")
    func keyElsewhereIsNotRecorded() {
        let rig = Rig()
        defer { rig.close() }
        _ = rig.window.makeFirstResponder(nil)
        rig.monitor.consider(rig.keyDown())
        #expect(rig.monitor.lastInputAt == nil)
    }

    @Test("(6) a web view with no window records nothing")
    func detachedWebViewRecordsNothing() {
        let rig = Rig()
        defer { rig.close() }
        let event = rig.mouseDown(at: NSPoint(x: 100, y: 100))
        rig.webView.removeFromSuperview()
        rig.monitor.consider(event)
        #expect(rig.monitor.lastInputAt == nil)
    }

    @Test("(7) start runs the monitor and stop ends it; a second start leaves it running (a second registration is not observable here)")
    func startAndStop() {
        let rig = Rig()
        defer { rig.close() }
        #expect(!rig.monitor.isRunning)
        rig.monitor.start()
        rig.monitor.start()
        #expect(rig.monitor.isRunning)
        rig.monitor.stop()
        #expect(!rig.monitor.isRunning)
    }

    @Test("(8) an event that goes through the application reaches the running monitor")
    func applicationDispatchReachesTheMonitor() {
        let rig = Rig()
        defer { rig.close() }
        rig.monitor.start()
        defer { rig.monitor.stop() }
        NSApp.sendEvent(rig.mouseDown(at: NSPoint(x: 100, y: 100), timestamp: 77))
        #expect(rig.monitor.lastInputAt == 77)
    }
}

// MARK: - The handler on a real panel, and the path from a real page

@MainActor
@Suite("AgentPaneRecordWiring", .serialized)
struct AgentPaneRecordWiringTests {

    private static let probe = "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.cmuxAgentPane)"

    private func makePane() -> BrowserPanel {
        BrowserPanel(workspaceId: UUID(), renderInitialNavigation: false, websiteDataStore: .nonPersistent())
    }

    private func makeAgentPane() -> BrowserPanel {
        let pane = makePane()
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        return pane
    }

    /// A page in a temp folder, loaded into `pane`, waited for.
    private func load(_ html: String, into pane: BrowserPanel) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-126.34-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("post.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        pane.webView.loadFileURL(url, allowingReadAccessTo: folder)
        try await waitUntilLoaded(pane, expecting: url)
        return url
    }

    private func waitUntilLoaded(_ pane: BrowserPanel, expecting url: URL?) async throws {
        for _ in 0..<200 {
            if !pane.webView.isLoading, pane.webView.url != nil, url == nil || pane.webView.url == url { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("the page never finished loading")
    }

    private func eval(_ script: String, in pane: BrowserPanel) async throws -> Any? {
        try await pane.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    private func type(in pane: BrowserPanel) async throws -> String? {
        try await eval("return \(Self.probe)", in: pane) as? String
    }

    private let postFill = """
        return await window.webkit.messageHandlers.cmuxAgentPane.postMessage({action: "fillRecord", part: "outie record"})
        """

    /// Swaps in a fake owner for the panels this test makes.
    private func withFakeOwner(_ run: (FakeOwner) async throws -> Void) async throws {
        let owner = FakeOwner()
        let previous = AgentPaneRecordBridge.makeHost
        AgentPaneRecordBridge.makeHost = { _ in owner }
        defer { AgentPaneRecordBridge.makeHost = previous }
        try await run(owner)
    }

    @Test("(1) a plain browser pane's web view has no cmuxAgentPane handler at all")
    func plainPaneHasNoHandler() async throws {
        let pane = makePane()
        defer { pane.close() }
        _ = try await load("<html><body>plain</body></html>", into: pane)
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) == nil)
        #expect(try await type(in: pane) == "undefined")
    }

    @Test("(2) an owner and no kind, a Figma pane, has none either")
    func ownerWithoutKindHasNoHandler() async throws {
        let pane = makePane()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        _ = try await load("<html><body>figma</body></html>", into: pane)
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) == nil)
        #expect(try await type(in: pane) == "undefined")
    }

    @Test("(3) an Agent Pane's page sees the handler")
    func agentPaneHasTheHandler() async throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        _ = try await load("<html><body>outie</body></html>", into: pane)
        #expect(try await type(in: pane) == "object")
    }

    @Test("(4) owner, then kind: the handler arrives when the second is set")
    func ownerThenKindAddsTheHandler() async throws {
        let pane = makePane()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) == nil)
        pane.ownedKind = .agentPane
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) != nil)
        _ = try await load("<html><body>outie</body></html>", into: pane)
        #expect(try await type(in: pane) == "object")
    }

    @Test("(5) kind, then owner: the handler arrives when the second is set")
    func kindThenOwnerAddsTheHandler() async throws {
        let pane = makePane()
        defer { pane.close() }
        pane.ownedKind = .agentPane
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) == nil)
        pane.ownerTerminalSurfaceId = UUID()
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) != nil)
    }

    @Test("(6) ownership set after the page has loaded: the page already on screen sees the handler")
    func lateOwnershipReachesALoadedPage() async throws {
        let pane = makePane()
        defer { pane.close() }
        _ = try await load("<html><body>outie</body></html>", into: pane)
        #expect(try await type(in: pane) == "undefined")
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        #expect(try await type(in: pane) == "object")
    }

    @Test("(7) bound again and again, the handler is added once: the same bridge stays and the page still sees one")
    func boundOftenIsAddedOnce() async throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        let first = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
        for _ in 0..<5 { pane.applyAgentPaneRecordBridgeIfNeeded() }
        pane.setBrowserThemeMode(.light)
        pane.ownedKind = .agentPane
        let owner = pane.ownerTerminalSurfaceId
        pane.ownerTerminalSurfaceId = owner
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) === first)
        _ = try await load("<html><body>outie</body></html>", into: pane)
        #expect(try await type(in: pane) == "object")
    }

    @Test("(8) a name already on the controller is removed first, never added twice")
    func existingHandlerIsRemovedFirst() async throws {
        final class Squatter: NSObject, WKScriptMessageHandlerWithReply {
            func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
                replyHandler("squatter", nil)
            }
        }
        let pane = makePane()
        defer { pane.close() }
        pane.webView.configuration.userContentController.addScriptMessageHandler(
            Squatter(), contentWorld: .page, name: AgentPaneRecordRules.handlerName
        )
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        _ = try await load("<html><body>outie</body></html>", into: pane)
        let reply = try await eval(postFill, in: pane) as? String
        #expect(reply == "refused", "the page reached \(reply ?? "nil"), not the bridge")
    }

    @Test("(9) a pane that stops being an Agent Pane loses the handler")
    func clearedKindRemovesTheHandler() async throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        _ = try await load("<html><body>outie</body></html>", into: pane)
        #expect(try await type(in: pane) == "object")
        pane.ownedKind = nil
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) == nil)
        #expect(try await type(in: pane) == "undefined")
    }

    @Test("(9b) the installed bridge listens for clicks: its monitor runs while the handler is on, and stops when it comes off")
    func installedBridgeListens() throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
        #expect(bridge.monitor.isRunning)
        pane.ownedKind = nil
        #expect(!bridge.monitor.isRunning)
    }

    @Test("(15) a click is used up by `waiting`: the same click answers nothing more, a new click does")
    func waitingUsesUpTheClick() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            owner.state = .waiting
            bridge.monitor.noteInput(at: bridge.now())
            #expect(try await eval(postFill, in: pane) as? String == "waiting")
            owner.state = .ready
            #expect(try await eval(postFill, in: pane) as? String == "refused")
            #expect(owner.pasted.isEmpty)
            bridge.monitor.noteInput(at: bridge.now())
            #expect(try await eval(postFill, in: pane) as? String == "filled")
        }
    }

    @Test("(16) a click is used up by `no terminal`, and by a fill")
    func noTerminalAndFillUseUpTheClick() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            owner.state = .gone
            bridge.monitor.noteInput(at: bridge.now())
            #expect(try await eval(postFill, in: pane) as? String == "no terminal")
            #expect(bridge.monitor.lastInputAt == nil)
            owner.state = .ready
            bridge.monitor.noteInput(at: bridge.now())
            #expect(try await eval(postFill, in: pane) as? String == "filled")
            #expect(bridge.monitor.lastInputAt == nil)
        }
    }

    @Test("(17) a refused message does not use up the click: a bad part, then a good one, on one click")
    func refusalKeepsTheClick() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            bridge.monitor.noteInput(at: bridge.now())
            let bad = "return await window.webkit.messageHandlers.cmuxAgentPane.postMessage({action: \"fillRecord\", part: \"\"})"
            #expect(try await eval(bad, in: pane) as? String == "refused")
            #expect(bridge.monitor.lastInputAt != nil)
            #expect(try await eval(postFill, in: pane) as? String == "filled")
            #expect(owner.pasted.count == 1)
        }
    }

    @Test("(18) a web view torn down for replacement loses its bridge, and its monitor stops")
    func teardownTakesTheBridgeOff() throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        let old = pane.webView
        let bridge = try #require(AgentPaneRecordBridge.bridge(on: old))
        #expect(bridge.monitor.isRunning)
        pane.tearDownWebViewBeforeReplacement(old, reason: "test")
        #expect(AgentPaneRecordBridge.bridge(on: old) == nil)
        #expect(!bridge.monitor.isRunning)
    }

    @Test("(19) uninstalling from another web view that shares the controller leaves this one's bridge")
    func uninstallFromAnotherWebViewIsRefused() throws {
        let pane = makeAgentPane()
        defer { pane.close() }
        let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
        let other = WKWebView(frame: .zero, configuration: pane.webView.configuration)
        AgentPaneRecordBridge.uninstall(from: other)
        #expect(AgentPaneRecordBridge.bridge(on: pane.webView) === bridge)
        #expect(bridge.monitor.isRunning)
    }

    @Test("(10) a page that posts with no click anywhere gets refused and nothing is pasted (Scenario 154 a, in unit form)")
    func pageWithoutAClickIsRefused() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            #expect(try await eval(postFill, in: pane) as? String == "refused")
            #expect(owner.pasted.isEmpty)
            #expect(owner.focusCount == 0)
        }
    }

    @Test("(11) after a click cmux saw in that pane, the page's message fills once and replies filled")
    func pageAfterAClickFills() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            bridge.monitor.noteInput(at: bridge.now())
            #expect(try await eval(postFill, in: pane) as? String == "filled")
            #expect(owner.pasted == ["record the part \"outie record\""])
            #expect(owner.focusCount == 1)
            // The same click does not fill twice inside the second.
            #expect(try await eval(postFill, in: pane) as? String == "refused")
            #expect(owner.pasted.count == 1)
        }
    }

    @Test("(12) a page that is not file:// is refused even after a click")
    func nonFilePageIsRefusedEvenAfterAClick() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            pane.webView.loadHTMLString("<html><body>web</body></html>", baseURL: nil)
            try await waitUntilLoaded(pane, expecting: nil)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            bridge.monitor.noteInput(at: bridge.now())
            #expect(pane.webView.url?.isFileURL != true)
            #expect(try await eval(postFill, in: pane) as? String == "refused")
            #expect(owner.pasted.isEmpty)
        }
    }

    @Test("(13) a subframe of the post is refused even after a click")
    func subframeIsRefusedEvenAfterAClick() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            let page = """
                <html><body><iframe id="f" srcdoc="<script>window.addEventListener('message',async e=>{\
                try{const r=await window.webkit.messageHandlers.cmuxAgentPane.postMessage({action:'fillRecord',part:'sub'});\
                parent.postMessage({reply:r},'*')}catch(x){parent.postMessage({reply:'error'},'*')}})</script>"></iframe></body></html>
                """
            _ = try await load(page, into: pane)
            try await Task.sleep(nanoseconds: 300_000_000)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            bridge.monitor.noteInput(at: bridge.now())
            let reply = try await eval("""
                return await new Promise(resolve => {
                  window.addEventListener('message', e => { if (e.data && e.data.reply !== undefined) resolve(e.data.reply) });
                  document.getElementById('f').contentWindow.postMessage('go', '*');
                  setTimeout(() => resolve('timeout'), 3000);
                });
                """, in: pane) as? String
            #expect(reply == "refused", "the subframe reached \(reply ?? "nil")")
            #expect(owner.pasted.isEmpty)
        }
    }

    @Test("(14) the replaced web view's old bridge refuses: only the panel's current web view is his click")
    func replacedWebViewIsRefused() async throws {
        try await withFakeOwner { owner in
            let pane = makeAgentPane()
            defer { pane.close() }
            _ = try await load("<html><body>outie</body></html>", into: pane)
            let bridge = try #require(AgentPaneRecordBridge.bridge(on: pane.webView))
            bridge.monitor.noteInput(at: bridge.now())
            let old = pane.webView
            // A web view the panel no longer shows: its handler stays, the panel's `webView` moves on.
            let probe = WKWebView(frame: .zero, configuration: old.configuration)
            #expect(probe !== pane.webView)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-126.34-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("p.html")
            try "<html><body>other</body></html>".write(to: url, atomically: true, encoding: .utf8)
            probe.loadFileURL(url, allowingReadAccessTo: folder)
            for _ in 0..<200 where probe.isLoading || probe.url == nil { try await Task.sleep(nanoseconds: 50_000_000) }
            let reply = try await probe.callAsyncJavaScript(postFill, arguments: [:], in: nil, contentWorld: .page) as? String
            #expect(reply == "refused")
            #expect(owner.pasted.isEmpty)
        }
    }
}
