import AppKit
import CmuxBrowser
import CmuxFoundation
import CmuxSettings
import CmuxTerminal
import CmuxTerminalCore
import Foundation
import Network
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// cmux-rbf #cm-150: behavioral tests for browser optical pinch magnification,
// context-menu hit-testing under optical zoom, View menu / Cmd+0 / Shift+Cmd+0
// window-Dock parity, and live WebKit navigation / reload / restore sync.

private final class OpticalZoomTestHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "cmux.test.optical-zoom-http-server")
    private(set) var port: UInt16 = 0
    private var slowRequestCount = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3.0) == .success, let port = listener.port?.rawValue else {
            throw NSError(domain: "OpticalZoomTestHTTPServer", code: 1)
        }
        self.port = port
    }

    func url(path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self, error == nil else {
                connection.cancel()
                return
            }
            var next = buffer
            if let data { next.append(data) }
            guard let text = String(data: next, encoding: .utf8), text.contains("\r\n\r\n") else {
                self.receive(on: connection, buffer: next)
                return
            }
            let firstLine = text.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            if path.hasPrefix("/slow") {
                self.sendSlowHTML(on: connection)
            } else if path.hasPrefix("/b") {
                self.sendHTML(
                    """
                    <!doctype html><html><body style="margin:0;width:1600px;height:1600px;">
                    <h1 id="page-b">Page B</h1>
                    </body></html>
                    """,
                    on: connection
                )
            } else {
                self.sendHTML(
                    """
                    <!doctype html><html><body style="margin:0;width:2400px;height:2400px;">
                    <div id="grid" style="position:relative;width:2400px;height:2400px;">
                      <a id="target-both" href="http://127.0.0.1:\(self.port)/b"
                         style="position:absolute;left:85px;top:55px;width:24px;height:24px;display:block;background:#2563eb;">B</a>
                      <a id="target-pz" href="http://127.0.0.1:\(self.port)/wrong"
                         style="position:absolute;left:180px;top:115px;width:24px;height:24px;display:block;background:#dc2626;">P</a>
                      <a id="target-scrolled" href="http://127.0.0.1:\(self.port)/scrolled"
                         style="position:absolute;left:385px;top:455px;width:24px;height:24px;display:block;background:#16a34a;">S</a>
                    </div></body></html>
                    """,
                    on: connection
                )
            }
        }
    }

    private func sendHTML(_ html: String, on connection: NWConnection) {
        let body = Data(html.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func sendSlowHTML(on connection: NWConnection) {
        slowRequestCount += 1
        let loadID = slowRequestCount
        let headChunk = """
        <!doctype html><html><body data-load-id="\(loadID)" style="margin:0;width:2400px;height:2400px;">
        <div id="slow-head" style="height:2400px;">Slow page head #\(loadID)</div>
        """
        let tailChunk = "<div id=\"slow-tail\">Slow page tail</div></body></html>"
        let totalLength = Data(headChunk.utf8).count + Data(tailChunk.utf8).count
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(totalLength)\r\nConnection: close\r\n\r\n"
        var first = Data(header.utf8)
        first.append(Data(headChunk.utf8))
        connection.send(content: first, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                connection.cancel()
                return
            }
            self.queue.asyncAfter(deadline: .now() + 1.4) {
                connection.send(content: Data(tailChunk.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        })
    }
}

@MainActor
private enum OpticalZoomTestHelpers {
    static func mountInWindow(_ view: NSView, size: NSSize = NSSize(width: 600, height: 400)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.layoutIfNeeded()
        return window
    }

    static func waitForCondition(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(25),
        _ predicate: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if predicate() { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return predicate()
    }

    static func waitForAsyncCondition(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(40),
        _ predicate: @MainActor () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return await predicate()
    }

    static func visualViewportScale(in webView: WKWebView) async -> Double? {
        guard let raw = try? await webView.evaluateJavaScript("window.visualViewport ? window.visualViewport.scale : 1") else {
            return nil
        }
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        return raw as? Double
    }

    static func scrollPosition(in webView: WKWebView) async -> CGPoint? {
        guard let raw = try? await webView.evaluateJavaScript("[window.scrollX, window.scrollY]") as? [NSNumber],
              raw.count == 2 else {
            return nil
        }
        return CGPoint(x: raw[0].doubleValue, y: raw[1].doubleValue)
    }

    static func waitForPageLoad(_ panel: BrowserPanel, pathSuffix: String) async -> Bool {
        await waitForCondition(timeout: .seconds(6)) {
            !panel.webView.isLoading && panel.webView.url?.path == pathSuffix
        }
    }
}

// MARK: - Scenario 1: Policy, shared event registry, and CmuxWebView hooks & context-menu hit-testing

private final class FakeMagnifyGestureEvent: NSEvent {
    override var type: NSEvent.EventType { .magnify }
    override var magnification: CGFloat { 0.0 }
    override var phase: NSEvent.Phase { .ended }
    override var locationInWindow: NSPoint { NSPoint(x: 100, y: 100) }
    override var timestamp: TimeInterval { 0 }
}

private func makeSyntheticAppKitEvent(
    window: NSWindow? = nil,
    locationInWindow: NSPoint = .zero
) throws -> NSEvent {
    try #require(
        NSEvent.otherEvent(
            with: .applicationDefined,
            location: locationInWindow,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        )
    )
}

@MainActor
@Suite("BrowserOpticalMagnificationPolicy")
struct BrowserOpticalMagnificationPolicyTests {
    @Test("Figma exclusion denies Figma panes and allows all other browser panes")
    func figmaExclusionRule() {
        #expect(BrowserOpticalMagnificationPolicy.allowsOpticalMagnification(isFigmaPane: false))
        #expect(!BrowserOpticalMagnificationPolicy.allowsOpticalMagnification(isFigmaPane: true))
    }

    @Test("isAdjusted respects adjustment epsilon and rejects non-finite values")
    func adjustmentEpsilonAndNonFiniteGuard() {
        #expect(!BrowserOpticalMagnificationPolicy.isAdjusted(1.0))
        #expect(!BrowserOpticalMagnificationPolicy.isAdjusted(1.00005))
        #expect(!BrowserOpticalMagnificationPolicy.isAdjusted(0.99995))
        #expect(BrowserOpticalMagnificationPolicy.isAdjusted(1.001))
        #expect(BrowserOpticalMagnificationPolicy.isAdjusted(2.0))
        #expect(!BrowserOpticalMagnificationPolicy.isAdjusted(.nan))
        #expect(!BrowserOpticalMagnificationPolicy.isAdjusted(.infinity))
    }

    @Test("syncedMagnification returns target only for magnified finite scales above current within upper bound, never downgrading")
    func syncedMagnificationRules() {
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 2.0) == 2.0)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.5, visualViewportScale: 2.0) == 2.0)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 10.0) == 10.0)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 10.01) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 100.0) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 2.0, visualViewportScale: 1.0) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 2.0, visualViewportScale: 1.5) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 2.0, visualViewportScale: 2.00001) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 1.0) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: 0.5) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: .nan) == nil)
        #expect(BrowserOpticalMagnificationPolicy.syncedMagnification(current: 1.0, visualViewportScale: .infinity) == nil)
    }
}

