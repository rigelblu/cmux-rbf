import AppKit
import Foundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// cmux-rbf #cm-126.3, #cm-126.14: the Agent Pane's rules, over plain values.

@Suite("AgentPaneMark")
struct AgentPaneMarkTests {

    private let terminalA = UUID()
    private let terminalB = UUID()

    private func agentPane(_ owner: UUID, id: UUID = UUID()) -> AgentPaneMark.Candidate {
        .init(panelID: id, owner: owner, kind: .agentPane)
    }

    @Test("isAgentPaneKind needs an owner and the Agent Pane kind: a Figma pane with an owner and no kind is not one")
    func isAgentPaneKindNeedsOwnerAndKind() {
        #expect(AgentPaneMark.isAgentPaneKind(owner: terminalA, kind: .agentPane))
        #expect(!AgentPaneMark.isAgentPaneKind(owner: terminalA, kind: nil))
        #expect(!AgentPaneMark.isAgentPaneKind(owner: nil, kind: .agentPane))
        #expect(!AgentPaneMark.isAgentPaneKind(owner: nil, kind: nil))
    }

    @Test("panes(ownedBy:) keeps only that terminal's panes, in the order given")
    func panesOwnedByKeepsTheOwnersOnly() {
        let first = agentPane(terminalA)
        let others = agentPane(terminalB)
        let figmaPane = AgentPaneMark.Candidate(panelID: UUID(), owner: terminalA, kind: nil)
        let second = agentPane(terminalA)
        let plain = AgentPaneMark.Candidate(panelID: UUID(), owner: nil, kind: nil)
        let found = AgentPaneMark.panes(ownedBy: terminalA, among: [first, others, figmaPane, second, plain])
        #expect(found == [first.panelID, second.panelID])
    }

    @Test("placement with no Agent Pane opens one")
    func placementWithNoneOpens() {
        #expect(AgentPaneMark.placement(panes: []) == .open)
    }

    @Test("placement with one Agent Pane steers it, with no others")
    func placementWithOneNavigates() {
        let id = UUID()
        #expect(AgentPaneMark.placement(panes: [id]) == .navigate(id, others: 0))
    }

    @Test("placement with two panes steers the first and counts the second")
    func placementWithTwoNavigatesTheFirst() {
        let first = UUID()
        let second = UUID()
        #expect(AgentPaneMark.placement(panes: [first, second]) == .navigate(first, others: 1))
    }

    @Test("picture is the mark for an Agent Pane, whatever the page's own icon")
    func pictureIsTheMarkForAnAgentPane() {
        let own = Data([1, 2, 3])
        #expect(AgentPaneMark.picture(isAgentPaneKind: true, own: own) == AgentPaneMark.shippedPicture)
        #expect(AgentPaneMark.picture(isAgentPaneKind: true, own: nil) == AgentPaneMark.shippedPicture)
    }

    @Test("picture is the page's own icon for a plain pane")
    func pictureIsTheOwnIconOtherwise() {
        let own = Data([1, 2, 3])
        #expect(AgentPaneMark.picture(isAgentPaneKind: false, own: own) == own)
        #expect(AgentPaneMark.picture(isAgentPaneKind: false, own: nil) == nil)
    }

    @Test("an Agent Pane title is its localized fixed caption")
    func agentPaneTitleIsFixed() {
        #expect(AgentPaneMark.title(isAgentPaneKind: true, own: "Page title") == "Agent Pane")
    }

    @Test("a plain browser pane keeps its own title")
    func plainPaneTitleIsUnchanged() {
        #expect(AgentPaneMark.title(isAgentPaneKind: false, own: "Page title") == "Page title")
    }

