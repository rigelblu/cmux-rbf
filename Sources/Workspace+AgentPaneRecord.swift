import AppKit
import CmuxSidebar
import Foundation
import ObjectiveC
import WebKit

// cmux-rbf #cm-126.34: the Record button's bridge. An Agent Pane's page can ask cmux to put `record the part "<part>"` in its
// owner terminal's prompt, and nothing else: no Return, no command run, nothing published.
//
// The decisions are pure and live in ``AgentPaneRecordRules`` and ``AgentPaneRecordCore``; the terminal, the paste and the
// keyboard sit behind ``AgentPaneRecordHost``, which a test fakes. ``AgentPaneRecordBridge`` is the WebKit handler and
// ``AgentPaneRecordInputMonitor`` is cmux's own record of the last click or key press in that web view, the one thing a page's
// script cannot forge.

/// What the page is told. The raw values are the words the page reads, so a rename is a contract change.
enum AgentPaneRecordReply: String, Equatable, Sendable {
    case filled
    case noTerminal = "no terminal"
    case waiting
    case refused

    /// Whether the reply used up the click or key press it answered: it reached the terminal's own state. A refusal
    /// leaves the click for the page's next, valid message.
    var usesUpInput: Bool {
        switch self {
        case .filled, .noTerminal, .waiting: true
        case .refused: false
        }
    }
}

/// What the owner terminal is doing, as far as a fill is concerned.
enum AgentPaneRecordOwner: Equatable, Sendable {
    /// Closed, moved away, or not a terminal.
    case gone
    /// Shows Needs permission or Needs input: Claude Code's prompt isn't there, and a paste may pick a menu option.
    case waiting
    case ready
}

/// The owner terminal, reached through three calls a test fakes.
@MainActor
protocol AgentPaneRecordHost: AnyObject {
    func ownerState() -> AgentPaneRecordOwner
    /// Pastes `text` into the owner's prompt, no newline, no Return. `false` when it could not be delivered.
    func paste(_ text: String) -> Bool
    func focusOwner()
}

enum AgentPaneRecordRules {
    static let handlerName = "cmuxAgentPane"
    static let action = "fillRecord"
    /// How long after a click or key press cmux saw in that web view a message still counts.
    static let inputWindow: TimeInterval = 1
    /// The least time between two fills in one pane.
    static let fillInterval: TimeInterval = 1
    static let partLimit = 40

    /// The scalars stripped from a part: C0 and C1 controls, U+2028, U+2029, and what zsh still reads inside double quotes
    /// (`"`, `` ` ``, `$`, `\`, `!`), so a Return in a bare shell runs only `record`. Never Unicode format characters: an
    /// emoji's joiner must survive. The same set `record --part` strips (`BUTTON_STRIP` in the cmux-agent-pane skill's
    /// pane.py): change both together, or a button-started Record can't find its part.
    private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029: true
        default: scalar == "\"" || scalar == "`" || scalar == "$" || scalar == "\\" || scalar == "!"
        }
    }

    /// `part` without the stripped scalars, or `nil` unless 1 to 40 characters are left.
    static func sanitized(_ part: String) -> String? {
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: part.unicodeScalars.filter { !isStripped($0) })
        let text = String(kept)
        return (1...partLimit).contains(text.count) ? text : nil
    }

    static func command(for part: String) -> String {
        "record the part \"\(part)\""
    }

    /// Whether the last click or key press cmux saw was less than a second before the message, so one click at the exact edge
    /// can't pass beside a fill a second later.
    static func inputIsFresh(lastInputAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastInputAt else { return false }
        let age = now - lastInputAt
        return age >= 0 && age < inputWindow
    }

    /// Whether a terminal shows Needs permission or Needs input by either source cmux keeps for it: the program's own report
    /// (any blocked record) or the agent hooks' `needsInput`.
    static func isWaiting(
        programStatus: ProgramStatusRecordStore?,
        lifecycle: [String: AgentHibernationLifecycleState]?
    ) -> Bool {
        if programStatus?.records.contains(where: { $0.state == .blocked }) == true { return true }
        return lifecycle?.values.contains(.needsInput) == true
    }
}

/// One message from the page, with what WebKit says about where it came from.
struct AgentPaneRecordMessage {
    let body: Any?
    let isMainFrame: Bool
    let isFileURL: Bool
}

