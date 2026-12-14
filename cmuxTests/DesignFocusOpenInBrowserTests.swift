// cmux-rbf #cm-152
import AppKit
import Bonsplit
import CmuxBrowser
import CmuxControlSocket
import CmuxSettings
import CmuxTerminal
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// One suite, so one `-only-testing:cmuxTests/DesignFocusOpenInBrowserTests` runs all of it.
@MainActor
@Suite("DesignFocusOpenInBrowser", .serialized)
struct DesignFocusOpenInBrowserTests {}

// MARK: - The rule that lets an Agent Pane's post leave cmux, over plain values

extension DesignFocusOpenInBrowserTests {
    @Test("An Agent Pane's .html or .htm file may leave, in any letter case",
          arguments: ["file:///tmp/post.html", "file:///tmp/post.HTML", "file:///tmp/post.HtM", "file:///tmp/a%20b/post.htm",
                      "file:///tmp/post.html?x=1#top"])
    func htmlMayLeave(raw: String) throws {
        #expect(AgentPaneMark.localPageMayLeave(try #require(URL(string: raw)), isAgentPane: true), "refused \(raw)")
    }

    @Test("A script, a document, a file with no ending or a folder with no page ending may not leave",
          arguments: ["file:///tmp/post.command", "file:///tmp/post.sh", "file:///tmp/post.pdf", "file:///tmp/post",
                      "file:///tmp/post.html.command", "file:///tmp/folder/", "file:///tmp/post.xhtml"])
    func everythingElseStays(raw: String) throws {
        #expect(!AgentPaneMark.localPageMayLeave(try #require(URL(string: raw)), isAgentPane: true), "allowed \(raw)")
    }

    @Test("A page that isn't an Agent Pane's may not leave, whatever its ending")
    func plainPaneStays() throws {
        #expect(!AgentPaneMark.localPageMayLeave(try #require(URL(string: "file:///tmp/post.html")), isAgentPane: false))
    }

    @Test("A web address is no local page")
    func webAddressIsNotLocal() throws {
        #expect(!AgentPaneMark.localPageMayLeave(try #require(URL(string: "https://example.com/post.html")), isAgentPane: true))
    }
}

// MARK: - The palette's path and the browser panel: an outie's own post opens, no other local page may