    @Test("the mark is the window, a 64 by 64 pixel PNG")
    func theMarkIsTheWindowAt64Pixels() throws {
        let bitmap = try #require(NSBitmapImageRep(data: AgentPaneMark.shippedPicture))
        // Require, don't expect: the pixel reads below assume 64 × 64 and would run past a smaller picture's buffer.
        try #require(bitmap.pixelsWide == 64 && bitmap.pixelsHigh == 64)
        // Read bytes, not `colorAt`, which converts colour spaces. Check the layout `rgba` assumes before reading.
        try #require(bitmap.bitsPerSample == 8 && bitmap.samplesPerPixel == 4 && !bitmap.isPlanar
            && !bitmap.bitmapFormat.contains(.alphaFirst))
        let bytes = try #require(bitmap.bitmapData)
        func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let p = bytes + y * bitmap.bytesPerRow + x * 4
            return (Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
        }
        #expect(rgba(0, 0).a == 0, "the corner outside the frame is clear")
        let sash = rgba(9, 20), cross = rgba(32, 32)
        #expect(sash.r > 240 && sash.g > 240 && sash.b > 240 && sash.a == 255, "the frame is white: \(sash)")
        #expect(cross.r > 240 && cross.g > 240 && cross.b > 240 && cross.a == 255, "the cross is white: \(cross)")
        // cmux-rbf: changed on purpose (#cm-126.13, 2026-11-18). Was one blue-to-red-orange gradient across the four panes
        // and a grey border; Tom asked for no reddish panes, each pane its own colour, pixelated glass and no border.
        let edge = rgba(6, 32)
        #expect(edge.r > 240 && edge.g > 240 && edge.b > 240, "no grey border on the frame's edge: \(edge)")
        // Each pane: its base-colour cell, and a lighter cell of the same pane (the 3 × 3 tint blocks).
        let green = rgba(13, 14), greenLight = rgba(13, 20)
        let blue = rgba(43, 20), blueLight = rgba(37, 14)
        let yellow = rgba(20, 36), yellowLight = rgba(13, 36)
        let purple = rgba(43, 49), purpleLight = rgba(43, 36)
        #expect(green.g > green.r + 60 && green.g > green.b + 50, "top-left is green: \(green)")
        #expect(blue.b > blue.r + 100 && blue.b > blue.g + 50, "top-right is blue: \(blue)")
        #expect(yellow.r > 230 && yellow.g > 170 && yellow.b < yellow.g - 80, "bottom-left is yellow: \(yellow)")
        #expect(purple.r > purple.g + 50 && purple.b > purple.g + 70, "bottom-right is purple: \(purple)")
        for (name, base, light) in [("green", green, greenLight), ("blue", blue, blueLight),
                                    ("yellow", yellow, yellowLight), ("purple", purple, purpleLight)] {
            // No channel near black, the way the old red-orange (≈ 229, 57, 53) had.
            #expect(min(base.r, base.g, base.b) > 60, "the \(name) pane is no strong red or orange: \(base)")
            let gap = max(abs(light.r - base.r), abs(light.g - base.g), abs(light.b - base.b))
            #expect(gap >= 30, "the \(name) pane's glass is pixelated, not flat: \(base) vs \(light)")
        }
    }

    @Test("paneHoldsAgentPane is true only for a pane with an Agent Pane among its tabs")
    func paneHoldsAgentPane() {
        let plain = AgentPaneMark.Candidate(panelID: UUID(), owner: nil, kind: nil)
        let figmaPane = AgentPaneMark.Candidate(panelID: UUID(), owner: terminalA, kind: nil)
        #expect(AgentPaneMark.paneHoldsAgentPane([plain, agentPane(terminalA)]))
        #expect(!AgentPaneMark.paneHoldsAgentPane([plain, figmaPane]))
        #expect(!AgentPaneMark.paneHoldsAgentPane([]))
    }

    @Test("the app's own page check refuses other schemes and Figma addresses, and takes file, https and http")
    func appRefusesSchemesAndFigma() throws {
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "javascript:alert(1)"))) == .badScheme)
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "data:text/html,x"))) == .badScheme)
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "about:blank"))) == .badScheme)
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "https://www.figma.com/design/K/x?node-id=1-2"))) == .figmaAddress)
        // cmux-rbf (#cm-126.3, #cm-73.40, #cm-142.1): cmux's page moved from cmux-figma: to an https address under
        // www.figma.com (#cm-73.40). The old address is refused for its scheme, the new one as a Figma address.
        #expect(AgentPaneMark.refusal(for: FigmaPaneURL.legacyServedPageURL) == .badScheme)
        #expect(AgentPaneMark.refusal(for: FigmaPaneURL.previewPageURL) == .figmaAddress)
        #expect(AgentPaneMark.refusal(for: FigmaPaneURL.wrapperFileURL()) == .figmaAddress)
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "https://example.org/"))) == nil)
        #expect(AgentPaneMark.refusal(for: try #require(URL(string: "http://localhost:8000/p.html"))) == nil)
        #expect(AgentPaneMark.refusal(for: URL(fileURLWithPath: "/tmp/p1.html")) == nil)
    }

    // MARK: - cmux-rbf #cm-126.14: State transition table

    @Test("isCleared is true for a URL inside the cleared folder and false for every other page")
    func isClearedDerivation() {
        let clearedFolder = URL(fileURLWithPath: "/Users/test/Library/Application Support/cmux/cleared")
        let clearedPage = URL(fileURLWithPath: "/Users/test/Library/Application Support/cmux/cleared/pane-1.html")
        let otherFolderPage = URL(fileURLWithPath: "/Users/test/Library/Application Support/cmux/other/pane-1.html")
        let tmpPage = URL(fileURLWithPath: "/Volumes/tom-ssd/tmp/page.html")
        let webURL = URL(string: "https://example.com/cleared/pane-1.html")

        #expect(AgentPaneMark.isCleared(url: clearedPage, clearedFolderURL: clearedFolder))
        #expect(!AgentPaneMark.isCleared(url: otherFolderPage, clearedFolderURL: clearedFolder))
        #expect(!AgentPaneMark.isCleared(url: tmpPage, clearedFolderURL: clearedFolder))
        #expect(!AgentPaneMark.isCleared(url: webURL, clearedFolderURL: clearedFolder))
        #expect(!AgentPaneMark.isCleared(url: nil, clearedFolderURL: clearedFolder))
    }

    @Test("isClearedPageURL checks directory boundary, scheme, dot-dot traversal, and symlinks")
    func isClearedPageURLBoundaryCheck() throws {
        let clearedFolder = URL(fileURLWithPath: "/app/cleared")
        let inside = URL(fileURLWithPath: "/app/cleared/1.html")
        let siblingWithCommonPrefix = URL(fileURLWithPath: "/app/cleared-other/1.html")
        let folderItself = URL(fileURLWithPath: "/app/cleared")
        let httpsWithSamePath = try #require(URL(string: "https://example.com/app/cleared/1.html"))
        let dotDotTraversal = URL(fileURLWithPath: "/app/cleared/../x.html")

        #expect(AgentPaneMark.isClearedPageURL(inside, in: clearedFolder))
        #expect(!AgentPaneMark.isClearedPageURL(siblingWithCommonPrefix, in: clearedFolder))
        #expect(!AgentPaneMark.isClearedPageURL(folderItself, in: clearedFolder))
        #expect(!AgentPaneMark.isClearedPageURL(httpsWithSamePath, in: clearedFolder))
        #expect(!AgentPaneMark.isClearedPageURL(dotDotTraversal, in: clearedFolder))

        // Symlinked folder check
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("AgentPaneMarkTests-\(UUID().uuidString)")
        let realDir = tempRoot.appendingPathComponent("real-cleared")
        let symlinkDir = tempRoot.appendingPathComponent("symlink-cleared")
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try fm.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

        let fileInRealDir = realDir.appendingPathComponent("pane.html")
        try Data("<html></html>".utf8).write(to: fileInRealDir)
        let fileViaSymlink = symlinkDir.appendingPathComponent("pane.html")
        #expect(AgentPaneMark.isClearedPageURL(fileInRealDir, in: symlinkDir))
        #expect(AgentPaneMark.isClearedPageURL(fileViaSymlink, in: realDir))
    }

    // MARK: - clear's page (cm-126.14)

    @Test("the cleared page is one file named by the pane's id, inside the cleared folder")
    func clearedPageIsNamedByThePanesID() {
        let folder = URL(fileURLWithPath: "/app/cleared", isDirectory: true)
        let a = UUID()
        let b = UUID()
        #expect(AgentPaneMark.clearedPageURL(panelID: a, in: folder).path == "/app/cleared/\(a.uuidString).html")
        #expect(AgentPaneMark.clearedPageURL(panelID: a, in: folder) != AgentPaneMark.clearedPageURL(panelID: b, in: folder))
        #expect(AgentPaneMark.isClearedPageURL(AgentPaneMark.clearedPageURL(panelID: a, in: folder), in: folder))
    }

    @Test("a page is removed when Tom closes the pane, and only then")
    func removesClearedPageOnlyWhenTomCloses() {
        for origin in ["tab_close", "pane_close"] {
            #expect(AgentPaneMark.removesClearedPage(origin: origin, closePanel: true, appIsTerminating: false))
            #expect(!AgentPaneMark.removesClearedPage(origin: origin, closePanel: false, appIsTerminating: false), "a move")
            #expect(!AgentPaneMark.removesClearedPage(origin: origin, closePanel: true, appIsTerminating: true), "a quit")
        }
        for origin in ["workspace_teardown", "terminal_respawn", ""] {
            #expect(!AgentPaneMark.removesClearedPage(origin: origin, closePanel: true, appIsTerminating: false), "\(origin)")
        }
    }

    private static let probePage = """
        <!doctype html>
        <html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Nothing to answer right now</title>
        <style>
          html, body { height: 100%; margin: 0; }
          body { display: flex; flex-direction: column; align-items: center; justify-content: center;
                 font: 13px -apple-system, system-ui, sans-serif; color: -apple-system-secondary-label; background: Canvas; }
          p { margin: 0; }
          p + p { margin-top: 1.4em; }
          a { color: inherit; text-decoration: underline; text-underline-offset: 2px; }
        </style></head>
        <body><p>Nothing to answer right now</p><p><a href="file:///Volumes/tom-ssd/tmp/cm-126/pages/update-2026-11-17T004357.991Z.html">The last post</a></p></body></html>

        """

    @Test("the cleared page is the captured design: its text, its link to the last post, light or dark")
    func clearedPageIsTheCapturedDesign() throws {
        let last = try #require(URL(string: "file:///Volumes/tom-ssd/tmp/cm-126/pages/update-2026-11-17T004357.991Z.html"))
        #expect(AgentPaneMark.clearedPageHTML(
            title: "Nothing to answer right now", linkText: "The last post", previousURL: last
        ) == Self.probePage)
    }

    @Test("with no earlier page the link is left out; the text and the title stay")
    func clearedPageWithoutAPreviousPageHasNoLink() {
        let html = AgentPaneMark.clearedPageHTML(title: "Nothing to answer right now", linkText: "The last post", previousURL: nil)
        #expect(html.contains("<body><p>Nothing to answer right now</p></body>"))
        #expect(!html.contains("<a "))
        #expect(!html.contains("The last post"))
    }

    @Test("a title, link text or address with markup is escaped, never written as markup")
    func clearedPageEscapesItsInputs() throws {
        let url = try #require(URL(string: "https://example.org/a?x=1&y=%22\"><script>"))
        let html = AgentPaneMark.clearedPageHTML(title: "<b>&'\"", linkText: "<i>post</i>", previousURL: url)
        #expect(!html.contains("<b>"))
        #expect(!html.contains("<i>"))
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;b&gt;&amp;&#39;&quot;"))
        #expect(html.contains("&lt;i&gt;post&lt;/i&gt;"))
        #expect(html.contains("x=1&amp;y="))
    }

    // MARK: - the cleared page's link (cm-126.14, step 3d)

    @Test("the link on a cleared page reads back as the address it was written with, special characters included")
    func clearedPageLinkRoundTrips() throws {
        let url = try #require(URL(string: "file:///posts/a%20b.html?x=1&y=%22#frag"))
        let html = AgentPaneMark.clearedPageHTML(title: "T", linkText: "L", previousURL: url)
        #expect(AgentPaneMark.clearedPageLink(inHTML: html) == url)
        #expect(AgentPaneMark.clearedPageLink(inHTML: AgentPaneMark.clearedPageHTML(title: "T", linkText: "L", previousURL: nil)) == nil)
        #expect(AgentPaneMark.clearedPageLink(inHTML: "<p>no link</p>") == nil)
    }

    @Test("the link is read from the page file; a missing file, a non-file address and no address give none")
    func clearedPageLinkAtAFile() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("cm-126.14-link-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let post = try #require(URL(string: "file:///posts/one.html"))
        let page = folder.appendingPathComponent("pane.html")
        try Data(AgentPaneMark.clearedPageHTML(title: "T", linkText: "L", previousURL: post).utf8).write(to: page)
        #expect(AgentPaneMark.clearedPageLink(at: page) == post)
        #expect(AgentPaneMark.clearedPageLink(at: folder.appendingPathComponent("missing.html")) == nil)
        #expect(AgentPaneMark.clearedPageLink(at: URL(string: "https://example.org/")) == nil)
        #expect(AgentPaneMark.clearedPageLink(at: nil) == nil)
    }

    private static let handOverFolder = URL(fileURLWithPath: "/app/cleared", isDirectory: true)
    private static let handOverSource = URL(fileURLWithPath: "/app/cleared/pane.html")
    private static let handOverLink = URL(string: "file:///posts/one.html")!

    private func hands(
        linkActivation: Bool = true,
        mainFrame: Bool = true,
        agentPane: Bool = true,
        source: URL? = AgentPaneMarkTests.handOverSource,
        target: URL = AgentPaneMarkTests.handOverLink,
        pageLink: URL? = AgentPaneMarkTests.handOverLink,
        folder: URL? = AgentPaneMarkTests.handOverFolder
    ) -> Bool {
        AgentPaneMark.handsLinkToApp(
            isLinkActivation: linkActivation, isMainFrame: mainFrame, isAgentPane: agentPane,
            source: source, target: target, clearedFolderURL: folder, pageLink: { pageLink }
        )
    }

    @Test("the click on a cleared page's own link is handed to the app")
    func handsTheClearedPagesOwnLink() {
        #expect(hands())
    }

    @Test("every other click goes through the browser's usual checks")
    func handsNothingElse() throws {
        #expect(!hands(target: URL(string: "file:///posts/two.html")!), "a link the page doesn't carry")
        #expect(!hands(source: URL(fileURLWithPath: "/elsewhere/page.html")), "a page that isn't a cleared page")
        #expect(!hands(source: URL(fileURLWithPath: "/app/cleared-other/pane.html")), "a folder with a common prefix")
        #expect(!hands(source: try #require(URL(string: "https://example.org/app/cleared/pane.html"))), "an https page at the same path")
        #expect(!hands(source: nil), "no page")
        #expect(!hands(pageLink: nil), "a page with no link")
        #expect(!hands(folder: nil), "no cleared folder")
        let web = try #require(URL(string: "https://example.org/post"))
        #expect(!hands(target: web, pageLink: web), "a web page, even when the page links it")
        let clearedTarget = URL(fileURLWithPath: "/app/cleared/other.html")
        #expect(!hands(target: clearedTarget, pageLink: clearedTarget), "another cleared page")
        #expect(!hands(target: URL(string: "file:///posts/one.html#frag")!), "the link with something added")
    }

    @Test("each guard on its own refuses: not a link click, not the main frame, not an Agent Pane")
    func handsNothingWithoutEachNavigationGuard() {
        #expect(!hands(linkActivation: false), "a reload, back/forward, form or script navigation")
        #expect(!hands(mainFrame: false), "a subframe")
        #expect(!hands(agentPane: false), "a pane that is not an Agent Pane")
    }

    @Test("the page's file is read only once every other guard has passed")
    func handsReadsThePageOnlyAtTheEnd() {
        func reads(_ call: (_ read: @escaping () -> URL?) -> Bool) -> (decision: Bool, count: Int) {
            var count = 0
            let decision = call { count += 1; return Self.handOverLink }
            return (decision, count)
        }
        func decide(
            linkActivation: Bool = true, mainFrame: Bool = true, agentPane: Bool = true,
            source: URL? = Self.handOverSource, target: URL = Self.handOverLink
        ) -> (decision: Bool, count: Int) {
            reads { read in
                AgentPaneMark.handsLinkToApp(
                    isLinkActivation: linkActivation, isMainFrame: mainFrame, isAgentPane: agentPane,
                    source: source, target: target, clearedFolderURL: Self.handOverFolder, pageLink: read
                )
            }
        }
        #expect(decide() == (true, 1))
        #expect(decide(linkActivation: false).count == 0)
        #expect(decide(mainFrame: false).count == 0)
        #expect(decide(agentPane: false).count == 0)
        #expect(decide(source: URL(fileURLWithPath: "/elsewhere/page.html")).count == 0, "not a cleared page: no disk read")
        #expect(decide(source: nil).count == 0)
        #expect(decide(target: URL(string: "https://example.org/")!).count == 0)
        #expect(decide(target: URL(fileURLWithPath: "/app/cleared/other.html")).count == 0)
    }

    @Test("a clear links the page the pane shows; on a cleared page it links the last post, then the page's own link; never a cleared page")
    func linkTargetNeverLinksAClearedPage() throws {
        let folder = Self.handOverFolder
        let cleared = Self.handOverSource
        let otherCleared = URL(fileURLWithPath: "/app/cleared/other.html")
        let post1 = try #require(URL(string: "https://example.org/one"))
        let post2 = try #require(URL(string: "https://example.org/two"))
        func target(_ shown: URL?, _ recorded: URL?, _ link: URL?) -> URL? {
            AgentPaneMark.linkTarget(shown: shown, recordedPost: recorded, pageLink: { link }, clearedFolderURL: folder)
        }
        #expect(target(post1, post2, nil) == post1, "a post shown now wins over the record")
        #expect(target(cleared, post2, post1) == post2, "back on the cleared page: the last post shown")
        #expect(target(cleared, nil, post1) == post1, "no record: the link the page has")
        #expect(target(cleared, otherCleared, post1) == post1, "a record that is a cleared page is skipped")
        #expect(target(cleared, otherCleared, otherCleared) == nil, "never a cleared page")
        #expect(target(cleared, nil, nil) == nil)
        #expect(target(nil, post1, post2) == nil, "no page shown")
    }

    @Test("a clear reads the cleared page's file only when the shown page and the record give nothing")
    func linkTargetReadsTheFileLast() throws {
        let folder = Self.handOverFolder
        let cleared = Self.handOverSource
        let post = try #require(URL(string: "https://example.org/one"))
        func reads(shown: URL?, recorded: URL?) -> Int {
            var count = 0
            _ = AgentPaneMark.linkTarget(shown: shown, recordedPost: recorded, pageLink: { count += 1; return post }, clearedFolderURL: folder)
            return count
        }
        #expect(reads(shown: post, recorded: nil) == 0, "a post is shown: nothing to read")
        #expect(reads(shown: nil, recorded: nil) == 0)
        #expect(reads(shown: cleared, recorded: post) == 0, "a recorded post settles it")
        #expect(reads(shown: cleared, recorded: nil) == 1)
        #expect(reads(shown: cleared, recorded: URL(fileURLWithPath: "/app/cleared/other.html")) == 1)
    }

    // Found in Scenario 36 (2026-11-18): a post's link to a file in another folder is refused by WebKit, the pane lands
    // on about:blank ("Can't open this page"), and the clear linked "The last post" to about:blank.
    @Test("a clear made on a page that failed to load links the last post, or nothing; never about:blank")
    func linkTargetSkipsAPageThatFailedToLoad() throws {
        let folder = Self.handOverFolder
        let blank = try #require(URL(string: "about:blank"))
        let post = URL(fileURLWithPath: "/Volumes/tom-ssd/tmp/posts/post-4.html")
        let otherCleared = URL(fileURLWithPath: "/app/cleared/other.html")
        func target(_ shown: URL?, _ recorded: URL?) -> URL? {
            AgentPaneMark.linkTarget(shown: shown, recordedPost: recorded, pageLink: { nil }, clearedFolderURL: folder)
        }
        #expect(target(blank, post) == post, "the post the agent showed last")
        #expect(target(blank, nil) == nil, "no record: no link")
        #expect(target(blank, otherCleared) == nil, "never a cleared page")
        let data = try #require(URL(string: "data:text/html,hi"))
        #expect(target(data, post) == post, "any page that isn't file, https or http links the post")
        let figma = try #require(URL(string: "https://www.figma.com/design/AAAAAAAAAAAAAAAAAAAAAA/board"))
        #expect(target(figma, post) == figma, "a Figma page Tom went to is a page: it keeps its own link")
    }

    // MARK: - the name for the pane's agent (cmux-rbf #cm-126.15)

    private let names = ["claude": "wg-still Outie", "*": "Agent Outie"]

    @Test("name: an exact slug beats *, and an agent with no entry takes *")
    func nameExactBeatsStar() {
        #expect(AgentPaneMark.name(agent: "claude", names: names) == "wg-still Outie")
        #expect(AgentPaneMark.name(agent: "codex", names: names) == "Agent Outie")
    }

    @Test("name: with no entry for the slug and none for *, there is no name")
    func nameNoneWithoutEntries() {
        #expect(AgentPaneMark.name(agent: "codex", names: ["claude": "wg-still Outie"]) == nil)
        #expect(AgentPaneMark.name(agent: nil, names: ["claude": "wg-still Outie"]) == nil)
        #expect(AgentPaneMark.name(agent: "claude", names: [:]) == nil)
    }

    @Test("name: * alone names every agent's pane, and an agent that is not known too")
    func nameStarOnly() {
        #expect(AgentPaneMark.name(agent: "claude", names: ["*": "Agent Outie"]) == "Agent Outie")
        #expect(AgentPaneMark.name(agent: nil, names: ["*": "Agent Outie"]) == "Agent Outie")
        #expect(AgentPaneMark.name(agent: "", names: ["*": "Agent Outie"]) == "Agent Outie")
    }

    @Test("name: the agent is normalized: case, spaces, and the launcher and lifecycle spellings")
    func nameNormalizesTheAgent() {
        #expect(AgentPaneMark.name(agent: " Claude ", names: ["claude": "Outie"]) == "Outie")
        #expect(AgentPaneMark.name(agent: "claudeteams", names: ["claude": "Outie"]) == "Outie")
        #expect(AgentPaneMark.name(agent: "codexTeams", names: ["codex": "Codex Outie", "*": "x"]) == "Codex Outie")
        #expect(AgentPaneMark.name(agent: "claude_code", names: ["claude": "Outie"]) == "Outie")
    }

    @Test("normalizedAgentSlug trims, lowercases and reads the launcher spellings; empty is none")
    func slugNormalizer() {
        #expect(AgentPaneMark.normalizedAgentSlug(" Claude ") == "claude")
        #expect(AgentPaneMark.normalizedAgentSlug("claudeteams") == "claude")
        #expect(AgentPaneMark.normalizedAgentSlug("codexTeams") == "codex")
        #expect(AgentPaneMark.normalizedAgentSlug("claude_code") == "claude")
        #expect(AgentPaneMark.normalizedAgentSlug("gemini") == "gemini")
        #expect(AgentPaneMark.normalizedAgentSlug("  ") == nil)
        #expect(AgentPaneMark.normalizedAgentSlug(nil) == nil)
    }

    @Test("title: the name Tom set, else Agent Pane; a plain pane keeps its own title, whatever the name")
    func titleOrder() {
        #expect(AgentPaneMark.title(isAgentPaneKind: true, own: "Page", name: "wg-still Outie") == "wg-still Outie")
        #expect(AgentPaneMark.title(isAgentPaneKind: true, own: "Page", name: nil) == "Agent Pane")
        #expect(AgentPaneMark.title(isAgentPaneKind: false, own: "Page", name: "Outie") == "Page")
    }

    @Test("agent: a show that sent one records it, and the one live agent wins when it differs")
    func agentSentAndLive() {
        #expect(AgentPaneMark.agent(sent: "claude", saved: nil, liveAgentKeys: []) == "claude")
        #expect(AgentPaneMark.agent(sent: "codex", saved: "claude", liveAgentKeys: []) == "codex")
        #expect(AgentPaneMark.agent(sent: "claudeteams", saved: nil, liveAgentKeys: ["claude_code"]) == "claude")
        // An inherited variable: gemini runs, the variable still says claude.
        #expect(AgentPaneMark.agent(sent: "claude", saved: nil, liveAgentKeys: ["gemini"]) == "gemini")
        // Two live agents: the variable stands.
        #expect(AgentPaneMark.agent(sent: "claude", saved: nil, liveAgentKeys: ["gemini", "codex"]) == "claude")
        #expect(AgentPaneMark.agent(sent: "claude", saved: nil, liveAgentKeys: ["claude_code", "claude"]) == "claude")
    }

    @Test("agent: a show that sent none takes the one live agent, else keeps the saved one, else none")
    func agentNoneSent() {
        // The one live agent beats a stale saved one: Claude exited and an unwrapped agent started in the terminal.
        #expect(AgentPaneMark.agent(sent: nil, saved: "claude", liveAgentKeys: ["gemini"]) == "gemini")
        // No live agent (exit, Clear Agent State, a restart), or two: the saved one stands.
        #expect(AgentPaneMark.agent(sent: nil, saved: "claude", liveAgentKeys: []) == "claude")
        #expect(AgentPaneMark.agent(sent: nil, saved: "claude", liveAgentKeys: ["gemini", "codex"]) == "claude")
        #expect(AgentPaneMark.agent(sent: nil, saved: nil, liveAgentKeys: ["claude_code"]) == "claude")
        #expect(AgentPaneMark.agent(sent: nil, saved: nil, liveAgentKeys: ["gemini", "codex"]) == nil)
        #expect(AgentPaneMark.agent(sent: nil, saved: nil, liveAgentKeys: []) == nil)
        #expect(AgentPaneMark.agent(sent: "  ", saved: "codex", liveAgentKeys: []) == "codex")
    }

    @Test("browserThemeMode: an Agent Pane stored dark follows the app")
    func agentPaneStoredDarkFollowsTheApp() {
        #expect(AgentPaneMark.browserThemeMode(stored: .dark, isAgentPane: true) == .system)
    }

    @Test("browserThemeMode: an Agent Pane stored light follows the app")
    func agentPaneStoredLightFollowsTheApp() {
        #expect(AgentPaneMark.browserThemeMode(stored: .light, isAgentPane: true) == .system)
    }

    @Test("browserThemeMode: an Agent Pane stored system follows the app")
    func agentPaneStoredSystemFollowsTheApp() {
        #expect(AgentPaneMark.browserThemeMode(stored: .system, isAgentPane: true) == .system)
    }

    @Test("browserThemeMode: a plain pane stored dark keeps dark")
    func plainPaneStoredDarkKeepsDark() {
        #expect(AgentPaneMark.browserThemeMode(stored: .dark, isAgentPane: false) == .dark)
    }

    @Test("browserThemeMode: a plain pane stored light keeps light")
    func plainPaneStoredLightKeepsLight() {
        #expect(AgentPaneMark.browserThemeMode(stored: .light, isAgentPane: false) == .light)
    }

    @Test("browserThemeMode: a plain pane stored system keeps system")
    func plainPaneStoredSystemKeepsSystem() {
        #expect(AgentPaneMark.browserThemeMode(stored: .system, isAgentPane: false) == .system)
    }

    // cmux-rbf #cm-126.24: hidesDots is true only for an Agent Pane with the setting off.
    @Test("hidesDots: an Agent Pane with the dots off hides them")
    func agentPaneDotsOffHides() {
        #expect(AgentPaneMark.hidesDots(isAgentPane: true, dotsOn: false))
    }

    @Test("hidesDots: an Agent Pane with the dots on shows them")
    func agentPaneDotsOnShows() {
        #expect(!AgentPaneMark.hidesDots(isAgentPane: true, dotsOn: true))
    }

    @Test("hidesDots: a plain pane with the dots off hides nothing")
    func plainPaneDotsOffHidesNothing() {
        #expect(!AgentPaneMark.hidesDots(isAgentPane: false, dotsOn: false))
    }

    @Test("hidesDots: a plain pane with the dots on hides nothing")
    func plainPaneDotsOnHidesNothing() {
        #expect(!AgentPaneMark.hidesDots(isAgentPane: false, dotsOn: true))
    }
}

