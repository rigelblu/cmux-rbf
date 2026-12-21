import AppKit
import CmuxBrowser
import Foundation
import WebKit

// cmux-rbf (#cm-150): Safari-style optical pinch magnification on non-Figma browser panes,
// reconciled with #cm-16 View menu / Cmd+0 / Shift+Cmd+0 zoom state and WebKit reload sync.

enum BrowserOpticalMagnificationPolicy {
    static let baselineMagnification: CGFloat = 1.0
    static let adjustmentEpsilon: CGFloat = 0.0001
    static let maximumSyncedMagnification: CGFloat = 10.0

    static func allowsOpticalMagnification(isFigmaPane: Bool) -> Bool {
        !isFigmaPane
    }

    static func isAdjusted(_ magnification: CGFloat) -> Bool {
        magnification.isFinite && abs(magnification - baselineMagnification) > adjustmentEpsilon
    }

    /// Returns the optical magnification to apply when WebKit's reported `magnification`
    /// lags behind a magnified DOM `window.visualViewport.scale` (e.g. top-left / quick
    /// zoom-then-reload without a prior Back, or a stopped slow reload).
    /// Never downgrades an active zoom downward, so a stale JS callback from a prior
    /// load cannot clobber a new pinch or programmatic zoom.
    static func syncedMagnification(current: CGFloat, visualViewportScale: Double) -> CGFloat? {
        guard visualViewportScale.isFinite,
              visualViewportScale > Double(baselineMagnification) + Double(adjustmentEpsilon),
              visualViewportScale <= Double(maximumSyncedMagnification) else {
            return nil
        }
        let target = CGFloat(visualViewportScale)
        if current.isFinite && target <= current + adjustmentEpsilon {
            return nil
        }
        return target
    }
}

@MainActor
final class BrowserOpticalMagnificationEventRegistry {
    typealias MonitorInstaller = @MainActor (
        NSEvent.EventTypeMask,
        @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> Any?
    typealias MonitorRemover = @MainActor (Any) -> Void

    static let shared = BrowserOpticalMagnificationEventRegistry()

    private struct Entry {
        weak var panel: BrowserPanel?
        var settleTask: Task<Void, Never>?
    }

    private var entries: [UUID: Entry] = [:]
    private var eventMonitor: Any?
    private let monitorInstaller: MonitorInstaller
    private let monitorRemover: MonitorRemover
    let gestureSettleDelaysNanoseconds: [UInt64]
    let navigationSettleDelayNanoseconds: UInt64

    var isMonitorInstalled: Bool {
        eventMonitor != nil
    }

    var registeredPanelCount: Int {
        entries.values.reduce(0) { $0 + ($1.panel != nil ? 1 : 0) }
    }

    init(
        gestureSettleDelaysNanoseconds: [UInt64] = [100_000_000, 400_000_000],
        navigationSettleDelayNanoseconds: UInt64 = 150_000_000,
        monitorInstaller: @escaping MonitorInstaller = { mask, handler in
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                MainActor.assumeIsolated {
                    handler(event)
                }
            }
        },
        monitorRemover: @escaping MonitorRemover = { token in
            NSEvent.removeMonitor(token)
        }
    ) {
        self.gestureSettleDelaysNanoseconds = gestureSettleDelaysNanoseconds
        self.navigationSettleDelayNanoseconds = navigationSettleDelayNanoseconds
        self.monitorInstaller = monitorInstaller
        self.monitorRemover = monitorRemover
    }

    func register(panel: BrowserPanel) {
        pruneDeadEntries()
        if let existing = entries[panel.id] {
            existing.settleTask?.cancel()
        }
        entries[panel.id] = Entry(panel: panel, settleTask: nil)
        installMonitorIfNeeded()
    }

    func unregister(panel: BrowserPanel) {
        if let existing = entries[panel.id],
           existing.panel == nil || existing.panel === panel {
            existing.settleTask?.cancel()
            entries.removeValue(forKey: panel.id)
        }
        pruneDeadEntries()
        removeMonitorIfEmpty()
    }

    func unregisterIfDeallocated(panelId: UUID) {
        if let existing = entries[panelId], existing.panel == nil {
            existing.settleTask?.cancel()
            entries.removeValue(forKey: panelId)
        }
        pruneDeadEntries()
        removeMonitorIfEmpty()
    }

    func cancelSettleTask(for panelId: UUID) {
        entries[panelId]?.settleTask?.cancel()
        entries[panelId]?.settleTask = nil
    }

