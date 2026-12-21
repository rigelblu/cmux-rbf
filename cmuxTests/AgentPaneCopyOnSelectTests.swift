import AppKit
import CmuxBrowser
import Foundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// cmux-rbf #cm-155: behavioral tests for Agent Pane pointer copy-on-select (Scenarios 1–6).

@MainActor
private final class FakeCopyHost: AgentPaneCopyOnSelectHost {
    var writeSucceeds = true
    private(set) var writes: [String] = []
    private(set) var confirmationCount = 0

    func writeToPasteboard(_ text: String) -> Bool {
        guard writeSucceeds else { return false }
        writes.append(text)
        return true
    }

    func showCopyConfirmation() {
        confirmationCount += 1
    }

    func reset() {
        writes.removeAll()
        confirmationCount = 0
    }
}

// MARK: - Scenario 1: Pure normalization and trust rules

@MainActor
@Suite("AgentPaneCopyOnSelectRules")
struct AgentPaneCopyOnSelectRulesTests {
    private let now: TimeInterval = 1_000

    private func message(
        action: Any? = AgentPaneCopyOnSelectRules.action,
        text: Any? = "alphaToken",
        clickCount: Any? = 2,
        matchesWebView: Bool = true
    ) -> AgentPaneCopyOnSelectMessage {
        var body: [String: Any] = [:]
        if let action { body["action"] = action }
        if let text { body["text"] = text }
        if let clickCount { body["clickCount"] = clickCount }
        return AgentPaneCopyOnSelectMessage(body: body, matchesWebView: matchesWebView)
    }

