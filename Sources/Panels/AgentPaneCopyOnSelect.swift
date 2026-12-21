import AppKit
import Foundation
import ObjectiveC
import WebKit

// cmux-rbf #cm-155: terminal-style pointer copy-on-select for Agent Panes.
// Runs in a dedicated WKContentWorld so untrusted pages cannot access the clipboard bridge;
// NSPasteboard and WindowBrowserSlotView sit behind AgentPaneCopyOnSelectHost so tests never touch the live pasteboard.

struct AgentPaneCopyOnSelectPointerUp: Equatable, Sendable {
    let at: TimeInterval
    let clickCount: Int
}

enum AgentPaneCopyOnSelectRules {
    static let handlerName = "cmuxAgentPaneCopy"
    static let worldName = "cmuxAgentPaneCopyOnSelect"
    static let action = "copySelection"
    static let scriptMarker = "cmux-agent-pane-copy-on-select"
    static let inputWindow: TimeInterval = 1.0
    static let maxClipboardBytes = 10 * 1024 * 1024

    static func isCopyOnSelectScript(source: String) -> Bool {
        source.contains(scriptMarker)
    }

    static func inputIsFresh(lastPointerUpAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastPointerUpAt else { return false }
        let age = now - lastPointerUpAt
        return age >= 0 && age < inputWindow
    }

    /// Prefers the earliest fresh exact `clickCount` match (FIFO) so an in-flight double-click IPC
    /// message cannot consume a queued triple-click's pointer-up, and rapid same-`clickCount` gestures
    /// consume in order rather than dropping the second gesture.
    static func matchingPointerUpIndex(
        in pointerUps: [AgentPaneCopyOnSelectPointerUp],
        clickCount: Int,
        now: TimeInterval
    ) -> Int? {
        if let exact = pointerUps.firstIndex(where: {
            $0.clickCount == clickCount && inputIsFresh(lastPointerUpAt: $0.at, now: now)
        }) {
            return exact
        }
        let hasHigherFresh = pointerUps.contains {
            $0.clickCount > clickCount && inputIsFresh(lastPointerUpAt: $0.at, now: now)
        }
        guard !hasHigherFresh else { return nil }
        return pointerUps.lastIndex { inputIsFresh(lastPointerUpAt: $0.at, now: now) }
    }

    /// Triple-click trims trailing line breaks so pasted commands don't auto-execute in a terminal,
    /// while keeping leading indentation.
    static func normalize(rawText: String, clickCount: Int) -> String? {
        guard rawText.utf8.count <= maxClipboardBytes else { return nil }
        var scalars = rawText.unicodeScalars
        if clickCount >= 3 {
            while let last = scalars.last, last == "\n" || last == "\r" {
                scalars.removeLast()
            }
        }
        let normalized = String(scalars)
        guard normalized.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return normalized
    }

    static let disableScript = "window.__cmuxCopyOnSelectDisabled = true;"

