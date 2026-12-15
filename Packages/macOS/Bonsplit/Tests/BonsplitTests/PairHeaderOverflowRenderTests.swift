// cmux-rbf #cm-73.30: Scenarios 430 and 433. The real TabBarView, hovered, rendered and scanned.
import AppKit
import CryptoKit
import SwiftUI
import Testing
@testable import Bonsplit

/// Lines the Debug log receives, in order.
private final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ line: String) { lock.lock(); storage.append(line); lock.unlock() }
    func clear() { lock.lock(); storage.removeAll(); lock.unlock() }
}

@MainActor
@Suite(.serialized)
struct PairHeaderOverflowRenderTests {
    static let headerColor = "#373546"
    static let figmaTitle = "Figma (cm 73 figma native pane)"

    /// A 14 pt square mark drawn edge to edge, so its first pixel is the frame's own edge.
    static let mark: Data = {
        let size = NSSize(width: 28, height: 28)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedRed: 0.95, green: 0.4, blue: 0.3, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let tiff = image.tiffRepresentation!
        return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
    }()

    struct Shot {
        var pixels: NSBitmapImageRep
        var width: CGFloat
        var controls: [String: CGRect]
        var measure: PairHeaderOverflow.CaptionMeasure?
        /// What the caption reports now, after whatever the view has laid out since the shot.
        var liveMeasure: () -> PairHeaderOverflow.CaptionMeasure?
        var host: NSView
        var window: NSWindow
        var controller: BonsplitController
        var paneId: PaneID

        /// Leftmost and rightmost columns, in points, that differ from the header colour inside `range`.
        func inked(in range: ClosedRange<CGFloat>) -> (min: CGFloat, max: CGFloat)? {
            let scale = CGFloat(pixels.pixelsWide) / width
            let rows = Int(6 * scale)..<(pixels.pixelsHigh - Int(6 * scale))
            let bg = pixels.colorAt(x: 0, y: pixels.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            var first: Int?, last: Int?
            let lower = max(0, Int((range.lowerBound * scale).rounded(.down)))
            let upper = min(pixels.pixelsWide - 1, Int((range.upperBound * scale).rounded(.up)))
            guard lower <= upper else { return nil }
            for x in lower...upper {
                for y in rows {
                    guard let c = pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let b = bg else { continue }
                    if abs(c.redComponent - b.redComponent) > 0.05 || abs(c.greenComponent - b.greenComponent) > 0.05
                        || abs(c.blueComponent - b.blueComponent) > 0.05 {
                        if first == nil { first = x }
                        last = x
                        break
                    }
                }
            }
            guard let first, let last else { return nil }
            return (CGFloat(first) / scale, CGFloat(last + 1) / scale)
        }
    }

    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