    @Test("empty and whitespace-only strings return nil", arguments: ["", " ", "\t", "\n", "\r\n", "  \t\n  "])
    func whitespaceOnlyReturnsNil(_ raw: String) {
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: raw, clickCount: 1) == nil)
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: raw, clickCount: 2) == nil)
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: raw, clickCount: 3) == nil)
    }

    @Test("double-click and drag preserve text verbatim including leading spaces and trailing newline")
    func dragAndDoubleClickPreserveText() {
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: "  let x = 1\n", clickCount: 1) == "  let x = 1\n")
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: "alphaToken", clickCount: 2) == "alphaToken")
    }

    @Test("triple-click and quadruple-click trim trailing CR/LF while keeping leading indentation and interior newlines")
    func tripleClickTrimsTrailingLineBreaksOnly() {
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: "    let newToken = 2\n", clickCount: 3) == "    let newToken = 2")
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: "\tindented\r\n\n", clickCount: 3) == "\tindented")
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: "line1\nline2\n\n", clickCount: 4) == "line1\nline2")
    }

    @Test("payloads exceeding 10 MiB are rejected while the exact boundary is accepted")
    func sizeCapEnforced() {
        let exact = String(repeating: "a", count: AgentPaneCopyOnSelectRules.maxClipboardBytes)
        let oversized = exact + "b"
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: exact, clickCount: 1) != nil)
        #expect(AgentPaneCopyOnSelectRules.normalize(rawText: oversized, clickCount: 1) == nil)
    }

    @Test("freshness window accepts [0, 1.0) seconds and rejects nil, negative, and >= 1.0")
    func freshnessWindowEnforced() {
        #expect(!AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: nil, now: now))
        #expect(!AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: now + 0.01, now: now))
        #expect(!AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: now - 1.0, now: now))
        #expect(!AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: now - 1.5, now: now))
        #expect(AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: now, now: now))
        #expect(AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: now - 0.999, now: now))
    }

    @Test("core accepts valid fresh message once, writes plain text, and triggers confirmation")
    func coreCopiesValidMessage() {
        let host = FakeCopyHost()
        let core = AgentPaneCopyOnSelectCore()
        var pointerUps = [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 3)]
        let outcome = core.handle(
            message(text: "    let x = 1\n", clickCount: 3),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(outcome == .copied("    let x = 1"))
        #expect(host.writes == ["    let x = 1"])
        #expect(host.confirmationCount == 1)
        #expect(pointerUps.isEmpty)

        let duplicate = core.handle(
            message(text: "    let x = 1\n", clickCount: 3),
            pointerUps: pointerUps,
            now: now,
            host: host
        )
        #expect(duplicate == .ignored)
        #expect(host.writes == ["    let x = 1"])
        #expect(host.confirmationCount == 1)
    }

    @Test("fast triple-click queue preserves click 3 when click 2 arrives late, while rejecting duplicate click 2")
    func fastTripleClickQueueMatchesByClickCount() {
        let host = FakeCopyHost()
        let core = AgentPaneCopyOnSelectCore()
        var pointerUps = [
            AgentPaneCopyOnSelectPointerUp(at: now - 0.25, clickCount: 1),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.15, clickCount: 2),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.05, clickCount: 3),
        ]

        let secondOutcome = core.handle(
            message(text: "alphaToken", clickCount: 2),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(secondOutcome == .copied("alphaToken"))
        #expect(pointerUps == [AgentPaneCopyOnSelectPointerUp(at: now - 0.05, clickCount: 3)])

        let duplicateSecond = core.handle(
            message(text: "alphaToken", clickCount: 2),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(duplicateSecond == .ignored)
        #expect(pointerUps.count == 1)

        let thirdOutcome = core.handle(
            message(text: "    let alphaToken = 1\n", clickCount: 3),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(thirdOutcome == .copied("    let alphaToken = 1"))
        #expect(pointerUps.isEmpty)
        #expect(host.writes == ["alphaToken", "    let alphaToken = 1"])
        #expect(host.confirmationCount == 2)
    }

    @Test("rapid same-clickCount gestures consume FIFO so the first IPC does not drop the second")
    func rapidSameClickCountGesturesConsumeFIFO() {
        let host = FakeCopyHost()
        let core = AgentPaneCopyOnSelectCore()
        var pointerUps = [
            AgentPaneCopyOnSelectPointerUp(at: now - 0.30, clickCount: 1),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.25, clickCount: 2),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.10, clickCount: 1),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.05, clickCount: 2),
        ]

        let first = core.handle(
            message(text: "wordA", clickCount: 2),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(first == .copied("wordA"))
        #expect(pointerUps == [
            AgentPaneCopyOnSelectPointerUp(at: now - 0.10, clickCount: 1),
            AgentPaneCopyOnSelectPointerUp(at: now - 0.05, clickCount: 2),
        ])

        let second = core.handle(
            message(text: "wordB", clickCount: 2),
            pointerUps: pointerUps,
            now: now,
            host: host,
            onConsume: { pointerUps.removeFirst($0 + 1) }
        )
        #expect(second == .copied("wordB"))
        #expect(pointerUps.isEmpty)
        #expect(host.writes == ["wordA", "wordB"])
        #expect(host.confirmationCount == 2)
    }

    @Test("core rejects stale input, mismatched webView, malformed bodies, boolean clickCount, and failed pasteboard writes")
    func coreRejectsInvalidMessages() {
        let core = AgentPaneCopyOnSelectCore()
        let cases: [(AgentPaneCopyOnSelectMessage, [AgentPaneCopyOnSelectPointerUp])] = [
            (message(matchesWebView: false), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
            (message(), []),
            (message(), [AgentPaneCopyOnSelectPointerUp(at: now - 1.0, clickCount: 2)]),
            (message(), [AgentPaneCopyOnSelectPointerUp(at: now + 1.0, clickCount: 2)]),
            (message(action: "other"), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
            (message(text: 42), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
            (message(text: "   \n"), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
            (message(clickCount: 0), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
            (message(clickCount: NSNumber(value: true)), [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)]),
        ]
        for (msg, ups) in cases {
            let host = FakeCopyHost()
            #expect(core.handle(msg, pointerUps: ups, now: now, host: host) == .ignored)
            #expect(host.writes.isEmpty)
            #expect(host.confirmationCount == 0)
        }

        let failingHost = FakeCopyHost()
        failingHost.writeSucceeds = false
        var consumed = false
        let failed = core.handle(
            message(),
            pointerUps: [AgentPaneCopyOnSelectPointerUp(at: now - 0.1, clickCount: 2)],
            now: now,
            host: failingHost,
            onConsume: { _ in consumed = true }
        )
        #expect(failed == .ignored)
        #expect(failingHost.confirmationCount == 0)
        #expect(!consumed)
    }
}

// MARK: - Scenario 2: AppKit pointer monitor

@MainActor
@Suite("AgentPaneCopyOnSelectInputMonitor", .serialized)
struct AgentPaneCopyOnSelectInputMonitorTests {

    @MainActor
    private final class Rig {
        let window: NSWindow
        let webView: WKWebView
        let sibling: NSView
        var currentTime: TimeInterval = 500
        let monitor: AgentPaneCopyOnSelectInputMonitor

        init() {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            window.contentView = content
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 300), configuration: WKWebViewConfiguration())
            sibling = NSView(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
            content.addSubview(webView)
            content.addSubview(sibling)
            monitor = AgentPaneCopyOnSelectInputMonitor(webView: webView)
            monitor.now = { [weak self] in self?.currentTime ?? 0 }
        }

        func event(_ type: NSEvent.EventType, at point: NSPoint, in target: NSWindow? = nil, clickCount: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: currentTime,
                windowNumber: (target ?? window).windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: clickCount,
                pressure: type == .leftMouseDown ? 1 : 0
            )!
        }

        func close() { window.close() }
    }

    @Test("leftMouseDown on webView followed by leftMouseUp inside or outside records fresh pointer up")
    func pointerDownAndUpInsideOrOutside() {
        let rig = Rig()
        defer { rig.close() }

        rig.currentTime = 501
        rig.monitor.consider(rig.event(.leftMouseDown, at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.pointerDownInWebView)
        #expect(rig.monitor.pendingPointerUps.isEmpty)

        rig.currentTime = 502
        rig.monitor.consider(rig.event(.leftMouseUp, at: NSPoint(x: 100, y: 100)))
        #expect(!rig.monitor.pointerDownInWebView)
        #expect(rig.monitor.pendingPointerUps == [AgentPaneCopyOnSelectPointerUp(at: 502, clickCount: 1)])

        rig.monitor.consumeInput(through: 0)
        #expect(rig.monitor.pendingPointerUps.isEmpty)

        rig.currentTime = 510
        rig.monitor.consider(rig.event(.leftMouseDown, at: NSPoint(x: 50, y: 100)))
        rig.currentTime = 511
        rig.monitor.consider(rig.event(.leftMouseUp, at: NSPoint(x: 350, y: 100)))
        #expect(rig.monitor.pendingPointerUps == [AgentPaneCopyOnSelectPointerUp(at: 511, clickCount: 1)])
    }

    @Test("leftMouseDown outside webView or in another window records nothing on release inside webView")
    func pointerDownOutsideRecordsNothing() {
        let rig = Rig()
        let other = Rig()
        defer { rig.close(); other.close() }

        rig.monitor.consider(rig.event(.leftMouseDown, at: NSPoint(x: 300, y: 100)))
        rig.monitor.consider(rig.event(.leftMouseUp, at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.pendingPointerUps.isEmpty)

        rig.monitor.consider(other.event(.leftMouseDown, at: NSPoint(x: 100, y: 100)))
        rig.monitor.consider(rig.event(.leftMouseUp, at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.pendingPointerUps.isEmpty)
    }

    @Test("right/other mouse events and detached webView record nothing; start/stop lifecycle holds")
    func nonPrimaryEventsAndStop() {
        let rig = Rig()
        defer { rig.close() }

        rig.monitor.consider(rig.event(.rightMouseDown, at: NSPoint(x: 100, y: 100)))
        rig.monitor.consider(rig.event(.rightMouseUp, at: NSPoint(x: 100, y: 100)))
        rig.monitor.consider(rig.event(.otherMouseDown, at: NSPoint(x: 100, y: 100)))
        rig.monitor.consider(rig.event(.otherMouseUp, at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.pendingPointerUps.isEmpty)

        rig.monitor.start()
        rig.monitor.start()
        #expect(rig.monitor.isRunning)
        rig.monitor.stop()
        #expect(!rig.monitor.isRunning)
        #expect(rig.monitor.pendingPointerUps.isEmpty)

        rig.webView.removeFromSuperview()
        rig.monitor.consider(rig.event(.leftMouseDown, at: NSPoint(x: 100, y: 100)))
        rig.monitor.consider(rig.event(.leftMouseUp, at: NSPoint(x: 100, y: 100)))
        #expect(rig.monitor.pendingPointerUps.isEmpty)
    }
}

// MARK: - Helpers for real BrowserPanel / WKWebView suites

@MainActor
private enum AgentPaneCopyTestHelper {
    struct LoadedPage {
        let url: URL
        let folder: URL

        func cleanup() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func makePane() -> BrowserPanel {
        BrowserPanel(workspaceId: UUID(), renderInitialNavigation: false, websiteDataStore: .nonPersistent())
    }

    static func makeAgentPane() -> BrowserPanel {
        let pane = makePane()
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        return pane
    }

    static func withFakeHost(_ body: (FakeCopyHost) async throws -> Void) async throws {
        let host = FakeCopyHost()
        let previous = AgentPaneCopyOnSelectBridge.makeHost
        AgentPaneCopyOnSelectBridge.makeHost = { _ in host }
        defer { AgentPaneCopyOnSelectBridge.makeHost = previous }
        try await body(host)
    }

    static func mountInWindow(_ webView: WKWebView, size: NSSize = NSSize(width: 720, height: 600)) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = content
        webView.frame = content.bounds
        content.addSubview(webView)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    static func loadFileHTML(_ html: String, into webView: WKWebView, folderName: String = "cm-155") async throws -> LoadedPage {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(folderName)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("page.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        webView.loadFileURL(url, allowingReadAccessTo: folder)
        try await waitUntilLoaded(webView, expecting: url)
        return LoadedPage(url: url, folder: folder)
    }

    static func waitUntilLoaded(_ webView: WKWebView, expecting url: URL?) async throws {
        for _ in 0..<200 {
            if !webView.isLoading, webView.url != nil, url == nil || webView.url == url {
                try await Task.sleep(nanoseconds: 80_000_000)
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("WKWebView did not finish loading \(url?.absoluteString ?? "page")")
    }

    static func waitForCondition(
        timeoutMilliseconds: Int = 2_000,
        description: String,
        _ predicate: @MainActor () -> Bool
    ) async {
        let steps = max(1, timeoutMilliseconds / 25)
        for _ in 0..<steps {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        if !predicate() {
            Issue.record("Timed out waiting for: \(description)")
        }
    }

    static func webPoint(for jsRectExpr: String, in webView: WKWebView, xFraction: Double = 0.5, yFraction: Double = 0.5) async throws -> NSPoint {
        let script = """
        const r = (\(jsRectExpr));
        if (!r) return null;
        return [r.left + r.width * \(xFraction), r.top + r.height * \(yFraction)];
        """
        let result = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let coords = try #require(result as? [Double], "Expected bounding rect coordinates for \(jsRectExpr)")
        let viewY = webView.isFlipped ? coords[1] : Double(webView.bounds.height) - coords[1]
        let viewPoint = NSPoint(x: coords[0], y: viewY)
        return webView.convert(viewPoint, to: nil)
    }

    static func dispatchClick(
        at windowPoint: NSPoint,
        clickCount: Int,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow,
        webView: WKWebView,
        bridge: AgentPaneCopyOnSelectBridge
    ) async {
        let baseTime = ProcessInfo.processInfo.systemUptime
        for step in 1...clickCount {
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: windowPoint,
                modifierFlags: modifierFlags,
                timestamp: baseTime + Double(step) * 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: step * 2,
                clickCount: step,
                pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: windowPoint,
                modifierFlags: modifierFlags,
                timestamp: baseTime + Double(step) * 0.01 + 0.005,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: step * 2 + 1,
                clickCount: step,
                pressure: 0
            )!
            bridge.monitor.consider(down)
            webView.mouseDown(with: down)
            bridge.monitor.consider(up)
            webView.mouseUp(with: up)
        }
    }

    static func dispatchDrag(
        from start: NSPoint,
        to end: NSPoint,
        initialClickCount: Int = 1,
        in window: NSWindow,
        webView: WKWebView,
        bridge: AgentPaneCopyOnSelectBridge
    ) async {
        let baseTime = ProcessInfo.processInfo.systemUptime
        if initialClickCount > 1 {
            for step in 1..<initialClickCount {
                let down = NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: start,
                    modifierFlags: [],
                    timestamp: baseTime + Double(step - 1) * 0.01,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 90 + step * 2,
                    clickCount: step,
                    pressure: 1
                )!
                let up = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: start,
                    modifierFlags: [],
                    timestamp: baseTime + Double(step - 1) * 0.01 + 0.005,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 91 + step * 2,
                    clickCount: step,
                    pressure: 0
                )!
                bridge.monitor.consider(down)
                webView.mouseDown(with: down)
                bridge.monitor.consider(up)
                webView.mouseUp(with: up)
            }
        }

        let dragStartTime = baseTime + Double(initialClickCount) * 0.01
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: start,
            modifierFlags: [],
            timestamp: dragStartTime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 100,
            clickCount: initialClickCount,
            pressure: 1
        )!
        bridge.monitor.consider(down)
        webView.mouseDown(with: down)

        for i in 1...5 {
            let t = CGFloat(i) / 5.0
            let pt = NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: pt,
                modifierFlags: [],
                timestamp: dragStartTime + Double(i) * 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 100 + i,
                clickCount: initialClickCount,
                pressure: 1
            )!
            webView.mouseDragged(with: drag)
        }

        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: end,
            modifierFlags: [],
            timestamp: dragStartTime + 0.08,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 110,
            clickCount: initialClickCount,
            pressure: 0
        )!
        bridge.monitor.consider(up)
        webView.mouseUp(with: up)
    }

    static func vendoredPierreDiffsBundleURL() -> URL? {
        let vendorDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents/skills/cmux-agent-pane/scripts/vendor")
        guard let entries = try? FileManager.default.contentsOfDirectory(at: vendorDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return entries
            .filter { $0.lastPathComponent.hasPrefix("pierre-diffs-") && $0.pathExtension == "js" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
    }
}

// MARK: - Scenarios 3 & 4: Real WKWebView end-to-end selection and exclusions

@MainActor
@Suite("AgentPaneCopyOnSelectWebView", .serialized)
struct AgentPaneCopyOnSelectWebViewTests {

    private static let fixtureHTML = """
    <!doctype html>
    <html><head><meta charset="utf-8"><style>
      body { font: 16px/1.6 -apple-system, sans-serif; margin: 20px; }
      pre { font: 14px/1.5 Menlo, monospace; white-space: pre-wrap; margin: 12px 0; }
      .noselect { user-select: none; -webkit-user-select: none; padding: 4px; }
      .spacer { height: 24px; }
      .ctrl { display: inline-block; padding: 2px 6px; margin-right: 6px; }
    </style></head><body>
      <p id="para">First <span id="w1">alphaToken</span> and <span id="w2">betaToken</span> inside one paragraph.</p>
      <pre id="code"><span id="pre1">echo hello-from-pre</span>
    <span id="pre2">    let indentedLine = 2</span></pre>
      <p id="linkpara"><span id="beforelink">before</span> <a id="reallink" href="#section-1">linkone linktwo</a> after</p>
      <p><button id="btn" type="button">Record</button> <label id="lbl" for="inp">Scratch</label> <input id="inp" value="replaceMeText"> <select id="sel"><option>selectOpt</option></select></p>
      <p><span id="rbtn" class="ctrl" role="button">roleBtn</span> <span id="rchk" class="ctrl" role="checkbox">roleChk</span> <span id="rsw" class="ctrl" role="switch">roleSw</span></p>
      <p><textarea id="ta">textareaWord</textarea></p>
      <div id="ce" contenteditable="true">editableWord</div>
      <div id="tb" role="textbox" tabindex="0">textboxWord</div>
      <div id="unsel" class="noselect">unselectableLabel</div>
      <div id="blank" class="spacer">      </div>
      <div id="shadow-host"></div>
      <iframe id="sub" width="320" height="50" srcdoc="<html><body style='margin:6px;font:16px sans-serif'><span id='ifw'>iframeWord</span></body></html>"></iframe>
      <script>
        const host = document.getElementById('shadow-host');
        const root = host.attachShadow({ mode: 'open' });
        root.innerHTML = `
          <style>
            .row { display: flex; font: 14px/1.5 Menlo, monospace; white-space: pre; }
            .ln, .mark { user-select: none; -webkit-user-select: none; padding-right: 6px; }
          </style>
          <div class="row"><span class="ln">10</span><span class="mark">+</span><span id="sd1">    let shadowAlpha = 1</span></div>
          <div class="row"><span class="ln">11</span><span class="mark">+</span><span id="sd2">    let shadowBeta = 2</span></div>
          <div><input id="sd-input" value="shadowEditable"></div>
        `;
      </script>
    </body></html>
    """

    @Test("double-click, triple-click, multi-click drags, indented pre, open Shadow DOM, drag across <a href>, Shift+click, drag outside webView, and iframe copy cleanly")
    func endToEndSelectionCopies() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makeAgentPane()
            defer { pane.close() }
            let window = AgentPaneCopyTestHelper.mountInWindow(pane.webView)
            defer { window.close() }

            let page = try await AgentPaneCopyTestHelper.loadFileHTML(Self.fixtureHTML, into: pane.webView)
            defer { page.cleanup() }
            let bridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))

            let w1Pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('w1').getBoundingClientRect()", in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchClick(at: w1Pt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "double-click word copy") { host.writes.count == 1 }
            #expect(host.writes.last == "alphaToken")
            #expect(host.confirmationCount == 1)

            host.reset()
            await AgentPaneCopyTestHelper.dispatchClick(at: w1Pt, clickCount: 3, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "triple-click paragraph copy") {
                host.writes.last?.contains("inside one paragraph.") == true
            }
            let paraText = try #require(host.writes.last)
            #expect(paraText == "First alphaToken and betaToken inside one paragraph.")
            #expect(!paraText.hasSuffix("\n"))

            host.reset()
            let pre1Pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('pre1').getBoundingClientRect()", in: pane.webView)
            let pre2Pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('pre2').getBoundingClientRect()", in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchClick(at: pre2Pt, clickCount: 3, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "triple-click indented pre line") {
                host.writes.last?.contains("indentedLine") == true
            }
            #expect(host.writes.last == "    let indentedLine = 2")

            host.reset()
            let w2Pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('w2').getBoundingClientRect()", in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchDrag(from: w1Pt, to: w2Pt, initialClickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "double-click+drag word-wise selection") {
                host.writes.last?.contains("betaToken") == true
            }
            let doubleDrag = try #require(host.writes.last)
            #expect(doubleDrag == "alphaToken and betaToken")

            host.reset()
            await AgentPaneCopyTestHelper.dispatchDrag(from: pre1Pt, to: pre2Pt, initialClickCount: 3, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "triple-click+drag multi-line selection") {
                host.writes.last?.contains("hello-from-pre") == true && host.writes.last?.contains("indentedLine") == true
            }
            let tripleDrag = try #require(host.writes.last)
            #expect(tripleDrag == "echo hello-from-pre\n    let indentedLine = 2")

            host.reset()
            let sd1Pt = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('shadow-host').shadowRoot.getElementById('sd1').getBoundingClientRect()",
                in: pane.webView
            )
            await AgentPaneCopyTestHelper.dispatchClick(at: sd1Pt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "shadow DOM double-click") { !host.writes.isEmpty }
            let sdWord = try #require(host.writes.last)
            #expect(!sdWord.contains("10") && !sdWord.contains("+"))

            host.reset()
            await AgentPaneCopyTestHelper.dispatchClick(at: sd1Pt, clickCount: 3, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "shadow DOM triple-click") {
                host.writes.last?.contains("shadowAlpha") == true
            }
            #expect(host.writes.last == "    let shadowAlpha = 1")

            host.reset()
            let sdStart = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('shadow-host').shadowRoot.getElementById('sd1').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.05
            )
            let sdEnd = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('shadow-host').shadowRoot.getElementById('sd2').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.98
            )
            await AgentPaneCopyTestHelper.dispatchDrag(from: sdStart, to: sdEnd, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "shadow DOM 2-line drag") {
                host.writes.last?.contains("shadowBeta") == true
            }
            let sdDrag = try #require(host.writes.last)
            #expect(sdDrag.contains("shadowAlpha") && sdDrag.contains("shadowBeta"))
            #expect(!sdDrag.contains("10") && !sdDrag.contains("11") && !sdDrag.contains("+"))

            host.reset()
            let linkDragStart = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('beforelink').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.05
            )
            let linkDragEnd = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('reallink').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.95
            )
            await AgentPaneCopyTestHelper.dispatchDrag(from: linkDragStart, to: linkDragEnd, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "drag across <a href>") { !host.writes.isEmpty }
            let linkText = try #require(host.writes.last)
            #expect(linkText.contains("linkone"))

            host.reset()
            let w1Start = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('w1').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.05
            )
            let w2End = try await AgentPaneCopyTestHelper.webPoint(
                for: "document.getElementById('w2').getBoundingClientRect()",
                in: pane.webView, xFraction: 0.98
            )
            await AgentPaneCopyTestHelper.dispatchClick(at: w1Start, clickCount: 1, in: window, webView: pane.webView, bridge: bridge)
            try await Task.sleep(nanoseconds: 60_000_000)
            await AgentPaneCopyTestHelper.dispatchClick(at: w2End, clickCount: 1, modifierFlags: [.shift], in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "Shift+click extended selection") { !host.writes.isEmpty }
            let shiftText = try #require(host.writes.last)
            #expect(shiftText.contains("alphaToken") && shiftText.contains("betaToken"))

            host.reset()
            let outsideEnd = NSPoint(x: -20, y: w1Start.y)
            await AgentPaneCopyTestHelper.dispatchDrag(from: w2End, to: outsideEnd, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "drag release outside webView") { !host.writes.isEmpty }
            #expect(host.writes.last?.contains("alphaToken") == true)

            host.reset()
            let iframePt = try await AgentPaneCopyTestHelper.webPoint(
                for: """
                (() => {
                  const f = document.getElementById('sub');
                  const fr = f.getBoundingClientRect();
                  const sr = f.contentDocument.getElementById('ifw').getBoundingClientRect();
                  return { left: fr.left + sr.left, top: fr.top + sr.top, width: sr.width, height: sr.height };
                })()
                """,
                in: pane.webView
            )
            await AgentPaneCopyTestHelper.dispatchClick(at: iframePt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "iframe double-click copy") { !host.writes.isEmpty }
            #expect(host.writes.last == "iframeWord")
            #expect(host.confirmationCount == 1)
        }
    }

    @Test("real vendored @pierre/diffs renders open Shadow DOM whose double-click, triple-click, and drag copy clean code")
    func realPierreDiffsCopiesCleanly() async throws {
        let vendorPath = try #require(
            AgentPaneCopyTestHelper.vendoredPierreDiffsBundleURL(),
            "Expected vendored pierre-diffs-*.js bundle under ~/.agents/skills/cmux-agent-pane/scripts/vendor/"
        )

        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makeAgentPane()
            defer { pane.close() }
            let window = AgentPaneCopyTestHelper.mountInWindow(pane.webView)
            defer { window.close() }

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-155-pierre-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let localJS = folder.appendingPathComponent("pierre.js")
            try FileManager.default.copyItem(at: vendorPath, to: localJS)

            let html = """
            <!doctype html>
            <html><head><meta charset="utf-8"></head><body>
            <div id="mount"></div>
            <script src="pierre.js"></script>
            <script>
              (function () {
                var P = window.PierreDiffs;
                var patch = [
                  'diff --git a/demo.swift b/demo.swift',
                  '--- a/demo.swift',
                  '+++ b/demo.swift',
                  '@@ -1,3 +1,4 @@',
                  ' func demo() {',
                  '-    let oldToken = 1',
                  '+    let newToken = 2',
                  '+    let addedLine = 3',
                  ' }',
                  ''
                ].join('\\n');
                var files = P.parsePatchFiles(patch);
                var fileDiff = files[0].files[0];
                fileDiff.lang = P.langOf(fileDiff.name);
                var mount = document.getElementById('mount');
                var fd = new P.FileDiff({
                  diffStyle: 'unified',
                  diffIndicators: 'classic',
                  themeType: 'light',
                  overflow: 'wrap',
                  preferredHighlighter: 'shiki-js',
                });
                fd.render({ fileDiff: fileDiff, containerWrapper: mount });
                window.__diffReady = function () {
                  var c = mount.firstElementChild;
                  var r = c && c.shadowRoot;
                  return Boolean(r && r.querySelector('[data-line-type]'));
                };
              })();
            </script>
            </body></html>
            """
            let url = folder.appendingPathComponent("diff.html")
            try html.write(to: url, atomically: true, encoding: .utf8)
            pane.webView.loadFileURL(url, allowingReadAccessTo: folder)
            try await AgentPaneCopyTestHelper.waitUntilLoaded(pane.webView, expecting: url)

            var ready = false
            for _ in 0..<80 {
                let flag = try await pane.webView.callAsyncJavaScript("return Boolean(window.__diffReady && window.__diffReady());", arguments: [:], in: nil, contentWorld: .page) as? Bool
                if flag == true { ready = true; break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            try #require(ready, "@pierre/diffs never finished rendering")
            let bridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))

            func tokenRectJS(_ needle: String) -> String {
                """
                (() => {
                  const host = document.getElementById('mount')?.firstElementChild;
                  const root = host && host.shadowRoot;
                  if (!root) return null;
                  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
                  let node;
                  while ((node = walker.nextNode())) {
                    const idx = node.textContent.indexOf('\(needle)');
                    if (idx >= 0) {
                      const range = document.createRange();
                      range.setStart(node, idx);
                      range.setEnd(node, idx + '\(needle)'.length);
                      return range.getBoundingClientRect();
                    }
                  }
                  return null;
                })()
                """
            }
            let tokenPt = try await AgentPaneCopyTestHelper.webPoint(for: tokenRectJS("newToken"), in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchClick(at: tokenPt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "pierre-diffs double-click") { !host.writes.isEmpty }
            #expect(host.writes.last == "newToken")

            host.reset()
            await AgentPaneCopyTestHelper.dispatchClick(at: tokenPt, clickCount: 3, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "pierre-diffs triple-click") {
                host.writes.last?.contains("let newToken = 2") == true
            }
            #expect(host.writes.last == "    let newToken = 2")

            host.reset()
            let addedPt = try await AgentPaneCopyTestHelper.webPoint(for: tokenRectJS("addedLine"), in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchDrag(
                from: NSPoint(x: tokenPt.x - 10, y: tokenPt.y),
                to: NSPoint(x: addedPt.x + 25, y: addedPt.y),
                in: window,
                webView: pane.webView,
                bridge: bridge
            )
            await AgentPaneCopyTestHelper.waitForCondition(description: "pierre-diffs 2-line drag") { !host.writes.isEmpty }
            let dragged = try #require(host.writes.last)
            #expect(dragged.contains("newToken"))
            #expect(dragged.contains("addedLine"))
            #expect(!dragged.contains("+"))
            #expect(!dragged.contains("\t"))
        }
    }

    @Test("exclusions: editable fields, Shadow DOM input, controls, stale-selection clicks/double-clicks, whitespace, collapse, and Cmd+C produce zero copies")
    func exclusionsNeverCopy() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makeAgentPane()
            defer { pane.close() }
            let window = AgentPaneCopyTestHelper.mountInWindow(pane.webView)
            defer { window.close() }

            let page = try await AgentPaneCopyTestHelper.loadFileHTML(Self.fixtureHTML, into: pane.webView)
            defer { page.cleanup() }
            let bridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))

            let editableExprs = [
                "document.getElementById('inp').getBoundingClientRect()",
                "document.getElementById('sel').getBoundingClientRect()",
                "document.getElementById('ta').getBoundingClientRect()",
                "document.getElementById('ce').getBoundingClientRect()",
                "document.getElementById('tb').getBoundingClientRect()",
                "document.getElementById('shadow-host').shadowRoot.getElementById('sd-input').getBoundingClientRect()",
            ]
            // Settle after every click so a later mousedown cannot cancel the prior click's setTimeout(0) via gestureId.
            for expr in editableExprs {
                let pt = try await AgentPaneCopyTestHelper.webPoint(for: expr, in: pane.webView)
                await AgentPaneCopyTestHelper.dispatchClick(at: pt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
                try await Task.sleep(nanoseconds: 80_000_000)
                #expect(host.writes.isEmpty, "Editable \(expr) triggered auto-copy: \(host.writes)")
            }
            let inpStart = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('inp').getBoundingClientRect()", in: pane.webView, xFraction: 0.1)
            let inpEnd = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('inp').getBoundingClientRect()", in: pane.webView, xFraction: 0.8)
            await AgentPaneCopyTestHelper.dispatchDrag(from: inpStart, to: inpEnd, in: window, webView: pane.webView, bridge: bridge)
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(host.writes.isEmpty)
            #expect(host.confirmationCount == 0)

            // Seed a real selection ("alphaToken") before each stale-selection check so an earlier click
            // (e.g. clicking <label for="inp">) cannot collapse the selection and hide a broken selChanged or control guard.
            let w1Pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('w1').getBoundingClientRect()", in: pane.webView)
            @MainActor func seedLiveSelection() async throws {
                host.reset()
                await AgentPaneCopyTestHelper.dispatchClick(at: w1Pt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
                await AgentPaneCopyTestHelper.waitForCondition(description: "seed selection before stale check") { host.writes == ["alphaToken"] }
                let selected = try await pane.webView.callAsyncJavaScript("return window.getSelection().toString();", arguments: [:], in: nil, contentWorld: .page) as? String
                try #require(selected == "alphaToken", "Expected live selection before stale-selection click, got \(String(describing: selected))")
                host.reset()
            }

            let btnPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('btn').getBoundingClientRect()", in: pane.webView)
            let lblPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('lbl').getBoundingClientRect()", in: pane.webView)
            let rbtnPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('rbtn').getBoundingClientRect()", in: pane.webView)
            let rchkPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('rchk').getBoundingClientRect()", in: pane.webView)
            let rswPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('rsw').getBoundingClientRect()", in: pane.webView)
            let linkPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('reallink').getBoundingClientRect()", in: pane.webView)
            let unselPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('unsel').getBoundingClientRect()", in: pane.webView)
            let blankPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('blank').getBoundingClientRect()", in: pane.webView)

            // Covers pane.py outline rows (<a href>) and user-select:none blocks while "alphaToken" stays highlighted.
            let staleCases: [(String, NSPoint, Int)] = [
                ("user-select:none 2x", unselPt, 2),
                ("<a href> 2x", linkPt, 2),
                ("<a href> 1x", linkPt, 1),
                ("<button> 1x", btnPt, 1),
                ("<button> 2x", btnPt, 2),
                ("<label> 2x", lblPt, 2),
                ("[role=button] 2x", rbtnPt, 2),
                ("[role=checkbox] 2x", rchkPt, 2),
                ("[role=switch] 2x", rswPt, 2),
                ("blank whitespace 2x", blankPt, 2),
            ]
            for (label, pt, clicks) in staleCases {
                try await seedLiveSelection()
                await AgentPaneCopyTestHelper.dispatchClick(at: pt, clickCount: clicks, in: window, webView: pane.webView, bridge: bridge)
                try await Task.sleep(nanoseconds: 100_000_000)
                #expect(host.writes.isEmpty, "\(label) triggered auto-copy: \(host.writes)")
                #expect(host.confirmationCount == 0, "\(label) triggered copy confirmation")
            }

            try await seedLiveSelection()
            let cmdC = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "c",
                charactersIgnoringModifiers: "c",
                isARepeat: false,
                keyCode: 8
            )!
            pane.webView.keyDown(with: cmdC)
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(host.writes.isEmpty, "Cmd+C triggered auto-copy: \(host.writes)")
            #expect(host.confirmationCount == 0)

            try await seedLiveSelection()
            let collapsePt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('para').getBoundingClientRect()", in: pane.webView, xFraction: 0.99)
            await AgentPaneCopyTestHelper.dispatchClick(at: collapsePt, clickCount: 1, in: window, webView: pane.webView, bridge: bridge)
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(host.writes.isEmpty, "Unexpected auto-copy writes: \(host.writes)")
            #expect(host.confirmationCount == 0)
        }
    }
}