    func scheduleGestureSettle(for panel: BrowserPanel) {
        guard var entry = entries[panel.id], entry.panel === panel else { return }
        entry.settleTask?.cancel()
        let delays = gestureSettleDelaysNanoseconds
        entry.settleTask = Task { @MainActor [weak panel] in
            for delay in delays {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                }
                guard !Task.isCancelled, let panel else { return }
                panel.reconcileOpticalMagnificationState(reason: "gestureSettle")
            }
        }
        entries[panel.id] = entry
    }

    func scheduleNavigationSettle(for panel: BrowserPanel, webView: WKWebView, reason: String) {
        guard var entry = entries[panel.id], entry.panel === panel else { return }
        entry.settleTask?.cancel()
        let delay = navigationSettleDelayNanoseconds
        entry.settleTask = Task { @MainActor [weak panel, weak webView] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let panel, let webView else { return }
            panel.syncOpticalMagnificationFromVisualViewport(for: webView, reason: "\(reason).settle")
            panel.reconcileOpticalMagnificationState(reason: "\(reason).settle")
        }
        entries[panel.id] = entry
    }

    @discardableResult
    func handleLocalEvent(
        _ event: NSEvent,
        eventTypeOverride: NSEvent.EventType? = nil
    ) -> NSEvent {
        pruneDeadEntries()
        removeMonitorIfEmpty()
        let eventType = eventTypeOverride ?? event.type
        guard eventType == .magnify || eventType == .smartMagnify else {
            return event
        }
        guard let eventWindow = event.window else {
            return event
        }
        let source = eventType == .smartMagnify ? "localMonitor.smartMagnify" : "localMonitor.magnify"
        // Collect matches before mutating `entries` inside `scheduleGestureSettle` to avoid COW copies per frame.
        var matchingPanels: [BrowserPanel] = []
        for entry in entries.values {
            guard let panel = entry.panel else { continue }
            let webView = panel.webView
            guard webView.window === eventWindow,
                  !webView.isHiddenOrHasHiddenAncestor,
                  webView.allowsMagnification else {
                continue
            }
            let localPoint = webView.convert(event.locationInWindow, from: nil)
            guard webView.bounds.contains(localPoint) else { continue }
            matchingPanels.append(panel)
        }
        for panel in matchingPanels {
            panel.noteOpticalMagnificationGestureActivity(source: source)
        }
        return event
    }

    private func installMonitorIfNeeded() {
        guard eventMonitor == nil, !entries.isEmpty else { return }
        eventMonitor = monitorInstaller([.magnify, .smartMagnify]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
    }

    private func removeMonitorIfEmpty() {
        guard entries.isEmpty, let token = eventMonitor else { return }
        eventMonitor = nil
        monitorRemover(token)
    }

    private func pruneDeadEntries() {
        for (panelId, entry) in entries where entry.panel == nil {
            entry.settleTask?.cancel()
            entries.removeValue(forKey: panelId)
        }
    }
}

extension BrowserPanel {
    var isOpticalMagnificationAdjusted: Bool {
        BrowserOpticalMagnificationPolicy.isAdjusted(webView.magnification)
    }

    func applyOpticalMagnificationPolicy() {
        let allows = BrowserOpticalMagnificationPolicy.allowsOpticalMagnification(
            isFigmaPane: isFigmaPaneForHiddenUnload
        )
        var policyChanged = false
        if webView.allowsMagnification != allows {
            webView.allowsMagnification = allows
            policyChanged = true
        }
        if let heldWebView = retainedFigmaPageWebView, heldWebView.allowsMagnification != allows {
            heldWebView.allowsMagnification = allows
            policyChanged = true
        }
        if !allows {
            _ = resetOpticalMagnificationIfNeeded(reason: "figmaPolicy")
        }
        if policyChanged {
#if DEBUG
            cmuxDebugLog(
                "browser.opticalMagnification.policy panel=\(id.uuidString.prefix(5)) " +
                "allows=\(allows ? 1 : 0) mag=\(String(format: "%.3f", Double(webView.magnification)))"
            )
#endif
        }
        reconcileOpticalMagnificationState(reason: "policy")
    }

    func reconcileOpticalMagnificationState(reason: String) {
        let adjusted = isOpticalMagnificationAdjusted
        guard adjusted != lastReportedOpticalMagnificationAdjusted else { return }
        lastReportedOpticalMagnificationAdjusted = adjusted
#if DEBUG
        cmuxDebugLog(
            "browser.opticalMagnification.reconcile panel=\(id.uuidString.prefix(5)) " +
            "adjusted=\(adjusted ? 1 : 0) mag=\(String(format: "%.3f", Double(webView.magnification))) " +
            "reason=\(reason)"
        )
#endif
        NotificationCenter.default.post(name: .paneZoomDidChange, object: self)
    }

    func noteOpticalMagnificationGestureActivity(source: String) {
        guard webView.allowsMagnification else { return }
        opticalMagnificationSyncGeneration &+= 1
        reconcileOpticalMagnificationState(reason: source)
        opticalMagnificationEventRegistry.scheduleGestureSettle(for: self)
    }