/// The bridge's whole decision, one pane's worth of state (the time of its last fill).
@MainActor
final class AgentPaneRecordCore {
    private var lastFillAt: TimeInterval?

    func reply(
        to message: AgentPaneRecordMessage,
        lastInputAt: TimeInterval?,
        now: TimeInterval,
        host: AgentPaneRecordHost
    ) -> AgentPaneRecordReply {
        guard message.isMainFrame, message.isFileURL,
              let body = message.body as? [String: Any],
              body["action"] as? String == AgentPaneRecordRules.action else { return .refused }
        guard AgentPaneRecordRules.inputIsFresh(lastInputAt: lastInputAt, now: now) else { return .refused }
        guard let raw = body["part"] as? String, let part = AgentPaneRecordRules.sanitized(raw) else { return .refused }
        if let lastFillAt, now - lastFillAt < AgentPaneRecordRules.fillInterval { return .refused }
        switch host.ownerState() {
        case .gone: return .noTerminal
        case .waiting: return .waiting
        case .ready: break
        }
        guard host.paste(AgentPaneRecordRules.command(for: part)) else { return .noTerminal }
        host.focusOwner()
        lastFillAt = now
        return .filled
    }
}

/// cmux's own record of the last mouse-down or key-down in one web view. A page's script can't make one, so a message
/// that follows one within a second came from him.
@MainActor
final class AgentPaneRecordInputMonitor {
    private(set) var lastInputAt: TimeInterval?
    private weak var webView: WKWebView?
    private nonisolated(unsafe) var token: Any?

    init(webView: WKWebView) {
        self.webView = webView
    }

    deinit {
        guard let token else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(token)
        } else {
            // A controller released off the main thread must not call AppKit from there.
            DispatchQueue.main.async { NSEvent.removeMonitor(token) }
        }
    }

    var isRunning: Bool { token != nil }

    func start() {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.consider(event) }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    /// Forgets the click or key press: the reply it was answering used it up.
    func consumeInput() {
        lastInputAt = nil
    }

    /// Records an input at `time` (system uptime), the clock `NSEvent.timestamp` and ``AgentPaneRecordBridge/now`` share.
    func noteInput(at time: TimeInterval) {
        lastInputAt = time
    }

    /// Records `event` when it is a click on this web view or a key press while it holds the keyboard.
    func consider(_ event: NSEvent) {
        guard let webView, let window = webView.window, event.window === window else { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard let content = window.contentView, let frame = content.superview else { return }
            let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil))
            guard let hit, hit.isDescendant(of: webView) else { return }
        case .keyDown:
            guard let responder = window.firstResponder as? NSView, responder.isDescendant(of: webView) else { return }
        default:
            return
        }
        noteInput(at: event.timestamp)
    }
}

/// The `cmuxAgentPane` handler for one Agent Pane web view.
@MainActor
final class AgentPaneRecordBridge: NSObject, WKScriptMessageHandlerWithReply {
    /// Where a bridge comes from. A test swaps it for a fake host and restores it in `defer`.
    static var makeHost: (BrowserPanel) -> AgentPaneRecordHost = { AgentPaneRecordProductionHost(panel: $0) }

    private static var installedKey: UInt8 = 0

    let monitor: AgentPaneRecordInputMonitor
    private weak var webView: WKWebView?
    private weak var panel: BrowserPanel?
    private let host: AgentPaneRecordHost
    private let core = AgentPaneRecordCore()
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private init(webView: WKWebView, panel: BrowserPanel, host: AgentPaneRecordHost) {
        self.webView = webView
        self.panel = panel
        self.host = host
        monitor = AgentPaneRecordInputMonitor(webView: webView)
        super.init()
    }

    /// The bridge on `webView`, or `nil` when it has none, which a plain browser pane never does.
    static func bridge(on webView: WKWebView) -> AgentPaneRecordBridge? {
        objc_getAssociatedObject(webView.configuration.userContentController, &installedKey) as? AgentPaneRecordBridge
    }