// MARK: - Scenario 5: Security isolation, Agent Pane scoping, rebind idempotency, and popup safety

@MainActor
@Suite("AgentPaneCopyOnSelectWiring", .serialized)
struct AgentPaneCopyOnSelectWiringTests {

    private static let pageHandlerProbe =
        "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(AgentPaneCopyOnSelectRules.handlerName))"

    private func copyScriptCount(on webView: WKWebView) -> Int {
        webView.configuration.userContentController.userScripts.filter {
            AgentPaneCopyOnSelectRules.isCopyOnSelectScript(source: $0.source)
        }.count
    }

    @Test("plain and Figma browser panes never receive the copy bridge or userScript")
    func nonAgentPanesStayClean() async throws {
        let plain = AgentPaneCopyTestHelper.makePane()
        defer { plain.close() }
        #expect(AgentPaneCopyOnSelectBridge.bridge(on: plain.webView) == nil)
        #expect(copyScriptCount(on: plain.webView) == 0)

        let figma = AgentPaneCopyTestHelper.makePane()
        defer { figma.close() }
        figma.ownerTerminalSurfaceId = UUID()
        #expect(AgentPaneCopyOnSelectBridge.bridge(on: figma.webView) == nil)
        #expect(copyScriptCount(on: figma.webView) == 0)
    }

