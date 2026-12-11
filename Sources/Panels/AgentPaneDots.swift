import CmuxSettings
import Foundation
import WebKit

// cmux-rbf #cm-126.24: turning the faint dots behind an Agent Pane's posts off and on.
//
// The rule and the page script are pure and live in `AgentPaneMark` (`hidesDots`, `dotsScript`). This file is the panel's
// side: keep the right script on the web view, and tell every panel when the setting changes.

/// Where the setting is read from. Production reads `UserDefaults.standard`; a test swaps ``defaults`` for a scratch suite and
/// restores it in `defer`. The seam is a static, so `BrowserPanel` gains no stored property.
@MainActor
enum AgentPaneDotsSettings {
    static var defaults: UserDefaults = .standard

    private static let key = SettingCatalog().browser.agentPaneDots

    /// Whether Agent Pane Dots are on: the stored value, else the catalog's default (`true`).
    static func isOn(defaults: UserDefaults? = nil) -> Bool {
        let defaults = defaults ?? Self.defaults
        guard defaults.object(forKey: Self.key.userDefaultsKey) != nil else { return Self.key.defaultValue }
        return defaults.bool(forKey: Self.key.userDefaultsKey)
    }
}

extension BrowserPanel {
    /// Puts the dots script this pane's web view should carry on it: one hidden script for an Agent Pane with the dots off, one
    /// shown script when it carried a hidden one and no longer should, none otherwise (a plain pane, or an Agent Pane with the
    /// dots on that never had one).
    ///
    /// The state lives on the web view's own controller, never on the panel: a replacement web view arrives with a new
    /// controller and none of the scripts added at run time, so a panel-side "last applied" would read stale after a swap.
    /// Only when it has just put a script on does it run that state's script on the page, so a repeated call costs one look at
    /// the script list.
    func applyAgentPaneDotsIfNeeded() {
        let wantHidden = AgentPaneMark.hidesDots(
            isAgentPane: AgentPaneMark.isAgentPaneKind(owner: ownerTerminalSurfaceId, kind: ownedKind),
            dotsOn: AgentPaneDotsSettings.isOn()
        )
        let view = webView
        let controller = view.configuration.userContentController
        let held = controller.userScripts.filter { AgentPaneMark.dotsScriptState(source: $0.source) != nil }
        if held.count == 1, AgentPaneMark.dotsScriptState(source: held[0].source) == wantHidden { return }
        if held.isEmpty, !wantHidden { return }

        // WebKit removes user scripts only all at once: keep every other script and add them back in order.
        let kept = controller.userScripts.filter { AgentPaneMark.dotsScriptState(source: $0.source) == nil }
        controller.removeAllUserScripts()
        kept.forEach(controller.addUserScript)
        let source = AgentPaneMark.dotsScript(hidden: wantHidden)
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        // A page already on screen is put right now. A web view with no `file:` page (discarded, not yet loaded, a website)
        // has nothing to put right, and evaluating would wake a discarded web view's process.
        if view.url?.isFileURL == true {
            view.evaluateJavaScript(source) { _, _ in }
        }
    }

    /// A main-frame navigation finished on the current web view: run the state its script holds on the page. A page WebKit
    /// brings back from its back/forward cache runs no document-start script, so a post cached before the setting changed is
    /// put right here.
    func applyAgentPaneDotsAfterNavigationFinish(on webView: WKWebView) {
        let scripts = webView.configuration.userContentController.userScripts
        guard let script = scripts.first(where: { AgentPaneMark.dotsScriptState(source: $0.source) != nil }) else { return }
        webView.evaluateJavaScript(script.source) { _, _ in }
    }
}

/// Watches the one setting and tells every panel when its value really changes.
///
/// Observes `UserDefaults.didChangeNotification` only: it fires for a write inside the app (the palette, a `cmux.json`
/// reload, a `setting` action). Unlike ``BrowserAvailabilityMonitor`` it does not also watch for the app becoming active:
/// that one is there for a write from another process, and nothing writes this setting from another process. It re-reads the
/// value and posts ``didChangeNotification`` only when the value differs, so an unrelated defaults write costs one read.
@MainActor
final class AgentPaneDotsMonitor {
    static let shared = AgentPaneDotsMonitor()

    /// Posted only when the setting's value differs from the last one read.
    static let didChangeNotification = Notification.Name("cmux.agentPaneDotsMonitorDidChange")

    private(set) var isOn: Bool
    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    /// Brings the lazy singleton up; panels observe ``didChangeNotification`` and never touch ``shared``.
    func activate() {}

    /// - Parameters:
    ///   - defaults: the store the setting is read from; production's is `UserDefaults.standard`.
    ///   - notificationCenter: injectable so a test drives the signal without touching the app-wide center.
    init(
        defaults: UserDefaults? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        let defaults = defaults ?? AgentPaneDotsSettings.defaults
        self.defaults = defaults
        // Listen first, then read: a write between the two would otherwise be missed. The placeholder is replaced below.
        isOn = true
        observer = notificationCenter.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reevaluate(notificationCenter: notificationCenter)
            }
        }
        isOn = AgentPaneDotsSettings.isOn(defaults: defaults)
    }

    private func reevaluate(notificationCenter: NotificationCenter) {
        let resolved = AgentPaneDotsSettings.isOn(defaults: defaults)
        guard resolved != isOn else { return }
        isOn = resolved
        notificationCenter.post(name: Self.didChangeNotification, object: self)
    }
}