    // Reads Selection.toString() directly without gating on Selection.isCollapsed,
    // which WebKit reports as true inside open Shadow DOM (@pierre/diffs).
    static let scriptSource: String = """
    /* \(scriptMarker) */
    (function() {
      "use strict";
      window.__cmuxCopyOnSelectDisabled = false;
      if (window.__cmuxCopyOnSelectInstalled) return;
      window.__cmuxCopyOnSelectInstalled = true;

      var EDITABLE_TAGS = { INPUT: 1, TEXTAREA: 1, SELECT: 1 };
      var CONTROL_TAGS = { BUTTON: 1, INPUT: 1, TEXTAREA: 1, SELECT: 1, LABEL: 1 };
      var CONTROL_ROLES = { button: 1, checkbox: 1, switch: 1 };

      function isEditableNode(node) {
        var cur = node;
        while (cur) {
          if (cur.nodeType === 1) {
            var tag = cur.tagName && cur.tagName.toUpperCase();
            if (tag && EDITABLE_TAGS[tag]) return true;
            if (cur.isContentEditable) return true;
            var role = cur.getAttribute && cur.getAttribute("role");
            if (role && role.toLowerCase() === "textbox") return true;
          }
          if (cur.parentNode) {
            cur = cur.parentNode;
          } else if (cur.host) {
            cur = cur.host;
          } else {
            cur = null;
          }
        }
        return false;
      }

      function isControlNode(node) {
        var cur = node;
        while (cur) {
          if (cur.nodeType === 1) {
            var tag = cur.tagName && cur.tagName.toUpperCase();
            if (tag && CONTROL_TAGS[tag]) return true;
            var role = cur.getAttribute && cur.getAttribute("role");
            if (role && CONTROL_ROLES[role.toLowerCase()]) return true;
          }
          if (cur.parentNode) {
            cur = cur.parentNode;
          } else if (cur.host) {
            cur = cur.host;
          } else {
            cur = null;
          }
        }
        return false;
      }

      function pathOf(e) {
        if (e && typeof e.composedPath === "function") {
          var p = e.composedPath();
          if (p && p.length) return p;
        }
        return e && e.target ? [e.target] : [];
      }

      function isEditableEvent(e) {
        var path = pathOf(e);
        for (var i = 0; i < path.length; i++) {
          if (isEditableNode(path[i])) return true;
        }
        return false;
      }

      function isControlEvent(e) {
        var path = pathOf(e);
        for (var i = 0; i < path.length; i++) {
          if (isControlNode(path[i])) return true;
        }
        return false;
      }

      function deepActiveElement() {
        var ae = document.activeElement;
        while (ae && ae.shadowRoot && ae.shadowRoot.activeElement) {
          ae = ae.shadowRoot.activeElement;
        }
        return ae;
      }

      var pointerDown = false;
      var selChanged = false;
      var downInEditable = false;
      var downOnControl = false;
      var downX = 0;
      var downY = 0;
      var gestureId = 0;

      document.addEventListener("selectionchange", function() {
        selChanged = true;
      }, true);

      window.addEventListener("mousedown", function(e) {
        if (window.__cmuxCopyOnSelectDisabled) return;
        if (!e.isTrusted || e.button !== 0) return;
        gestureId += 1;
        pointerDown = true;
        selChanged = false;
        downInEditable = isEditableEvent(e);
        downOnControl = isControlEvent(e);
        downX = e.clientX;
        downY = e.clientY;
      }, true);

      window.addEventListener("mouseup", function(e) {
        if (window.__cmuxCopyOnSelectDisabled) return;
        if (!e.isTrusted || e.button !== 0 || !pointerDown) return;
        var gid = gestureId;
        var wasEditable = downInEditable || isEditableEvent(e);
        var wasControl = downOnControl;
        var dx = e.clientX - downX;
        var dy = e.clientY - downY;
        var hadDrag = (dx * dx + dy * dy) >= 16;
        var detail = (typeof e.detail === "number" && e.detail >= 1) ? Math.floor(e.detail) : 1;
        pointerDown = false;

        setTimeout(function() {
          if (window.__cmuxCopyOnSelectDisabled) return;
          if (gid !== gestureId) return;
          if (wasEditable || isEditableNode(deepActiveElement())) return;
          if (wasControl && (detail >= 2 || !hadDrag)) return;
          if (!selChanged) return;
          var sel = window.getSelection();
          var raw = sel ? sel.toString() : "";
          if (!raw || !/\\S/.test(raw)) return;
          var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
          if (!handler) return;
          handler.postMessage({
            action: "\(action)",
            text: raw,
            clickCount: detail
          });
        }, 0);
      }, true);
    })();
    """
}

struct AgentPaneCopyOnSelectMessage {
    let body: Any?
    let matchesWebView: Bool
}

enum AgentPaneCopyOnSelectOutcome: Equatable, Sendable {
    case copied(String)
    case ignored
}

@MainActor
protocol AgentPaneCopyOnSelectHost: AnyObject {
    func writeToPasteboard(_ text: String) -> Bool
    func showCopyConfirmation()
}

@MainActor
final class AgentPaneCopyOnSelectCore {
    func handle(
        _ message: AgentPaneCopyOnSelectMessage,
        pointerUps: [AgentPaneCopyOnSelectPointerUp],
        now: TimeInterval,
        host: AgentPaneCopyOnSelectHost,
        onConsume: (Int) -> Void = { _ in }
    ) -> AgentPaneCopyOnSelectOutcome {
        guard message.matchesWebView,
              let body = message.body as? [String: Any],
              body["action"] as? String == AgentPaneCopyOnSelectRules.action,
              let rawText = body["text"] as? String,
              let clickCount = Self.parseClickCount(body["clickCount"]) else {
            return .ignored
        }
        guard let matchedIndex = AgentPaneCopyOnSelectRules.matchingPointerUpIndex(
            in: pointerUps,
            clickCount: clickCount,
            now: now
        ) else {
            return .ignored
        }
        guard let normalized = AgentPaneCopyOnSelectRules.normalize(rawText: rawText, clickCount: clickCount) else {
            return .ignored
        }
        guard host.writeToPasteboard(normalized) else {
            return .ignored
        }
        host.showCopyConfirmation()
        onConsume(matchedIndex)
        return .copied(normalized)
    }

