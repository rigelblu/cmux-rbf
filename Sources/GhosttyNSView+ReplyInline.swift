import AppKit
import GhosttyKit

// `cm-136.1` reply inline's release gather and pane accessors, split out of
// GhosttyTerminalView.swift. The stored properties stay in the class bodies.

extension GhosttyNSView {
    /// `cm-136.1` — a release that made or changed a selection in an agent
    /// pane brings up the Reply toolbar over it.
    ///
    /// The decision is ``ReplyInlineTrigger``, which runs its checks cheapest
    /// first through the closures below, so a release that is not a selection
    /// never reads one. `⌘⇧` stays `#cm-89`'s (the decision's first check, on
    /// the release flags `startReplyFromTerminalIfRequested` reads). It gathers
    /// the facts and acts on `.show`. A `cm-136.10` span it selected first is
    /// cleared again whenever no toolbar comes up.
    func showReplyInlineIfRequested(
        with event: NSEvent,
        pressFlags: NSEvent.ModifierFlags,
        didDrag: Bool,
        clickCount: Int,
        releaseSurfacePoint: NSPoint,
        surface: ghostty_surface_t
    ) {
        // First statement, as `startReplyFromTerminalIfRequested`'s is: `⌘⇧` is
        // `#cm-89`'s, and must not even create this pane's controller.
        guard !event.modifierFlags.contains([.command, .shift]) else { return }
        guard let terminalSurface, let window,
              let pane = terminalSurface.paneHost as? GhosttySurfaceScrollView else { return }
        // A release that shows makes the pane's controller. Any other release reads the
        // controller that exists, or the one production environment, and makes nothing.
        let environment = pane.replyInlineIfCreated?.environment
            ?? pane.replyInlineEnvironmentForNewController
            ?? ReplyInlineEnvironment.production
        let panelID = terminalSurface.id
        // `cm-136.10`: a drag the program kept (no Ghostty selection), that started
        // without `⇧` and ends with it held, is selected by cell first, so the decision
        // below reads that selection as it reads a `⇧`-drag's.
        let spanSelected = selectShiftJoinedSpan(
            event: event, didDrag: didDrag,
            releaseSurfacePoint: releaseSurfacePoint,
            environment: environment, panelID: panelID, surface: surface
        )
        let decision = ReplyInlineTrigger.decide(ReplyInlineTriggerInput(
            releaseModifiers: event.modifierFlags,
            pressModifiers: pressFlags,
            didDrag: didDrag,
            clickCount: clickCount,
            settingEnabled: environment.settingEnabled(),
            hasSelection: { environment.hasSelection(surface) },
            isAgentPane: { environment.isAgentPane(panelID) },
            readSelection: { [weak self] in
                guard let self, let surface = self.surface else { return nil }
                return environment.readSelection(self, surface)
            },
            grid: { environment.grid(surface) },
            sourcePanelID: panelID
        ))
        switch decision {
        case .ignore(let reason):
            // No highlight is left without a toolbar.
            if spanSelected { environment.clearSelection(surface) }
            #if DEBUG
            // Only a release that made or changed a selection says why it was
            // turned away, so ordinary clicks log nothing.
            switch reason {
            case .notAgentPane, .blankSelection:
                environment.log("ignore reason=\(reason) surface=\(panelID.uuidString.prefix(5))")
            default:
                break
            }
            #endif
        case .show(let passage):
            let shown = pane.showReplyInline(passage, in: window) { [weak self] in
                guard let self, let surface = self.surface, environment.hasSelection(surface) else { return nil }
                return environment.readSelection(self, surface)
            }
            // A pane narrower than the toolbar mounts none.
            if !shown, spanSelected { environment.clearSelection(surface) }
        }
    }
}

extension GhosttyNSView {
    /// `cm-136.10` — selects the drag's whole span when `ReplyInlineShiftJoin` says so.
    /// `true` when it selected the span. When Ghostty refused a cell it clears what the
    /// first cell selected, so no toolbar follows.
    private func selectShiftJoinedSpan(
        event: NSEvent,
        didDrag: Bool,
        releaseSurfacePoint: NSPoint,
        environment: ReplyInlineEnvironment,
        panelID: UUID,
        surface: ghostty_surface_t
    ) -> Bool {
        // One read of the grid serves both cells.
        var metrics: ReplyInlineShiftJoin.Metrics??
        func cell(at point: NSPoint) -> (column: UInt16, row: UInt16)? {
            if metrics == nil { metrics = .some(environment.spanMetrics(surface)) }
            guard let grid = metrics ?? nil else { return nil }
            return ReplyInlineShiftJoin.cell(at: point, metrics: grid)
        }
        // The flags `mouseDown` saw, not the gesture's: those read `[]` when the
        // gesture was cancelled, which would pass for a press with no modifiers.
        guard let press = pendingLeftMousePress else { return false }
        guard let span = ReplyInlineShiftJoin.span(ReplyInlineShiftJoinInput(
            pressFlags: press.flags,
            releaseFlags: event.modifierFlags,
            didDrag: didDrag,
            settingEnabled: { environment.settingEnabled() },
            hasSelection: { environment.hasSelection(surface) },
            mouseCaptured: { environment.mouseCaptured(surface) },
            isAgentPane: { environment.isAgentPane(panelID) },
            pressCell: { cell(at: press.surfacePoint) },
            releaseCell: { cell(at: releaseSurfacePoint) }
        )) else { return false }
        let selected = environment.selectSpan(
            surface,
            (span.startColumn, span.startRow),
            (span.endColumn, span.endRow)
        )
        #if DEBUG
        environment.log(
            "shiftJoin selected=\(selected ? 1 : 0) start=\(span.startColumn),\(span.startRow) end=\(span.endColumn),\(span.endRow)"
        )
        #endif
        if !selected { environment.clearSelection(surface) }
        return selected
    }
}

extension GhosttySurfaceScrollView {
    /// This pane's Reply toolbar. Mounted here, in the AppKit layer the find
    /// bar uses, and never from a SwiftUI panel container: portal-hosted
    /// terminal views can sit above SwiftUI during split and workspace churn.
    var replyInline: ReplyInlineToolbarController {
        if let existing = replyInlineStorage { return existing }
        let created = ReplyInlineToolbarController(
            host: self,
            environment: replyInlineEnvironmentForNewController
        )
        replyInlineStorage = created
        return created
    }

    /// Whether this pane has made its controller yet; a `⌘⇧` release (which is
    /// `#cm-89`'s) must leave it unmade.
    var replyInlineIfCreated: ReplyInlineToolbarController? { replyInlineStorage }

    @discardableResult
    func showReplyInline(
        _ passage: ReplyInlinePassage,
        in window: NSWindow,
        currentSelection: @escaping () -> ReplyInlineSelectionGeometry?
    ) -> Bool {
        replyInline.show(passage, contentFrame: sessionContentFrame, in: window, currentSelection: currentSelection)
    }
}
