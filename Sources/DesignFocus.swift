// cmux-rbf #cm-73.2a
import Foundation
import CoreGraphics

/// Pure types and rules for Design Focus (cm-73.2a).
///
/// Holds `DesignFocusPair` (which terminal tab and which Figma tab are shown,
/// the shared-area ratio orientation) and `DesignFocusRouting` (the
/// routing decision table for pages, tabs, splits and moves entering a workspace).
enum DesignFocusPair {

    enum Orientation: Equatable, Sendable {
        case beside
        case below
    }

    enum Refusal: Error, Equatable, Sendable {
        case canvasLayout
        case noPageTab // cmux-rbf #cm-126.12: the second side is a Figma page or an Agent Pane
        case noTerminalTab
    }

    struct Tab: Equatable, Sendable {
        let id: UUID
        let paneId: UUID
        let isTerminal: Bool
        let isFigma: Bool
        /// cmux-rbf #cm-126.12: an Agent Pane. Never also Figma.
        let isAgentPane: Bool
        /// cmux-rbf #cm-73.45: a terminal tab's restart-stable surface id, what a Figma tab's owner names.
        let stableSurfaceId: UUID?
        /// cmux-rbf #cm-73.45: a Figma tab's owner, the stable surface id of the terminal that last opened or pointed it.
        /// cmux-rbf #cm-126.12: an Agent Pane's owner too.
        let ownerTerminalSurfaceId: UUID?
        /// cmux-rbf #cm-126.12: when Tom was last in this page, from his own click or key (`ProcessInfo.systemUptime`), or nil.
        let lastInAt: TimeInterval?

        init(
            id: UUID,
            paneId: UUID,
            isTerminal: Bool,
            isFigma: Bool,
            isAgentPane: Bool = false,
            stableSurfaceId: UUID? = nil,
            ownerTerminalSurfaceId: UUID? = nil,
            lastInAt: TimeInterval? = nil
        ) {
            self.id = id
            self.paneId = paneId
            self.isTerminal = isTerminal
            self.isFigma = isFigma
            self.isAgentPane = isAgentPane
            self.stableSurfaceId = stableSurfaceId
            self.ownerTerminalSurfaceId = ownerTerminalSurfaceId
            self.lastInAt = lastInAt
        }

        /// cmux-rbf #cm-126.12: a tab that can be the pair's second side.
        var isPage: Bool { isFigma || isAgentPane }
    }

    struct Pane: Equatable, Sendable {
        let id: UUID
        let frame: CGRect
        let tabs: [Tab]
        let selectedTabId: UUID?

        init(
            id: UUID,
            frame: CGRect,
            tabs: [Tab],
            selectedTabId: UUID? = nil
        ) {
            self.id = id
            self.frame = frame
            self.tabs = tabs
            self.selectedTabId = selectedTabId
        }
    }

    struct Selection: Equatable, Sendable {
        let terminalTab: Tab
        /// cmux-rbf #cm-126.12: was `figmaTab`; the page is a Figma page or an Agent Pane.
        let pageTab: Tab

        init(terminalTab: Tab, pageTab: Tab) {
            self.terminalTab = terminalTab
            self.pageTab = pageTab
        }
    }

    typealias PickResult = Result<Selection, Refusal>

    /// cmux-rbf #cm-73.45: which rule chose the terminal side. Only the Debug log reads it.
    enum TerminalRule: String, Equatable, Sendable {
        case focused
        case owner
        case last
        case nearest
    }

    // cmux-rbf #cm-73.2a
    static let entryAspectRatioLine: CGFloat = 1.0
    static let besideSwitchAspectRatio: CGFloat = 1.1
    static let belowSwitchAspectRatio: CGFloat = 0.9
    static let aspectRatioTolerance: CGFloat = 1e-9