    @Test("page world cannot see the handler and synthetic MouseEvents trigger zero copies")
    func contentWorldIsolationBlocksPageScripts() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makeAgentPane()
            defer { pane.close() }
            let page = try await AgentPaneCopyTestHelper.loadFileHTML("<html><body><p id='p'>secretToken</p></body></html>", into: pane.webView)
            defer { page.cleanup() }

            let handlerType = try await pane.webView.callAsyncJavaScript(
                "return \(Self.pageHandlerProbe);",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? String
            #expect(handlerType == "undefined")

            let bridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))
            bridge.monitor.notePointerUp(at: bridge.now())

            _ = try await pane.webView.callAsyncJavaScript(
                """
                const p = document.getElementById('p');
                const r = document.createRange();
                r.selectNodeContents(p);
                const s = window.getSelection();
                s.removeAllRanges();
                s.addRange(r);
                p.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, button: 0, detail: 2 }));
                document.dispatchEvent(new Event('selectionchange'));
                p.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, button: 0, detail: 2 }));
                return true;
                """,
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            try await Task.sleep(nanoseconds: 150_000_000)
            #expect(host.writes.isEmpty)
            #expect(host.confirmationCount == 0)
        }
    }

    @Test("promotion, idempotent rebind, squatter replacement, navigation reapply, demotion, teardown, and neighbor preservation")
    func lifecycleAndNeighborPreservation() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            final class Squatter: NSObject, WKScriptMessageHandler {
                func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
            }
            let pane = AgentPaneCopyTestHelper.makePane()
            defer { pane.close() }
            pane.webView.configuration.userContentController.add(
                Squatter(),
                contentWorld: AgentPaneCopyOnSelectBridge.contentWorld,
                name: AgentPaneCopyOnSelectRules.handlerName
            )

            pane.ownedKind = .agentPane
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView) == nil)
            pane.ownerTerminalSurfaceId = UUID()
            let firstBridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))
            #expect(firstBridge.monitor.isRunning)
            #expect(copyScriptCount(on: pane.webView) == 1)

            for _ in 0..<4 {
                pane.applyBrowserThemeModeIfNeeded()
                pane.applyAgentPaneCopyOnSelectIfNeeded()
            }
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView) === firstBridge)
            #expect(copyScriptCount(on: pane.webView) == 1)
            #expect(AgentPaneRecordBridge.bridge(on: pane.webView) != nil)

            let window = AgentPaneCopyTestHelper.mountInWindow(pane.webView)
            defer { window.close() }
            let page = try await AgentPaneCopyTestHelper.loadFileHTML("<html><body><p><span id='w'>reapplyWord</span></p></body></html>", into: pane.webView)
            defer { page.cleanup() }
            pane.applyAgentPaneCopyOnSelectAfterNavigationFinish(on: pane.webView)
            pane.applyAgentPaneCopyOnSelectAfterNavigationFinish(on: pane.webView)
            try await Task.sleep(nanoseconds: 60_000_000)

            let pt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('w').getBoundingClientRect()", in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchClick(at: pt, clickCount: 2, in: window, webView: pane.webView, bridge: firstBridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "single copy after reapply") { host.writes.count == 1 }
            try await Task.sleep(nanoseconds: 100_000_000)
            #expect(host.writes == ["reapplyWord"])

            let existingScript = WKUserScript(source: "/* neighbor-script */", injectionTime: .atDocumentStart, forMainFrameOnly: true)
            pane.webView.configuration.userContentController.addUserScript(existingScript)
            pane.ownedKind = nil
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView) == nil)
            #expect(!firstBridge.monitor.isRunning)
            #expect(copyScriptCount(on: pane.webView) == 0)
            #expect(pane.webView.configuration.userContentController.userScripts.contains(where: { $0.source == "/* neighbor-script */" }))

            pane.ownedKind = .agentPane
            let secondBridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))
            #expect(secondBridge.monitor.isRunning)
            let oldWebView = pane.webView
            pane.tearDownWebViewBeforeReplacement(oldWebView, reason: "test-teardown")
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: oldWebView) == nil)
            #expect(!secondBridge.monitor.isRunning)
            #expect(copyScriptCount(on: oldWebView) == 0)
        }
    }

    @Test("promoting an already-loaded page with an iframe activates main frame immediately and activates iframe on reload")
    func alreadyLoadedIframePromotion() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makePane()
            defer { pane.close() }
            let window = AgentPaneCopyTestHelper.mountInWindow(pane.webView)
            defer { window.close() }

            let html = """
            <html><body style="font:16px sans-serif;margin:16px">
              <p><span id="mainw">promotedWord</span></p>
              <iframe id="sub" width="240" height="50" srcdoc="<html><body style='margin:6px;font:16px sans-serif'><span id='ifw'>subWord</span></body></html>"></iframe>
            </body></html>
            """
            let page = try await AgentPaneCopyTestHelper.loadFileHTML(html, into: pane.webView)
            defer { page.cleanup() }
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView) == nil)

            pane.ownerTerminalSurfaceId = UUID()
            pane.ownedKind = .agentPane
            try await Task.sleep(nanoseconds: 100_000_000)
            let bridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))

            let mainPt = try await AgentPaneCopyTestHelper.webPoint(for: "document.getElementById('mainw').getBoundingClientRect()", in: pane.webView)
            await AgentPaneCopyTestHelper.dispatchClick(at: mainPt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "promoted main-frame double-click") { host.writes == ["promotedWord"] }

            host.reset()
            pane.webView.loadFileURL(page.url, allowingReadAccessTo: page.folder)
            try await AgentPaneCopyTestHelper.waitUntilLoaded(pane.webView, expecting: page.url)

            let iframePt = try await AgentPaneCopyTestHelper.webPoint(
                for: """
                (() => {
                  const f = document.getElementById('sub');
                  const fr = f.getBoundingClientRect();
                  const sr = f.contentDocument.getElementById('ifw').getBoundingClientRect();
                  return { left: fr.left + sr.left, top: fr.top + sr.top, width: sr.width, height: sr.height };
                })()
                """,
                in: pane.webView
            )
            await AgentPaneCopyTestHelper.dispatchClick(at: iframePt, clickCount: 2, in: window, webView: pane.webView, bridge: bridge)
            await AgentPaneCopyTestHelper.waitForCondition(description: "reloaded iframe double-click") { host.writes == ["subWord"] }
        }
    }

    @Test("popup sharing userContentController cannot trigger copies or uninstall the opener bridge")
    func popupIsolationAndUninstallSafety() async throws {
        try await AgentPaneCopyTestHelper.withFakeHost { host in
            let pane = AgentPaneCopyTestHelper.makeAgentPane()
            defer { pane.close() }
            let openerBridge = try #require(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView))

            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: pane.webView.configuration)
            let popupWindow = AgentPaneCopyTestHelper.mountInWindow(popup, size: NSSize(width: 400, height: 300))
            defer { popupWindow.close() }

            let page = try await AgentPaneCopyTestHelper.loadFileHTML("<html><body><p id='pw'>popupWord</p></body></html>", into: popup)
            defer { page.cleanup() }
            openerBridge.monitor.notePointerUp(at: openerBridge.now())
            _ = try await popup.callAsyncJavaScript(
                """
                window.webkit.messageHandlers.\(AgentPaneCopyOnSelectRules.handlerName).postMessage({
                  action: "\(AgentPaneCopyOnSelectRules.action)",
                  text: "popupWord",
                  clickCount: 2
                });
                return true;
                """,
                arguments: [:],
                in: nil,
                contentWorld: AgentPaneCopyOnSelectBridge.contentWorld
            )
            try await Task.sleep(nanoseconds: 150_000_000)
            #expect(host.writes.isEmpty)

            AgentPaneCopyOnSelectBridge.uninstall(from: popup)
            #expect(AgentPaneCopyOnSelectBridge.bridge(on: pane.webView) === openerBridge)
            #expect(openerBridge.monitor.isRunning)
            #expect(copyScriptCount(on: pane.webView) == 1)
        }
    }
}