// These panels stay out of any view: BrowserPanelView re-applies the theme on every appear, which would pass these tests
// even without the `didSet`s on `ownerTerminalSurfaceId` and `ownedKind`, or without `showFigmaPage`'s own apply.
@MainActor
@Suite("AgentPaneThemeWiring", .serialized)
struct AgentPaneThemeWiringTests {

    private func darkPanel() -> BrowserPanel {
        let pane = BrowserPanel(workspaceId: UUID(), renderInitialNavigation: false, websiteDataStore: .nonPersistent())
        pane.setBrowserThemeMode(.dark)
        return pane
    }

    @Test("(a) a plain pane stored dark shows dark")
    func plainPaneShowsDark() {
        let pane = darkPanel()
        defer { pane.close() }
        #expect(pane.webView.appearance?.name == .darkAqua)
    }

    @Test("(b) owner set, then the Agent Pane kind: the web view follows the app")
    func ownerThenKindFollowsTheApp() {
        let pane = darkPanel()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        #expect(pane.webView.appearance == nil)
    }

    @Test("(c) the Agent Pane kind first, then the owner: the web view follows the app")
    func kindThenOwnerFollowsTheApp() {
        let pane = darkPanel()
        defer { pane.close() }
        pane.ownedKind = .agentPane
        pane.ownerTerminalSurfaceId = UUID()
        #expect(pane.webView.appearance == nil)
    }