    /// Puts the handler on `webView` once, however often it is called. A handler added when a web view is bound is removed first,
    /// in the same content world: a second add of one name raises and ends the app.
    static func install(on webView: WKWebView, panel: BrowserPanel) {
        let controller = webView.configuration.userContentController
        let existing = bridge(on: webView)
        if let existing, existing.webView === webView { return }
        controller.removeScriptMessageHandler(forName: AgentPaneRecordRules.handlerName, contentWorld: .page)
        existing?.monitor.stop()
        let bridge = AgentPaneRecordBridge(webView: webView, panel: panel, host: makeHost(panel))
        controller.addScriptMessageHandler(bridge, contentWorld: .page, name: AgentPaneRecordRules.handlerName)
        objc_setAssociatedObject(controller, &installedKey, bridge, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        bridge.monitor.start()
    }

    /// Takes the handler off `webView`. A web view that never had one is left alone, and so is a bridge that belongs to another
    /// web view sharing the controller (a popup shares its opener's).
    static func uninstall(from webView: WKWebView) {
        guard let existing = bridge(on: webView), existing.webView == nil || existing.webView === webView else { return }
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: AgentPaneRecordRules.handlerName, contentWorld: .page)
        existing.monitor.stop()
        objc_setAssociatedObject(controller, &installedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        let arrival = now()
        // A message from a web view the panel has since replaced, or a panel that is gone, is not his click.
        let current = message.webView != nil && message.webView === webView && panel?.webView === webView
        let reply: AgentPaneRecordReply
        if current {
            reply = core.reply(
                to: AgentPaneRecordMessage(
                    body: message.body,
                    isMainFrame: message.frameInfo.isMainFrame,
                    isFileURL: message.frameInfo.request.url?.isFileURL == true
                ),
                lastInputAt: monitor.lastInputAt,
                now: arrival,
                host: host
            )
        } else {
            reply = .refused
        }
        #if DEBUG
        cmuxDebugLog(
            "agentpane.record kind=\(panel?.ownedKind?.rawValue ?? "nil") clickAt=\(monitor.lastInputAt.map { String(format: "%.3f", $0) } ?? "nil") " +
            "arrival=\(String(format: "%.3f", arrival)) reply=\(reply.rawValue)"
        )
        #endif
        if reply.usesUpInput { monitor.consumeInput() }
        replyHandler(reply.rawValue, nil)
    }
}

/// The real owner terminal: found by the pane's stored owner as `show` does, pasted through `cm-136`'s paste path.
@MainActor
final class AgentPaneRecordProductionHost: AgentPaneRecordHost {
    private weak var panel: BrowserPanel?

    init(panel: BrowserPanel) {
        self.panel = panel
    }

    private func located() -> (workspace: Workspace, terminal: TerminalPanel)? {
        guard let panel, let owner = panel.ownerTerminalSurfaceId,
              let workspace = AppDelegate.shared?.workspaceContainingPanel(
                  panelId: panel.id,
                  preferredWorkspaceId: panel.workspaceId
              )?.workspace,
              let terminal = workspace.agentPaneOwnerTerminal(stableID: owner) else { return nil }
        return (workspace, terminal)
    }

    func ownerState() -> AgentPaneRecordOwner {
        guard let (workspace, terminal) = located() else { return .gone }
        return AgentPaneRecordRules.isWaiting(
            programStatus: workspace.programStatusStoresByPanelId[terminal.id],
            lifecycle: workspace.agentLifecycleStatesByPanelId[terminal.id]
        ) ? .waiting : .ready
    }

    func paste(_ text: String) -> Bool {
        guard let (_, terminal) = located() else { return false }
        return ReplyInlineWorkspacePasteTarget().send([.pasteText(text)], toPanel: terminal.id)
    }

    func focusOwner() {
        guard let (_, terminal) = located(), let window = panel?.webView.window else { return }
        _ = AppDelegate.shared?.keyboardFocusCoordinator(for: window)?.focusTerminal(panelID: terminal.id)
    }
}

extension BrowserPanel {
    /// Puts the `cmuxAgentPane` handler on an Agent Pane's web view and takes it off any other. Every entrance that applies the
    /// theme runs it (`applyBrowserThemeModeIfNeeded`), since ownership arrives after the panel is made and a replacement web view
    /// arrives bare.
    func applyAgentPaneRecordBridgeIfNeeded() {
        if AgentPaneMark.isAgentPaneKind(owner: ownerTerminalSurfaceId, kind: ownedKind) {
            AgentPaneRecordBridge.install(on: webView, panel: self)
        } else {
            AgentPaneRecordBridge.uninstall(from: webView)
        }
    }
}