    /// Decides whether the pair sits beside each other or stacked below, by the shared area's aspect ratio.
    /// On entry (current == nil), ratio >= 1.0 -> beside, else below.
    /// With current orientation, band prevents jitter: switch to beside at >= 1.1, back to below at < 0.9.
    static func orientation(areaSize: CGSize, current: Orientation? = nil) -> Orientation {
        guard areaSize.height > 0 else {
            return current ?? .below
        }
        let ratio = areaSize.width / areaSize.height
        switch current {
        case nil:
            return ratio >= entryAspectRatioLine ? .beside : .below
        case .below:
            return ratio >= besideSwitchAspectRatio - aspectRatioTolerance ? .beside : .below
        case .beside:
            return ratio < belowSwitchAspectRatio - aspectRatioTolerance ? .below : .beside
        }
    }

    /// Picks the terminal tab and the page tab (a Figma tab or an Agent Pane) to pair, or returns a refusal.
    ///
    /// The focused pane's selected tab wins when it is a page; else the rule in `pickWithRule`;
    /// the terminal side is the focused terminal, else the page tab's owner, else the terminal
    /// Tom was last in, else the terminal nearest the page side (see `pickWithRule`);
    /// nearest is by pane frame centres.
    static func pick(
        isCanvasLayout: Bool,
        focusedPaneId: UUID?,
        panes: [Pane],
        lastTerminalTabId: UUID? = nil
    ) -> PickResult {
        pickWithRule(
            isCanvasLayout: isCanvasLayout,
            focusedPaneId: focusedPaneId,
            panes: panes,
            lastTerminalTabId: lastTerminalTabId
        ).map(\.selection)
    }

    private typealias PagePick = (tab: Tab, pane: Pane)