    @Test("(d) an owner and no kind, a Figma pane, stays dark")
    func ownerWithoutKindStaysDark() {
        let pane = darkPanel()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        #expect(pane.webView.appearance?.name == .darkAqua)
    }

    @Test("(e) an Agent Pane given the light theme still follows the app")
    func agentPaneGivenLightStillFollowsTheApp() {
        let pane = darkPanel()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        pane.setBrowserThemeMode(.light)
        #expect(pane.webView.appearance == nil)
    }

    @Test("(f) an Agent Pane whose kind is cleared goes back to dark")
    func clearedKindGoesBackToDark() {
        let pane = darkPanel()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        pane.ownedKind = nil
        #expect(pane.webView.appearance?.name == .darkAqua)
    }

    private func figmaSwitchedPanel(kind: BrowserOwnedKind?) throws -> BrowserPanel {
        let document = try #require(URL(string: "https://www.figma.com/design/KEY/screen"))
        let preview = try FigmaPaneURL.destination(for: document, node: "12-2", wrapper: FigmaPaneURL.previewPageURL).url
        let pane = BrowserPanel(workspaceId: UUID(), chromeVisibility: .hidden, websiteDataStore: .nonPersistent())
        pane.setBrowserThemeMode(.dark)
        pane.publishObservedDocumentURL(preview)
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = kind
        let original = pane.webView
        do {
            try #require(pane.switchFigmaPreviewAndEditor(wrapper: FigmaPaneURL.previewPageURL))
            try #require(pane.webView !== original)
        } catch {
            pane.close()
            throw error
        }
        return pane
    }

