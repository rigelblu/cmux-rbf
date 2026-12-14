// cmux-rbf #cm-152
import AppKit
import SwiftUI
import Testing
@testable import Bonsplit

@Suite(.serialized) @MainActor
struct PairOpenInBrowserTests {
    private static let openID = "paneTabBarControl.pairOpenInBrowser"
    private static let exitID = "paneTabBarControl.pairExit"

    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

    /// The row pinned to the right end of a fixed-width host, as the header pins it, so a distance from the right edge is exact.
    private func row(designControls: Bool, onOpen: (() -> Void)?, onExit: @escaping () -> Void = {}) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(PairHeaderControlsView(
            orientation: .horizontal, appearance: .init(), tooltips: .init(),
            barHeight: 28, iconScale: 1, liveOrientation: { .horizontal },
            onChoose: { _ in }, onEqualize: {}, onExit: onExit, figmaPage: .preview,
            showsDesignControls: designControls, onOpenInBrowser: onOpen
        ).frame(width: 400, height: 28, alignment: .trailing)))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 28)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func button(_ id: String, in host: NSView) -> NSButton? {
        descendants(host).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == id }
    }

    private func pair(_ controller: BonsplitController) throws -> (PaneID, PaneID) {
        let first = try #require(controller.focusedPaneId)
        let second = try #require(controller.splitPane(first, orientation: .horizontal, withTab: Bonsplit.Tab(title: "Page")))
        try #require(controller.setPairZoom(firstPane: first, secondPane: second, orientation: .horizontal))
        return (first, second)
    }

    // Scenario 1: first in both rows, one press, one call.
    @Test(arguments: [true, false]) func buttonIsFirstInTheRowAndAsksOnce(designControls: Bool) throws {
        var presses = 0
        let host = row(designControls: designControls, onOpen: { presses += 1 })
        let open = try #require(button(Self.openID, in: host), "no open-in-browser button")
        #expect(open.toolTip == "Open in Default Browser")
        #expect(open.accessibilityLabel() == "Open in Default Browser")
        #expect(open.image != nil)
        let openMaxX = open.convert(open.bounds, to: host).maxX
        let segments = descendants(host).compactMap { $0 as? NSSegmentedControl }
        #expect(segments.count == (designControls ? 3 : 1))
        for segment in segments {
            #expect(openMaxX <= segment.convert(segment.bounds, to: host).minX, "a segmented control sits left of the button")
        }
        let exit = try #require(button(Self.exitID, in: host))
        #expect(openMaxX <= exit.convert(exit.bounds, to: host).minX)
        open.performClick(nil)
        #expect(presses == 1)
    }

    @Test func nilClosureDrawsNoButton() {
        #expect(button(Self.openID, in: row(designControls: true, onOpen: nil)) == nil)
    }

    @Test func requestReachesTheHostOnlyWhileAPairShows() throws {
        let controller = BonsplitController()
        let spy = Spy()
        controller.delegate = spy
        controller.requestPairOpenInBrowser()
        #expect(spy.openCount == 0)
        _ = try pair(controller)
        controller.requestPairOpenInBrowser()
        #expect(spy.openCount == 1)
    }

    // Scenario 2: the old controls keep their distance from the row's right edge, in both pairs.
    @Test(arguments: [true, false]) func nothingElseInTheRowMoves(designControls: Bool) throws {
        let without = row(designControls: designControls, onOpen: nil)
        let with = row(designControls: designControls, onOpen: {})
        let added = PairHeaderControls.glyphButtonWidth + PairHeaderControls.segmentedSpacing
        #expect(added == 24.5)
        func rowWidth(_ designControls: Bool, _ open: (() -> Void)?) -> CGFloat {
            NSHostingView(rootView: PairHeaderControlsView(
                orientation: .horizontal, appearance: .init(), tooltips: .init(), barHeight: 28, iconScale: 1,
                liveOrientation: { .horizontal }, onChoose: { _ in }, onEqualize: {}, onExit: {}, figmaPage: .preview,
                showsDesignControls: designControls, onOpenInBrowser: open
            )).fittingSize.width
        }
        let grew = rowWidth(designControls, {}) - rowWidth(designControls, nil)
        #expect(abs(grew - added) <= 1, "row grew by \(grew), expected \(added)")
        func gaps(_ host: NSView) -> [CGFloat] {
            let all = descendants(host)
            let exit = all.compactMap { $0 as? NSButton }.filter { $0.identifier?.rawValue == Self.exitID }
            let segments = all.compactMap { $0 as? NSSegmentedControl }.sorted { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }
            return (exit + segments).map { host.bounds.maxX - $0.convert($0.bounds, to: host).maxX }
        }
        let before = gaps(without)
        let after = gaps(with)
        // Measured in this host with no button (the row as it was): exit, then the Figma switch, the arrangement switch and the board control.
        let measured: [CGFloat] = designControls ? [5.5, 195, 139, 55] : [5.5, 55]
        for (m, a) in zip(measured, after) { #expect(abs(m - a) < 0.5, "a control sits \(a) from the right edge; the row without the button has it at \(m)") }
        #expect(before.count == (designControls ? 4 : 2))
        #expect(before.count == after.count)
        for (b, a) in zip(before, after) { #expect(abs(b - a) < 0.5, "a control moved: \(before) -> \(after)") }
    }

    // The press through the real header: TabBarView's closure, the controller, the delegate.
    @Test func realHeaderDrawsTheButtonAndAPressReachesTheHost() throws {
        let controller = BonsplitController()
        controller.tabShortcutHintsEnabled = false
        let spy = Spy()
        controller.delegate = spy
        let (_, second) = try pair(controller)
        let pane = try #require(controller.internalController.paneState(for: second))
        let host = NSHostingView(rootView: TabBarView(
            pane: pane, isFocused: false, showSplitButtons: false, presentation: .caption
        ).environment(controller).environment(controller.internalController))
        host.frame = NSRect(x: 0, y: 0, width: 635, height: 28)
        host.layoutSubtreeIfNeeded()
        let background = try #require(descendants(host).compactMap { $0 as? TabBarDragAndHoverView.TabBarBackgroundNSView }.first)
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil
        ))
        background.mouseEntered(with: event)
        host.layoutSubtreeIfNeeded()
        try #require(controller.internalController.showsPairHeaderControls(on: second), "the row did not show")
        let open = try #require(button(Self.openID, in: host), "the real header draws no open-in-browser button")
        open.performClick(nil)
        #expect(spy.openCount == 1)
        controller.isInteractive = false
        open.performClick(nil)
        #expect(spy.openCount == 1, "a press while the host is not interactive reached it")
        background.mouseExited(with: event)
    }

    @MainActor private final class Spy: BonsplitDelegate {
        var openCount = 0
        func splitTabBarDidRequestOpenPairPageInBrowser(_ controller: BonsplitController) { openCount += 1 }
    }
}
