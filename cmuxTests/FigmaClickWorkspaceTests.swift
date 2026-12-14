import AppKit
import Bonsplit
import CmuxBrowser
import CmuxPanes
import CmuxSettings
import Foundation
import Testing
import struct CmuxSettings.AppCatalogSection

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The `Workspace` method that acts on ``FigmaClickRoute``. Every test builds on
/// the served read-view page production loads (`cm-73.39`; nothing is written)
/// and its own `UserDefaults` suite, so none touches the shared browser setting. The panes
/// the fixture builds never fall back to the system browser. The pane a click
/// makes still reads the shared browser setting inside `newBrowserSurface`: if
/// the browser is turned off in `.standard` while these run, that pane's address
/// goes to the system browser.
@MainActor
@Suite("FigmaClickWorkspace", .serialized)
struct FigmaClickWorkspaceTests {

    /// One workspace holding a terminal, with defaults of its own.
    @MainActor
    private final class Fixture {
        let workspace = Workspace()
        let page = FigmaPaneURL.previewPageURL
        let defaults: UserDefaults
        private let suiteName = "figma-click-workspace-tests-\(UUID().uuidString)"
        let terminalId: UUID

        init() throws {
            _ = NSApplication.shared
            defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            defaults.set(false, forKey: BrowserAvailabilitySettings.disabledKey)
            terminalId = try #require(workspace.focusedPanelId)
            workspace.figmaClickEnvironment = FigmaClickEnvironment(page: page, defaults: defaults)
        }

        func cleanup() {
            workspace.teardownAllPanels()
            defaults.removePersistentDomain(forName: suiteName)
        }

        var panelCount: Int { workspace.panels.count }
        var tabCount: Int { workspace.bonsplitController.allTabIds.count }
        var browserPanelIds: Set<UUID> {
            Set(workspace.panels.values.compactMap { ($0 as? BrowserPanel)?.id })
        }