    @Test("(g) an Agent Pane's Figma preview/editor switch: the incoming web view follows the app")
    func figmaSwitchIncomingWebViewFollowsTheApp() throws {
        let pane = try figmaSwitchedPanel(kind: .agentPane)
        defer { pane.close() }
        #expect(pane.webView.appearance == nil)
    }

    @Test("(h) a Figma pane's preview/editor switch, an owner and no kind: the incoming web view stays dark")
    func figmaSwitchWithoutKindStaysDark() throws {
        let pane = try figmaSwitchedPanel(kind: nil)
        defer { pane.close() }
        #expect(pane.webView.appearance?.name == .darkAqua)
    }
}

// cmux-rbf #cm-126.24: the page script, in a real WKWebView on a page that carries the skill's rules.
@MainActor
final class AgentPaneDotsPageLoader: NSObject, WKNavigationDelegate {
    private var completion: CheckedContinuation<Void, Error>?

    /// The skill's two background rules, in the order a post carries them: `.21`'s `html body` colour, then the dots.
    static let pageHTML = """
        <!doctype html><html><head><style>
        html body{background:#1e1e1e}
        :root body{background-image:radial-gradient(circle,light-dark(#f6f6f6,#242424) 0 1.1px,transparent 1.6px);background-size:12.5px 12.5px}
        </style></head><body>Post</body></html>
        """

