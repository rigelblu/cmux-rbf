import AppKit
import CMUXAgentLaunch
import Bonsplit
import CmuxBrowser
import CmuxMobileHost
import CmuxSettings
import Foundation
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor @Suite(.serialized) struct FigmaButtonMenuWorkspaceTests {
    private let folder = "https://www.figma.com/files/team/764866853003674551/folder/643299150"
    private func select(_ title: String, in menu: NSMenu) throws {
        let index = try #require(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: index)
    }
    private func panelAddress(_ panel: BrowserPanel) -> String? {
        (panel.navigationDelegate?.lastAttemptedURL ?? panel.currentURL)?.absoluteString
    }
    // cmux-rbf #cm-73.16: kind is recovered from the saved URL, including legacy /file/ links.
    @Test func kindImagesOnNewAndSavedRows() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        for path in ["design/D/Design", "file/F/Legacy", "board/B/Board", "slides/S/Slides"] {
            w.figmaFiles.show(URL(string: "https://www.figma.com/\(path)")!)
        }
        let menu = w.figmaButtonMenu(inPane: pane, choice: .defaultOnly(folder))
        var data: [String: Data] = [:]
        for title in ["Design", "Legacy", "Board", "Slides", "New Design File", "New FigJam Board", "New Slide Deck"] {
            let item = try #require(menu.items.first { $0.title == title })
            let image = try #require(item.image, "kind image missing for \(title)")
            #expect(image.size == NSSize(width: 16, height: 16))
            #expect(!image.isTemplate)
            data[title] = try #require(image.tiffRepresentation)
            let picture = try #require(data[title])
            let rep = try #require(NSBitmapImageRep(data: picture))
            let rgb = title.contains("Board") ? [136, 72, 240] : title.contains("Slides") || title.contains("Slide Deck") ? [232, 96, 48] : [64, 144, 240]
            // colorAt returns calibrated NSColor values; pin the stored sRGB bytes, as FigmaMarkAsset does.
            try #require(rep.bitsPerSample == 8 && rep.samplesPerPixel == 4)
            let bytes = try #require(rep.bitmapData)
            var tilePixels = 0
            var whitePixels = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    let pixel = bytes + y * rep.bytesPerRow + x * 4
                    guard pixel[3] > 242 else { continue }
                    if (0..<3).allSatisfy({ abs(Int(pixel[$0]) - rgb[$0]) < 3 }) { tilePixels += 1 }
                    if (0..<3).allSatisfy({ pixel[$0] > 242 }) { whitePixels += 1 }
                }
            }
            #expect(tilePixels > 20, "wrong kind tile colour for \(title)")
            #expect(whitePixels > 2, "missing white glyph for \(title)")
            #expect(bytes[3] < 128, "tile corners should be rounded")
        }
        #expect(data["Design"] == data["New Design File"])
        #expect(data["Legacy"] == data["Design"])
        #expect(data["Board"] == data["New FigJam Board"])
        #expect(data["Slides"] == data["New Slide Deck"])
        #expect(data["Design"] != data["Board"])
        #expect(data["Board"] != data["Slides"])
        #expect(menu.items.first { $0.title == "Recents…" }?.image == nil)
    }
    // cmux-rbf #cm-73.16: non-file pages have no kind image; decoding is reused across menu builds.
    @Test func kindImageFallbackAndCache() throws {
        #expect(FigmaKindIcon.kind(for: URL(string: "https://www.figma.com/files/recent")!) == nil)
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        let menu = w.figmaButtonMenu(inPane: pane, choice: .defaultOnly("invalid"))
        for title in ["Choose Figma Folder…", "Recents…", "Enter Design Focus"] {
            let item = try #require(menu.items.first { $0.title == title })
            #expect(item.image == nil)
        }
        for kind in FigmaNewFileLink.Kind.allCases {
            let first = try #require(FigmaKindIcon.image(for: kind))
            #expect(first === FigmaKindIcon.image(for: kind))
        }
        #expect(Workspace.currentSplitButtonTooltips().pairExit == KeyboardShortcutSettings.Action.toggleDesignFocus.tooltip(
            String(localized: "workspace.tooltip.pairExit", defaultValue: "Exit Design Focus")
        ))
    }

    @Test func recentsAndNewFileActionsUseClickedPaneAndFocus() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let first = try #require(w.bonsplitController.allPaneIds.first)
        let terminal = try #require(w.focusedPanelId)
        _ = try #require(w.newTerminalSplit(from: terminal, orientation: .horizontal))
        let clicked = w.bonsplitController.allPaneIds[1]
        w.focusPanel(terminal)
        let beforeFirst = w.bonsplitController.tabs(inPane: first).count
        let beforeClicked = w.bonsplitController.tabs(inPane: clicked).count
        let menu = w.figmaButtonMenu(inPane: clicked, choice: .defaultOnly(folder))
        try select("Recents…", in: menu)
        #expect(w.bonsplitController.tabs(inPane: clicked).count == beforeClicked + 1)
        #expect(w.bonsplitController.tabs(inPane: first).count == beforeFirst)
        for (kind, title) in [("design", "New Design File"), ("board", "New FigJam Board"), ("slides", "New Slide Deck")] {
            try select(title, in: menu)
            let panel = try #require(w.panels[w.focusedPanelId ?? UUID()] as? BrowserPanel)
            #expect(w.paneId(forPanelId: panel.id) == clicked)
            #expect(panelAddress(panel) == "https://www.figma.com/\(kind)/new?folder_id=643299150&team_id=764866853003674551")
            #expect(!panel.isOmnibarVisible)
        }
    }
    @Test func picksFirstOpenTabWithoutNavigationOrReordering() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let first = try #require(w.bonsplitController.allPaneIds.first)
        let a = try #require(w.newFigmaSurface(inPane: first))
        let url = URL(string: "https://www.figma.com/design/A/Name?node-id=9-8")!
        a.publishObservedDocumentURL(url)
        let terminal = try #require(w.panels.values.first { $0 is TerminalPanel })
        _ = try #require(w.newTerminalSplit(from: terminal.id, orientation: .horizontal))
        let clicked = w.bonsplitController.allPaneIds[1]
        let b = try #require(w.newFigmaSurface(inPane: clicked))
        b.publishObservedDocumentURL(url)
        w.figmaFiles.show(URL(string: "https://www.figma.com/design/A/Name?node-id=2-3")!, title: "Saved – Figma")
        let before = w.figmaFiles.entries
        let attemptedBefore = a.navigationDelegate?.lastAttemptedURL
        let tabCount = w.bonsplitController.allTabIds.count
        let menu = w.figmaButtonMenu(inPane: clicked)
        try select("Saved", in: menu)
        #expect(w.focusedPanelId == a.id)
        #expect(w.bonsplitController.allTabIds.count == tabCount)
        #expect(a.navigationDelegate?.lastAttemptedURL == attemptedBefore)
        #expect(w.figmaFiles.entries == before)
    }
    @Test func closedEditorAndReadRowsReopenTheirViewAndFrame() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("figma-menu-\(UUID()).html")
        defer { try? FileManager.default.removeItem(at: page) }
        let editor = URL(string: "https://www.figma.com/design/A/Editor?node-id=2-3&mode=dev")!
        w.figmaFiles.show(editor, title: "Editor – Figma")
        let readLink = URL(string: "https://www.figma.com/design/B/Read?node-id=8-7")!
        let read = try FigmaPaneURL.destination(for: readLink).url
        w.figmaFiles.show(read, title: "Figma")
        let menu = w.figmaButtonMenu(inPane: pane, page: page)
        try select("Editor", in: menu)
        let editorPanel = try #require(w.panels[w.focusedPanelId ?? UUID()] as? BrowserPanel)
        #expect(panelAddress(editorPanel) == editor.absoluteString)
        try select("Read", in: menu)
        let readPanel = try #require(w.panels[w.focusedPanelId ?? UUID()] as? BrowserPanel)
        let address = try #require(panelAddress(readPanel).flatMap(URL.init(string:)))
        #expect(FigmaPaneURL.isWrapperPage(address, wrapper: page))
        #expect(FigmaPaneURL.node(fromPaneURL: address, wrapper: page) == "8-7")
    }
    @Test func newSurfaceChecksRequestedAddressAllowlist() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        let name = "figma-menu-\(UUID())"; let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: BrowserAvailabilitySettings.disabledKey)
        defaults.set("www.figma.com", forKey: BrowserURLAllowlistPolicy.userDefaultsKey)
        let requested = URL(string: "https://figma.com/design/new?folder_id=1&team_id=2")!
        var handedOff: [URL] = []
        let panel = w.newFigmaSurface(inPane: pane, address: requested, defaults: defaults, openExternally: { handedOff.append($0) })
        #expect(panel == nil)
        #expect(handedOff == [requested])
    }
    @Test func choosesFolderWithSettingsAnchorAndHighlight() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        var destination: SettingsNavigationDestination?
        let menu = w.figmaButtonMenu(inPane: pane, choice: .defaultOnly("invalid"), showSettings: { target, anchor, highlight in
            destination = SettingsNavigationDestination(target: target, anchorID: anchor, shouldHighlight: highlight)
        })
        try select("Choose Figma Folder…", in: menu)
        #expect(destination?.target == .automation)
        #expect(destination?.anchorID == "setting:automation:figma-default-folder")
        #expect(destination?.shouldHighlight == true)
    }
    @Test func focusEligibilityUsesTheSameGuardsAndMenuEnters() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        #expect(!w.canEnterDesignFocusFromFigmaMenu) // no Figma
        let terminal = try #require(w.focusedPanelId)
        let figma = try #require(w.newFigmaSurface(inPane: pane))
        #expect(w.canEnterDesignFocusFromFigmaMenu)
        w.layoutMode = .canvas
        #expect(!w.canEnterDesignFocusFromFigmaMenu)
        w.layoutMode = .splits
        _ = w.closePanel(terminal, force: true)
        #expect(!w.canEnterDesignFocusFromFigmaMenu) // no terminal
        _ = w.newTerminalSurface(inPane: pane)
        w.focusPanel(figma.id)
        let menu = w.figmaButtonMenu(inPane: pane)
        let item = try #require(menu.items.first { $0.title == "Enter Design Focus" })
        #expect(item.isEnabled)
        #expect(item.keyEquivalent == (KeyboardShortcutSettings.menuShortcut(for: .toggleDesignFocus).menuItemKeyEquivalent ?? ""))
        try select("Enter Design Focus", in: menu)
        #expect(w.isDesignFocusActive)
    }
    // cmux-rbf #cm-126.12
    @Test func enterDesignFocusRowEntersOnTheTerminalAndItsAgentPane() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let terminalId = try #require(w.focusedPanelId)
        let terminal = try #require(w.terminalPanel(for: terminalId))
        terminal.adoptStableSurfaceId(UUID())
        let outie = try #require(w.openAgentPane(
            beside: terminalId, url: URL(string: "https://127.0.0.1:9/outie")!, owner: terminal.stableSurfaceId
        ))
        let outiePane = try #require(w.paneId(forPanelId: outie.id))
        for focused in [terminalId, outie.id] {
            w.focusPanel(focused)
            let pane = try #require(w.paneId(forPanelId: focused))
            let menu = w.figmaButtonMenu(inPane: pane)
            let item = try #require(menu.items.first { $0.title == "Enter Design Focus" })
            #expect(item.isEnabled, "the row is disabled from \(focused == terminalId ? "the terminal" : "the Agent Pane")")
            try select("Enter Design Focus", in: menu)
            #expect(w.isDesignFocusActive)
            #expect(w.bonsplitController.pairZoomPanes?.second == outiePane)
            #expect(w.toggleDesignFocus())
        }
    }
    // cmux-rbf #cm-126.12
    @Test func switchPreviewAndEditorAnswersFalseOnAnAgentPanePair() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let terminalId = try #require(w.focusedPanelId)
        let terminal = try #require(w.terminalPanel(for: terminalId))
        terminal.adoptStableSurfaceId(UUID())
        let terminalPane = try #require(w.paneId(forPanelId: terminalId))
        let hidden = try #require(w.newBrowserSurface(
            inPane: terminalPane, url: URL(string: "https://www.figma.com/design/KEYHID/hidden"), focus: false,
            allowsExternalBrowserFallback: false, chromeVisibility: BrowserChromeVisibility(omnibarVisible: false)
        ))
        let outie = try #require(w.openAgentPane(
            beside: terminalId, url: URL(string: "https://127.0.0.1:9/outie")!, owner: terminal.stableSurfaceId
        ))
        w.focusPanel(terminalId)
        w.focusPanel(outie.id)
        try #require(w.toggleDesignFocus())
        try #require(w.bonsplitController.pairZoomPanes?.second == w.paneId(forPanelId: outie.id), "the pair is not the Agent Pane's")
        let before = panelAddress(hidden)

        #expect(!w.switchFigmaPreviewAndEditor())
        #expect(panelAddress(hidden) == before, "the hidden Figma page changed side")
    }
    // cmux-rbf #cm-73.16 R6, amended for #cm-73.39: the read view is cmux's own page on a trusted
    // internal scheme, not a local file, so a forced local-file ban no longer refuses it. Read opens
    // the read view in a new tab and hands nothing to the system browser.
    @Test func readViewOpensUnderALocalFileBan() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        let name = "figma-read-refusal-\(UUID())"
        let defaults = try #require(LocalFileRefusingDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: BrowserAvailabilitySettings.disabledKey)
        try #require(!BrowserURLAllowlistPolicy(defaults: defaults).allowsLocalFiles)
        let link = URL(string: "https://www.figma.com/design/A/Read?node-id=8-7")!
        w.figmaFiles.show(try FigmaPaneURL.destination(for: link).url)
        try #require(w.figmaFiles.entries.first?.view == .read)
        var handedOff: [URL] = []
        let before = w.bonsplitController.allTabIds.count
        let beforePanels = Set(w.panels.keys)
        let menu = w.figmaButtonMenu(inPane: pane, defaults: defaults, openExternally: { handedOff.append($0) })
        try select("Read", in: menu)
        #expect(handedOff.isEmpty, "\(handedOff)")
        #expect(w.bonsplitController.allTabIds.count == before + 1)
        let added = try #require(w.panels.values.compactMap { $0 as? BrowserPanel }.first { !beforePanels.contains($0.id) })
        let address = try #require(panelAddress(added).flatMap(URL.init(string:)))
        #expect(FigmaPaneURL.isWrapperPage(address, wrapper: FigmaPaneURL.previewPageURL), "\(address)")
        #expect(address.absoluteString.hasPrefix("https://www.figma.com/cmux-preview/figma-embed.html"), "\(address)")
        #expect(FigmaPaneURL.node(fromPaneURL: address) == "8-7", "\(address)")
    }

    // Immutable overrides over Foundation's thread-safe preference store; no extra mutable state.
    private final class LocalFileRefusingDefaults: UserDefaults, @unchecked Sendable {
        override func objectIsForced(forKey key: String) -> Bool {
            key == "BrowserAllowLocalFiles" || super.objectIsForced(forKey: key)
        }
        override func object(forKey key: String) -> Any? {
            key == "BrowserAllowLocalFiles" ? false : super.object(forKey: key)
        }
    }

    // cmux-rbf #cm-73.17: render and invoke the real menu, with recorded delivery only.
    @Test func handOffMenuRechecksStateAndInstallsInInjectedHome() throws {
        let w = Workspace(); defer { w.teardownAllPanels() }
        let pane = try #require(w.bonsplitController.allPaneIds.first)
        let panel = try #require(w.focusedPanelId)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".agents"), withIntermediateDirectories: true)
        let registry = AgentChatSessionRegistry(hookStore: AgentChatHookSessionStore(homeDirectory: home))
        func fire(_ event: WorkstreamEvent.HookEventName) {
            _ = registry.noteHookEvent(WorkstreamEvent(sessionId: panel.uuidString, hookEventName: event, source: "claude", surfaceId: panel.uuidString))
        }
        var sent: [[TextBoxSubmit.DispatchEvent]] = [], logs: [String] = []
        func menu() -> NSMenu {
            w.figmaButtonMenu(inPane: pane, choice: .defaultOnly(folder), agentRegistry: registry, skillHome: home, deliverHandOff: { id, events in
                #expect(id == panel); sent.append(events)
            }, logHandOffRefusal: { logs.append($0) })
        }
        var m = menu()
        for title in ["Put Design into Figma", "Ask Agent to Design in Figma"] {
            let item = try #require(m.items.first { $0.title == title })
            #expect(!item.isEnabled)
            #expect(item.toolTip == "Available when your agent is waiting for you")
        }
        fire(.sessionStart); m = menu()
        for title in ["Put Design into Figma", "Ask Agent to Design in Figma"] {
            let item = try #require(m.items.first { $0.title == title })
            #expect(item.isEnabled); #expect(item.toolTip == nil)
        }
        fire(.userPromptSubmit)
        try select("Put Design into Figma", in: m)
        #expect(sent.isEmpty); #expect(logs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/design-in-figma-pane/SKILL.md").path))
        fire(.stop); m = menu()
        try select("Put Design into Figma", in: m)
        try select("Ask Agent to Design in Figma", in: m)
        #expect(sent == [FigmaDesignHandOff.dispatchEvents(for: .put, kind: .claude), FigmaDesignHandOff.dispatchEvents(for: .new, kind: .claude)])
        #expect(try String(contentsOf: home.appendingPathComponent(".claude/skills/design-in-figma-pane/SKILL.md"), encoding: .utf8) == FigmaDesignSkill.document())
        #expect(w.focusedPanelId == panel)
    }

}