    /// Renders the Figma pair's second pane header, as the probe did: dark, 2x.
    func render(
        width: CGFloat, title: String = PairHeaderOverflowRenderTests.figmaTitle, designControls: Bool = true,
        hover: Bool, paired: Bool = true, captionOnly: Bool = false, extraTab: Bool = false, pinned: Bool = false, allowsClose: Bool = true, icon: String? = nil, loading: Bool = false,
        reduceMotion: Bool? = nil, settle: TimeInterval = 0.5,
        presentMenu: (@MainActor (PairHeaderOverflowMenu, NSView) -> Void)? = nil
    ) throws -> Shot {
        let controller = BonsplitController()
        controller.tabShortcutHintsEnabled = false
        var config = controller.configuration
        config.appearance.tabBarHeight = 28
        config.allowCloseTabs = allowsClose
        config.appearance.chromeColors.tabBarBackgroundHex = Self.headerColor
        controller.configuration = config
        let first = try #require(controller.focusedPaneId)
        let second = try #require(controller.splitPane(first, orientation: .horizontal, withTab: Bonsplit.Tab(
            title: title, icon: icon, iconImageData: icon == nil ? Self.mark : nil, isLoading: loading, isPinned: pinned)))
        if extraTab { _ = controller.createTab(title: "Second tab", inPane: second) }
        if paired {
            try #require(controller.setPairZoom(firstPane: first, secondPane: second, orientation: .horizontal))
            controller.pairShowsDesignControls = designControls
            controller.internalController.pairFigmaPage = .preview
        }
        let pane = try #require(controller.internalController.paneState(for: second))
        let h = config.appearance.tabBarHeight
        var reported: PairHeaderOverflow.CaptionMeasure?
        var tabBar = TabBarView(
            pane: pane, isFocused: true, showSplitButtons: false, presentation: paired || captionOnly ? .caption : .tabs
        )
        if let presentMenu { tabBar.presentOverflowMenu = presentMenu }
        tabBar.reduceMotionOverride = reduceMotion
        let root = tabBar
        .environment(controller).environment(controller.internalController).environment(\.colorScheme, .dark)
        .onPreferenceChange(SurfaceCaptionMeasureKey.self) { reported = $0 }
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: h), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: h)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        if hover {
            let background = try #require(descendants(host).compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }.first)
            let event = try #require(NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 1, trackingNumber: 0, userData: nil))
            background.mouseEntered(with: event)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            host.layoutSubtreeIfNeeded()
            if paired { try #require(controller.internalController.showsPairHeaderControls(on: second)) }
        } else {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        var controls: [String: CGRect] = [:]
        for view in descendants(host) {
            let id = view.accessibilityIdentifier()
            if id.hasPrefix("paneTabBarControl.") { controls[id] = view.convert(view.bounds, to: host) }
        }
        let pixels = try snap(host, pixels: Int(width * 2), height: h)
        return Shot(pixels: pixels, width: width, controls: controls, measure: reported, liveMeasure: { reported }, host: host, window: window,
                    controller: controller, paneId: second)
    }

    private func snap(_ host: NSView, pixels: Int, height h: CGFloat) throws -> NSBitmapImageRep {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: Int(h * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = host.bounds.size
        NSGraphicsContext.saveGraphicsState()
        let g = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = g
        host.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); host.bounds.fill() }
        NSGraphicsContext.restoreGraphicsState()
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    static func save(_ shot: Shot, as name: String) {
        guard let dir = ProcessInfo.processInfo.environment["BONSPLIT_RENDER_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? shot.pixels.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
    }

    // MARK: Scenario 430

    struct Case: CustomTestStringConvertible, Sendable {
        let width: CGFloat
        let agent: Bool
        var testDescription: String { "\(agent ? "Agent Pane" : "Figma") \(Int(width)) pt" }
    }

    static let cases: [Case] = [900, 560, 460, 380, 330, 250, 240, 100].map { Case(width: $0, agent: false) }
        + [225, 170].map { Case(width: $0, agent: true) }

    @Test("the header as drawn never covers the caption", arguments: PairHeaderOverflowRenderTests.cases)
    func theHeaderNeverCoversTheCaption(testCase: Case) throws {
        let log = LogCapture()
        DebugEventLog.setExternalSink { log.append($0) }
        defer { DebugEventLog.setExternalSink(nil) }

        let width = testCase.width
        let shot = try render(
            width: width, title: testCase.agent ? "Agent Pane" : Self.figmaTitle, designControls: !testCase.agent, hover: true
        )
        defer { shot.window.close() }
        Self.save(shot, as: "\(testCase.agent ? "agent" : "figma")-\(Int(width)).png")

        let measure = try #require(shot.measure, "the caption reported nothing")
        let pinned = testCase.agent ? PairHeaderOverflowTests.agentMeasure : PairHeaderOverflowTests.figmaMeasure
        #expect(abs(measure.frameWidth - pinned.frameWidth) < 0.01 && abs(measure.leadingOffset - pinned.leadingOffset) < 0.01
                && abs(measure.drawnWidth - pinned.drawnWidth) < 0.01,
                "the build reports \(measure), the pure table is pinned to \(pinned)")
        let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: width)
        let controls: [PairHeaderControl] = testCase.agent
            ? [.openInBrowser, .arrangement, .equalize, .exit]
            : PairHeaderControl.allCases
        let expected = PairHeaderOverflow.layout(
            headerWidth: width, captionMinX: extent.minX, captionMaxX: extent.maxX, controls: controls)

        // The row: its first hit area and its last pixel.
        let rowFrames = shot.controls.values
        let firstHit = try #require(rowFrames.map(\.minX).min(), "no control drawn")
        let lastHit = try #require(rowFrames.map(\.maxX).max())
        #expect(lastHit <= width + 0.001, "a control runs off the header's right edge")
        #expect(firstHit >= 0, "a control runs off the header's left edge")

        // `…` is drawn exactly where something is folded.
        #expect((shot.controls["paneTabBarControl.pairMore"] != nil) == expected.showsMore,
                "… drawn: \(shot.controls["paneTabBarControl.pairMore"] != nil), table folds \(expected.folded)")
        #expect(shot.controls["paneTabBarControl.pairExit"] != nil, "Exit is always on the bar")
        #expect((shot.controls["paneTabBarControl.pairOpenInBrowser"] != nil) == expected.visible.contains(.openInBrowser))
        // Equalize is a SwiftUI button with no view of its own: the row's width says whether it is there.
        let rowWidth = PairHeaderOverflow.span(of: expected.visible, showsMore: expected.showsMore)
        #expect(abs((width - firstHit) - rowWidth) < 0.5, "the row starts at \(firstHit), the layout's controls span \(rowWidth)")
        #expect((shot.controls["paneTabBarControl.figmaPage"] != nil) == expected.visible.contains(.figmaPage))
        #expect((shot.controls["paneTabBarControl.boardLayout"] != nil) == expected.visible.contains(.boards))

        // The caption: nothing within 8 pt left of the row's first hit area, nothing within 6.5 pt of the left edge.
        let caption = try #require(shot.inked(in: 0...max(0, firstHit - 0.5)), "no caption pixel found")
        #expect(caption.max <= firstHit - PairHeaderOverflow.captionClear + 0.5,
                "caption ends at \(caption.max), row starts at \(firstHit)")
        #expect(caption.min >= PairHeaderOverflow.captionLeadingLimit - 0.5, "caption starts at \(caption.min)")
        #expect(shot.inked(in: max(0, firstHit - 7.5)...max(firstHit, max(0, firstHit - 7.5))) == nil, "a caption pixel within 8 pt of the row")

        // The layout the view used is the table's.
        let drawn = log.lines.filter { $0.hasPrefix("pair.overflow ") }
        try #require(drawn.count >= 1, "no pair.overflow line")
        let line = try #require(drawn.last)
        let folded = expected.folded.map(String.init(describing:)).joined(separator: ",")
        #expect(line.contains("folded=\(folded) "), "\(line) vs folded=\(folded)")
        if let shift = expected.captionShift {
            #expect(line.contains("cut=none"))
            let logged = Double(line.components(separatedBy: "shift=")[1].components(separatedBy: " ")[0]) ?? -1
            #expect(abs(logged - Double(shift)) < 0.01, "\(line)")
        } else {
            #expect(line.contains("shift=none"))
        }
        // One hover, one line; a second layout pass writes none, so a cut caption doesn't feed back into its numbers.
        #expect(drawn.count == 1, "hover wrote \(drawn.count) lines: \(drawn)")
        shot.host.setNeedsDisplay(shot.host.bounds)
        shot.host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        #expect(log.lines.filter { $0.hasPrefix("pair.overflow ") }.count == 1, "a second layout pass wrote a line")
        #expect(shot.liveMeasure() == measure, "the second layout pass changed what the caption reports")
    }

    @Test(arguments: [false, true])
    func atRestTheReportedExtentIsTheDrawnPixelsToOnePoint(allowsClose: Bool) throws {
        let shot = try render(width: 900, hover: false, allowsClose: allowsClose)
        defer { shot.window.close() }
        let measure = try #require(shot.measure)
        let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: 900)
        let inked = try #require(shot.inked(in: 0...900))
        // A closable caption reserves the close button's slot, which draws nothing until the pointer is on the caption.
        let reserved: CGFloat = allowsClose ? 22 : 0
        #expect(abs(inked.min - extent.minX) <= 1, "reported minX \(extent.minX), drawn \(inked.min)")
        #expect(abs(inked.max - (extent.maxX - reserved)) <= 1, "reported maxX \(extent.maxX), drawn \(inked.max), reserved \(reserved)")
        #expect(measure.frameWidth == 220)
    }

    // MARK: Scenario 433

    /// SHA-256 of each render at `bc4e23dad80c`, before this slice, with the indicator rows blanked
    /// (see `accentNeutralHash`). They hold on this machine's rendering (macOS 27, dark, 2x); if the system's text or
    /// chrome drawing changes, re-render those three cases at that commit and update them.
    static let referenceHashes = [
        "outside": "1ccd5478488dbe0bef3e3ad11b34283c0727a20f9caba258d3de72d5fa33c332",
        "not hovered": "1ccd5478488dbe0bef3e3ad11b34283c0727a20f9caba258d3de72d5fa33c332",
        "two tabs": "e56492654165b36f65cec741b93f2201e1ec2c7ab669364dcb0b254445afc5eb"
    ]

    /// The selected tab's indicator is drawn in `controlAccentColor`, which follows the system setting, and the render draws
    /// it in a shade no API call resolves to from here. So the pixels are blanked by position: the indicator is the top three
    /// pixel rows (measured on the two-tab render at `bc4e23dad80c`, x 440-665).
    static let indicatorRows = 3

    static func accentNeutralHash(png: Data) -> String {
        guard let rep = NSBitmapImageRep(data: png), let data = rep.bitmapData else { return "undecodable" }
        var bytes = [UInt8](UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
        for i in 0..<(rep.bytesPerRow * min(Self.indicatorRows, rep.pixelsHigh)) { bytes[i] = 0 }
        return SHA256.hash(data: Data(bytes) + Data("\(rep.pixelsWide)x\(rep.pixelsHigh)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the indicator rows of `png` differ from `other`'s, so a test knows the blanked rows are where the accent is.
    static func indicatorRowsDiffer(_ png: Data, from other: Data) -> Bool {
        guard let a = NSBitmapImageRep(data: png), let b = NSBitmapImageRep(data: other),
              let da = a.bitmapData, let db = b.bitmapData, a.bytesPerRow == b.bytesPerRow else { return false }
        return memcmp(da, db, a.bytesPerRow * Self.indicatorRows) != 0
    }

    @Test func noOtherHeaderFoldsOrMoves() throws {
        // A caption pane outside Design Focus, a pair header the pointer isn't on, and a two-tab strip.
        let outside = try render(width: 380, hover: true, paired: false, captionOnly: true)
        defer { outside.window.close() }
        let notHovered = try render(width: 380, hover: false)
        defer { notHovered.window.close() }
        let tabs = try render(width: 380, hover: true, paired: false, extraTab: true)
        defer { tabs.window.close() }
        Self.save(outside, as: "outside-380.png")
        Self.save(notHovered, as: "pair-not-hovered-380.png")
        Self.save(tabs, as: "two-tabs-380.png")
        for (name, shot) in [("outside", outside), ("not hovered", notHovered), ("two tabs", tabs)] {
            #expect(shot.controls["paneTabBarControl.pairMore"] == nil, "\(name) shows …")
            #expect(shot.controls["paneTabBarControl.pairExit"] == nil, "\(name) shows the row")
            let png = try #require(shot.pixels.representation(using: .png, properties: [:]))
            let hash = Self.accentNeutralHash(png: png)
            #expect(hash == Self.referenceHashes[name], "\(name) no longer renders as it did at bc4e23dad80c: \(hash)")
        }
        let outsidePNG = try #require(outside.pixels.representation(using: .png, properties: [:]))
        let tabsPNG = try #require(tabs.pixels.representation(using: .png, properties: [:]))
        #expect(Self.indicatorRowsDiffer(tabsPNG, from: outsidePNG), "the rows the hash blanks hold no accent indicator")
        // The caption frames: centred at rest, where the row would otherwise have moved them.
        for (name, shot) in [("outside", outside), ("not hovered", notHovered)] {
            let frame = try #require(captionFrame(in: shot), "\(name) has no caption")
            #expect(frame.minX == CGFloat(80), "\(name) caption at \(frame.minX)")
            #expect(frame.width == 220, "\(name) caption is \(frame.width) wide")
        }
        // The pair header at rest keeps the caption where the row centres it.
        let measure = try #require(notHovered.measure)
        let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: 380)
        let inked = try #require(notHovered.inked(in: 0...380))
        #expect(abs(inked.min - extent.minX) <= 1, "at rest the caption sits at \(inked.min), expected \(extent.minX)")
    }

    /// The caption's frame in the header's coordinates.
    func captionFrame(in shot: Shot) -> CGRect? {
        allViewsIn(shot.host).first { String(describing: type(of: $0)).contains("MiddleClick") }
            .map { $0.convert($0.bounds, to: shot.host) }
    }

    func allViewsIn(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { allViewsIn($0) } }

    @Test(arguments: [200, 100] as [CGFloat])
    func belowTheCaptionsWidthItsFrameIsCentredAndOverflowsBothEdges(width: CGFloat) throws {
        let shot = try render(width: width, hover: false)
        defer { shot.window.close() }
        let frame = try #require(captionFrame(in: shot))
        #expect(frame.minX == (width - 220) / 2, "x = \(frame.minX)")
        let measure = try #require(shot.measure)
        let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: width)
        #expect(extent.minX == frame.minX + measure.leadingOffset)
    }

    /// The measuring copy draws a placeholder where the icon and the trailing slot go, whatever they would draw.
    @Test(arguments: [(nil, false), ("globe", false), ("terminal", false), (nil, true)] as [(String?, Bool)])
    func theMeasureDoesNotDependOnWhatTheIconDraws(icon: String?, loading: Bool) throws {
        let shot = try render(width: 900, hover: false, icon: icon, loading: loading)
        defer { shot.window.close() }
        let measure = try #require(shot.measure)
        let pinned = PairHeaderOverflowTests.figmaMeasure
        #expect(measure.frameWidth == pinned.frameWidth && measure.leadingOffset == pinned.leadingOffset
                && measure.drawnWidth == pinned.drawnWidth, "icon \(icon ?? "favicon") loading \(loading): \(measure)")
    }
}