    private static func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }

    private static func distanceSquared(from p1: CGPoint, to p2: CGPoint) -> CGFloat {
        let dx = p1.x - p2.x
        let dy = p1.y - p2.y
        return dx * dx + dy * dy
    }

    /// cmux-rbf #cm-126.12, step 2: the Agent Panes that can be picked. From a terminal, only the first one in pane order
    /// that terminal owns, the one its posts go to. From any other pane, every one whose agent's terminal is in the workspace.
    private static func pickableAgentPanes(panes: [Pane], focusedTerminal: Tab?, terminalTabs: [Tab]) -> [PagePick] {
        var found: [PagePick] = []
        for pane in panes {
            for tab in pane.tabs where tab.isAgentPane {
                if let focusedTerminal {
                    if let stable = focusedTerminal.stableSurfaceId, tab.ownerTerminalSurfaceId == stable {
                        found.append((tab, pane))
                    }
                } else if let owner = tab.ownerTerminalSurfaceId,
                          terminalTabs.contains(where: { $0.stableSurfaceId == owner }) {
                    found.append((tab, pane))
                }
            }
        }
        return focusedTerminal != nil ? Array(found.prefix(1)) : found
    }

    /// Step 3: today's Figma rule, moved here unchanged. Nil when the workspace has no Figma tab.
    private static func figmaRule(panes: [Pane], focusedPane: Pane?) -> PagePick? {
        let figmaPanes = panes.filter { pane in
            pane.tabs.contains(where: { $0.isFigma })
        }
        if figmaPanes.isEmpty {
            return nil
        }

        // Which Figma pane wins?
        // Focused Figma pane wins; else Figma pane nearest the focused pane (or first Figma pane).
        let chosenFigmaPane: Pane
        if let focusedPane, figmaPanes.contains(where: { $0.id == focusedPane.id }) {
            chosenFigmaPane = focusedPane
        } else if let focusedPane {
            let focusCenter = center(of: focusedPane.frame)
            chosenFigmaPane = figmaPanes.min(by: { p1, p2 in
                distanceSquared(from: focusCenter, to: center(of: p1.frame)) <
                distanceSquared(from: focusCenter, to: center(of: p2.frame))
            }) ?? figmaPanes[0]
        } else {
            chosenFigmaPane = figmaPanes[0]
        }

        let chosenFigmaTab: Tab
        if let selectedId = chosenFigmaPane.selectedTabId,
           let selected = chosenFigmaPane.tabs.first(where: { $0.id == selectedId && $0.isFigma }) {
            chosenFigmaTab = selected
        } else {
            chosenFigmaTab = chosenFigmaPane.tabs.first(where: { $0.isFigma })!
        }
        return (chosenFigmaTab, chosenFigmaPane)
    }

    /// Step 4: the Agent Panes and every Figma tab compete. From a terminal, a Figma tab another live terminal owns doesn't.
    /// The latest `lastInAt` wins. With none: the nearest pane (the first when none is focused); in it Figma before an Agent
    /// Pane, and among its Figma tabs the selected one, else the first in tab order, as `figmaRule` does.
    private static func latestOrNearest(
        agentPanes: [PagePick],
        panes: [Pane],
        focusedPane: Pane?,
        focusedTerminal: Tab?,
        terminalTabs: [Tab]
    ) -> PagePick {
        let agentTabIds = Set(agentPanes.map(\.tab.id))
        var candidates: [PagePick] = []
        for pane in panes {
            for tab in pane.tabs {
                if agentTabIds.contains(tab.id) {
                    candidates.append((tab, pane))
                } else if tab.isFigma {
                    if let focusedTerminal, let owner = tab.ownerTerminalSurfaceId,
                       owner != focusedTerminal.stableSurfaceId,
                       terminalTabs.contains(where: { $0.stableSurfaceId == owner }) {
                        continue
                    }
                    candidates.append((tab, pane))
                }
            }
        }

        if let top = candidates.compactMap({ $0.tab.lastInAt }).max() {
            return candidates.first(where: { $0.tab.lastInAt == top }) ?? candidates[0]
        }

        let nearestPane: Pane
        if let focusedPane {
            let focusCenter = center(of: focusedPane.frame)
            let holdsFigma: (Pane) -> Bool = { pane in candidates.contains { $0.pane.id == pane.id && $0.tab.isFigma } }
            nearestPane = candidates.map(\.pane).min(by: { p1, p2 in
                let d1 = distanceSquared(from: focusCenter, to: center(of: p1.frame))
                let d2 = distanceSquared(from: focusCenter, to: center(of: p2.frame))
                if d1 != d2 { return d1 < d2 }
                return holdsFigma(p1) && !holdsFigma(p2) // a tie goes to Figma
            }) ?? candidates[0].pane
        } else {
            nearestPane = candidates[0].pane
        }
        let inPane = candidates.filter { $0.pane.id == nearestPane.id }
        let figma = inPane.filter { $0.tab.isFigma }
        if let selected = figma.first(where: { $0.tab.id == nearestPane.selectedTabId }) { return selected }
        return figma.first ?? inPane[0]
    }

    /// cmux-rbf #cm-73.45: the terminal side is, in order: the focused terminal; else the terminal that owns the
    /// chosen page tab, wherever it sits (even behind another tab in its pane); else `lastTerminalTabId`, the
    /// terminal Tom was last in; else the terminal nearest the page side. A name that matches no live terminal
    /// falls to the next rule.
    static func pickWithRule(
        isCanvasLayout: Bool,
        focusedPaneId: UUID?,
        panes: [Pane],
        lastTerminalTabId: UUID? = nil
    ) -> Result<(selection: Selection, rule: TerminalRule), Refusal> {
        if isCanvasLayout {
            return .failure(.canvasLayout)
        }

        let terminalPanes = panes.filter { pane in
            pane.tabs.contains(where: { $0.isTerminal })
        }

        let focusedPane = panes.first(where: { $0.id == focusedPaneId })
        let focusedSelectedTab = focusedPane.flatMap { pane in
            pane.selectedTabId.flatMap { id in pane.tabs.first(where: { $0.id == id }) }
        }
        let allTerminalTabs = terminalPanes.flatMap { $0.tabs.filter { $0.isTerminal } }

        // cmux-rbf #cm-126.12: the page (the second side), in order.
        let chosenPageTab: Tab
        let chosenPagePane: Pane
        if let focusedPane, let selected = focusedSelectedTab, selected.isPage {
            // 1: the focused pane's selected tab is a page.
            chosenPageTab = selected
            chosenPagePane = focusedPane
        } else {
            let focusedTerminal = (focusedSelectedTab?.isTerminal == true) ? focusedSelectedTab : nil
            let pickable = pickableAgentPanes(panes: panes, focusedTerminal: focusedTerminal, terminalTabs: allTerminalTabs)
            if pickable.isEmpty {
                // 3: no Agent Pane to pick, so today's Figma rule.
                guard let figma = figmaRule(panes: panes, focusedPane: focusedPane) else {
                    return .failure(.noPageTab)
                }
                chosenPageTab = figma.tab
                chosenPagePane = figma.pane
            } else {
                // 4: those Agent Panes and every Figma tab compete.
                let winner = latestOrNearest(
                    agentPanes: pickable,
                    panes: panes,
                    focusedPane: focusedPane,
                    focusedTerminal: focusedTerminal,
                    terminalTabs: allTerminalTabs
                )
                chosenPageTab = winner.tab
                chosenPagePane = winner.pane
            }
        }

        if terminalPanes.isEmpty {
            return .failure(.noTerminalTab)
        }

        // Which terminal pane wins?
        // Focused terminal pane wins (meaning focused pane's selected tab is a terminal);
        // else the owner, else the last terminal, else the nearest (Figma pane itself has distance 0).
        let isFocusedTerminal: Bool
        if let focusedPane,
           let selectedId = focusedPane.selectedTabId,
           let selectedTab = focusedPane.tabs.first(where: { $0.id == selectedId }),
           selectedTab.isTerminal {
            isFocusedTerminal = true
        } else {
            isFocusedTerminal = false
        }

        let ownerTab = chosenPageTab.ownerTerminalSurfaceId.flatMap { owner in
            allTerminalTabs.first(where: { $0.stableSurfaceId == owner })
        }
        let lastTab = lastTerminalTabId.flatMap { last in
            allTerminalTabs.first(where: { $0.id == last })
        }

        let chosenTerminalTab: Tab
        let rule: TerminalRule
        if isFocusedTerminal, let focusedPane {
            rule = .focused
            if let selectedId = focusedPane.selectedTabId,
               let selected = focusedPane.tabs.first(where: { $0.id == selectedId && $0.isTerminal }) {
                chosenTerminalTab = selected
            } else {
                chosenTerminalTab = focusedPane.tabs.first(where: { $0.isTerminal })!
            }
        } else if let ownerTab {
            rule = .owner
            chosenTerminalTab = ownerTab
        } else if let lastTab {
            rule = .last
            chosenTerminalTab = lastTab
        } else {
            rule = .nearest
            let figmaCenter = center(of: chosenPagePane.frame)
            let chosenTerminalPane = terminalPanes.min(by: { p1, p2 in
                distanceSquared(from: figmaCenter, to: center(of: p1.frame)) <
                distanceSquared(from: figmaCenter, to: center(of: p2.frame))
            }) ?? terminalPanes[0]
            if let selectedId = chosenTerminalPane.selectedTabId,
               let selected = chosenTerminalPane.tabs.first(where: { $0.id == selectedId && $0.isTerminal }) {
                chosenTerminalTab = selected
            } else {
                chosenTerminalTab = chosenTerminalPane.tabs.first(where: { $0.isTerminal })!
            }
        }

        return .success((Selection(terminalTab: chosenTerminalTab, pageTab: chosenPageTab), rule))
    }
}