    static func writePage(named name: String = "post.html", html: String = pageHTML) throws -> (file: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-dots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try html.write(to: file, atomically: true, encoding: .utf8)
        return (file, folder)
    }

    func loadFile(_ webView: WKWebView, file: URL, folder: URL) async throws {
        try await wait(webView) { webView.loadFileURL(file, allowingReadAccessTo: folder) }
    }

    func loadHTML(_ webView: WKWebView, html: String, baseURL: URL?) async throws {
        try await wait(webView) { webView.loadHTMLString(html, baseURL: baseURL) }
    }

    private var expected: WKNavigation?

    func wait(_ webView: WKWebView, start: () -> WKNavigation?) async throws {
        let previous = webView.navigationDelegate
        defer { webView.navigationDelegate = previous; expected = nil }
        webView.navigationDelegate = self
        let deadline = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            completion?.resume(throwing: URLError(.timedOut))
            completion = nil
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            expected = start()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === expected else { return }
        completion?.resume()
        completion = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === expected else { return }
        completion?.resume(throwing: error)
        completion = nil
    }
}

@MainActor
@Suite("AgentPaneDotsScript", .serialized)
struct AgentPaneDotsScriptTests {

    private func backgroundImage(_ view: WKWebView) async throws -> String {
        try await view.evaluateJavaScript("getComputedStyle(document.body).backgroundImage") as? String ?? "<nil>"
    }

    private func backgroundColor(_ view: WKWebView) async throws -> String {
        try await view.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as? String ?? "<nil>"
    }

    private func styleCount(_ view: WKWebView) async throws -> Int {
        try await view.evaluateJavaScript("document.querySelectorAll('#cmux-agent-pane-dots-off').length") as? Int ?? -1
    }

    @Test("a file: page: dots at first, none after hidden, dots again after shown, colour held all three times")
    func filePageHidesAndShowsTheDots() async throws {
        let page = try AgentPaneDotsPageLoader.writePage()
        defer { try? FileManager.default.removeItem(at: page.folder) }
        let loader = AgentPaneDotsPageLoader()
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300))
        try await loader.loadFile(view, file: page.file, folder: page.folder)

        let first = try await backgroundImage(view)
        #expect(first.contains("radial-gradient"), "before: \(first)")
        #expect(try await backgroundColor(view) == "rgb(30, 30, 30)")

        _ = try await view.evaluateJavaScript(AgentPaneMark.dotsScript(hidden: true))
        let hidden = try await backgroundImage(view)
        #expect(hidden == "none", "hidden: \(hidden)")
        #expect(try await backgroundColor(view) == "rgb(30, 30, 30)")

        _ = try await view.evaluateJavaScript(AgentPaneMark.dotsScript(hidden: false))
        let shown = try await backgroundImage(view)
        #expect(shown.contains("radial-gradient"), "shown again: \(shown)")
        #expect(try await backgroundColor(view) == "rgb(30, 30, 30)")
    }

    @Test("hidden run twice leaves one style element")
    func hiddenTwiceLeavesOneStyle() async throws {
        let page = try AgentPaneDotsPageLoader.writePage()
        defer { try? FileManager.default.removeItem(at: page.folder) }
        let loader = AgentPaneDotsPageLoader()
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300))
        try await loader.loadFile(view, file: page.file, folder: page.folder)
        _ = try await view.evaluateJavaScript(AgentPaneMark.dotsScript(hidden: true))
        _ = try await view.evaluateJavaScript(AgentPaneMark.dotsScript(hidden: true))
        #expect(try await styleCount(view) == 1)
    }

    @Test("a page that is not a file: page keeps its dots after hidden")
    func webPageKeepsItsDots() async throws {
        let loader = AgentPaneDotsPageLoader()
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300))
        try await loader.loadHTML(view, html: AgentPaneDotsPageLoader.pageHTML, baseURL: URL(string: "https://example.invalid/"))
        _ = try await view.evaluateJavaScript(AgentPaneMark.dotsScript(hidden: true))
        let image = try await backgroundImage(view)
        #expect(image.contains("radial-gradient"), "after hidden on https: \(image)")
        #expect(try await styleCount(view) == 0)
    }

    @Test("a new post: the script as a document-start user script takes the dots off from load")
    func documentStartScriptHidesOnLoad() async throws {
        let page = try AgentPaneDotsPageLoader.writePage()
        defer { try? FileManager.default.removeItem(at: page.folder) }
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: AgentPaneMark.dotsScript(hidden: true), injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loader = AgentPaneDotsPageLoader()
        try await loader.loadFile(view, file: page.file, folder: page.folder)
        let image = try await backgroundImage(view)
        #expect(image == "none", "after load: \(image)")
        #expect(try await backgroundColor(view) == "rgb(30, 30, 30)")
    }
}

// cmux-rbf #cm-126.24: the palette entry and its registrations, reached by string so each test compiles before the code.
// @MainActor: `descriptors`' initializer has a stack frame too large for a cooperative-pool thread (SIGBUS, "Thread stack size exceeded"); the main thread's stack holds it.
@MainActor
@Suite("AgentPaneDotsSetting", .serialized)
struct AgentPaneDotsSettingTests {
    private static let key = "browserAgentPaneDots"
    private static let settingsFileBackupsDefaultsKey = "cmux.settingsFile.backups.v1"
    private static let importedManagedDefaultsKey = "cmux.settingsFile.importedManagedDefaults.v1"

    @Test("the palette holds the Agent Pane Dots toggle: Disable while on, Enable while off, flipping browserAgentPaneDots")
    func paletteToggleFlipsTheSetting() throws {
        let descriptor = try #require(CommandPaletteSettingsToggleCommands.descriptor(commandId: "palette.toggleSetting.agentPaneDots"))
        let suiteName = "cm-126.24-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(descriptor.commandTitle(defaults: defaults) == "Disable Agent Pane Dots")
        descriptor.toggle(defaults: defaults, notificationCenter: NotificationCenter())
        #expect(defaults.object(forKey: Self.key) as? Bool == false)
        #expect(descriptor.commandTitle(defaults: defaults) == "Enable Agent Pane Dots")
        #expect(descriptor.commandSubtitle(defaults: defaults) == "Browser • Off")
    }

    @Test("the palette toggle names browser.agentPaneDots and its keywords")
    func paletteToggleKeywords() throws {
        let descriptor = try #require(CommandPaletteSettingsToggleCommands.descriptor(commandId: "palette.toggleSetting.agentPaneDots"))
        #expect(descriptor.settingsKey == "browser.agentPaneDots")
        #expect(descriptor.keywords == ["browser.agentPaneDots", "dots", "outie", "agent", "pane", "background"])
    }

    @Test("cmux.json {browser: {agentPaneDots: false}} turns browserAgentPaneDots off")
    func settingsFileTurnsTheDotsOff() throws {
        let defaults = UserDefaults.standard
        let keys = [Self.key, Self.settingsFileBackupsDefaultsKey, Self.importedManagedDefaultsKey]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        let directoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-dots-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let settingsFileURL = directoryURL.appendingPathComponent("cmux.json", isDirectory: false)
        try #"{"browser": {"agentPaneDots": false}}"#.write(to: settingsFileURL, atomically: true, encoding: .utf8)

        _ = KeyboardShortcutSettingsFileStore(
            primaryPath: settingsFileURL.path,
            fallbackPath: nil,
            additionalFallbackPaths: [],
            startWatching: false
        )

        #expect(defaults.object(forKey: Self.key) as? Bool == false)
    }

