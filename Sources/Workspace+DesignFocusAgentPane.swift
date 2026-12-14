import AppKit
import Bonsplit
import CmuxBrowser
import Foundation

// cmux-rbf #cm-126.12: Design Focus takes the Agent Pane: the reads, the page's last-in record, and the takeover of the
// Agent Pane's place by Tom's Figma page, kept out of `Workspace.swift`.

extension Workspace {

    // cmux-rbf #cm-126.12
    /// What the pair's second pane shows now: an Agent Pane, else Figma.
    var designFocusSecondSide: DesignFocusRouting.SecondSide {
        guard isDesignFocusActive,
              let second = bonsplitController.pairZoomPanes?.second,
              let tab = bonsplitController.selectedTab(inPane: second),
              let browser = panelIdFromSurfaceId(tab.id).flatMap({ panels[$0] as? BrowserPanel }),
              AgentPaneMark.isAgentPaneKind(owner: browser.ownerTerminalSurfaceId, kind: browser.ownedKind)
        else { return .figma }
        return .agentPane
    }

    // cmux-rbf #cm-152
    /// Opens the page the pair's second pane shows in the default browser, as the palette's "Open Current Page in Default Browser" does.
    /// False when there is nothing to open, or the open failed (the panel has already shown its alert).
    @discardableResult
    func openDesignFocusPageInDefaultBrowser() -> Bool {
        guard isDesignFocusActive,
              let second = bonsplitController.pairZoomPanes?.second,
              let tab = bonsplitController.selectedTab(inPane: second),
              let browser = panelIdFromSurfaceId(tab.id).flatMap({ panels[$0] as? BrowserPanel }) else { return false }
        return browser.openCurrentPageInDefaultBrowser(defaultBrowserOpenAction: Workspace.designFocusExternalOpen)
    }

    // cmux-rbf #cm-126.12
    /// Whether the mode is on and `panelID` is the selected tab of the pair's second pane: the pane on screen beside the terminal.
    func designFocusShows(_ panelID: UUID?) -> Bool {
        guard isDesignFocusActive, let panelID,
              let second = bonsplitController.pairZoomPanes?.second,
              let tab = bonsplitController.selectedTab(inPane: second) else { return false }
        return panelIdFromSurfaceId(tab.id) == panelID
    }

    // cmux-rbf #cm-126.12
    /// The terminal and page tabs for `enterDesignFocus`, read the way the picker reads them. Nil when either isn't a tab here.
    func designFocusSelection(terminalPanelId: UUID, pagePanelId: UUID) -> DesignFocusPair.Selection? {
        guard let terminalSurface = surfaceIdFromPanelId(terminalPanelId)?.uuid,
              let pageSurface = surfaceIdFromPanelId(pagePanelId)?.uuid else { return nil }
        let tabs = designFocusCandidatePanes().flatMap(\.tabs)
        guard let terminalTab = tabs.first(where: { $0.id == terminalSurface && $0.isTerminal }),
              let pageTab = tabs.first(where: { $0.id == pageSurface && $0.isPage }) else { return nil }
        return DesignFocusPair.Selection(terminalTab: terminalTab, pageTab: pageTab)
    }

    // cmux-rbf #cm-126.12
    /// Tom's Figma page takes the Agent Pane's place: leave the mode, run `open` (which makes or brings forward the page, as it
    /// runs outside the mode, and names the owner itself when a click names one), and enter again with the two directly, not
    /// through the picker.
    /// Callers have already run every check that can refuse the open. The arrangement he chose and the edge he left are put
    /// back, the keyboard goes to the page and its last-in time is set. When `open` makes nothing, the pair is entered again
    /// on the terminal and the Agent Pane, and this answers nil: the caller must not say the link was taken. When the page
    /// opened but entering again fails (no room to split its pane), he is out of the mode and the tab, the focus and the
    /// keyboard stay as `open` left them.
    func openFigmaPageInPlaceOfAgentPane(_ open: () -> BrowserPanel?) -> BrowserPanel? {
        guard designFocusSecondSide == .agentPane,
              let pair = bonsplitController.pairZoomPanes,
              let terminalPanelId = bonsplitController.selectedTab(inPane: pair.first).flatMap({ panelIdFromSurfaceId($0.id) }),
              let agentPanePanelId = bonsplitController.selectedTab(inPane: pair.second).flatMap({ panelIdFromSurfaceId($0.id) })
        else { return open() }
        let chosenOrientation = isDesignFocusOrientationPinned ? bonsplitController.pairZoomOrientation : nil
        let edge = bonsplitController.pairZoomDividerPosition

        func enterAgain(on pagePanelId: UUID) -> Bool {
            guard let selection = designFocusSelection(terminalPanelId: terminalPanelId, pagePanelId: pagePanelId),
                  enterDesignFocus(selection) else { return false }
            if let chosenOrientation {
                isDesignFocusOrientationPinned = true // his choice may equal the automatic one, and still must hold
                if bonsplitController.pairZoomOrientation != chosenOrientation {
                    bonsplitController.setPairZoomOrientation(chosenOrientation)
                }
            }
            if let edge { _ = bonsplitController.setPairZoomDividerPosition(edge) }
            return true
        }

        exitDesignFocus(reason: "figmaPageTakesAgentPane")
        guard let page = open() else {
            if !enterAgain(on: agentPanePanelId) { focusPanel(terminalPanelId) }
            return nil
        }
        page.lastInAt = ProcessInfo.processInfo.systemUptime // opening it was his own act, in the mode or not
        if enterAgain(on: page.id) { focusPanel(page.id) }
        return page
    }

    /// cmux-rbf #cm-126.12: set while the focus a socket command queued for the main queue runs: it runs after the command,
    /// with Tom's last input still fresh, but he didn't go there.
    private(set) static var isRunningFocusQueuedBySocketCommand = false

    static func runFocus(queuedBySocketCommand: Bool, _ body: () -> Void) {
        let outer = isRunningFocusQueuedBySocketCommand
        isRunningFocusQueuedBySocketCommand = queuedBySocketCommand
        defer { isRunningFocusQueuedBySocketCommand = outer }
        body()
    }

    /// cmux-rbf #cm-126.12: a real click, key, scroll or gesture, fresh enough that no agent's call could be it. The one test
    /// the terminal's record and the page's record share.
    static func isTomsOwnInput(_ event: NSEvent?, now: TimeInterval) -> Bool {
        guard let event else { return false }
        return isExplicitFocusInputType(event.type) && now - event.timestamp < lastTerminalInputMaxAge
    }

    /// cmux-rbf #cm-126.12: Tom was last in this Figma page or Agent Pane now. Sets `BrowserPanel.lastInAt`, which Design
    /// Focus's picker reads. Nothing is recorded while the mode is entered or left (both select tabs in the pair's panes with
    /// his key press still fresh), nor while a socket command runs, nor while the focus a socket command queued runs.
    func recordLastTomWasInPage(
        _ panelId: UUID,
        event: NSEvent?,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard !isEnteringDesignFocus, !isExitingDesignFocus,
              !TerminalController.shouldSuppressSocketCommandActivation(),
              !Self.isRunningFocusQueuedBySocketCommand,
              Self.isTomsOwnInput(event, now: now),
              let browser = panels[panelId] as? BrowserPanel,
              browser.isFigmaPaneForHiddenUnload
                || AgentPaneMark.isAgentPaneKind(owner: browser.ownerTerminalSurfaceId, kind: browser.ownedKind)
        else { return }
        browser.lastInAt = now
    }
}