enum DesignFocusRouting {

    enum Target: Equatable, Sendable {
        case newTab
        case newSplit
        case movedIntoPairPane
        case pairTabNavigated
        case hiddenTabNavigated
        /// cmux-rbf #cm-126.12: an Agent Pane navigated by a post. Every address stays in cmux. An agent's call that asks for
        /// focus still ends the mode (`decide` checks that first).
        case agentPaneNavigated
    }

    /// cmux-rbf #cm-126.12: what the pair's second pane shows.
    enum SecondSide: Equatable, Sendable {
        case figma
        case agentPane
    }

    enum Asker: Equatable, Sendable {
        case user
        case agent
        case page
    }

    enum Outcome: Equatable, Sendable {
        case intoFigmaSide(selectKeyboard: Bool)
        case externalBrowser
        case behind
        case madeOutOfSight
        case endModeThenAsToday
        case asToday
    }

    /// Pure routing table decision for Design Focus.
    static func decide(
        url: URL?,
        showsAddressBar: Bool = false,
        target: Target,
        asker: Asker,
        wantsFocus: Bool = false,
        modeEnabled: Bool = true,
        wrapper: URL = FigmaPaneURL.previewPageURL,
        secondSide: SecondSide = .figma // cmux-rbf #cm-126.12
    ) -> Outcome {
        guard modeEnabled else {
            return .asToday
        }

        // Whatever the row, an agent's call that asks for focus ends the mode and shows what it made or moved.
        if wantsFocus && asker == .agent {
            return .endModeThenAsToday
        }

        // Tom's own Move Surface ends the mode
        if asker == .user && target == .movedIntoPairPane {
            return .endModeThenAsToday
        }

        let isFigma = FigmaTabMark.applies(address: url, showsAddressBar: showsAddressBar, wrapper: wrapper)

        if isFigma {
            switch target {
            case .newTab where secondSide == .agentPane, .newSplit where secondSide == .agentPane:
                // cmux-rbf #cm-126.12: the Agent Pane is the second side. Tom's Figma page takes its place by leaving the mode
                // and coming back (the caller); an agent's lands out of sight and the Agent Pane stays.
                switch asker {
                case .user, .page:
                    return .endModeThenAsToday
                case .agent:
                    return target == .newSplit ? .madeOutOfSight : .behind
                }
            case .newTab, .newSplit:
                switch asker {
                case .user:
                    return .intoFigmaSide(selectKeyboard: true)
                case .agent:
                    return .intoFigmaSide(selectKeyboard: false)
                case .page:
                    return .endModeThenAsToday
                }
            case .movedIntoPairPane:
                return .behind
            case .pairTabNavigated, .hiddenTabNavigated, .agentPaneNavigated:
                return .asToday
            }
        }

        let scheme = url?.scheme?.lowercased()
        let isHttp = (scheme == "http" || scheme == "https")

        if isHttp {
            switch target {
            case .newTab, .newSplit:
                switch asker {
                case .user, .agent:
                    return .externalBrowser
                case .page:
                    return .endModeThenAsToday
                }
            case .movedIntoPairPane:
                return .behind
            case .pairTabNavigated:
                return .externalBrowser
            case .hiddenTabNavigated, .agentPaneNavigated:
                return .asToday
            }
        }

        let isBlank = (url == nil || url?.absoluteString == "about:blank")

        if isBlank {
            switch target {
            case .newTab:
                switch asker {
                case .user, .page:
                    return .endModeThenAsToday
                case .agent:
                    return .behind
                }
            case .newSplit:
                switch asker {
                case .user:
                    return .endModeThenAsToday
                case .agent:
                    return .madeOutOfSight
                case .page:
                    return .endModeThenAsToday
                }
            case .movedIntoPairPane:
                return .behind
            case .pairTabNavigated, .hiddenTabNavigated, .agentPaneNavigated:
                return .asToday
            }
        }

        // Row 4: cmux pages (cmux-diff-viewer://) and local HTML (file://)
        switch target {
        case .newTab:
            switch asker {
            case .user, .page:
                return .endModeThenAsToday
            case .agent:
                return .behind
            }
        case .newSplit:
            switch asker {
            case .user:
                return .endModeThenAsToday
            case .agent:
                return .madeOutOfSight
            case .page:
                return .endModeThenAsToday
            }
        case .movedIntoPairPane:
            return .behind
        case .pairTabNavigated, .hiddenTabNavigated, .agentPaneNavigated:
            return .asToday
        }
    }
}