// MARK: The menu's hover hold, and the motion

extension PairHeaderOverflowRenderTests {
    private func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { allViews($0) } }

    @MainActor
    final class MenuProbe {
        var titles: [String] = []
        var rowShownWhileOpen: Bool?
        var moreDrawnWhileOpen: Bool?
        var presentedBelow: NSView?
    }

    /// Hovers the header, presses `…` with a presenter that returns at once, and, while the menu would be open, lets
    /// the pointer leave the header.
    @Test func theRowWaitsForTheMenuAndLeavesOnceItIsClosed() throws {
        let log = LogCapture()
        DebugEventLog.setExternalSink { log.append($0) }
        defer { DebugEventLog.setExternalSink(nil) }
        let probe = MenuProbe()
        var shotRef: Shot?
        var backgroundRef: TabBarDragAndHoverView.TabBarBackgroundNSView?
        let shot = try render(width: 380, hover: true, presentMenu: { menu, button in
            probe.presentedBelow = button
            probe.titles = menu.makeMenu().items.map { $0.isSeparatorItem ? "-" : $0.title }
            guard let shot = shotRef, let background = backgroundRef,
                  let exit = NSEvent.enterExitEvent(
                    with: .mouseExited, location: NSPoint(x: -500, y: -500), modifierFlags: [], timestamp: 0,
                    windowNumber: shot.window.windowNumber, context: nil, eventNumber: 2, trackingNumber: 0, userData: nil)
            else { return }
            background.mouseExited(with: exit)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            shot.host.layoutSubtreeIfNeeded()
            probe.rowShownWhileOpen = shot.controller.internalController.showsPairHeaderControls(on: shot.paneId)
            probe.moreDrawnWhileOpen = self.allViews(shot.host).contains { $0.accessibilityIdentifier() == "paneTabBarControl.pairMore" }
        })
        defer { shot.window.close() }
        shotRef = shot
        backgroundRef = allViews(shot.host).compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }.first
        let more = try #require(allViews(shot.host).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "paneTabBarControl.pairMore" })
        more.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        #expect(probe.presentedBelow === more, "the menu is shown from the … button")
        #expect(probe.titles == [
            "Open in Default Browser", "-", "Side by Side", "Stacked", "-",
            "Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip"
        ], "\(probe.titles)")
        #expect(probe.rowShownWhileOpen == true, "the row went away while the menu was open")
        #expect(probe.moreDrawnWhileOpen == true, "… went away while the menu was open")
        #expect(!shot.controller.internalController.showsPairHeaderControls(on: shot.paneId),
                "the pointer is off the header: the row is gone once the menu closes")
        let menuLines = log.lines.filter { $0.hasPrefix("pair.overflow.menu") }
        #expect(menuLines == ["pair.overflow.menu open", "pair.overflow.menu close hover=0"], "\(menuLines)")
        #expect(log.lines.contains("pair.overflow.pointer hover=0 menuOpen=1"), "the pointer leaving while the menu was open is logged")
    }

    struct MotionSamples {
        var alphas: [CGFloat] = []
        var captionX: [CGFloat] = []
        /// Each sample's caption right edge, less the frame's trailing inset, and the row's left edge.
        var drawingEnds: [CGFloat] = []
        var rowStarts: [CGFloat] = []
    }

    func sampleMotion(
        width: CGFloat, duration: TimeInterval = 0.4, reduceMotion: Bool? = nil, interval: TimeInterval = 0.015
    ) throws -> MotionSamples {
        let controller = BonsplitController()
        controller.tabShortcutHintsEnabled = false
        var config = controller.configuration
        config.appearance.tabBarHeight = 28
        controller.configuration = config
        let first = try #require(controller.focusedPaneId)
        let second = try #require(controller.splitPane(first, orientation: .horizontal, withTab: Bonsplit.Tab(
            title: Self.figmaTitle, iconImageData: Self.mark)))
        try #require(controller.setPairZoom(firstPane: first, secondPane: second, orientation: .horizontal))
        controller.pairShowsDesignControls = true
        controller.internalController.pairFigmaPage = .preview
        let pane = try #require(controller.internalController.paneState(for: second))
        var tabBar = TabBarView(pane: pane, isFocused: true, showSplitButtons: false, presentation: .caption)
        tabBar.reduceMotionOverride = reduceMotion
        let host = NSHostingView(rootView: tabBar
            .environment(controller).environment(controller.internalController).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: 28), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        defer { window.close() }
        let background = try #require(allViews(host).compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }.first)
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 1, trackingNumber: 0, userData: nil))
        background.mouseEntered(with: event)
        var samples = MotionSamples()
        let end = Date().addingTimeInterval(duration)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(interval))
            let views = allViews(host)
            if let exit = views.first(where: { $0.accessibilityIdentifier() == "paneTabBarControl.pairExit" }) {
                var alpha: CGFloat = 1
                var view: NSView? = exit
                while let current = view { alpha *= current.alphaValue; view = current.superview }
                samples.alphas.append(alpha)
                let rowStart = views.filter { $0.accessibilityIdentifier().hasPrefix("paneTabBarControl.") }
                    .map { $0.convert($0.bounds, to: host).minX }.min() ?? width
                if let caption = views.first(where: { String(describing: type(of: $0)).contains("MiddleClick") }) {
                    let frame = caption.convert(caption.bounds, to: host)
                    samples.captionX.append(frame.minX)
                    // The frame ends 6 pt past the 205.5 pt drawing (slot included) and 8.5 pt before its edge.
                    samples.drawingEnds.append(frame.maxX - 8.5)
                    samples.rowStarts.append(rowStart)
                }
            }
        }
        return samples
    }

    @Test func theRowFadesInAndTheCaptionSlidesOverTheirOwnTime() throws {
        let samples = try sampleMotion(width: 560)
        let alphas = samples.alphas, captionX = samples.captionX
        #expect(alphas.contains { $0 > 0.1 && $0 < 0.9 }, "the row jumped in: \(alphas)")
        #expect(alphas.last == 1)
        let start = try #require(captionX.first), end = try #require(captionX.last)
        #expect(end < start - 5, "the caption did not move: \(captionX)")
        let midway = captionX.filter { $0 > end + 2 && $0 < (captionX.max() ?? 0) - 2 }
        #expect(!midway.isEmpty, "the caption jumped: \(captionX)")
    }

    /// Reduce Motion reaches the views: the row is whole and the caption already at its place on the first frame.
    @Test func withReduceMotionTheRowAndTheCaptionDoNotAnimate() throws {
        let samples = try sampleMotion(width: 560, duration: 0.3, reduceMotion: true, interval: 0.01)
        let first = try #require(samples.alphas.first)
        #expect(samples.alphas.allSatisfy { $0 == 1 }, "the row faded: \(samples.alphas)")
        #expect(first == 1)
        let place = try #require(samples.captionX.last)
        #expect(samples.captionX.allSatisfy { abs($0 - place) < 0.01 }, "the caption slid: \(samples.captionX)")
    }

    /// At 240 pt the caption is cut: its width limit lands at once and only the position slides, so no sample ever has the
    /// drawing past the 8 pt it leaves the row, however far the fade and the slide have got.
    @Test func theDrawingNeverPassesTheRowWhileTheCutCaptionSlidesIn() throws {
        let samples = try sampleMotion(width: 240, duration: 0.3, interval: 0.005)
        try #require(!samples.drawingEnds.isEmpty)
        for (end, rowStart) in zip(samples.drawingEnds, samples.rowStarts) {
            #expect(end <= rowStart - PairHeaderOverflow.captionClear + 0.5, "the drawing ends at \(end), the row starts at \(rowStart)")
        }
    }

    /// The caption's registered hit region and what the header hits are where the caption is drawn, not where it would rest.
    @Test(arguments: [607, 240] as [CGFloat])
    func theHitRegionFollowsTheSlideAndTheCut(width: CGFloat) throws {
        let shot = try render(width: width, hover: true)
        defer { shot.window.close() }
        let measure = try #require(shot.measure)
        let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: width)
        let layout = PairHeaderOverflow.layout(
            headerWidth: width, captionMinX: extent.minX, captionMaxX: extent.maxX, controls: PairHeaderControl.allCases)
        let rowStart = try #require(shot.controls.values.map(\.minX).min())
        let ink = try #require(shot.inked(in: 0...max(0, rowStart - 0.5)))
        let frameWidth = layout.captionWidthLimit.map { PairHeaderOverflow.narrowedFrameWidth(limit: $0, measure: measure) }
            ?? measure.frameWidth
        let frameMaxX = ink.min - measure.leadingOffset + frameWidth
        let y: CGFloat = 14
        func registered(_ x: CGFloat) -> Bool {
            BonsplitTabItemHitRegionRegistry.containsWindowPoint(CGPoint(x: x, y: y), in: shot.window)
        }
        // The drag zone only captures a mouse down, so say this is one.
        let dragZones = allViewsIn(shot.host).compactMap { $0 as? TabBarDragZoneView.DragNSView }
        try #require(!dragZones.isEmpty, "no drag zone under the header")
        dragZones.forEach { $0.hitTestEventTypeOverride = .leftMouseDown }
        func hit(_ x: CGFloat) -> String {
            shot.host.hitTest(NSPoint(x: x, y: y)).map { String(describing: type(of: $0)) } ?? "nil"
        }
        for x in [ink.min + 4, min(ink.max, frameMaxX) - 4] {
            #expect(registered(x), "x = \(x) is 4 pt inside the drawn caption (ink \(ink)) and not in its hit region")
            #expect(!hit(x).contains("DragNSView"), "x = \(x) hits the window drag zone: \(hit(x))")
        }
        if width == 607 { // left of the slid caption, nothing is registered: the drag zone answers, so the override is live
            #expect(hit(60).contains("DragNSView"), "x = 60 hits \(hit(60)), not the drag zone")
        }
        // Past the slid caption, inside where it would have rested. The row sits right against it, so only the registry
        // can be asked there.
        let vacated = frameMaxX + 20 // the region reaches a few points past the caption's frame
        #expect(!registered(vacated), "x = \(vacated) is past the slid caption and still in its hit region")
    }

    /// Hovering and leaving a header whose caption is wider than it leaves the caption's scroll view and frame exactly where
    /// they were: the click area follows the slide, but scrolling to reveal the selected tab never reads it.
    @Test(arguments: [200, 100] as [CGFloat])
    func hoverAndLeaveThriceReturnsTheScrollAndTheCaptionToRest(width: CGFloat) throws {
        let rig = try Rig(width: width)
        defer { rig.window.close() }
        let host = rig.host, background = rig.background
        let restScroll = rig.restScroll, restCaption = rig.restCaption
        func pump(_ seconds: TimeInterval) { rig.pump(seconds) }
        func scrollX() -> CGFloat? { rig.scrollX() }
        func captionMinX() -> CGFloat? { rig.captionMinX() }
        func event(_ type: NSEvent.EventType) throws -> NSEvent { try rig.event(type) }
        _ = host
        for cycle in 1...3 {
            background.mouseEntered(with: try event(.mouseEntered))
            pump(0.6)
            let hovered = try #require(captionMinX())
            #expect(hovered + 6 >= PairHeaderOverflow.captionLeadingLimit - 0.01,
                    "cycle \(cycle) hovered: the cut caption draws from \(hovered + 6)")
            background.mouseExited(with: try event(.mouseExited))
            pump(1.0)
            #expect(scrollX() == restScroll, "cycle \(cycle): scroll x \(String(describing: scrollX())), at rest it was \(restScroll)")
            #expect(captionMinX() == restCaption, "cycle \(cycle): caption at \(String(describing: captionMinX())), at rest \(restCaption)")
        }
    }

    /// Leaving a cut caption lands it at rest at once: the cut and the rest offsets are measured against different frame
    /// widths, so easing between them would draw past the edge, and the re-reveal after the slide must not move it again.
    @Test(arguments: [CGFloat(240), 200, 100])
    func leavingACutCaptionLandsAtRestWithoutMovingAgain(width: CGFloat) throws {
        let rig = try Rig(width: width)
        defer { rig.window.close() }
        rig.background.mouseEntered(with: try rig.event(.mouseEntered))
        rig.pump(0.6)
        let cut = try #require(rig.captionMinX())
        rig.background.mouseExited(with: try rig.event(.mouseExited))
        var samples: [CGFloat] = []
        for _ in 0..<240 {
            rig.pump(0.005)
            if let x = rig.captionMinX() { samples.append(x) }
        }
        let rest = rig.restCaption
        let lo = min(cut, rest) - 0.01, hi = max(cut, rest) + 0.01
        print("leave \(width): cut \(cut), rest \(rest), first \(samples.prefix(6)), last \(samples.last ?? .nan)")
        #expect(samples.allSatisfy { $0 >= lo && $0 <= hi }, "the frame leaves \(lo)...\(hi): \(samples.min() ?? .nan)...\(samples.max() ?? .nan)")
        let jumps = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        #expect((jumps.max() ?? 0) <= 1, "a frame-to-frame jump of \(jumps.max() ?? 0) after the first sample")
        #expect(samples.last == rest, "ends at \(String(describing: samples.last)), rest is \(rest)")
    }

    /// A caption remounted while it is cut (`.id(tab.id)`, a tab change under the pointer) is cut on its first render, and
    /// leaving it still lands at rest at once: the flag follows the caption on screen, not an old caption's teardown.
    @Test func leavingACaptionThatWasRemountedWhileCutStillLandsAtRest() throws {
        let rig = try Rig(width: 240)
        defer { rig.window.close() }
        rig.background.mouseEntered(with: try rig.event(.mouseEntered))
        rig.pump(0.6)
        let cut = try #require(rig.captionMinX())
        // A second tab with the same title, selected while the pointer is on the header.
        let other = try #require(rig.controller.createTab(
            title: Self.figmaTitle, iconImageData: Self.mark, inPane: rig.secondPane))
        rig.controller.selectTab(other)
        rig.pump(0.6)
        let hovered = try #require(rig.captionMinX())
        #expect(hovered == cut, "the remounted caption is cut as before: \(cut) then \(hovered)")
        rig.background.mouseExited(with: try rig.event(.mouseExited))
        var samples: [CGFloat] = []
        for _ in 0..<240 {
            rig.pump(0.005)
            if let x = rig.captionMinX() { samples.append(x) }
        }
        let rest = rig.restCaption
        let lo = min(cut, rest) - 0.01, hi = max(cut, rest) + 0.01
        #expect(samples.allSatisfy { $0 >= lo && $0 <= hi }, "the frame leaves \(lo)...\(hi): \(samples.min() ?? .nan)...\(samples.max() ?? .nan)")
        #expect((samples.min() ?? 0) + 6 >= PairHeaderOverflow.captionLeadingLimit - 0.01,
                "a frame draws from \((samples.min() ?? .nan) + 6), left of \(PairHeaderOverflow.captionLeadingLimit)")
        let jumps = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        #expect((jumps.max() ?? 0) <= 1, "a frame-to-frame jump of \(jumps.max() ?? 0)")
    }

    /// The re-reveal at rest corrects a scroll that is off by half a point, which the 0.5 dead band would leave.
    @Test func theSettleRevealCorrectsAHalfPointDriftThatANormalRevealLeaves() throws {
        let rig = try Rig(width: 200)
        defer { rig.window.close() }
        let region = try #require(allViews(rig.host).compactMap { $0 as? TabItemHitRegionView.RegionNSView }.first)
        let registry = try #require(region.geometryRegistry)
        let tabId = try #require(region.tabId)
        let scroll = try #require(allViews(rig.host).compactMap { $0 as? NSScrollView }.first)
        func scrollTo(_ x: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        scrollTo(rig.restScroll - 0.5)
        registry.revealSelection(tabId)
        #expect(rig.scrollX() == rig.restScroll - 0.5, "a normal reveal keeps its dead band, scroll \(String(describing: rig.scrollX()))")
        registry.revealSelection(tabId, exact: true)
        #expect(rig.scrollX() == rig.restScroll, "the settle reveal lands on rest, scroll \(String(describing: rig.scrollX()))")
        // The region view's own settle, the call the slide's end makes, is the exact one.
        scrollTo(rig.restScroll - 0.5)
        region.settleIfBackAtRest(wasSlid: true)
        #expect(rig.scrollX() == rig.restScroll, "the slide's settle lands on rest, scroll \(String(describing: rig.scrollX()))")
        scrollTo(rig.restScroll - 0.5)
        region.settleIfBackAtRest(wasSlid: false)
        #expect(rig.scrollX() == rig.restScroll - 0.5, "no settle without a slide, scroll \(String(describing: rig.scrollX()))")
    }

    /// `pairCaptionWasCut` must not outlive the caption: exiting Design Focus while the caption is cut, then coming back at an
    /// uncut width, still eases the hover slide. Run in a real two-pane `BonsplitView`, where the pane host survives the exit.
    @Test func hoverSlideStillEasesAfterExitingDesignFocusWhileCut() throws {
        let controller = BonsplitController()
        controller.tabShortcutHintsEnabled = false
        var config = controller.configuration
        config.appearance.tabBarHeight = 28
        controller.configuration = config
        let first = try #require(controller.focusedPaneId)
        let second = try #require(controller.splitPane(first, orientation: .horizontal, withTab: Bonsplit.Tab(
            title: Self.figmaTitle, iconImageData: Self.mark)))
        func enterDesignFocus() throws {
            try #require(controller.setPairZoom(firstPane: first, secondPane: second, orientation: .horizontal))
            controller.pairShowsDesignControls = true
            controller.internalController.pairFigmaPage = .preview
        }
        try enterDesignFocus()
        let host = NSHostingView(rootView: BonsplitView(controller: controller) { _, _ in Color.clear } emptyPane: { _ in Color.clear })
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 480, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
        defer { window.close() }
        func pump(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            host.layoutSubtreeIfNeeded()
        }
        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 300))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 300)
            pump(0.5)
        }
        func captions() -> [NSView] { Rig.all(host).filter { String(describing: type(of: $0)).contains("MiddleClick") } }
        func backgrounds() -> [TabBarDragAndHoverView.TabBarBackgroundNSView] {
            Rig.all(host).compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.enterExitEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 1, trackingNumber: 0, userData: nil))
        }
        func carrierCaptionMinX() -> CGFloat? {
            // The Figma pane is the second one, so its caption is the last.
            guard let c = captions().last else { return nil }
            return c.convert(c.bounds, to: host).minX
        }
        pump(0.5)
        // Whether a stale flag shows depends on update timing, so the round runs three times: a flag left stale by one
        // round's exit is read by the next.
        for round in 1...3 {
            // Hover while the caption is cut, then exit Design Focus under the pointer.
            for b in backgrounds() { b.mouseEntered(with: try event(.mouseEntered)) }
            pump(0.6)
            #expect(controller.clearPairZoom())
            pump(0.5)
            for b in backgrounds() { b.mouseExited(with: try event(.mouseExited)) }
            pump(0.5)
            resize(1100)
            try enterDesignFocus()
            pump(0.6)
            let rest = carrierCaptionMinX()
            for b in backgrounds() { b.mouseEntered(with: try event(.mouseEntered)) }
            var samples: [CGFloat] = []
            for _ in 0..<120 {
                pump(0.005)
                if let x = carrierCaptionMinX() { samples.append(x) }
            }
            let start = rest ?? samples.first ?? 0, end = samples.last ?? 0
            let lo = min(start, end), hi = max(start, end)
            #expect(hi - lo > 1, "round \(round): the hover moved nothing: \(start) -> \(end)")
            #expect(samples.contains { $0 > lo + 1 && $0 < hi - 1 },
                    "round \(round): the hover slide jumped, with no frame between \(start) and \(end)")
            for b in backgrounds() { b.mouseExited(with: try event(.mouseExited)) }
            pump(0.8)
            resize(480)
        }
    }

    /// One pair header at `width`, at rest, with the hover row's enter and exit callable.
    @MainActor
    private struct Rig {
        let controller: BonsplitController
        let secondPane: PaneID
        let host: NSHostingView<AnyView>
        let window: NSWindow
        let background: TabBarDragAndHoverView.TabBarBackgroundNSView
        let restScroll: CGFloat
        let restCaption: CGFloat

        init(width: CGFloat) throws {
            let controller = BonsplitController()
            controller.tabShortcutHintsEnabled = false
            var config = controller.configuration
            config.appearance.tabBarHeight = 28
            controller.configuration = config
            let first = try #require(controller.focusedPaneId)
            let second = try #require(controller.splitPane(first, orientation: .horizontal, withTab: Bonsplit.Tab(
                title: PairHeaderOverflowRenderTests.figmaTitle, iconImageData: PairHeaderOverflowRenderTests.mark)))
            try #require(controller.setPairZoom(firstPane: first, secondPane: second, orientation: .horizontal))
            controller.pairShowsDesignControls = true
            controller.internalController.pairFigmaPage = .preview
            let pane = try #require(controller.internalController.paneState(for: second))
            let host = NSHostingView(rootView: AnyView(TabBarView(
                pane: pane, isFocused: true, showSplitButtons: false, presentation: .caption
            ).environment(controller).environment(controller.internalController).environment(\.colorScheme, .dark)))
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: width, height: 28), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: width, height: 28)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            host.layoutSubtreeIfNeeded()
            let views = Rig.all(host)
            self.controller = controller
            self.secondPane = second
            self.host = host
            self.window = window
            self.background = try #require(views.compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }.first)
            self.restScroll = try #require(views.compactMap { $0 as? NSScrollView }.first?.contentView.bounds.origin.x)
            let caption = try #require(views.first { String(describing: type(of: $0)).contains("MiddleClick") })
            self.restCaption = caption.convert(caption.bounds, to: host).minX
        }

        static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { all($0) } }

        func pump(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            host.layoutSubtreeIfNeeded()
        }
        func scrollX() -> CGFloat? {
            Rig.all(host).compactMap { $0 as? NSScrollView }.first?.contentView.bounds.origin.x
        }
        func captionMinX() -> CGFloat? {
            Rig.all(host).first { String(describing: type(of: $0)).contains("MiddleClick") }
                .map { $0.convert($0.bounds, to: host).minX }
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.enterExitEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 1, trackingNumber: 0, userData: nil))
        }
    }

    @Test func theMoreButtonIsLabelledMoreControlsAndIsTheRowsFirstButton() throws {
        let shot = try render(width: 380, hover: true)
        defer { shot.window.close() }
        let buttons = allViews(shot.host).compactMap { $0 as? NSButton }
        let more = try #require(buttons.first { $0.accessibilityIdentifier() == "paneTabBarControl.pairMore" })
        #expect(more.accessibilityLabel() == "More Controls")
        #expect(more.toolTip == "More Controls")
        #expect(more.image != nil)
        let frame = more.convert(more.bounds, to: shot.host)
        #expect(frame.width == 22, "as wide as Exit")
        let others = shot.controls.filter { $0.key != "paneTabBarControl.pairMore" }.values
        #expect(others.allSatisfy { $0.minX > frame.maxX }, "… is first in the row")
    }

    /// The caption's trailing slot is always laid out, 6 pt of spacing then 16 pt. The extent counts it when a pin, badge or
    /// edit dot draws there at rest, and when the close button can draw there on hover. Hovering the caption can't be driven
    /// headless (enter and move events sent to the hosting view and its window change no pixel), so this pins what the extent
    /// counts and leaves the hovered close button to the app.
    @Test func theExtentCountsTheTrailingSlotWhenSomethingCanDrawInIt() throws {
        func measure(pinned: Bool, allowsClose: Bool) throws -> PairHeaderOverflow.CaptionMeasure {
            let shot = try render(width: 900, title: "Agent Pane", designControls: false, hover: false,
                                  pinned: pinned, allowsClose: allowsClose)
            defer { shot.window.close() }
            return try #require(shot.measure)
        }
        let closable = try measure(pinned: false, allowsClose: true)
        let notClosable = try measure(pinned: false, allowsClose: false)
        #expect(closable.drawnWidth - notClosable.drawnWidth == 22, "spacing 6 + slot 16 for the close button")
        #expect(try measure(pinned: true, allowsClose: false).drawnWidth == closable.drawnWidth, "a pin draws in the same slot")
        #expect(try measure(pinned: true, allowsClose: true).drawnWidth == closable.drawnWidth, "never counted twice")
    }
}