    func reconcileOpticalMagnificationAfterCommit(for committedWebView: WKWebView) {
        guard self.webView === committedWebView else { return }
        opticalMagnificationSyncGeneration &+= 1
        reconcileOpticalMagnificationState(reason: "didCommit")
        if committedWebView.allowsMagnification {
            opticalMagnificationEventRegistry.scheduleNavigationSettle(
                for: self,
                webView: committedWebView,
                reason: "didCommit"
            )
        }
    }

    func reconcileOpticalMagnificationAfterNavigationEnd(for finishedWebView: WKWebView, reason: String) {
        guard self.webView === finishedWebView else { return }
        opticalMagnificationSyncGeneration &+= 1
        reconcileOpticalMagnificationState(reason: reason)
        guard finishedWebView.allowsMagnification else { return }
        syncOpticalMagnificationFromVisualViewport(for: finishedWebView, reason: reason)
        opticalMagnificationEventRegistry.scheduleNavigationSettle(
            for: self,
            webView: finishedWebView,
            reason: reason
        )
    }

    func syncOpticalMagnificationFromVisualViewport(for targetWebView: WKWebView, reason: String) {
        guard self.webView === targetWebView, targetWebView.allowsMagnification else { return }
        let expectedObservationGeneration = webViewObservationGeneration
        let expectedSyncGeneration = opticalMagnificationSyncGeneration
        let magnificationBeforeEval = targetWebView.magnification
        targetWebView.evaluateJavaScript(
            "window.visualViewport ? window.visualViewport.scale : 1",
            in: nil,
            in: .defaultClient
        ) { [weak self, weak targetWebView] result in
            guard case .success(let raw) = result else { return }
            let scale = (raw as? NSNumber)?.doubleValue ?? (raw as? Double)
            guard let scale else { return }
            MainActor.assumeIsolated {
                guard let self,
                      let targetWebView,
                      self.webView === targetWebView,
                      self.webViewObservationGeneration == expectedObservationGeneration,
                      self.opticalMagnificationSyncGeneration == expectedSyncGeneration,
                      targetWebView.allowsMagnification else {
                    return
                }
                // Drop stale callbacks if magnification changed while JS evaluation was in flight
                // (for example, a user pinch or Cmd+0 reset landed before the callback returned).
                guard abs(targetWebView.magnification - magnificationBeforeEval)
                    <= BrowserOpticalMagnificationPolicy.adjustmentEpsilon else {
                    return
                }
                guard let target = BrowserOpticalMagnificationPolicy.syncedMagnification(
                    current: targetWebView.magnification,
                    visualViewportScale: scale
                ) else {
                    return
                }
#if DEBUG
                cmuxDebugLog(
                    "browser.opticalMagnification.syncVisualViewport panel=\(self.id.uuidString.prefix(5)) " +
                    "from=\(String(format: "%.3f", Double(targetWebView.magnification))) " +
                    "to=\(String(format: "%.3f", Double(target))) reason=\(reason)"
                )
#endif
                // Anchor at .zero so syncing a reloaded scrolled page keeps its current scroll origin.
                targetWebView.setMagnification(target, centeredAt: .zero)
                self.reconcileOpticalMagnificationState(reason: "\(reason).visualViewportSync")
            }
        }
    }

    @discardableResult
    func resetOpticalMagnificationIfNeeded(reason: String) -> Bool {
        opticalMagnificationSyncGeneration &+= 1
        opticalMagnificationEventRegistry.cancelSettleTask(for: id)
        let wasAdjusted = isOpticalMagnificationAdjusted
        let hadReportedAdjusted = lastReportedOpticalMagnificationAdjusted
        if wasAdjusted {
            webView.magnification = BrowserOpticalMagnificationPolicy.baselineMagnification
        }
        lastReportedOpticalMagnificationAdjusted = false
        guard wasAdjusted || hadReportedAdjusted else { return false }
#if DEBUG
        cmuxDebugLog(
            "browser.opticalMagnification.reset panel=\(id.uuidString.prefix(5)) " +
            "wasAdjusted=\(wasAdjusted ? 1 : 0) reason=\(reason)"
        )
#endif
        NotificationCenter.default.post(name: .paneZoomDidChange, object: self)
        return wasAdjusted
    }

    func tearDownOpticalMagnificationTracking(isClosing: Bool) {
        opticalMagnificationSyncGeneration &+= 1
        let wasAdjusted = isOpticalMagnificationAdjusted || lastReportedOpticalMagnificationAdjusted
        opticalMagnificationEventRegistry.unregister(panel: self)
        if isClosing {
            lastReportedOpticalMagnificationAdjusted = false
            if wasAdjusted {
                NotificationCenter.default.post(name: .paneZoomDidChange, object: self)
            }
        }
        // On web-view replacement (`isClosing == false`), keep `lastReportedOpticalMagnificationAdjusted`
        // intact so `bindWebView(replacement)` transitions `true -> false` and posts `.paneZoomDidChange`
        // once the new 1.0x web view is installed.
    }
}