extension DesignFocusOpenInBrowserTests {
    /// Real files in a temp folder: a page, a text file named `payload.command` that nothing runs, and a `.html` link to it.
    static func pageFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-152-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<!doctype html><title>post</title>".utf8).write(to: folder.appendingPathComponent("post.html"))
        try Data("echo not run".utf8).write(to: folder.appendingPathComponent("payload.command"))
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent("link.html").path, withDestinationPath: "payload.command"
        )
        return folder
    }

    /// Stands in for the opener: records each file and app it is given, and puts the real one back.
    @MainActor private final class Seam {
        var calls: [(file: URL, app: URL)] = []
        private let previous = AgentPaneMark.openFileInApp
        init() { AgentPaneMark.openFileInApp = { [self] file, app in calls.append((file, app)) } }
        func restore() { AgentPaneMark.openFileInApp = previous }
    }

    private func panel(_ raw: String, agentPane: Bool) throws -> BrowserPanel {
        let url = try #require(URL(string: raw))
        let panel = BrowserPanel(
            workspaceId: UUID(), initialURL: url,
            renderInitialNavigation: false, websiteDataStore: .nonPersistent()
        )
        if agentPane {
            panel.ownerTerminalSurfaceId = UUID()
            panel.ownedKind = .agentPane
        }
        return panel
    }

    private func palette(_ panel: BrowserPanel) -> (opened: Bool, urls: [URL]) {
        var urls: [URL] = []
        let opened = BrowserActionDispatcher(appDelegate: AppDelegate()).openInDefaultBrowser(
            panel,
            defaultBrowserOpenAction: DefaultBrowserOpenAction { url in urls.append(url); return true }
        )
        return (opened, urls)
    }

    // Scenario 5
    @Test("The palette opens an Agent Pane's local post once, and not a plain browser pane's")
    func paletteOpensAnOutiesPostOnly() throws {
        let post = "file:///tmp/cm-152/post.html"
        let outie = try panel(post, agentPane: true)
        defer { outie.close() }
        let sent = palette(outie)
        #expect(sent.opened)
        #expect(sent.urls.map(\.absoluteString) == [post])
        #expect(outie.canOpenCurrentPageInDefaultBrowser)

        let plain = try panel(post, agentPane: false)
        defer { plain.close() }
        let refused = palette(plain)
        #expect(!refused.opened)
        #expect(refused.urls.isEmpty)
        #expect(!plain.canOpenCurrentPageInDefaultBrowser)
    }

    @Test("With the default action a post opens in the browser macOS uses for https, by name, and a link opens there too",
          arguments: ["post.html", "link.html"])
    func defaultActionOpensTheBrowserByName(name: String) throws {
        let seam = Seam(); defer { seam.restore() }
        let folder = try Self.pageFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let web = try #require(URL(string: "https://example.com"))
        let browser = try #require(NSWorkspace.shared.urlForApplication(toOpen: web), "no browser for https")
        let file = folder.appendingPathComponent(name)
        let outie = try panel(file.absoluteString, agentPane: true)
        defer { outie.close() }
        var alerts = 0
        let opened = outie.openCurrentPageInDefaultBrowser(presentAlert: { _, _, _, _ in alerts += 1 })
        #expect(opened, "\(name) did not open")
        #expect(seam.calls.count == 1, "the opener was asked \(seam.calls.count) times")
        #expect(seam.calls.first?.file.path == file.path, "opened \(seam.calls.first?.file.path ?? "nothing")")
        #expect(seam.calls.first?.app.path == browser.path, "opened in \(seam.calls.first?.app.path ?? "nothing"), not \(browser.path)")
        #expect(alerts == 0)
    }

    @Test("In an Agent Pane .HTM opens, and .command, .sh, .pdf and no ending open nothing",
          arguments: [("file:///tmp/cm-152/post.HTM", true), ("file:///tmp/cm-152/post.command", false),
                      ("file:///tmp/cm-152/post.sh", false), ("file:///tmp/cm-152/post.pdf", false),
                      ("file:///tmp/cm-152/post", false)])
    func agentPaneOpensOnlyHTML(raw: String, opens: Bool) throws {
        let outie = try panel(raw, agentPane: true)
        defer { outie.close() }
        let sent = palette(outie)
        #expect(sent.opened == opens, "\(raw)")
        #expect(sent.urls.map(\.absoluteString) == (opens ? [raw] : []), "\(raw)")
    }

    // Scenario 6
    @Test("A post whose file is gone: nothing opens, one alert is shown, and the press returns false")
    func missingPostAlertsOnce() throws {
        let seam = Seam(); defer { seam.restore() }
        let gone = "file:///tmp/cm-152-gone-\(UUID().uuidString).html"
        let outie = try panel(gone, agentPane: true)
        defer { outie.close() }
        var alerts: [String] = []
        let opened = outie.openCurrentPageInDefaultBrowser(presentAlert: { alert, _, _, _ in alerts.append(alert.messageText) })
        #expect(!opened)
        #expect(seam.calls.isEmpty, "opened \(seam.calls)")
        #expect(alerts == [String(localized: "browser.externalOpenFailure.title", defaultValue: "Cannot Open Link")])
    }

    @Test("A blank page returns false and shows no alert")
    func blankPageDoesNothing() throws {
        let blank = try panel("about:blank", agentPane: true)
        defer { blank.close() }
        var alerts = 0
        var opens = 0
        let opened = blank.openCurrentPageInDefaultBrowser(
            defaultBrowserOpenAction: DefaultBrowserOpenAction { _ in opens += 1; return true },
            presentAlert: { _, _, completion, _ in alerts += 1; completion(.alertFirstButtonReturn) }
        )
        #expect(!opened)
        #expect(alerts == 0)
        #expect(opens == 0)
    }
}

// MARK: - The press, through the real `Workspace` and the real controller

extension DesignFocusOpenInBrowserTests {

    @MainActor
    private final class Rig {
        let manager = TabManager()
        let workspace: Workspace
        let terminalPanelId: UUID
        let terminalPaneId: PaneID
        var pagePanelId: UUID?
        var opened: [URL] = []
        var scratch: [URL] = []
        let clearedFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cm-152-cleared-\(UUID().uuidString)", isDirectory: true)
        private let previousOpen: DefaultBrowserOpenAction
        private let previousBrowserOverride: Any?