@MainActor
@Suite("BrowserOpticalMagnificationEventRegistry", .serialized)
struct BrowserOpticalMagnificationEventRegistryTests {
    @Test("shared monitor installs once on 0->1, stays single on 1->2, and removes cleanly on 1->0")
    func sharedMonitorLifecycleIsO1AndLeakFree() {
        var installCount = 0
        var removeCount = 0
        var installedMask: NSEvent.EventTypeMask?
        let registry = BrowserOpticalMagnificationEventRegistry(
            gestureSettleDelaysNanoseconds: [0],
            navigationSettleDelayNanoseconds: 0,
            monitorInstaller: { mask, _ in
                installCount += 1
                installedMask = mask
                return NSObject()
            },
            monitorRemover: { _ in
                removeCount += 1
            }
        )

        let panelA = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com/a")!)
        let panelB = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com/b")!)
        defer {
            panelA.close()
            panelB.close()
        }

        #expect(!registry.isMonitorInstalled)
        registry.register(panel: panelA)
        #expect(registry.isMonitorInstalled)
        #expect(installCount == 1)
        #expect(installedMask == [.magnify, .smartMagnify])

        registry.register(panel: panelB)
        #expect(installCount == 1)
        #expect(registry.registeredPanelCount == 2)

        registry.unregister(panel: panelA)
        #expect(registry.isMonitorInstalled)
        #expect(removeCount == 0)

        registry.unregister(panel: panelB)
        #expect(!registry.isMonitorInstalled)
        #expect(removeCount == 1)
        #expect(registry.registeredPanelCount == 0)
    }