        /// A browser pane in a new split to the right of the terminal (or of `source`).
        @discardableResult
        func addBrowser(
            _ address: String,
            addressBar: Bool = false,
            from source: UUID? = nil,
            insertFirst: Bool = false
        ) throws -> BrowserPanel {
            try #require(workspace.newBrowserSplit(
                from: source ?? terminalId,
                orientation: .horizontal,
                insertFirst: insertFirst,
                url: URL(string: address),
                focus: false,
                // Never hand the address to the system browser, whatever `.standard` holds.
                allowsExternalBrowserFallback: false,
                chromeVisibility: BrowserChromeVisibility(omnibarVisible: addressBar)
            ))
        }

        /// What the pane loads for a link: the editor as given, or the read view on a frame.
        func address(_ link: String, node: String? = nil) throws -> String {
            try FigmaPaneURL.destination(for: URL(string: link)!, node: node, wrapper: page).url.absoluteString
        }

        func click(_ link: String) -> Bool {
            workspace.openClickedFigmaLink(URL(string: link)!, sourcePanelId: terminalId, page: page, defaults: defaults)
        }

        /// The address the pane was last told to load. `navigate` records it at
        /// once; `currentURL` follows the commit.
        func loading(_ panel: BrowserPanel) -> String? {
            panel.navigationDelegate?.lastAttemptedURL?.absoluteString ?? panel.currentURL?.absoluteString
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try body(fixture)
    }

    @Test("clicked file uses the same shape rule as CLI open")
    func clickedFileUsesSourceShape() throws {
        for (width, height): (CGFloat, CGFloat) in [(600, 900), (1300, 900)] {
            try withFixture { f in
                f.workspace.bonsplitController.setContainerFrame(CGRect(x: 0, y: 0, width: width, height: height))
                #expect(f.click("https://www.figma.com/design/NEW/name"))
                let browser = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }.first)
                let pane = try #require(f.workspace.paneId(forPanelId: browser.id))
                let source = try #require(f.workspace.paneId(forPanelId: f.terminalId))
                let frames = f.workspace.bonsplitController.layoutSnapshot().panes
                let a = try #require(frames.first { $0.paneId == source.id.uuidString }?.frame)
                let b = try #require(frames.first { $0.paneId == pane.id.uuidString }?.frame)
                #expect(width < height ? b.y > a.y : b.x > a.x)
                #expect(browser.figmaBoardLayoutBinding == nil)
            }
        }
    }

    @Test("clicked file reuses a right pane even when the source is tall")
    func clickedFileReusesRightPane() throws {
        try withFixture { f in
            f.workspace.bonsplitController.setContainerFrame(CGRect(x: 0, y: 0, width: 1272, height: 917))
            let existing = try f.addBrowser("https://www.figma.com/design/OTHER/name")
            let target = try #require(f.workspace.paneId(forPanelId: existing.id))
            let before = f.browserPanelIds
            #expect(f.click("https://www.figma.com/design/NEW/name"))
            let created = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }.first { !before.contains($0.id) })
            #expect(f.workspace.paneId(forPanelId: created.id) == target)
            #expect(f.workspace.bonsplitController.allPaneIds.count == 2)
        }
    }

    private let key = "https://www.figma.com/design/KEY"

    @Test("a clicked whole-file link makes a pane that fits once; a clicked frame link, a board and a deck do not")
    func clickedLinkSetsTheFitMark() throws {
        for (link, fits): (String, Bool) in [
            ("https://www.figma.com/design/NEW/name", true),
            ("https://www.figma.com/design/NEW/name?node-id=1-2", false),
            ("https://www.figma.com/board/NEW/name", false),
            ("https://www.figma.com/slides/NEW/name", false)
        ] {
            try withFixture { f in
                #expect(f.click(link), "\(link)")
                let browser = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }.first)
                #expect(browser.figmaFitMark.isPending == fits, "\(link)")
            }
        }
    }

    @Test("a pane already on the file keeps its mark clear when a link moves it: a frame link never fits")
    func movingAPaneSetsNoFitMark() throws {
        try withFixture { f in
            let pane = try f.addBrowser(f.address("https://www.figma.com/design/KEY/old-name?node-id=1-1"))
            #expect(f.click("https://www.figma.com/design/KEY/name?node-id=3-4"))
            #expect(!pane.figmaFitMark.isPending)
        }
    }

    @Test("W1 a Figma pane on the file, a link with a frame: it moves to the frame on its own path, and nothing is added")
    func w1MovesThePane() throws {
        try withFixture { f in
            let pane = try f.addBrowser(f.address("\(key)/old-name?node-id=1-1"))
            let panels = f.panelCount, tabs = f.tabCount

            #expect(f.click("\(key)/new-name?node-id=12-2"))

            #expect(f.loading(pane) == (try f.address("\(key)/old-name", node: "12-2")))
            #expect(f.workspace.focusedPanelId == pane.id)
            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W2 a Figma pane that is the editor, a link with a frame: it becomes the read view, and no pane is added")
    func w2EditorBecomesReadView() throws {
        try withFixture { f in
            let pane = try f.addBrowser("\(key)/old-name")
            let panels = f.panelCount, tabs = f.tabCount

            #expect(f.click("\(key)/new-name?node-id=12-2"))

            let moved = try #require(f.loading(pane))
            #expect(moved == (try f.address("\(key)/old-name", node: "12-2")))
            #expect(moved.hasPrefix(FigmaPaneURL.previewPageURL.absoluteString + "?")) // cmux-rbf #cm-73.40
            #expect(f.workspace.focusedPanelId == pane.id)
            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W3 a Figma pane on the file, a link with no frame: it is the front tab of its pane, and its address is unchanged")
    func w3BringsThePaneForward() throws {
        try withFixture { f in
            let pane = try f.addBrowser("\(key)/old-name")
            let paneId = try #require(f.workspace.paneId(forPanelId: pane.id))
            // Another tab in front of the Figma tab, and the terminal holding focus.
            let other = try #require(f.workspace.newBrowserSurface(
                inPane: paneId, url: URL(string: "https://example.com/"), focus: false,
                allowsExternalBrowserFallback: false
            ))
            let otherTab = try #require(f.workspace.surfaceIdFromPanelId(other.id))
            f.workspace.bonsplitController.selectTab(otherTab)
            f.workspace.focusPanel(f.terminalId)
            let figmaTab = try #require(f.workspace.surfaceIdFromPanelId(pane.id))
            try #require(f.workspace.bonsplitController.selectedTab(inPane: paneId)?.id == otherTab)
            let before = f.loading(pane)
            let panels = f.panelCount, tabs = f.tabCount

            #expect(f.click("\(key)/new-name"))

            #expect(f.workspace.bonsplitController.selectedTab(inPane: paneId)?.id == figmaTab)
            #expect(f.workspace.focusedPanelId == pane.id)
            #expect(f.loading(pane) == before)
            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W4 no Figma pane: one tab is added with its address bar hidden, the read view for a frame and the editor for none")
    func w4OpensANewTab() throws {
        try withFixture { f in
            let before = f.browserPanelIds
            let panels = f.panelCount

            #expect(f.click("\(key)/name?node-id=12-2"))
            let framed = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }
                .first { !before.contains($0.id) })
            #expect(!framed.isOmnibarVisible)
            #expect(f.workspace.focusedPanelId == framed.id)
            #expect(framed.currentURL?.absoluteString == (try f.address("\(key)/name", node: "12-2")))
            #expect(f.panelCount == panels + 1)

            let beforeSecond = f.browserPanelIds
            #expect(f.click("https://www.figma.com/design/OTHER/name"))
            let bare = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }
                .first { !beforeSecond.contains($0.id) })
            #expect(!bare.isOmnibarVisible)
            #expect(bare.currentURL?.absoluteString == "https://www.figma.com/design/OTHER/name")
            #expect(f.panelCount == panels + 2)
        }
    }

    @Test("W5 a Figma pane on a different file is not touched, and one tab is added")
    func w5DifferentFile() throws {
        try withFixture { f in
            let pane = try f.addBrowser("https://www.figma.com/design/OTHER/name")
            let before = f.loading(pane)
            let panels = f.panelCount

            #expect(f.click("\(key)/name?node-id=12-2"))

            #expect(f.loading(pane) == before)
            #expect(f.panelCount == panels + 1)
        }
    }

    @Test("W6 an ordinary browser pane on the file is not moved, and one tab is added")
    func w6OrdinaryPaneUntouched() throws {
        try withFixture { f in
            let pane = try f.addBrowser("\(key)/name", addressBar: true)
            let before = f.loading(pane)
            let panels = f.panelCount

            #expect(f.click("\(key)/name?node-id=12-2"))

            #expect(f.loading(pane) == before)
            #expect(f.panelCount == panels + 1)
        }
    }

    @Test("W7 a link that is not a Figma file link: the method returns false and adds nothing")
    func w7NotOurs() throws {
        try withFixture { f in
            let panels = f.panelCount, tabs = f.tabCount
            for link in ["https://example.com/", "https://www.figma.com/proto/KEY/name"] {
                #expect(!f.click(link), "\(link)")
            }
            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W8 cmux's browser turned off: false, nothing added")
    func w8BrowserOff() throws {
        try withFixture { f in
            f.defaults.set(true, forKey: BrowserAvailabilitySettings.disabledKey)
            let panels = f.panelCount, tabs = f.tabCount

            #expect(!f.click("\(key)/name?node-id=12-2"))

            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W11 openTerminalBrowserLink itself takes a framed Figma link into a pane with no address bar to the right of the terminal")
    func w11TerminalCallerCallsTheRule() throws {
        try withFixture { f in
            let terminalPane = try #require(f.workspace.paneId(forPanelId: f.terminalId))
            let before = f.browserPanelIds

            let took = f.workspace.openTerminalBrowserLink(
                url: URL(string: "\(key)/name?node-id=12-2")!, sourcePanelId: f.terminalId
            )

            #expect(took)
            let added = try #require(f.workspace.panels.values.compactMap { $0 as? BrowserPanel }
                .first { !before.contains($0.id) })
            #expect(!added.isOmnibarVisible)
            let addedPane = try #require(f.workspace.paneId(forPanelId: added.id))
            #expect(addedPane != terminalPane)
            #expect(f.workspace.bonsplitController.allPaneIds.count == 2)
        }
    }

    @Test("W12 a person's link settings win: an external-open pattern that matches figma.com sends the link out once, and no pane is made or moved")
    func w12LinkSettingsWin() throws {
        try withFixture { f in
            f.defaults.set(true, forKey: BrowserLinkOpenSettings.openTerminalLinksInCmuxBrowserKey)
            f.defaults.set([".*figma\\.com.*"], forKey: BrowserLinkOpenSettings.browserExternalOpenPatternsKey)
            let pane = try f.addBrowser("\(key)/name")
            let before = f.loading(pane)
            let panels = f.panelCount, tabs = f.tabCount
            let link = try #require(URL(string: "\(key)/name?node-id=12-2"))
            var externallyOpened: [URL] = []
            let terminalId = f.terminalId
            let workspace = f.workspace
            let coordinator = TerminalLinkOpenCoordinator(
                defaults: f.defaults,
                containerResolver: { _, panelId in panelId == terminalId ? workspace : nil },
                externalOpen: { url in
                    externallyOpened.append(url)
                    return true
                },
                deferOperation: { operation in operation() }
            )

            #expect(coordinator.open(TerminalLinkOpenRequest(
                rawValue: link.absoluteString,
                sourceWorkspaceId: nil,
                sourcePanelId: terminalId,
                workingDirectory: nil
            )))

            #expect(externallyOpened == [link])
            #expect(f.loading(pane) == before)
            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W13 this workspace only: a Figma pane on the file in another workspace is not moved, and this one gets a tab")
    func w13ThisWorkspaceOnly() throws {
        let first = try Fixture()
        defer { first.cleanup() }
        let second = try Fixture()
        defer { second.cleanup() }
        let elsewhere = try second.addBrowser("\(key)/name")
        let before = second.loading(elsewhere)
        let panels = first.panelCount

        #expect(first.click("\(key)/name?node-id=12-2"))

        #expect(second.loading(elsewhere) == before)
        #expect(first.panelCount == panels + 1)
    }

    @Test("W14 the order handed over is the split tree's: of five panes on one file, built last-in-tree first, the first in the tree moves")
    func w14TreeOrder() throws {
        for round in 1...5 {
            try withFixture { f in
                // Each split of the terminal's pane puts the new pane between the
                // terminal and the earlier ones, so the tree reads p5 ... p1.
                var panes: [BrowserPanel] = []
                for index in 1...5 {
                    panes.append(try f.addBrowser("\(key)/p\(index)"))
                }
                let before = panes.map { f.loading($0) }

                #expect(f.click("\(key)/anything?node-id=12-2"), "round \(round)")

                let moved = panes.indices.filter { f.loading(panes[$0]) != before[$0] }
                #expect(moved == [4], "round \(round): moved \(moved.map { $0 + 1 })")
                #expect(f.loading(panes[4]) == (try f.address("\(key)/p5", node: "12-2")), "round \(round)")
            }
        }
    }

    /// A workspace restored from a snapshot with its browser panes left as
    /// placeholders, as after a restart and before the tabs are shown.
    private func restoredWithDeferredFigmaPane(
        _ f: Fixture,
        address: String,
        addressBar: Bool = false
    ) throws -> (workspace: Workspace, pane: UUID, terminal: UUID) {
        let source = Workspace()
        defer { source.retireFromOwningTabManager() }
        let sourceTerminal = try #require(source.focusedPanelId)
        let sourceBrowser = try #require(source.newBrowserSplit(
            from: sourceTerminal,
            orientation: .horizontal,
            url: URL(string: address),
            focus: false,
            // Never hand the address to the system browser, whatever `.standard` holds.
            allowsExternalBrowserFallback: false,
            chromeVisibility: BrowserChromeVisibility(omnibarVisible: addressBar)
        ))
        let snapshot = source.sessionSnapshot(includeScrollback: false)
        let restored = Workspace()
        let remap = restored.restoreSessionSnapshot(snapshot, deferBrowserPanels: true)
        let pane = try #require(remap[sourceBrowser.id])
        let terminal = try #require(remap[sourceTerminal])
        try #require(restored.panels[pane] is DeferredBrowserPanel)
        return (restored, pane, terminal)
    }

    @Test("W15 a restored Figma tab not yet shown, on the file, a link with a frame: it is shown and moves, and no pane is added")
    func w15DeferredPaneMoves() throws {
        try withFixture { f in
            let (restored, paneId, terminal) = try restoredWithDeferredFigmaPane(f, address: "\(key)/old-name")
            defer { restored.teardownAllPanels() }
            let panels = restored.panels.count

            #expect(restored.openClickedFigmaLink(
                URL(string: "\(key)/new-name?node-id=12-2")!, sourcePanelId: terminal, page: f.page, defaults: f.defaults
            ))

            let pane = try #require(restored.panels[paneId] as? BrowserPanel)
            #expect(f.loading(pane) == (try f.address("\(key)/old-name", node: "12-2")))
            #expect(restored.focusedPanelId == paneId)
            #expect(restored.panels.count == panels)
        }
    }

    @Test("W16 a restored Figma tab not yet shown, on the file, a link with no frame: it comes forward, and no pane is added")
    func w16DeferredPaneComesForward() throws {
        try withFixture { f in
            let (restored, paneId, terminal) = try restoredWithDeferredFigmaPane(f, address: "\(key)/old-name")
            defer { restored.teardownAllPanels() }
            let panels = restored.panels.count

            #expect(restored.openClickedFigmaLink(
                URL(string: "\(key)/new-name")!, sourcePanelId: terminal, page: f.page, defaults: f.defaults
            ))

            #expect(restored.focusedPanelId == paneId)
            #expect(restored.panels.count == panels)
        }
    }

    @Test("W17 a restored Figma tab with its address bar showing is not counted: a tab is added and it stays as it was")
    func w17DeferredPaneWithAddressBarNotCounted() throws {
        try withFixture { f in
            let (restored, paneId, terminal) = try restoredWithDeferredFigmaPane(f, address: "\(key)/old-name", addressBar: true)
            defer { restored.teardownAllPanels() }
            let panels = restored.panels.count

            #expect(restored.openClickedFigmaLink(
                URL(string: "\(key)/new-name?node-id=12-2")!, sourcePanelId: terminal, page: f.page, defaults: f.defaults
            ))

            #expect(restored.panels[paneId] is DeferredBrowserPanel)
            #expect(restored.panels.count == panels + 1)
        }
    }

    @Test("W18 two Figma tabs on the file in one pane: the first in tab order moves")
    func w18TabOrderInsideOnePane() throws {
        try withFixture { f in
            let first = try f.addBrowser("\(key)/first")
            let paneId = try #require(f.workspace.paneId(forPanelId: first.id))
            let second = try #require(f.workspace.newBrowserSurface(
                inPane: paneId,
                url: URL(string: "\(key)/second"),
                focus: false,
                insertAtEnd: true,
                allowsExternalBrowserFallback: false,
                chromeVisibility: BrowserChromeVisibility(omnibarVisible: false)
            ))
            let order = f.workspace.surfaceIdsInTabOrder(inPaneId: paneId.id)
                .compactMap { f.workspace.panelId(forSurfaceId: $0) }
            try #require(order == [first.id, second.id])
            let secondBefore = f.loading(second)

            #expect(f.click("\(key)/anything?node-id=12-2"))

            #expect(f.loading(first) == (try f.address("\(key)/first", node: "12-2")))
            #expect(f.loading(second) == secondBefore)
        }
    }

    @Test("W19 a link the embedded browser's URL policy refuses is not taken: false, and nothing is added")
    func w19UrlPolicyRefuses() throws {
        try withFixture { f in
            f.defaults.set("example.com", forKey: BrowserURLAllowlistPolicy.userDefaultsKey)
            let panels = f.panelCount, tabs = f.tabCount

            #expect(!f.click("\(key)/name"))

            #expect(f.panelCount == panels)
            #expect(f.tabCount == tabs)
        }
    }

    @Test("W20 a click that makes a pane publishes the socket's read snapshot before it returns, with no wait")
    func w20ClickThatMakesAPanePublishesTheSocketSnapshot() throws {
        try withFixture { f in
            let store = TerminalController.shared.socketReadSnapshotStore

            // Nothing here yields, so a generation bump is the click's own publish
            // and not the refresh the app schedules for the next actor turn.
            // Not checked: that the publish comes after the pane exists. A bare
            // `Workspace()` is not registered with the app, so the published
            // `surface.list` never holds its panes.
            let before = store.read().generation
            #expect(f.click("\(key)/name?node-id=12-2"))
            #expect(store.read().generation != before)
        }
    }
}