        init() throws {
            _ = NSApplication.shared
            previousOpen = Workspace.designFocusExternalOpen
            previousBrowserOverride = UserDefaults.standard.object(forKey: BrowserAvailabilitySettings.disabledKey)
            BrowserAvailabilitySettings.setDisabled(false, defaults: .standard)
            workspace = try #require(manager.selectedWorkspace)
            terminalPanelId = try #require(workspace.focusedPanelId)
            terminalPaneId = try #require(workspace.paneId(forPanelId: terminalPanelId))
            workspace.agentPaneClearedFolderOverride = clearedFolder
            Workspace.designFocusExternalOpen = DefaultBrowserOpenAction { [weak self] url in
                self?.opened.append(url)
                return true
            }
        }

        func cleanup() {
            Workspace.designFocusExternalOpen = previousOpen
            if let previousBrowserOverride {
                UserDefaults.standard.set(previousBrowserOverride, forKey: BrowserAvailabilitySettings.disabledKey)
            } else {
                UserDefaults.standard.removeObject(forKey: BrowserAvailabilitySettings.disabledKey)
            }
            workspace.teardownAllPanels()
            scratch.forEach { try? FileManager.default.removeItem(at: $0) }
            try? FileManager.default.removeItem(at: clearedFolder)
        }

        /// A real `.html` file, so the post loads and the Agent Pane reads it as its page.
        func post(named name: String = "post.html") throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-152-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try Data("<!doctype html><title>post</title><p>post</p>".utf8).write(to: file)
            scratch.append(folder)
            return file
        }