    @Test("unregisterIfDeallocated never evicts a newly restored live panel reusing the same panelId")
    func unregisterIfDeallocatedPreservesReusedLivePanelId() {
        var removeCount = 0
        let registry = BrowserOpticalMagnificationEventRegistry(
            gestureSettleDelaysNanoseconds: [0],
            navigationSettleDelayNanoseconds: 0,
            monitorInstaller: { _, _ in NSObject() },
            monitorRemover: { _ in removeCount += 1 }
        )

        let reusedId = UUID()
        let livePanel = BrowserPanel(id: reusedId, workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        defer { livePanel.close() }

        registry.register(panel: livePanel)
        #expect(registry.registeredPanelCount == 1)

        // Simulating a late deinit task from a prior panel with the same UUID must NOT evict livePanel.
        registry.unregisterIfDeallocated(panelId: reusedId)
        #expect(registry.isMonitorInstalled)
        #expect(registry.registeredPanelCount == 1)
        #expect(removeCount == 0)

        registry.unregister(panel: livePanel)
        #expect(!registry.isMonitorInstalled)
        #expect(removeCount == 1)
    }

    @Test("local monitor returns event untouched, hit-tests visible panels only, and triggers gesture settle")
    func localMonitorHitTestsVisiblePanelAndSettlesMenuState() async throws {
        var capturedHandler: (@MainActor (NSEvent) -> NSEvent?)?
        let registry = BrowserOpticalMagnificationEventRegistry(
            gestureSettleDelaysNanoseconds: [10_000_000],
            navigationSettleDelayNanoseconds: 10_000_000,
            monitorInstaller: { _, handler in
                capturedHandler = handler
                return NSObject()
            },
            monitorRemover: { _ in
                capturedHandler = nil
            }
        )

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        defer { panel.close() }
        panel.opticalMagnificationEventRegistry = registry
        registry.register(panel: panel)
        #expect(capturedHandler != nil)

        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: panel,
            queue: .main
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Deliver synthetic .smartMagnify inside bounds, then simulate delayed WebKit magnification update.
        let event = try makeSyntheticAppKitEvent(
            window: window,
            locationInWindow: NSPoint(x: 100, y: 100)
        )
        let returned = registry.handleLocalEvent(event, eventTypeOverride: .smartMagnify)
        #expect(returned === event)

        panel.webView.magnification = 1.8
        let notified = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(2)) {
            notifications >= 1
        }
        #expect(notified)

        // Hidden panel must be ignored.
        panel.webView.isHidden = true
        panel.webView.magnification = 1.0
        let beforeHidden = notifications
        _ = registry.handleLocalEvent(event, eventTypeOverride: .smartMagnify)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(notifications == beforeHidden)
    }
}

@MainActor
@Suite("CmuxWebView optical magnification", .serialized)
struct CmuxWebViewOpticalMagnificationTests {
    @Test("magnify and smartMagnify responder hooks trigger BrowserPanel zoom reconciliation")
    func responderHooksTriggerPanelReconciliation() throws {
        let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        defer { panel.close() }

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: panel,
            queue: .main
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let smartEvent = try makeSyntheticAppKitEvent()
        panel.webView.magnification = 1.75
        panel.webView.magnify(with: FakeMagnifyGestureEvent())
        #expect(notifications == 1)

        panel.webView.magnification = 1.0
        panel.webView.smartMagnify(with: smartEvent)
        #expect(notifications == 2)
    }
    @Test("cssViewportPoint divides by pageZoom * magnification")
    func cssViewportPointDividesByPageZoomAndMagnification() {
        _ = NSApplication.shared
        let webView = CmuxWebView(
            frame: NSRect(x: 0, y: 0, width: 600, height: 400),
            configuration: WKWebViewConfiguration(),
            host: CmuxWebViewAppHost()
        )
        webView.allowsMagnification = true
        webView.pageZoom = 1.6
        webView.magnification = 2.0

        let css = webView.cssViewportPoint(for: NSPoint(x: 320, y: 160))
        #expect(abs(css.x - 100.0) < 0.001)
        #expect(abs(css.y - 50.0) < 0.001)
    }

    @Test("live elementFromPoint resolves right-clicked link under pageZoom 1.6 and optical magnification 2.0 before and after scrolling")
    func liveElementFromPointUnderPageZoomAndOpticalMagnification() async throws {
        let server = try OpticalZoomTestHTTPServer()
        defer { server.stop() }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: server.url(path: "/a"))
        defer { panel.close() }
        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        let loaded = await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/a")
        #expect(loaded)

        panel.webView.allowsMagnification = true
        panel.webView.pageZoom = 1.6
        panel.webView.setMagnification(2.0, centeredAt: .zero)
        try? await Task.sleep(for: .milliseconds(150))

        let cmuxWebView = try #require(panel.webView as? CmuxWebView)
        // At pageZoom=1.6, magnification=2.0 -> total scale 3.2.
        // View-local point (300, 200) -> CSS (93.75, 62.5) -> inside #target-both (85..109, 55..79).
        let unScrolledCSS = cmuxWebView.cssViewportPoint(for: NSPoint(x: 300, y: 200))
        let unScrolledHit = try await panel.webView.evaluateJavaScript(
            "document.elementFromPoint(\(unScrolledCSS.x), \(unScrolledCSS.y))?.id || ''"
        ) as? String
        #expect(unScrolledHit == "target-both")