// MARK: - Scenario 6: Browser-slot confirmation overlay lifecycle

@MainActor
@Suite("AgentPaneCopyOnSelectOverlay", .serialized)
struct AgentPaneCopyOnSelectOverlayTests {

    @Test("slot mounts one non-interactive capsule sized to linkHoverIndicatorFrame, layers above webView/hover and below search, and hides on swap or slot hide")
    func slotOverlayLifecycleAndLayering() throws {
        let slot = WindowBrowserSlotView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let webView1 = WKWebView(frame: NSRect(x: 0, y: 120, width: 400, height: 180), configuration: WKWebViewConfiguration())
        let webView2 = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())

        // Simulate docked bottom Web Inspector leaving webView1 in the top 180 pt.
        slot.addSubview(webView1)
        slot.pinHostedWebView(webView1)
        webView1.frame = NSRect(x: 0, y: 120, width: 400, height: 180)

        slot.setLinkHoverURL("https://example.com", from: .pointer)
        slot.setSearchOverlay(BrowserPortalSearchOverlayConfiguration(
            panelId: UUID(),
            searchState: BrowserSearchState(),
            focusRequestGeneration: 0,
            canApplyFocusRequest: { _ in false },
            onNext: {},
            onPrevious: {},
            onClose: {},
            onFieldDidFocus: {}
        ))