        /// A page pane to the terminal's right, entered as Design Focus's pair.
        func enterFigmaPair(_ address: String) throws {
            let browser = try #require(workspace.newBrowserSplit(
                from: terminalPanelId, orientation: .horizontal, url: URL(string: address)!, focus: false,
                chromeVisibility: BrowserChromeVisibility(omnibarVisible: false)
            ))
            pagePanelId = browser.id
            try enter(second: browser.id)
        }

        func enterOutiePair(_ url: URL, third: String? = nil) throws {
            let terminal = try #require(workspace.terminalPanel(for: terminalPanelId))
            terminal.adoptStableSurfaceId(UUID())
            if let third {
                _ = try #require(workspace.newBrowserSplit(
                    from: terminalPanelId, orientation: .vertical, url: URL(string: third)!, focus: false,
                    chromeVisibility: BrowserChromeVisibility(omnibarVisible: false)
                ))
            }
            let outie = try #require(workspace.openAgentPane(beside: terminalPanelId, url: url, owner: terminal.stableSurfaceId))
            pagePanelId = outie.id
            workspace.focusPanel(outie.id)
            _ = workspace.toggleDesignFocus()
            workspace.focusPanel(terminalPanelId)
            try #require(workspace.isDesignFocusActive, "the mode did not start")
            try #require(workspace.bonsplitController.pairZoomPanes?.first == terminalPaneId)
            try #require(workspace.bonsplitController.pairZoomPanes?.second == workspace.paneId(forPanelId: outie.id), "the pair's second pane is not the outie")
        }

        private func enter(second: UUID) throws {
            _ = workspace.toggleDesignFocus()
            try #require(workspace.isDesignFocusActive, "the mode did not start")
            try #require(workspace.bonsplitController.pairZoomPanes?.second == workspace.paneId(forPanelId: second), "the pair's second pane is not the page")
        }

        var page: BrowserPanel? { pagePanelId.flatMap { workspace.panels[$0] as? BrowserPanel } }

        /// Waits until the page pane has an address to hand over (a file loads after it is made), then presses the header's button once.
        func press(expecting expected: URL) async throws {
            let panel = try #require(page)
            let deadline = Date().addingTimeInterval(10)
            while panel.currentDefaultBrowserURL() != expected, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(panel.currentDefaultBrowserURL() == expected, "the page never offered \(expected.absoluteString); it offers \(panel.currentDefaultBrowserURL()?.absoluteString ?? "nothing")")
            workspace.bonsplitController.requestPairOpenInBrowser()
        }
    }

    // Scenario 3
    @Test("Figma Preview opens Figma's own link on the board showing, not cmux's page")
    func previewOpensFigmasOwnLink() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let embedded = URL(string: "https://embed.figma.com/design/KEY/screen?embed-host=cmux&footer=0&page-selector=0&node-id=12-2")!
        let address = FigmaPaneURL.wrapperURL(FigmaPaneURL.previewPageURL, embedding: embedded, motion: false)
        try rig.enterFigmaPair(address.absoluteString)
        try await rig.press(expecting: URL(string: "https://www.figma.com/design/KEY/screen?node-id=12-2")!)
        #expect(rig.opened.map(\.absoluteString) == ["https://www.figma.com/design/KEY/screen?node-id=12-2"])
    }

    @Test("Figma Editor opens the editor's own address")
    func editorOpensItsAddress() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let editor = URL(string: "https://www.figma.com/design/KEY/screen?node-id=81-3&m=dev")!
        try rig.enterFigmaPair(editor.absoluteString)
        try await rig.press(expecting: editor)
        #expect(rig.opened == [editor])
    }

    @Test("Figma's recent-files page opens as the web page it is")
    func recentFilesOpensAsAWebPage() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let recent = URL(string: "https://www.figma.com/files/recent")!
        try rig.enterFigmaPair(recent.absoluteString)
        try await rig.press(expecting: recent)
        #expect(rig.opened == [recent])
    }

    @Test("An outie's local post opens as its file")
    func outieLocalPostOpensItsFile() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let file = try rig.post()
        try rig.enterOutiePair(file)
        try await rig.press(expecting: file)
        #expect(rig.opened == [file])
    }

    @Test("An outie's web post opens its address")
    func outieWebPostOpensItsAddress() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let post = URL(string: "https://claude.ai/public/artifacts/cm-152-post")!
        try rig.enterOutiePair(post)
        try await rig.press(expecting: post)
        #expect(rig.opened == [post])
    }

    @Test("A cleared outie opens its cleared page")
    func clearedOutieOpensItsClearedPage() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let file = try rig.post()
        try rig.enterOutiePair(file)
        let outieId = try #require(rig.pagePanelId)
        _ = rig.workspace.clearAgentPane(outieId)
        let cleared = AgentPaneMark.clearedPageURL(panelID: outieId, in: rig.clearedFolder)
        try await rig.press(expecting: cleared)
        #expect(rig.opened == [cleared])
    }

    @Test("It opens the second pane of the pair, not a browser pane the mode hides, and not the focused one")
    func opensThePairsSecondPane() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let file = try rig.post()
        try rig.enterOutiePair(file, third: "https://example.com/hidden-third")
        try await rig.press(expecting: file)
        #expect(rig.opened == [file])
    }

    @Test("An outie showing a text file opens nothing, and the workspace answers false")
    func outieShowingATextFileOpensNothing() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let text = try rig.post(named: "notes.txt")
        try rig.enterOutiePair(text)
        rig.workspace.bonsplitController.requestPairOpenInBrowser()
        #expect(rig.opened.isEmpty)
        #expect(!rig.workspace.openDesignFocusPageInDefaultBrowser())
    }

    @Test("With a blank page and with no mode there is nothing to open")
    func nothingToOpen() throws {
        let rig = try Rig(); defer { rig.cleanup() }
        #expect(!rig.workspace.openDesignFocusPageInDefaultBrowser(), "no mode")
        try rig.enterOutiePair(URL(string: "about:blank")!)
        #expect(!rig.workspace.openDesignFocusPageInDefaultBrowser(), "a blank page")
        rig.workspace.bonsplitController.requestPairOpenInBrowser()
        #expect(rig.opened.isEmpty)
    }

    // Scenario 4
    @Test("After the press the mode, the panes, the arrangement, the divider, the focus and the page are as they were")
    func cmuxStaysAsItWas() async throws {
        let rig = try Rig(); defer { rig.cleanup() }
        let file = try rig.post()
        try rig.enterOutiePair(file)
        let controller = rig.workspace.bonsplitController
        let panel = try #require(rig.page)
        func state() -> String {
            let panes = controller.pairZoomPanes
            return [
                "active=\(rig.workspace.isDesignFocusActive)",
                "first=\(panes?.first.id.uuidString ?? "nil")", "second=\(panes?.second.id.uuidString ?? "nil")",
                "orientation=\(String(describing: controller.pairZoomOrientation))",
                "divider=\(controller.pairZoomDividerPosition.map { "\($0)" } ?? "nil")",
                "focusedPanel=\(rig.workspace.focusedPanelId?.uuidString ?? "nil")",
                "focusedPane=\(controller.focusedPaneId?.id.uuidString ?? "nil")",
                "page=\(panel.currentURL?.absoluteString ?? "nil")",
            ].joined(separator: "\n")
        }
        let before = state()
        try await rig.press(expecting: file)
        #expect(rig.opened == [file])
        #expect(state() == before)
    }
}