        // Scroll page to (300, 400): #target-scrolled at (385, 455) now sits at CSS viewport (85, 55) -> view-local (300, 200).
        _ = try await panel.webView.evaluateJavaScript("window.scrollTo(300, 400)")
        try? await Task.sleep(for: .milliseconds(100))
        let scrolledCSS = cmuxWebView.cssViewportPoint(for: NSPoint(x: 300, y: 200))
        let scrolledHit = try await panel.webView.evaluateJavaScript(
            "document.elementFromPoint(\(scrolledCSS.x), \(scrolledCSS.y))?.id || ''"
        ) as? String
        #expect(scrolledHit == "target-scrolled")
    }
}

// MARK: - Scenario 2: BrowserPanel, Figma exclusion, resetZoom, and Window Dock GlobalZoomAction

@MainActor
@Suite("BrowserPanel optical magnification integration", .serialized)
struct BrowserOpticalMagnificationPanelTests {
    @Test("regular BrowserPanel and Agent Pane enable allowsMagnification by default via bindWebView")
    func regularBrowserPanelEnablesOpticalMagnification() {
        let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        defer { panel.close() }
        #expect(panel.webView.allowsMagnification)

        let agentPane = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com/outie")!)
        defer { agentPane.close() }
        agentPane.ownedKind = .agentPane
        #expect(agentPane.webView.allowsMagnification)
    }