    private static func parseClickCount(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let count = number.intValue
            return count >= 1 ? count : nil
        }
        if let count = value as? Int, count >= 1 {
            return count
        }
        return nil
    }
}

/// Uses `systemUptime` rather than `NSEvent.timestamp` to avoid clock-base mismatches,
/// ensuring synthetic or cross-window events cannot forge a copy gesture.
@MainActor
final class AgentPaneCopyOnSelectInputMonitor {
    static let maxBufferedPointerUps = 16

    private(set) var pointerDownInWebView = false
    private(set) var pendingPointerUps: [AgentPaneCopyOnSelectPointerUp] = []
    private weak var webView: WKWebView?
    private nonisolated(unsafe) var token: Any?
    var now: () -> TimeInterval

    init(
        webView: WKWebView,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.webView = webView
        self.now = now
    }

    deinit {
        guard let token else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(token)
        } else {
            DispatchQueue.main.async { NSEvent.removeMonitor(token) }
        }
    }

    var isRunning: Bool { token != nil }

    func start() {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.consider(event) }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
        pointerDownInWebView = false
        pendingPointerUps.removeAll()
    }

    func consumeInput(through index: Int) {
        guard pendingPointerUps.indices.contains(index) else { return }
        pendingPointerUps.removeFirst(index + 1)
    }

    func notePointerUp(at time: TimeInterval, clickCount: Int = 1) {
        pointerDownInWebView = false
        pendingPointerUps.removeAll { !AgentPaneCopyOnSelectRules.inputIsFresh(lastPointerUpAt: $0.at, now: time) }
        pendingPointerUps.append(AgentPaneCopyOnSelectPointerUp(at: time, clickCount: max(1, clickCount)))
        if pendingPointerUps.count > Self.maxBufferedPointerUps {
            pendingPointerUps.removeFirst(pendingPointerUps.count - Self.maxBufferedPointerUps)
        }
    }

    func consider(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            guard let webView, let window = webView.window, event.window === window,
                  let content = window.contentView, let frame = content.superview else {
                pointerDownInWebView = false
                return
            }
            let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil))
            pointerDownInWebView = hit.map { $0.isDescendant(of: webView) } ?? false
        case .leftMouseUp:
            guard webView != nil, pointerDownInWebView else {
                pointerDownInWebView = false
                return
            }
            notePointerUp(at: now(), clickCount: max(1, event.clickCount))
        default:
            return
        }
    }
}

@MainActor
final class AgentPaneCopyOnSelectBridge: NSObject, WKScriptMessageHandler {
    static var makeHost: (BrowserPanel) -> AgentPaneCopyOnSelectHost = { AgentPaneCopyOnSelectProductionHost(panel: $0) }
    static var contentWorld: WKContentWorld { WKContentWorld.world(name: AgentPaneCopyOnSelectRules.worldName) }

    private static var installedKey: UInt8 = 0