        slot.showCopyConfirmation()
        let first = try #require(slot.copyConfirmationView)
        #expect(!first.isHidden)
        #expect(!first.acceptsFirstResponder)
        #expect(first.hitTest(NSPoint(x: 200, y: 20)) == nil)
        #expect(first.frame == NSRect(x: 0, y: 120, width: 400, height: 180))

        slot.showCopyConfirmation()
        #expect(slot.copyConfirmationView === first)
        #expect(slot.subviews.filter { $0 is TerminalCopyConfirmationView }.count == 1)

        let subviews = slot.subviews
        let webIdx = try #require(subviews.firstIndex(where: { $0 === webView1 }))
        let hoverIdx = try #require(subviews.firstIndex(where: { $0 is LinkHoverIndicatorView }))
        let copyIdx = try #require(subviews.firstIndex(where: { $0 === first }))
        let searchIdx = try #require(subviews.firstIndex(where: { NSStringFromClass(type(of: $0)).contains("BrowserSearchOverlay") }))
        #expect(webIdx < hoverIdx)
        #expect(hoverIdx < copyIdx)
        #expect(copyIdx < searchIdx)

        slot.addSubview(webView2)
        slot.pinHostedWebView(webView2)
        #expect(first.isHidden)
        #expect(first.superview === slot)