    @Test("popup-adopted BrowserPanel webView enables allowsMagnification via bindWebView")
    func popupAdoptedTabEnablesOpticalMagnification() {
        let url = URL(string: "https://example.com/popup-tab")!
        let adoptedWebView = CmuxWebView(
            frame: .zero,
            configuration: WKWebViewConfiguration(),
            host: CmuxWebViewAppHost()
        )
        #expect(!adoptedWebView.allowsMagnification)
        BrowserPanel.pendingPopupWebView = (url, adoptedWebView)
        defer { BrowserPanel.pendingPopupWebView = nil }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: url)
        defer { panel.close() }
        #expect(panel.webView === adoptedWebView)
        #expect(panel.webView.allowsMagnification)
    }

    @Test("Figma pane disables allowsMagnification, resets active optical magnification on entry, and re-enables when leaving Figma mode")
    func figmaPaneDisablesOpticalMagnificationAndResetsOnTransition() {
        let figmaURL = URL(string: "https://www.figma.com/design/ABC12345/TestFile")!
        let panel = BrowserPanel(workspaceId: UUID(), initialURL: figmaURL)
        defer { panel.close() }

        // With omnibar visible it is a regular browser tab, NOT a cmux Figma pane.
        #expect(panel.isOmnibarVisible)
        #expect(panel.webView.allowsMagnification)
        panel.webView.magnification = 2.0
        #expect(panel.isPageZoomAdjusted)

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: panel,
            queue: .main
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Hiding omnibar on a Figma URL enters cmux Figma pane mode.
        #expect(panel.setChromeVisibility(.hidden))
        #expect(panel.isFigmaPaneForHiddenUnload)
        #expect(!panel.webView.allowsMagnification)
        #expect(abs(panel.webView.magnification - 1.0) < 0.0001)
        #expect(!panel.isPageZoomAdjusted)
        #expect(notifications >= 1)

        // Showing omnibar again leaves cmux Figma pane mode and re-enables optical magnification.
        #expect(panel.setChromeVisibility(.visible))
        #expect(!panel.isFigmaPaneForHiddenUnload)
        #expect(panel.webView.allowsMagnification)
    }

    @Test("Figma preview/editor switch keeps both active and retainedFigmaPageWebView synced with Figma policy")
    func retainedFigmaPageWebViewStaysSyncedWithFigmaPolicy() throws {
        let figmaDoc = URL(string: "https://www.figma.com/design/ABC12345/TestFile")!
        let panel = BrowserPanel(
            workspaceId: UUID(),
            initialURL: figmaDoc,
            chromeVisibility: .hidden
        )
        defer { panel.close() }

        #expect(panel.isFigmaPaneForHiddenUnload)
        #expect(!panel.webView.allowsMagnification)

        try #require(panel.switchFigmaPreviewAndEditor())
        let heldWebView = try #require(panel.retainedFigmaPageWebView)
        #expect(!panel.webView.allowsMagnification)
        #expect(!heldWebView.allowsMagnification)

        // Showing the omnibar exits Figma pane mode and re-enables optical magnification on both views.
        #expect(panel.setChromeVisibility(.visible))
        #expect(!panel.isFigmaPaneForHiddenUnload)
        #expect(panel.webView.allowsMagnification)
        #expect(heldWebView.allowsMagnification)

        // Hiding the omnibar re-enters Figma pane mode and disables optical magnification on both views.
        #expect(panel.setChromeVisibility(.hidden))
        #expect(panel.isFigmaPaneForHiddenUnload)
        #expect(!panel.webView.allowsMagnification)
        #expect(!heldWebView.allowsMagnification)
    }

    @Test("web-view replacement posts paneZoomDidChange, clears old gesture hook, and re-registers replacement; close unregisters cleanly")
    func webViewReplacementAndCloseTeardownReconcileAndUnregister() throws {
        let registry = BrowserOpticalMagnificationEventRegistry(
            gestureSettleDelaysNanoseconds: [0],
            navigationSettleDelayNanoseconds: 0,
            monitorInstaller: { _, _ in NSObject() },
            monitorRemover: { _ in }
        )

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        panel.opticalMagnificationEventRegistry = registry
        #expect(registry.registeredPanelCount == 1)
        #expect(registry.isMonitorInstalled)

        // Zoom optically and trigger reconciliation so lastReportedOpticalMagnificationAdjusted == true.
        let oldWebView = try #require(panel.webView as? CmuxWebView)
        #expect(oldWebView.onMagnificationGesture != nil)
        panel.webView.magnification = 2.0
        panel.reconcileOpticalMagnificationState(reason: "test.zoom")
        #expect(panel.isPageZoomAdjusted)

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: panel,
            queue: .main
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Simulate web-view replacement (teardown + bindWebView on replacement).
        panel.tearDownWebViewBeforeReplacement(oldWebView, reason: "contextReset")
        #expect(oldWebView.onMagnificationGesture == nil)
        let replacement = CmuxWebView(
            frame: .zero,
            configuration: WKWebViewConfiguration(),
            host: CmuxWebViewAppHost()
        )
        panel.webView = replacement
        panel.bindWebView(replacement)
        #expect(notifications == 1)
        #expect(!panel.isPageZoomAdjusted)
        #expect(replacement.allowsMagnification)
        #expect(replacement.onMagnificationGesture != nil)
        #expect(registry.registeredPanelCount == 1)

        // Zoom again and close() -> must unregister, clear hook, and post .paneZoomDidChange.
        panel.webView.magnification = 1.9
        panel.reconcileOpticalMagnificationState(reason: "test.preCloseZoom")
        let beforeCloseNotifications = notifications
        panel.close()
        #expect(replacement.onMagnificationGesture == nil)
        #expect(registry.registeredPanelCount == 0)
        #expect(!registry.isMonitorInstalled)
        #expect(notifications == beforeCloseNotifications + 1)
    }

    @Test("isPageZoomAdjusted and resetZoom handle optical-only magnification at both 100% and 160% global scale")
    func isPageZoomAdjustedAndResetZoomCoverOpticalMagnification() throws {
        let originalPercent = GlobalFontMagnification.storedPercent
        defer { GlobalFontMagnification.setPercent(originalPercent) }

        for percent in [100, 160] {
            GlobalFontMagnification.setPercent(percent)
            let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
            defer { panel.close() }

            #expect(!panel.isPageZoomAdjusted)
            panel.webView.magnification = 2.25
            #expect(panel.isPageZoomAdjusted)

            var didNotify = false
            let observer = NotificationCenter.default.addObserver(
                forName: .paneZoomDidChange,
                object: panel,
                queue: .main
            ) { _ in
                didNotify = true
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            let resetChanged = try panel.resetZoomResult().get()
            #expect(resetChanged)
            #expect(abs(panel.webView.magnification - 1.0) < 0.0001)
            #expect(!panel.isPageZoomAdjusted)
            #expect(didNotify)
            #expect(abs(panel.currentPageZoomFactor() - GlobalFontMagnification.scale) < 0.001)

            // Second reset at baseline returns false.
            #expect(try panel.resetZoomResult().get() == false)
        }
    }

    @Test("resetZoomResult still clears optical magnification when applyPageZoom fails renderGeometryTooLarge")
    func resetZoomClearsOpticalMagnificationOnRenderGeometryFailure() throws {
        let originalPercent = GlobalFontMagnification.storedPercent
        defer { GlobalFontMagnification.setPercent(originalPercent) }

        GlobalFontMagnification.setPercent(200)
        let panel = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "about:blank")!)
        defer { panel.close() }

        #expect(panel.setPageZoomFactor(0.5))
        let wideViewport = try #require(BrowserViewport(width: 4_096, height: 4_096))
        _ = try panel.setAutomationViewport(wideViewport).get()
        panel.webView.magnification = 2.0

        let result = panel.resetZoomResult()
        if case .failure(.renderGeometryTooLarge) = result {
            // Expected failure: (4096 * 2.0)^2 = 67_108_864 > 33_554_432.
        } else {
            Issue.record("Expected renderGeometryTooLarge failure, got \(String(describing: result))")
        }
        // Optical magnification must be cleared even on pageZoom geometry failure, while rendered pageZoom stays intact.
        #expect(abs(panel.webView.magnification - 1.0) < 0.0001)
        #expect(abs(panel.currentPageZoomFactor() - 0.5) < 0.001)
    }

    @Test("Shift+Cmd+0 (GlobalZoomAction) detects and resets all 4 zoomable pane types in a visible per-window Dock store")
    func windowDockGlobalZoomResetCoversAllFourZoomablePaneTypes() throws {
        let originalPercent = GlobalFontMagnification.storedPercent
        GlobalFontMagnification.setPercent(GlobalFontMagnification.defaultPercent)
        defer { GlobalFontMagnification.setPercent(originalPercent) }

        let tabManager = TabManager()
        let workspace = tabManager.addWorkspace(select: true)
        _ = workspace
        let windowDock = tabManager.makeWindowDockStore(windowId: UUID())
        defer { windowDock.closeAllPanels() }

        // 1. BrowserPanel with optical-only magnification
        let dockBrowser = BrowserPanel(workspaceId: windowDock.workspaceId, initialURL: URL(string: "https://example.com")!)
        dockBrowser.webView.magnification = 2.0
        windowDock.panels[dockBrowser.id] = dockBrowser

        // 2. TerminalPanel with explicit font-size override
        var configTemplate = CmuxSurfaceConfigTemplate()
        configTemplate.fontSizeLineage = TerminalFontSizeLineage(basePoints: 20, isExplicitOverride: true)
        let dockTerminal = TerminalPanel(
            workspaceId: windowDock.workspaceId,
            configTemplate: configTemplate,
            runtimeSpawnPolicy: .pacedSessionRestore
        )
        windowDock.panels[dockTerminal.id] = dockTerminal

        // 3. MarkdownPanel in preview mode with adjusted font size
        let mdPath = NSTemporaryDirectory() + "dock-zoom-\(UUID().uuidString).md"
        let dockMarkdown = MarkdownPanel(workspaceId: windowDock.workspaceId, filePath: mdPath)
        dockMarkdown.setDisplayMode(.preview)
        _ = dockMarkdown.setFontSize(24)
        windowDock.panels[dockMarkdown.id] = dockMarkdown

        // 4. FilePreviewPanel in text mode with zoomed text view
        let txtPath = NSTemporaryDirectory() + "dock-zoom-\(UUID().uuidString).txt"
        FileManager.default.createFile(atPath: txtPath, contents: Data("hello".utf8))
        defer { try? FileManager.default.removeItem(atPath: txtPath) }
        let dockPreview = FilePreviewPanel(
            workspaceId: windowDock.workspaceId,
            filePath: txtPath,
            startFileWatcher: false
        )
        let textView = SavingTextView()
        dockPreview.attachTextView(textView)
        #expect(textView.zoomPreviewFontIn())
        windowDock.panels[dockPreview.id] = dockPreview

        #expect(dockBrowser.isPageZoomAdjusted)
        #expect(dockTerminal.isFontSizeAdjusted)
        #expect(dockMarkdown.isFontSizeAdjusted)
        #expect(dockPreview.isTextPreviewZoomed)
        #expect(tabManager.hasAnyZoomedPane)
        #expect(GlobalZoomAction.canReset(in: tabManager))

        #expect(GlobalZoomAction.reset.perform(in: tabManager))

        #expect(abs(dockBrowser.webView.magnification - 1.0) < 0.0001)
        #expect(!dockBrowser.isPageZoomAdjusted)
        #expect(!dockTerminal.isFontSizeAdjusted)
        #expect(!dockMarkdown.isFontSizeAdjusted)
        #expect(!dockPreview.isTextPreviewZoomed)
        #expect(!tabManager.hasAnyZoomedPane)
        #expect(!GlobalZoomAction.canReset(in: tabManager))
    }
}