// cmux-rbf #cm-126.12: Design Focus takes the Agent Pane (Scenario 174, the entrances Tom uses). While the Agent Pane shows,
// his Figma page takes its place; the Agent Pane is never covered. Tests enter through `enterOutiePair`, the key's path.
extension FigmaClickWorkspaceTests {

    private typealias Panes = (terminal: PaneID, outie: PaneID)

    @MainActor
    private final class ExternalOpens { var urls: [URL] = [] }

    /// The default-browser recorder for the length of `body`.
    private func withExternalOpens(_ body: (ExternalOpens) throws -> Void) rethrows {
        let opens = ExternalOpens()
        let previous = Workspace.designFocusExternalOpen
        Workspace.designFocusExternalOpen = DefaultBrowserOpenAction { url in
            opens.urls.append(url)
            return true
        }
        defer { Workspace.designFocusExternalOpen = previous }
        try body(opens)
    }

    private func stableId(_ f: Fixture) throws -> UUID {
        try #require(f.workspace.terminalPanel(for: f.terminalId)).stableSurfaceId
    }

    /// The terminal's Agent Pane, to its right, as `show` makes it.
    private func addOutie(_ f: Fixture) throws -> BrowserPanel {
        let terminal = try #require(f.workspace.terminalPanel(for: f.terminalId))
        terminal.adoptStableSurfaceId(UUID())
        return try #require(f.workspace.openAgentPane(
            beside: f.terminalId, url: URL(string: "https://example.org/one")!, owner: terminal.stableSurfaceId
        ))
    }

    @discardableResult
    private func enterOutiePair(_ f: Fixture, _ outie: BrowserPanel) throws -> Panes {
        let terminalPane = try #require(f.workspace.paneId(forPanelId: f.terminalId))
        let outiePane = try #require(f.workspace.paneId(forPanelId: outie.id))
        // The key from the outie: a focused page wins the pick, so a Figma tab elsewhere can't take the pair.
        f.workspace.focusPanel(outie.id)
        _ = f.workspace.toggleDesignFocus()
        f.workspace.focusPanel(f.terminalId)
        try #require(f.workspace.bonsplitController.pairZoomPanes?.first == terminalPane)
        try #require(f.workspace.bonsplitController.pairZoomPanes?.second == outiePane)
        return (terminalPane, outiePane)
    }

    /// Ask for a rig that is right before asking for a fault: the mode is on the terminal and its outie.
    private func requirePair(_ f: Fixture, _ panes: Panes) throws {
        try #require(f.workspace.bonsplitController.pairZoomPanes?.first == panes.terminal)
        try #require(f.workspace.bonsplitController.pairZoomPanes?.second == panes.outie)
    }

    /// The page he opened is in the second pane with his keyboard, the mode is on, the outie's pane is as it was.
    @discardableResult
    private func expectTookTheOutiesPlace(_ f: Fixture, before: Set<UUID>, owner: UUID?, _ panes: Panes) throws -> BrowserPanel {
        let created = f.workspace.panels.values.compactMap { $0 as? BrowserPanel }.first { !before.contains($0.id) }
        let figma = try #require(created, "no Figma page was made")
        let controller = f.workspace.bonsplitController
        #expect(f.workspace.isDesignFocusActive, "the mode ended")
        #expect(controller.pairZoomPanes?.first == panes.terminal)
        #expect(controller.pairZoomPanes?.second == f.workspace.paneId(forPanelId: figma.id), "the pair's second pane isn't the new page's")
        #expect(f.workspace.focusedPanelId == figma.id, "the keyboard isn't in the page")
        #expect(controller.tabs(inPane: panes.outie).count == 1, "the outie's pane holds \(controller.tabs(inPane: panes.outie).count) tabs")
        #expect(figma.ownerTerminalSurfaceId == owner, "the page's owner is \(String(describing: figma.ownerTerminalSurfaceId)), not \(String(describing: owner))")
        return figma
    }

    @Test("174 a Figma link clicked in the terminal takes the outie's place: the mode stays, the page has the keyboard, the outie's pane keeps one tab")
    func clickInTheTerminalWhileTheOutieShowsTakesItsPlace() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            let before = f.browserPanelIds

            #expect(f.click("https://www.figma.com/design/NEW/name"))

            try expectTookTheOutiesPlace(f, before: before, owner: try stableId(f), panes)
        }
    }

    @Test("174 the palette's New Tab (Figma) takes the outie's place the same way")
    func paletteFigmaRowWhileTheOutieShowsTakesItsPlace() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            let before = f.browserPanelIds

            let made = f.workspace.openFigmaTabInFocusedPane(defaults: f.defaults, openExternally: { _ in })

            #expect(made != nil)
            try expectTookTheOutiesPlace(f, before: before, owner: nil, panes)
        }
    }

    @Test("174 when the mode can't be entered again, the Figma page he asked for stays in front with the keyboard")
    func paletteFigmaRowWithNoRoomToEnterAgainLeavesThePageInFront() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            let controller = f.workspace.bonsplitController
            // His terminal's pane is 190 pt wide, as in the app: half of it is under Bonsplit's 100 pt minimum.
            controller.setContainerFrame(CGRect(x: 0, y: 0, width: 400, height: 1000))
            let before = f.browserPanelIds

            let made = try #require(f.workspace.openFigmaTabInFocusedPane(defaults: f.defaults, openExternally: { _ in }))

            #expect(!f.browserPanelIds.subtracting(before).isEmpty, "no page was made")
            #expect(!f.workspace.isDesignFocusActive, "the rig had room: entering again worked")
            let pane = try #require(f.workspace.paneId(forPanelId: made.id))
            let tab = try #require(f.workspace.surfaceIdFromPanelId(made.id))
            #expect(controller.selectedTab(inPane: pane)?.id == tab, "the page he asked for is behind another tab")
            #expect(f.workspace.focusedPanelId == made.id, "the keyboard is not in the page he asked for")
            #expect(made.lastInAt != nil, "opening it was his own act")
        }
    }

    @Test("174 a link with a frame to a file already open in another pane moves that pane into the pair, and adds none")
    func clickOnAFileOpenElsewhereWhileTheOutieShows() throws {
        try withFixture { f in
            let existing = try f.addBrowser("\(key)/old-name")
            let existingPane = try #require(f.workspace.paneId(forPanelId: existing.id))
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            let panels = f.panelCount

            #expect(f.click("\(key)/new-name?node-id=12-2"))

            let controller = f.workspace.bonsplitController
            #expect(f.workspace.isDesignFocusActive)
            #expect(controller.pairZoomPanes?.first == panes.terminal)
            #expect(controller.pairZoomPanes?.second == existingPane)
            #expect(f.workspace.focusedPanelId == existing.id)
            #expect(existing.ownerTerminalSurfaceId == (try stableId(f)), "the clicked terminal is not the page's owner")
            #expect(controller.tabs(inPane: panes.outie).count == 1)
            #expect(controller.pairShowsDesignControls, "the Figma page that took the pair has no design controls")
            #expect(existing.lastInAt != nil, "opening the page was his own act, and it has no last-in time")
            #expect(f.panelCount == panels)
        }
    }

    @Test("174 a link with no frame to a file already open in another pane brings that pane into the pair")
    func clickOnAFileWithNoFrameOpenElsewhereWhileTheOutieShows() throws {
        try withFixture { f in
            let existing = try f.addBrowser("\(key)/old-name")
            let existingPane = try #require(f.workspace.paneId(forPanelId: existing.id))
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)

            #expect(f.click("\(key)/new-name"))

            let controller = f.workspace.bonsplitController
            #expect(f.workspace.isDesignFocusActive)
            #expect(controller.pairZoomPanes?.first == panes.terminal)
            #expect(controller.pairZoomPanes?.second == existingPane)
            #expect(f.workspace.focusedPanelId == existing.id)
            #expect(existing.ownerTerminalSurfaceId == (try stableId(f)), "the clicked terminal is not the page's owner")
            #expect(controller.tabs(inPane: panes.outie).count == 1)
            #expect(controller.pairShowsDesignControls, "the Figma page that took the pair has no design controls")
            #expect(existing.lastInAt != nil, "opening the page was his own act, and it has no last-in time")
        }
    }

    @Test("174 a link to a file that is a tab behind the terminal, with a frame or without, brings it beside the terminal as the pair's second pane")
    func clickOnAFileBehindTheTerminalWhileTheOutieShows() throws {
        for link in ["\(key)/new-name", "\(key)/new-name?node-id=12-2"] { // the one with a frame takes the move route
            try withFixture { f in
                let terminalPane = try #require(f.workspace.paneId(forPanelId: f.terminalId))
                let behind = try #require(f.workspace.newBrowserSurface(
                    inPane: terminalPane, url: URL(string: "\(key)/old-name"), focus: false,
                    allowsExternalBrowserFallback: false, chromeVisibility: BrowserChromeVisibility(omnibarVisible: false)
                ))
                let behindTab = try #require(f.workspace.surfaceIdFromPanelId(behind.id))
                let terminalTab = try #require(f.workspace.surfaceIdFromPanelId(f.terminalId))
                f.workspace.bonsplitController.selectTab(terminalTab)
                let outie = try addOutie(f)
                let panes = try enterOutiePair(f, outie)
                try requirePair(f, panes)

                #expect(f.click(link), "\(link)")

                let controller = f.workspace.bonsplitController
                #expect(f.workspace.isDesignFocusActive)
                let second = controller.pairZoomPanes?.second
                #expect(second != nil && second != panes.terminal && second != panes.outie, "the pair's second pane isn't a pane of the file's own")
                if let second { #expect(controller.selectedTab(inPane: second)?.id == behindTab) }
                #expect(controller.selectedTab(inPane: panes.terminal)?.id == terminalTab)
                #expect(f.workspace.focusedPanelId == behind.id)
                #expect(behind.ownerTerminalSurfaceId == (try stableId(f)), "the clicked terminal is not the page's owner")
                #expect(controller.tabs(inPane: panes.outie).count == 1)
            }
        }
    }

    @Test("174 with the terminal zoomed inside the mode, a clicked Figma link still takes the outie's place")
    func clickWithTheTerminalZoomedInsideTheMode() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            #expect(f.workspace.bonsplitController.togglePaneZoom(inPane: panes.terminal))
            try #require(f.workspace.bonsplitController.zoomedPaneId == panes.terminal)
            let before = f.browserPanelIds

            #expect(f.click("https://www.figma.com/design/NEW/name"))

            try expectTookTheOutiesPlace(f, before: before, owner: try stableId(f), panes)
        }
    }

    @Test("174 an arrangement he chose and an edge he dragged are kept when the page takes the outie's place")
    func clickKeepsTheArrangementAndTheEdge() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            let controller = f.workspace.bonsplitController
            f.workspace.updateDesignFocusOrientationIfNeeded(areaSize: CGSize(width: 1800, height: 1000))
            try #require(controller.pairZoomOrientation == .horizontal)
            try #require(f.workspace.flipDesignFocusLayout(requestBoardLayout: { _ in }))
            try #require(controller.pairZoomOrientation == .vertical)
            try #require(controller.setPairZoomDividerPosition(0.3))
            let before = f.browserPanelIds

            #expect(f.click("https://www.figma.com/design/NEW/name"))

            try expectTookTheOutiesPlace(f, before: before, owner: try stableId(f), panes)
            #expect(controller.pairZoomOrientation == .vertical, "the arrangement was lost")
            #expect(abs((controller.pairZoomDividerPosition ?? 0) - 0.3) < 0.01, "the edge moved to \(String(describing: controller.pairZoomDividerPosition))")
        }
    }

    @Test("174 the palette row run in an outie the mode moved to a pane of its own makes its page in a pane that exists and shows")
    func paletteRowFromAnOutieTheModeMovedToAPaneOfItsOwn() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let terminalPane = try #require(f.workspace.paneId(forPanelId: f.terminalId))
            #expect(f.workspace.moveSurface(panelId: outie.id, toPane: terminalPane, focus: false))
            let terminalTab = try #require(f.workspace.surfaceIdFromPanelId(f.terminalId))
            f.workspace.bonsplitController.selectTab(terminalTab)
            f.workspace.focusPanel(f.terminalId)
            guard f.workspace.toggleDesignFocus() else {
                Issue.record("the key refused with the outie behind its terminal: the picker sees no Figma tab")
                return
            }
            f.workspace.focusPanel(outie.id)
            let before = f.browserPanelIds

            let made = f.workspace.openFigmaTabInFocusedPane(defaults: f.defaults, openExternally: { _ in })

            let figma = try #require(made)
            #expect(!before.contains(figma.id))
            let figmaPane = try #require(f.workspace.paneId(forPanelId: figma.id))
            let controller = f.workspace.bonsplitController
            #expect(controller.allPaneIds.contains(figmaPane), "the page's pane doesn't exist")
            #expect(f.workspace.isDesignFocusActive)
            #expect(controller.pairZoomPanes?.second == figmaPane)
            #expect(controller.selectedTab(inPane: figmaPane)?.id == f.workspace.surfaceIdFromPanelId(figma.id))
            #expect(f.workspace.focusedPanelId == figma.id)
        }
    }

    @Test("174 with two agents as tabs of one pane, the other in front, the palette row's page keeps the pair's agent, and no owner is stored")
    func twoAgentsAsTabsKeepTheAgentTheyHad() throws {
        try withFixture { f in
            let outie = try addOutie(f)
            let terminalPane = try #require(f.workspace.paneId(forPanelId: f.terminalId))
            let outiePane = try #require(f.workspace.paneId(forPanelId: outie.id))
            let other = try #require(f.workspace.newTerminalSurface(inPane: terminalPane, focus: false))
            other.adoptStableSurfaceId(UUID())
            let controller = f.workspace.bonsplitController
            let tabA = try #require(f.workspace.surfaceIdFromPanelId(f.terminalId))
            let tabOther = try #require(f.workspace.surfaceIdFromPanelId(other.id))
            controller.selectTab(tabOther)
            try #require(controller.selectedTab(inPane: terminalPane)?.id == tabOther)
            f.workspace.focusPanel(outie.id)
            try #require(f.workspace.toggleDesignFocus())
            try #require(f.workspace.isDesignFocusActive)
            try requirePair(f, (terminalPane, outiePane))
            try #require(controller.selectedTab(inPane: terminalPane)?.id == tabA)
            let before = f.browserPanelIds

            let made = f.workspace.openFigmaTabInFocusedPane(defaults: f.defaults, openExternally: { _ in })

            #expect(made != nil)
            try expectTookTheOutiesPlace(f, before: before, owner: nil, (terminalPane, outiePane))
            #expect(controller.selectedTab(inPane: terminalPane)?.id == tabA, "the pair's terminal isn't the agent it had")
        }
    }

    @Test("174 a link the address policy refuses leaves him in the mode on his agent and its outie, and sends nothing to the recorder (a control)")
    func addressPolicyRefusalLeavesTheModeAlone() throws {
        try withFixture { f in
            try withExternalOpens { opens in
                let outie = try addOutie(f)
                let panes = try enterOutiePair(f, outie)
                try requirePair(f, panes)
                f.defaults.set("example.com", forKey: BrowserURLAllowlistPolicy.userDefaultsKey)
                let panels = f.panelCount

                #expect(!f.click("\(key)/name"))

                #expect(f.workspace.isDesignFocusActive)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.first == panes.terminal)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.second == panes.outie)
                #expect(f.panelCount == panels)
                #expect(opens.urls.isEmpty, "the recorder got \(opens.urls)")
            }
        }
    }

    @Test("174 the palette row's address refused by the policy leaves the mode alone, as today (a control)")
    func paletteAddressPolicyRefusalLeavesTheModeAlone() throws {
        try withFixture { f in
            try withExternalOpens { opens in
                let outie = try addOutie(f)
                let panes = try enterOutiePair(f, outie)
                try requirePair(f, panes)
                f.defaults.set("example.com", forKey: BrowserURLAllowlistPolicy.userDefaultsKey)
                var handedOver: [URL] = []

                let made = f.workspace.newFigmaSurface(
                    inPane: panes.terminal, defaults: f.defaults, openExternally: { handedOver.append($0) }
                )

                #expect(made == nil)
                #expect(handedOver == [Workspace.figmaRecentFilesURL])
                #expect(f.workspace.isDesignFocusActive)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.first == panes.terminal)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.second == panes.outie)
                #expect(opens.urls.isEmpty, "the recorder got \(opens.urls)")
            }
        }
    }

    @Test("176 the hover row's design controls: off on an Agent Pane, on after a Figma link takes its place, on when the pair is entered on a Figma pane")
    func pairShowsDesignControlsFollowsTheSecondSide() throws {
        try withFixture { f in
            let controller = f.workspace.bonsplitController
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            #expect(!controller.pairShowsDesignControls, "the row draws Figma's controls over an Agent Pane")
            let before = f.browserPanelIds

            #expect(f.click("https://www.figma.com/design/NEW/name"))

            let figma = try expectTookTheOutiesPlace(f, before: before, owner: try stableId(f), panes)
            #expect(controller.pairShowsDesignControls, "the Figma page that took its place has no controls")
            // Leave and enter on the Figma page itself.
            #expect(f.workspace.toggleDesignFocus())
            try #require(!f.workspace.isDesignFocusActive)
            f.workspace.focusPanel(figma.id)
            try #require(f.workspace.toggleDesignFocus())
            #expect(controller.pairShowsDesignControls)
            // And back to an Agent Pane: entering on it turns the controls off again.
            #expect(f.workspace.toggleDesignFocus())
            f.workspace.focusPanel(outie.id)
            try #require(f.workspace.toggleDesignFocus())
            #expect(controller.pairZoomPanes?.second == panes.outie)
            #expect(!controller.pairShowsDesignControls)
        }
    }

    @Test("174 with no room to split, the click opens nothing by itself: the link reaches his default browser once, and the mode stays on his agent and its outie")
    func noRoomToSplitLeavesTheModeAlone() throws {
        try withFixture { f in
            try withExternalOpens { opens in
                let outie = try addOutie(f)
                let panes = try enterOutiePair(f, outie)
                try requirePair(f, panes)
                f.workspace.bonsplitController.setContainerFrame(CGRect(x: 0, y: 0, width: 100, height: 100))
                let verdict = f.workspace.splitSpaceVerdict(splittingPanel: f.terminalId, orientation: .horizontal)
                try #require(verdict != .fits && verdict != .fitsAfterEqualizingRun, "the rig has room to split: \(verdict)")
                let panels = f.panelCount
                let link = "https://www.figma.com/design/NEW/name"

                // The real entrance: a link clicked in the terminal. Its caller goes on when the Figma route says no.
                _ = f.workspace.openTerminalBrowserLink(url: URL(string: link)!, sourcePanelId: f.terminalId)

                #expect(opens.urls == [URL(string: link)!], "the recorder got \(opens.urls)")
                #expect(f.workspace.isDesignFocusActive)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.first == panes.terminal)
                #expect(f.workspace.bonsplitController.pairZoomPanes?.second == panes.outie)
                #expect(f.workspace.bonsplitController.tabs(inPane: panes.outie).count == 1, "the page covers the outie")
                #expect(f.panelCount == panels)
            }
        }
    }

    @Test("174 a chosen arrangement that equals the automatic one is still chosen after a page takes the outie's place")
    func clickKeepsAChosenArrangementThatEqualsTheAutomaticOne() throws {
        try withFixture { f in
            let controller = f.workspace.bonsplitController
            controller.setContainerFrame(CGRect(x: 0, y: 0, width: 1800, height: 1000))
            let outie = try addOutie(f)
            let panes = try enterOutiePair(f, outie)
            try requirePair(f, panes)
            f.workspace.updateDesignFocusOrientationIfNeeded(areaSize: CGSize(width: 1800, height: 1000))
            try #require(controller.pairZoomOrientation == .horizontal)
            // Flip twice: he chose, and the choice is the arrangement the area gives anyway.
            try #require(f.workspace.flipDesignFocusLayout(requestBoardLayout: { _ in }))
            try #require(f.workspace.flipDesignFocusLayout(requestBoardLayout: { _ in }))
            try #require(controller.pairZoomOrientation == .horizontal)
            try #require(f.workspace.isDesignFocusOrientationPinned)
            let before = f.browserPanelIds

            #expect(f.click("https://www.figma.com/design/NEW/name"))

            try expectTookTheOutiesPlace(f, before: before, owner: try stableId(f), panes)
            #expect(f.workspace.isDesignFocusOrientationPinned, "his choice was forgotten")
            // A tall area would turn an automatic arrangement; a chosen one stays.
            f.workspace.updateDesignFocusOrientationIfNeeded(areaSize: CGSize(width: 500, height: 1000))
            #expect(controller.pairZoomOrientation == .horizontal, "the pair turned to \(String(describing: controller.pairZoomOrientation))")
        }
    }
}