    @Test("supportedSettingsJSONPaths holds browser.agentPaneDots")
    func supportedPathsHoldTheKey() {
        #expect(CmuxSettingsFileStore.supportedSettingsJSONPaths.contains("browser.agentPaneDots"))
    }
}

// cmux-rbf #cm-126.24: a real BrowserPanel keeps the right dots script on its current web view at every entrance. These panels
// stay out of any view, as AgentPaneThemeWiring's do. The setting is read from a scratch suite through
// `AgentPaneDotsSettings.defaults`; `scratch.set` writes it and posts the monitor's notification, which is what the monitor does.
@MainActor
@Suite("AgentPaneDotsWiring", .serialized)
struct AgentPaneDotsWiringTests {

    private static let key = "browserAgentPaneDots"

    private final class Scratch {
        let name = "cm-126.24-\(UUID().uuidString)"
        let defaults: UserDefaults
        private let previous: UserDefaults

        @MainActor
        init(dotsOn: Bool?) {
            defaults = UserDefaults(suiteName: name)!
            if let dotsOn { defaults.set(dotsOn, forKey: AgentPaneDotsWiringTests.key) }
            previous = AgentPaneDotsSettings.defaults
            AgentPaneDotsSettings.defaults = defaults
        }

        @MainActor
        func set(_ on: Bool) {
            defaults.set(on, forKey: AgentPaneDotsWiringTests.key)
            NotificationCenter.default.post(name: AgentPaneDotsMonitor.didChangeNotification, object: nil)
        }

        @MainActor
        func restore() {
            AgentPaneDotsSettings.defaults = previous
            defaults.removePersistentDomain(forName: name)
        }
    }

    private func makePane() -> BrowserPanel {
        BrowserPanel(workspaceId: UUID(), renderInitialNavigation: false, websiteDataStore: .nonPersistent())
    }

    private func makeAgentPane() -> BrowserPanel {
        let pane = makePane()
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        return pane
    }

    /// The states of the dots scripts on the current web view's controller: `true` hidden, `false` shown.
    private func states(_ pane: BrowserPanel) -> [Bool] {
        pane.webView.configuration.userContentController.userScripts.compactMap {
            AgentPaneMark.dotsScriptState(source: $0.source)
        }
    }

    private func dotScripts(_ pane: BrowserPanel) -> [ObjectIdentifier] {
        pane.webView.configuration.userContentController.userScripts
            .filter { AgentPaneMark.dotsScriptState(source: $0.source) != nil }
            .map(ObjectIdentifier.init)
    }