        slot.showCopyConfirmation()
        #expect(!first.isHidden)
        slot.isHidden = true
        #expect(first.isHidden)
    }

    @Test("Reduce Motion is scoped strictly to the browser slot and never alters terminal confirmation views")
    func reduceMotionScopedToBrowserSlot() throws {
        let slot = WindowBrowserSlotView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        slot.showCopyConfirmation()
        let browserCapsule = try #require(slot.copyConfirmationView)
        browserCapsule.reduceMotionProvider = { true }
        #expect(browserCapsule.effectiveFadeInDuration == 0)
        #expect(browserCapsule.effectiveFadeOutDuration == 0)

        browserCapsule.reduceMotionProvider = { false }
        #expect(browserCapsule.effectiveFadeInDuration > 0)
        #expect(browserCapsule.effectiveFadeOutDuration > 0)

        let terminalCapsule = TerminalCopyConfirmationView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        terminalCapsule.reduceMotionProvider = { true }
        #expect(terminalCapsule.effectiveFadeInDuration > 0)
        #expect(terminalCapsule.effectiveFadeOutDuration > 0)
    }

    @Test("fullscreen hold (#cm-143): showing and hiding confirmation never removes the subview")
    func fullscreenSafetyNeverRemovesSubview() throws {
        let slot = WindowBrowserSlotView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        slot.overlayHoldProbeForTesting = { true }

        slot.showCopyConfirmation()
        let capsule = try #require(slot.copyConfirmationView)
        #expect(capsule.superview === slot)
        #expect(!capsule.isHidden)

        slot.hideCopyConfirmation()
        #expect(capsule.superview === slot)
        #expect(capsule.isHidden)
    }
}