// MARK: - Scenario 3a: Browser popup windows

@MainActor
@Suite("BrowserPopup optical magnification", .serialized)
struct BrowserOpticalMagnificationPopupTests {
    @Test("BrowserPopupWindowController enables allowsMagnification on its CmuxWebView")
    func popupWindowEnablesOpticalMagnification() throws {
        let opener = BrowserPanel(workspaceId: UUID(), initialURL: URL(string: "https://example.com")!)
        defer { opener.close() }

        let popupWebView = try #require(
            opener.createFloatingPopup(
                configuration: WKWebViewConfiguration(),
                windowFeatures: WKWindowFeatures()
            )
        )
        #expect(popupWebView.allowsMagnification)
    }
}

// MARK: - Scenario 3b: Live WebKit navigation, reload without Back, stopped reload, Back, and interactionState restore

@MainActor
@Suite("BrowserPanel live WebKit optical magnification navigation", .serialized)
struct BrowserOpticalMagnificationNavigationTests {
    @Test("zoom then reload without prior Back resyncs webView.magnification from visualViewport.scale and Cmd+0 resets both to 1.0")
    func zoomThenReloadWithoutPriorBackResyncsAndResets() async throws {
        let server = try OpticalZoomTestHTTPServer()
        defer { server.stop() }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: server.url(path: "/a"))
        defer { panel.close() }
        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/a"))