    @Test("(a) a plain pane with the setting off carries no script")
    func plainPaneCarriesNone() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makePane()
        defer { pane.close() }
        scratch.set(false)
        #expect(states(pane) == [])
    }

    @Test("(b) owner set, then the Agent Pane kind, setting off: one hidden script")
    func ownerThenKindHides() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makePane()
        defer { pane.close() }
        pane.ownerTerminalSurfaceId = UUID()
        pane.ownedKind = .agentPane
        #expect(states(pane) == [true])
    }

    @Test("(c) the Agent Pane kind first, then the owner, setting off: one hidden script")
    func kindThenOwnerHides() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makePane()
        defer { pane.close() }
        pane.ownedKind = .agentPane
        pane.ownerTerminalSurfaceId = UUID()
        #expect(states(pane) == [true])
    }

    @Test("(d) an Agent Pane, setting turned off, then on: one script, shown")
    func turnedOffThenOn() {
        let scratch = Scratch(dotsOn: true)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        #expect(states(pane) == [])
        scratch.set(false)
        #expect(states(pane) == [true])
        scratch.set(true)
        #expect(states(pane) == [false])
    }

    @Test("(e) the same value written twice changes nothing more")
    func theSameValueTwiceChangesNothing() {
        let scratch = Scratch(dotsOn: true)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        scratch.set(false)
        let first = dotScripts(pane)
        scratch.set(false)
        #expect(first.count == 1)
        #expect(dotScripts(pane) == first, "the second write replaced the script")
        #expect(states(pane) == [true])
    }

    @Test("(f) an Agent Pane whose kind is cleared, setting off: one script, shown")
    func clearedKindShows() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        #expect(states(pane) == [true])
        pane.ownedKind = nil
        #expect(states(pane) == [false])
    }

    @Test("(g) a web view swapped in by replaceWebViewPreservingState carries exactly one hidden script")
    func swappedWebViewCarriesOneHiddenScript() throws {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        let original = pane.webView
        try #require(
            pane.replaceWebViewPreservingState(
                from: original,
                websiteDataStore: .nonPersistent(),
                reason: "test.swap",
                restoreAfterReplacement: false
            ),
            "fixture: the swap did not happen"
        )
        try #require(pane.webView !== original, "fixture: the web view is the same one")
        #expect(states(pane) == [true])
    }

    @Test("(h) after a hidden tab's discard and restore: exactly one hidden script")
    func discardAndRestoreCarryOneHiddenScript() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        let original = pane.webView
        pane.noteWebViewVisibility(false, reason: "test.hidden")
        _ = pane.debugDiscardForTesting(force: true)
        #expect(pane.webView !== original, "fixture: the discard kept the web view")
        #expect(states(pane) == [true], "after the discard")
        _ = pane.restoreDiscardedWebViewIfNeeded(reason: "test.restore")
        #expect(states(pane) == [true], "after the restore")
    }

    private final class PostCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func bump() { lock.lock(); value += 1; lock.unlock() }
    }

    @Test("(i) the monitor posts once for a real change and not for an unrelated write")
    func monitorPostsOnlyForARealChange() async throws {
        let scratch = Scratch(dotsOn: true)
        defer { scratch.restore() }
        let center = NotificationCenter()
        let monitor = AgentPaneDotsMonitor(defaults: scratch.defaults, notificationCenter: center)
        let counter = PostCounter()
        let observer = center.addObserver(forName: AgentPaneDotsMonitor.didChangeNotification, object: nil, queue: nil) { _ in
            counter.bump()
        }
        defer { center.removeObserver(observer) }

        scratch.defaults.set("x", forKey: "cm-126.24.unrelated")
        center.post(name: UserDefaults.didChangeNotification, object: scratch.defaults)
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 0, "an unrelated write posted")

        scratch.defaults.set(false, forKey: Self.key)
        center.post(name: UserDefaults.didChangeNotification, object: scratch.defaults)
        for _ in 0..<100 where counter.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1, "a real change posted \(counter.count) times")

        center.post(name: UserDefaults.didChangeNotification, object: scratch.defaults)
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1, "a write that changed nothing posted again")
        withExtendedLifetime(monitor) {}
    }

    // MARK: pages on a real pane

    private func page(_ name: String, in folder: URL) throws -> URL {
        let html = AgentPaneDotsPageLoader.pageHTML.replacingOccurrences(
            of: "<body>Post</body>",
            with: "<body>\(name)<script>window.__mark='\(name)';window.addEventListener('pageshow',function(e){window.__persisted=e.persisted;});</script></body>"
        )
        let file = folder.appendingPathComponent("\(name).html")
        try html.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-dots-wiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func load(_ pane: BrowserPanel, _ file: URL, in folder: URL) async throws {
        pane.webView.loadFileURL(file, allowingReadAccessTo: folder)
        try await settle(pane, on: file)
    }

    private func settle(_ pane: BrowserPanel, on file: URL) async throws {
        for _ in 0..<400 {
            if pane.webView.url?.lastPathComponent == file.lastPathComponent && !pane.webView.isLoading { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        // The panel's didFinish runs its script a moment after isLoading clears.
        try await Task.sleep(for: .milliseconds(250))
        try #require(pane.webView.url?.lastPathComponent == file.lastPathComponent, "fixture: \(file.lastPathComponent) did not load")
    }

    private func read(_ pane: BrowserPanel, _ code: String) async throws -> String {
        let value = try await pane.webView.evaluateJavaScript(code)
        return value.map { "\($0)" } ?? "<nil>"
    }

    private func image(_ pane: BrowserPanel) async throws -> String {
        try await read(pane, "getComputedStyle(document.body).backgroundImage")
    }

    @Test("(j) turned on with no reload, the post on screen has its dots; Back to a cached post puts it right too")
    func turningOnPutsTheScreenAndTheCachedPostRight() async throws {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try page("a", in: folder)
        let b = try page("b", in: folder)

        try await load(pane, a, in: folder)
        #expect(try await image(pane) == "none", "A with the dots off")
        try await load(pane, b, in: folder)
        #expect(try await image(pane) == "none", "B with the dots off")
        let origin = try await read(pane, "String(performance.timeOrigin)")

        scratch.set(true)
        try await Task.sleep(for: .milliseconds(250))
        let onScreen = try await image(pane)
        #expect(onScreen.contains("radial-gradient"), "B after the flip: \(onScreen)")
        #expect(try await read(pane, "window.__mark") == "b", "B was reloaded: its mark is gone")
        #expect(try await read(pane, "String(performance.timeOrigin)") == origin, "B was reloaded: a new document")

        pane.goBack()
        try await settle(pane, on: a)
        let persisted = try await read(pane, "String(window.__persisted)")
        let cached = try await image(pane)
        #expect(persisted == "true", "A came back by a reload, not from WebKit's cache (pageshow persisted: \(persisted)); line 2 is not testable here")
        #expect(cached.contains("radial-gradient"), "A after Back, persisted \(persisted): \(cached)")
    }

    @Test("(k) an Agent Pane with the dots on loses them on screen when turned off, colour held, no reload")
    func turningOffHidesTheScreen() async throws {
        let scratch = Scratch(dotsOn: true)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try page("a", in: folder)

        try await load(pane, a, in: folder)
        #expect(try await image(pane).contains("radial-gradient"), "A with the dots on")
        let colour = try await read(pane, "getComputedStyle(document.body).backgroundColor")
        let origin = try await read(pane, "String(performance.timeOrigin)")

        scratch.set(false)
        try await Task.sleep(for: .milliseconds(250))
        #expect(try await image(pane) == "none", "A after the flip")
        #expect(try await read(pane, "getComputedStyle(document.body).backgroundColor") == colour)
        #expect(colour == "rgb(30, 30, 30)")
        #expect(try await read(pane, "String(performance.timeOrigin)") == origin, "A was reloaded")
    }

    @Test("(m) the real chain: a write to the app's defaults reaches an open Agent Pane through the shared monitor AppDelegate starts")
    func realChainFromDefaultsWriteToThePanel() async throws {
        // No scratch suite, no hand-posted notification, and `.shared` is never touched here: the monitor is whatever
        // `applicationDidFinishLaunching` started with `AgentPaneDotsMonitor.shared.activate()`, on `UserDefaults.standard`.
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: Self.key)
        defer {
            if let saved { defaults.set(saved, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        }
        defaults.removeObject(forKey: Self.key)
        let pane = makeAgentPane()
        defer { pane.close() }
        #expect(states(pane) == [], "fixture: the dots start on")

        func wait(for expected: [Bool]) async throws {
            for _ in 0..<150 where states(pane) != expected { try await Task.sleep(for: .milliseconds(20)) }
        }
        defaults.set(false, forKey: Self.key)
        try await wait(for: [true])
        #expect(states(pane) == [true], "turning the dots off in the app's defaults did not reach the pane")
        defaults.set(true, forKey: Self.key)
        try await wait(for: [false])
        #expect(states(pane) == [false], "turning the dots back on did not reach the pane")
    }

    @Test("(n) a popup the REPL adopts from an Agent Pane gets a controller of its own: the opener keeps its one hidden script")
    func adoptedPopupLeavesTheOpenersScriptAlone() throws {
        // Drives the real `BrowserReplTabAttachment.adoptPopup`. WebKit hands it a configuration copied from the opener's,
        // which shares the opener's user content controller; `adoptPopup` gives the popup a controller of its own
        // (`configuration.userContentController = WKUserContentController()`). Without that line the adopted popup's
        // plain-pane apply would find the opener's hidden script, remove it and add a shown one.
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        _ = NSApplication.shared
        let previousAppDelegate = AppDelegate.shared
        let app = AppDelegate()
        AppDelegate.shared = app
        defer { AppDelegate.shared = previousAppDelegate }
        let manager = TabManager()
        app.tabManager = manager
        let workspace = try #require(manager.selectedWorkspace)
        let paneId = try #require(workspace.bonsplitController.focusedPaneId)
        let opener = try #require(workspace.newBrowserSurface(
            inPane: paneId,
            url: URL(string: "about:blank"),
            focus: false,
            creationPolicy: .restoration,
            websiteDataStore: .nonPersistent()
        ))
        defer { opener.close() }
        opener.ownerTerminalSurfaceId = UUID()
        opener.ownedKind = .agentPane
        try #require(states(opener) == [true], "fixture: the Agent Pane carries its hidden script")

        let attachment = BrowserReplTabAttachment(panel: opener)
        try attachment.addSink(
            sessionID: "cm-126.24-test",
            world: WKContentWorld.world(name: "cm-126.24-test"),
            ledger: nil,
            sink: { _, _ in }
        )
        defer { attachment.removeSink(sessionID: "cm-126.24-test") }
        let configuration = try #require(opener.webView.configuration.copy() as? WKWebViewConfiguration)
        try #require(
            configuration.userContentController === opener.webView.configuration.userContentController,
            "fixture: WebKit's copy shares the opener's controller"
        )
        let adoption = attachment.adoptPopup(
            request: URLRequest(url: try #require(URL(string: "https://example.invalid/popup"))),
            configuration: configuration
        )
        guard case .opened(let popupView)? = adoption, let popupView else {
            Issue.record("fixture: the popup was not adopted: \(String(describing: adoption))")
            return
        }
        defer {
            for case let panel as BrowserPanel in workspace.panels.values where panel.webView === popupView { panel.close() }
        }
        #expect(popupView.configuration.userContentController !== opener.webView.configuration.userContentController)
        #expect(states(opener) == [true], "the adopted popup's apply rewrote the opener's scripts")
        let popupStates = popupView.configuration.userContentController.userScripts.compactMap {
            AgentPaneMark.dotsScriptState(source: $0.source)
        }
        #expect(popupStates == [])
    }

    @Test("(l) while the dots are off, a Light/Dark switch leaves exactly one hidden script")
    func themeSwitchKeepsOneHiddenScript() {
        let scratch = Scratch(dotsOn: false)
        defer { scratch.restore() }
        let pane = makeAgentPane()
        defer { pane.close() }
        #expect(states(pane) == [true])
        pane.setBrowserThemeMode(.dark)
        #expect(states(pane) == [true], "after dark")
        pane.setBrowserThemeMode(.light)
        #expect(states(pane) == [true], "after light")
    }
}