    let monitor: AgentPaneCopyOnSelectInputMonitor
    private weak var webView: WKWebView?
    private weak var panel: BrowserPanel?
    private let host: AgentPaneCopyOnSelectHost
    private let core = AgentPaneCopyOnSelectCore()
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime } {
        didSet { monitor.now = now }
    }

    private init(webView: WKWebView, panel: BrowserPanel, host: AgentPaneCopyOnSelectHost) {
        self.webView = webView
        self.panel = panel
        self.host = host
        monitor = AgentPaneCopyOnSelectInputMonitor(webView: webView)
        super.init()
    }

    static func bridge(on webView: WKWebView) -> AgentPaneCopyOnSelectBridge? {
        objc_getAssociatedObject(webView.configuration.userContentController, &installedKey) as? AgentPaneCopyOnSelectBridge
    }

    static func install(on webView: WKWebView, panel: BrowserPanel) {
        let controller = webView.configuration.userContentController
        let world = contentWorld
        let existing = bridge(on: webView)
        if let existing, existing.webView === webView {
            ensureUserScript(on: controller, world: world)
            existing.monitor.start()
            return
        }

        // Remove in the exact same content world before adding; WebKit raises on a duplicate handler name.
        controller.removeScriptMessageHandler(forName: AgentPaneCopyOnSelectRules.handlerName, contentWorld: world)
        existing?.monitor.stop()
        ensureUserScript(on: controller, world: world)

        let bridge = AgentPaneCopyOnSelectBridge(webView: webView, panel: panel, host: makeHost(panel))
        controller.add(bridge, contentWorld: world, name: AgentPaneCopyOnSelectRules.handlerName)
        objc_setAssociatedObject(controller, &installedKey, bridge, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        bridge.monitor.start()

        if webView.url != nil {
            webView.evaluateJavaScript(AgentPaneCopyOnSelectRules.scriptSource, in: nil, in: world) { _ in }
        }
    }

    static func reapplyAfterNavigationFinish(on webView: WKWebView) {
        guard let existing = bridge(on: webView), existing.webView === webView, webView.url != nil else { return }
        webView.evaluateJavaScript(AgentPaneCopyOnSelectRules.scriptSource, in: nil, in: contentWorld) { _ in }
    }

    static func uninstall(from webView: WKWebView) {
        // Guard against a popup sharing its opener's WKUserContentController.
        guard let existing = bridge(on: webView), existing.webView == nil || existing.webView === webView else { return }
        let controller = webView.configuration.userContentController
        let world = contentWorld
        controller.removeScriptMessageHandler(forName: AgentPaneCopyOnSelectRules.handlerName, contentWorld: world)
        removeUserScripts(from: controller)
        existing.monitor.stop()
        WindowBrowserSlotView.hosting(webView)?.hideCopyConfirmation()
        objc_setAssociatedObject(controller, &installedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if webView.url != nil {
            webView.evaluateJavaScript(AgentPaneCopyOnSelectRules.disableScript, in: nil, in: world) { _ in }
        }
    }

    private static func ensureUserScript(on controller: WKUserContentController, world: WKContentWorld) {
        let matching = controller.userScripts.filter { AgentPaneCopyOnSelectRules.isCopyOnSelectScript(source: $0.source) }
        if matching.count == 1 { return }
        let kept = controller.userScripts.filter { !AgentPaneCopyOnSelectRules.isCopyOnSelectScript(source: $0.source) }
        controller.removeAllUserScripts()
        kept.forEach(controller.addUserScript)
        controller.addUserScript(
            WKUserScript(
                source: AgentPaneCopyOnSelectRules.scriptSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: world
            )
        )
    }

    private static func removeUserScripts(from controller: WKUserContentController) {
        guard controller.userScripts.contains(where: { AgentPaneCopyOnSelectRules.isCopyOnSelectScript(source: $0.source) }) else {
            return
        }
        let kept = controller.userScripts.filter { !AgentPaneCopyOnSelectRules.isCopyOnSelectScript(source: $0.source) }
        controller.removeAllUserScripts()
        kept.forEach(controller.addUserScript)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let arrival = now()
        let current = message.webView != nil && message.webView === webView && panel?.webView === webView
        let outcome = core.handle(
            AgentPaneCopyOnSelectMessage(body: message.body, matchesWebView: current),
            pointerUps: monitor.pendingPointerUps,
            now: arrival,
            host: host,
            onConsume: { [monitor] index in
                monitor.consumeInput(through: index)
            }
        )
        #if DEBUG
        let clicks = (message.body as? [String: Any])?["clickCount"] ?? "nil"
        let length = ((message.body as? [String: Any])?["text"] as? String)?.count ?? -1
        let status: String
        switch outcome {
        case .copied(let text): status = "copied(\(text.count))"
        case .ignored: status = "ignored"
        }
        cmuxDebugLog(
            "agentpane.copyOnSelect kind=\(panel?.ownedKind?.rawValue ?? "nil") clicks=\(clicks) " +
            "rawLen=\(length) outcome=\(status)"
        )
        #endif
    }
}

@MainActor
final class AgentPaneCopyOnSelectProductionHost: AgentPaneCopyOnSelectHost {
    private weak var panel: BrowserPanel?

    init(panel: BrowserPanel) {
        self.panel = panel
    }

    func writeToPasteboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    func showCopyConfirmation() {
        guard let webView = panel?.webView else { return }
        WindowBrowserSlotView.hosting(webView)?.showCopyConfirmation()
    }
}

extension BrowserPanel {
    func applyAgentPaneCopyOnSelectIfNeeded() {
        if AgentPaneMark.isAgentPaneKind(owner: ownerTerminalSurfaceId, kind: ownedKind) {
            AgentPaneCopyOnSelectBridge.install(on: webView, panel: self)
        } else {
            AgentPaneCopyOnSelectBridge.uninstall(from: webView)
        }
    }

    func applyAgentPaneCopyOnSelectAfterNavigationFinish(on webView: WKWebView) {
        AgentPaneCopyOnSelectBridge.reapplyAfterNavigationFinish(on: webView)
    }
}