        // Stay at top-left (unscrolled) and zoom, then immediately reload WITHOUT any prior Back navigation.
        panel.webView.setMagnification(2.0, centeredAt: .zero)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(abs(panel.webView.magnification - 2.0) < 0.01)

        panel.webView.reload()
        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/a"))

        let synced = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(3)) {
            abs(panel.webView.magnification - 2.0) < 0.05 && panel.isPageZoomAdjusted
        }
        #expect(synced, "Expected webView.magnification to resync to 2.0 after top-left reload, got \(panel.webView.magnification)")

        #expect(panel.resetZoom())
        #expect(abs(panel.webView.magnification - 1.0) < 0.01)
        let vvAfterReset = await OpticalZoomTestHelpers.waitForAsyncCondition(timeout: .seconds(2)) {
            guard let scale = await OpticalZoomTestHelpers.visualViewportScale(in: panel.webView) else { return false }
            return abs(scale - 1.0) < 0.05
        }
        #expect(vvAfterReset)
    }

    @Test("zoom then reload slow page, scroll mid-load: sync keeps scroll position and Cmd+0 works mid-load")
    func zoomThenSlowReloadPreservesScrollPositionAndAllowsMidLoadReset() async throws {
        let server = try OpticalZoomTestHTTPServer()
        defer { server.stop() }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: server.url(path: "/slow"))
        defer { panel.close() }
        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/slow"))

        panel.webView.setMagnification(2.0, centeredAt: .zero)
        try? await Task.sleep(for: .milliseconds(150))

        panel.webView.reload()
        // Wait for the reloaded slow document (#2) to commit while its tail is still in flight.
        let committedReload = await OpticalZoomTestHelpers.waitForAsyncCondition(timeout: .seconds(3)) {
            let loadID = try? await panel.webView.evaluateJavaScript("document.body?.dataset?.loadId || ''") as? String
            return loadID == "2"
        }
        #expect(committedReload)

        // Scroll while the slow reload is still in flight.
        _ = try? await panel.webView.evaluateJavaScript("window.scrollTo(300, 400)")
        try? await Task.sleep(for: .milliseconds(50))
        let before = try #require(await OpticalZoomTestHelpers.scrollPosition(in: panel.webView))
        #expect(before.x >= 250 && before.y >= 350, "Expected scrollTo(300, 400) to take effect before sync, got \(before)")

        // Wait for mid-load sync (didCommit + 150ms) while load is still active (1.4s tail).
        let midLoadSynced = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(1.2)) {
            abs(panel.webView.magnification - 2.0) < 0.05 && panel.isPageZoomAdjusted
        }
        #expect(midLoadSynced)
        #expect(panel.webView.isLoading, "Expected mid-load sync to complete before slow reload finished")

        // Verify scroll position did NOT jump toward center (anchored at .zero).
        let after = try #require(await OpticalZoomTestHelpers.scrollPosition(in: panel.webView))
        #expect(abs(after.x - before.x) < 10.0, "Scroll X jumped from \(before.x) to \(after.x)")
        #expect(abs(after.y - before.y) < 10.0, "Scroll Y jumped from \(before.y) to \(after.y)")

        // Reset mid-load while still loading and confirm both webView.magnification and visualViewport.scale return to 1.0.
        #expect(panel.resetZoom())
        #expect(abs(panel.webView.magnification - 1.0) < 0.01)
        let vvAfterMidLoadReset = await OpticalZoomTestHelpers.waitForAsyncCondition(timeout: .seconds(2)) {
            guard let scale = await OpticalZoomTestHelpers.visualViewportScale(in: panel.webView) else { return false }
            return abs(scale - 1.0) < 0.05
        }
        #expect(vvAfterMidLoadReset)
        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/slow"))
        #expect(abs(panel.webView.magnification - 1.0) < 0.01)
    }

    @Test("stopping a slow reload mid-load still resyncs magnification and lets Cmd+0 reset")
    func stoppedSlowReloadResyncsAndAllowsReset() async throws {
        let server = try OpticalZoomTestHTTPServer()
        defer { server.stop() }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: server.url(path: "/slow"))
        defer { panel.close() }
        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/slow"))

        panel.webView.setMagnification(2.0, centeredAt: .zero)
        try? await Task.sleep(for: .milliseconds(150))

        panel.webView.reload()
        // Wait for the reloaded document (#2) to commit before stopping mid-load.
        let committedReload = await OpticalZoomTestHelpers.waitForAsyncCondition(timeout: .seconds(3)) {
            let loadID = try? await panel.webView.evaluateJavaScript("document.body?.dataset?.loadId || ''") as? String
            return loadID == "2"
        }
        #expect(committedReload)
        panel.webView.stopLoading()

        let synced = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(3)) {
            !panel.webView.isLoading && abs(panel.webView.magnification - 2.0) < 0.05 && panel.isPageZoomAdjusted
        }
        #expect(synced, "Expected magnification resync after stopping slow reload, got \(panel.webView.magnification)")

        #expect(panel.resetZoom())
        #expect(abs(panel.webView.magnification - 1.0) < 0.01)
    }

    @Test("new URL resets magnification, Back restores magnification, and interactionState restore reconciles menu state")
    func newURLBackAndInteractionStateRestoreReconcile() async throws {
        let server = try OpticalZoomTestHTTPServer()
        defer { server.stop() }

        let panel = BrowserPanel(workspaceId: UUID(), initialURL: server.url(path: "/a"))
        defer { panel.close() }
        let window = OpticalZoomTestHelpers.mountInWindow(panel.webView)
        defer { window.close() }

        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/a"))
        panel.webView.setMagnification(2.0, centeredAt: .zero)
        try? await Task.sleep(for: .milliseconds(150))

        // Navigate to new URL /b -> WebKit resets magnification to 1.0 and panel posts .paneZoomDidChange.
        var zoomNotifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: panel,
            queue: .main
        ) { _ in
            zoomNotifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        panel.navigate(to: server.url(path: "/b"))
        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/b"))
        #expect(abs(panel.webView.magnification - 1.0) < 0.01)
        #expect(!panel.isPageZoomAdjusted)

        // Go Back to /a -> WebKit restores 2.0 by didFinish and panel posts .paneZoomDidChange.
        let beforeBackCount = zoomNotifications
        panel.webView.goBack()
        #expect(await OpticalZoomTestHelpers.waitForPageLoad(panel, pathSuffix: "/a"))
        let restoredOnBack = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(3)) {
            abs(panel.webView.magnification - 2.0) < 0.05 && panel.isPageZoomAdjusted && zoomNotifications > beforeBackCount
        }
        #expect(restoredOnBack)

        // Capture snapshotted interactionState while /a is zoomed at 2.0, restore into a fresh BrowserPanel
        // using the same UA-policy pre-step as BrowserPanel+PageRestoration.swift.
        let savedState = try #require(panel.webView.interactionState)
        let restoredPanel = BrowserPanel(workspaceId: UUID())
        defer { restoredPanel.close() }
        let restoredWindow = OpticalZoomTestHelpers.mountInWindow(restoredPanel.webView)
        defer { restoredWindow.close() }

        var restoredNotifications = 0
        let restoredObserver = NotificationCenter.default.addObserver(
            forName: .paneZoomDidChange,
            object: restoredPanel,
            queue: .main
        ) { _ in
            restoredNotifications += 1
        }
        defer { NotificationCenter.default.removeObserver(restoredObserver) }

        restoredPanel.webView.applyBrowserUserAgentPolicy(for: server.url(path: "/a"))
        restoredPanel.webView.interactionState = savedState
        #expect(await OpticalZoomTestHelpers.waitForPageLoad(restoredPanel, pathSuffix: "/a"))
        let restoredZoom = await OpticalZoomTestHelpers.waitForCondition(timeout: .seconds(3)) {
            abs(restoredPanel.webView.magnification - 2.0) < 0.05
                && restoredPanel.isPageZoomAdjusted
                && restoredNotifications >= 1
        }
        #expect(restoredZoom)
        #expect(restoredPanel.resetZoom())
        #expect(abs(restoredPanel.webView.magnification - 1.0) < 0.01)
    }
}
