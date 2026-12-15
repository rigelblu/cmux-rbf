// cmux-rbf #cm-73.2a
import AppKit
import SwiftUI

/// cmux-rbf #cm-73.16: arrangement, equalize and exit controls on the hovered pair header.
enum PairHeaderControls {
    /// cmux-rbf #cm-73.16: the last glyph's center sits this far from the pane's right edge.
    static let glyphCenterFromTrailing: CGFloat = 17.5
    /// The segmented control's right edge sits this far left of the 50/50 glyph's center.
    static let segmentedTrailingGapFromGlyphCenter: CGFloat = 13.5
    /// The width of the 50/50 button's hit area (the same as a header glyph button's reserved width).
    static let glyphButtonWidth: CGFloat = TabBarStyling.splitActionButtonReservedWidth
    /// The AppKit small segmented control, two segments: 54 x 20 pt in Light.
    static let segmentedSize = CGSize(width: 54, height: 20)

    /// cmux-rbf #cm-73.16: space between the pane's right edge and the last button's hit area, centering it on
    /// `glyphCenterFromTrailing`.
    static var buttonTrailingPadding: CGFloat {
        glyphCenterFromTrailing - glyphButtonWidth / 2
    }

    /// Space between the segmented control and the 50/50 button's hit area.
    static var segmentedSpacing: CGFloat {
        segmentedTrailingGapFromGlyphCenter - glyphButtonWidth / 2
    }

    /// The header that carries the controls: the pair header the pointer is over, or `nil` when it is over neither.
    static func carrierPane(hovered: PaneID?, first: PaneID, second: PaneID) -> PaneID? { // cmux-rbf #cm-73.2a
        guard let hovered, hovered == first || hovered == second else { return nil }
        return hovered
    }

    /// The 50/50 glyph: side by side uses `distribute.vertical.center`, stacked uses `distribute.horizontal.center`.
    /// This is the reverse of the symbols' names, which is how Tom reads them.
    static func equalizeSymbolName(for orientation: SplitOrientation) -> String {
        switch orientation {
        case .horizontal:
            return "distribute.vertical.center" // cmux-rbf #cm-73.2a
        case .vertical:
            return "distribute.horizontal.center" // cmux-rbf #cm-73.2a
        }
    }

    static func segmentIndex(for orientation: SplitOrientation) -> Int {
        switch orientation {
        case .horizontal:
            return 0
        case .vertical:
            return 1
        }
    }

    static func orientation(forSegment index: Int) -> SplitOrientation {
        index == 0 ? .horizontal : .vertical
    }

    // cmux-rbf (#cm-73.37): motion controls live on the preview canvas.

    /// cmux-rbf #cm-73.30: the board control's three 27 pt segments.
    static let boardControlWidth: CGFloat = 81
}

/// cmux-rbf #cm-73.30: a control in the hover row, in row order.
enum PairHeaderControl: CaseIterable, Hashable {
    case openInBrowser
    case figmaPage
    case arrangement
    case boards
    case equalize
    case exit

    var width: CGFloat {
        switch self {
        case .openInBrowser, .equalize, .exit: return PairHeaderControls.glyphButtonWidth
        case .figmaPage, .arrangement: return PairHeaderControls.segmentedSize.width
        case .boards: return PairHeaderControls.boardControlWidth
        }
    }
}

/// cmux-rbf #cm-73.30: which controls of the hover row fit beside the caption, and how far the caption moves for them.
enum PairHeaderOverflow {
    /// First to fold first. `.exit` is absent, so it never folds.
    static let foldOrder: [PairHeaderControl] = [.boards, .openInBrowser, .arrangement, .figmaPage, .equalize]
    /// The `…` button is as wide as Exit.
    static let moreWidth: CGFloat = PairHeaderControls.glyphButtonWidth
    /// Space between the row's first hit area and the caption's last drawn pixel.
    static let captionClear: CGFloat = 8
    /// The furthest left the caption's drawing may go.
    static let captionLeadingLimit: CGFloat = 6.5
    /// The most the caption slides to make room (Tom).
    static let maxCaptionShift: CGFloat = 80

    struct Layout: Equatable {
        /// On the bar after `…`, in row order.
        var visible: [PairHeaderControl]
        /// Behind `…`, in row order.
        var folded: [PairHeaderControl]
        /// How far the caption slides left; `nil` when it is cut short instead.
        var captionShift: CGFloat?
        /// The limit on the caption's drawn width; `nil` unless it is cut short.
        var captionWidthLimit: CGFloat?
        /// Where the cut caption's drawing starts; `nil` unless it is cut short.
        var captionLeadingEdge: CGFloat?

        var showsMore: Bool { !folded.isEmpty }
    }

    /// What `SurfaceCaptionView` reports about itself, unchanged by the slide and the limit.
    struct CaptionMeasure: Equatable {
        /// Its frame's width after the tab width range's clamp.
        var frameWidth: CGFloat
        /// Where its drawing starts inside that frame.
        var leadingOffset: CGFloat
        /// From its mark's first pixel to its title's last, or to its trailing slot's end when something draws there.
        var drawnWidth: CGFloat
    }

    static func span(of visible: [PairHeaderControl], showsMore: Bool) -> CGFloat {
        let widths = visible.map(\.width) + (showsMore ? [moreWidth] : [])
        return widths.reduce(0, +)
            + PairHeaderControls.segmentedSpacing * CGFloat(max(0, widths.count - 1))
            + PairHeaderControls.buttonTrailingPadding
    }

    /// Every x is in the tab strip's viewport. Each call starts from every present control, so the folded set only
    /// grows as the header narrows and a control never goes in and out of `…`.
    static func layout(
        headerWidth: CGFloat, captionMinX: CGFloat, captionMaxX: CGFloat, controls: [PairHeaderControl]
    ) -> Layout {
        let present = PairHeaderControl.allCases.filter { controls.contains($0) }
        let maxShift = min(maxCaptionShift, max(0, captionMinX - captionLeadingLimit))
        func room(_ shift: CGFloat) -> CGFloat { headerWidth - (captionMaxX - shift) - captionClear }

        var visible = present
        var folded: [PairHeaderControl] = []
        for control in foldOrder where visible.contains(control) {
            if span(of: visible, showsMore: !folded.isEmpty) <= room(maxShift) { break }
            folded.append(control)
            visible.removeAll { $0 == control }
        }
        let foldedInRowOrder = present.filter { folded.contains($0) }
        let span = span(of: visible, showsMore: !foldedInRowOrder.isEmpty)
        if span > room(maxShift) {
            return Layout(
                visible: visible, folded: foldedInRowOrder, captionShift: nil,
                captionWidthLimit: max(0, headerWidth - span - captionClear - captionLeadingLimit),
                captionLeadingEdge: captionLeadingLimit
            )
        }
        return Layout(
            visible: visible, folded: foldedInRowOrder,
            captionShift: min(maxShift, max(0, span - room(0))),
            captionWidthLimit: nil, captionLeadingEdge: nil
        )
    }

    /// Where the caption row puts a frame of this width: centred, past both edges when it is wider than the header.
    static func restFrameMinX(frameWidth: CGFloat, containerWidth: CGFloat) -> CGFloat {
        (containerWidth - frameWidth) / 2
    }

    /// The caption's drawn extent at rest, from the numbers it reports.
    static func captionExtent(measure: CaptionMeasure, containerWidth: CGFloat) -> (minX: CGFloat, maxX: CGFloat) {
        let minX = restFrameMinX(frameWidth: measure.frameWidth, containerWidth: containerWidth) + measure.leadingOffset
        return (minX, minX + measure.drawnWidth)
    }

    /// The width its frame takes when its drawing is limited to `limit`.
    static func narrowedFrameWidth(limit: CGFloat, measure: CaptionMeasure) -> CGFloat {
        limit + (measure.frameWidth - measure.drawnWidth)
    }

    /// The caption's `.offset` for this layout: the slide, or, while it is cut, whatever puts its drawing at the
    /// leading limit given where the row would centre the narrowed frame.
    static func captionOffset(layout: Layout, measure: CaptionMeasure, containerWidth: CGFloat) -> CGFloat {
        if let shift = layout.captionShift { return -shift }
        guard let edge = layout.captionLeadingEdge, let limit = layout.captionWidthLimit else { return 0 }
        let frame = narrowedFrameWidth(limit: limit, measure: measure)
        return edge - (restFrameMinX(frameWidth: frame, containerWidth: containerWidth) + measure.leadingOffset)
    }

    /// The motion the caption's slide and the row's fade take, from Reduce Motion.
    struct Motion: Equatable {
        var captionSlide: Double?
        var rowFade: Double?
    }

    static func motion(reduceMotion: Bool) -> Motion {
        reduceMotion ? Motion(captionSlide: nil, rowFade: nil) : Motion(captionSlide: captionSlideDuration, rowFade: rowFadeDuration)
    }

    static let captionSlideDuration: Double = 0.14
    static let rowFadeDuration: Double = 0.12
}

/// cmux-rbf #cm-73.16: arrangement, 50/50 and exit (and #cm-152's open in browser), drawn at the right of the hovered header.
struct PairHeaderControlsView: View {
    let orientation: SplitOrientation
    let appearance: BonsplitConfiguration.Appearance
    let tooltips: BonsplitConfiguration.SplitButtonTooltips
    let barHeight: CGFloat
    let iconScale: CGFloat
    let liveOrientation: () -> SplitOrientation?
    let boardState: PairBoardControlState
    let liveBoardState: () -> PairBoardControlState
    let onLayoutBoards: (BoardLayoutOrientation) -> Void
    let onTogglePin: () -> Void
    let onChoose: (SplitOrientation) -> Void
    let onEqualize: () -> Void
    let onExit: () -> Void // cmux-rbf #cm-73.16
    /// cmux-rbf #cm-152: nil draws no open-in-browser button.
    let onOpenInBrowser: (() -> Void)?
    // cmux-rbf #cm-73.3
    let figmaPage: PairFigmaPage?
    let liveFigmaPage: () -> PairFigmaPage?
    let onChooseFigmaPage: (PairFigmaPage) -> Void
    /// cmux-rbf #cm-126.12: false when the pair's second pane shows an Agent Pane, which has no Preview / Editor and no boards.
    let showsDesignControls: Bool
    /// cmux-rbf #cm-73.30: the controls on the bar and the ones behind `…`. `nil` draws every control present.
    let layout: PairHeaderOverflow.Layout?
    /// cmux-rbf #cm-73.30: `…` opened and closed its menu; the header holds its hover between the two.
    let onMenuPresented: (Bool) -> Void
    /// cmux-rbf #cm-73.30: shows the menu below its button and returns when it closes.
    let presentMenu: @MainActor (PairHeaderOverflowMenu, NSView) -> Void

    init(orientation: SplitOrientation, appearance: BonsplitConfiguration.Appearance,
         tooltips: BonsplitConfiguration.SplitButtonTooltips, barHeight: CGFloat, iconScale: CGFloat,
         liveOrientation: @escaping () -> SplitOrientation?,
         boardState: PairBoardControlState = PairBoardControlState(),
         liveBoardState: @escaping () -> PairBoardControlState = { PairBoardControlState() },
         onLayoutBoards: @escaping (BoardLayoutOrientation) -> Void = { _ in },
         onTogglePin: @escaping () -> Void = {},
         onChoose: @escaping (SplitOrientation) -> Void,
         onEqualize: @escaping () -> Void, onExit: @escaping () -> Void,
         figmaPage: PairFigmaPage? = nil, // cmux-rbf #cm-73.3
         liveFigmaPage: @escaping () -> PairFigmaPage? = { nil },
         onChooseFigmaPage: @escaping (PairFigmaPage) -> Void = { _ in },
         showsDesignControls: Bool = true, // cmux-rbf #cm-126.12
         layout: PairHeaderOverflow.Layout? = nil, // cmux-rbf #cm-73.30
         onMenuPresented: @escaping (Bool) -> Void = { _ in },
         presentMenu: @escaping @MainActor (PairHeaderOverflowMenu, NSView) -> Void = { $0.popUp(below: $1) },
         onOpenInBrowser: (() -> Void)? = nil) { // cmux-rbf #cm-152
        self.orientation = orientation
        self.appearance = appearance
        self.tooltips = tooltips
        self.barHeight = barHeight
        self.iconScale = iconScale
        self.liveOrientation = liveOrientation
        self.boardState = boardState
        self.liveBoardState = liveBoardState
        self.onLayoutBoards = onLayoutBoards
        self.onTogglePin = onTogglePin
        self.onChoose = onChoose
        self.onEqualize = onEqualize
        self.onExit = onExit
        self.figmaPage = figmaPage
        self.liveFigmaPage = liveFigmaPage
        self.onChooseFigmaPage = onChooseFigmaPage
        self.showsDesignControls = showsDesignControls
        self.layout = layout
        self.onMenuPresented = onMenuPresented
        self.presentMenu = presentMenu
        self.onOpenInBrowser = onOpenInBrowser
    }

    private func shows(_ control: PairHeaderControl) -> Bool {
        layout?.visible.contains(control) ?? true
    }

    private var overflowMenu: PairHeaderOverflowMenu {
        PairHeaderOverflowMenu(
            folded: layout?.folded ?? [], tooltips: tooltips,
            liveFigmaPage: liveFigmaPage, liveOrientation: liveOrientation, liveBoardState: liveBoardState,
            onOpenInBrowser: onOpenInBrowser, onChooseFigmaPage: onChooseFigmaPage, onChoose: onChoose,
            onLayoutBoards: onLayoutBoards, onTogglePin: onTogglePin, onEqualize: onEqualize
        )
    }

    var body: some View {
        HStack(spacing: PairHeaderControls.segmentedSpacing) {
            // cmux-rbf #cm-73.30: first in the row, as a toolbar puts its overflow.
            if layout?.showsMore == true {
                PairHeaderIconButton(
                    symbolName: "ellipsis.circle", identifier: "paneTabBarControl.pairMore",
                    tooltip: tooltips.pairMore, appearance: appearance, iconScale: iconScale, onPress: {},
                    onPressFrom: { button in
                        onMenuPresented(true)
                        presentMenu(overflowMenu, button)
                        onMenuPresented(false)
                    }
                )
                .frame(width: PairHeaderOverflow.moreWidth, height: barHeight)
            }

            // cmux-rbf #cm-152: first, so every control already in the row keeps its distance from the right edge.
            if let onOpenInBrowser, shows(.openInBrowser) {
                PairHeaderIconButton(
                    symbolName: "arrow.up.right.square", identifier: "paneTabBarControl.pairOpenInBrowser",
                    tooltip: tooltips.pairOpenInBrowser, appearance: appearance, iconScale: iconScale,
                    onPress: onOpenInBrowser
                )
                .frame(width: PairHeaderControls.glyphButtonWidth, height: barHeight)
            }

            // cmux-rbf (#cm-73.37): playback is on the canvas, not this row.
            // cmux-rbf #cm-73.3: only this Design Focus hover row gets the clickable switch.
            if showsDesignControls, shows(.figmaPage) { // cmux-rbf #cm-126.12
                PairFigmaPageSegmentedControl(
                    selected: figmaPage, tooltips: tooltips, symbolPointSize: 12 * iconScale,
                    liveSelected: liveFigmaPage, onChoose: onChooseFigmaPage
                )
                .frame(width: PairHeaderControls.segmentedSize.width, height: PairHeaderControls.segmentedSize.height)
            }

            if shows(.arrangement) {
                PairArrangementSegmentedControl(
                    selected: orientation,
                    sideBySideTooltip: tooltips.pairSideBySide,
                    stackedTooltip: tooltips.pairStacked,
                    symbolPointSize: 12 * iconScale,
                    liveSelected: liveOrientation,
                    onChoose: onChoose
                )
                .frame(
                    width: PairHeaderControls.segmentedSize.width,
                    height: PairHeaderControls.segmentedSize.height
                )
            }

            if showsDesignControls, shows(.boards) { // cmux-rbf #cm-126.12
                PairBoardSegmentedControl(
                    state: boardState, tooltips: tooltips, symbolPointSize: 12 * iconScale,
                    liveState: liveBoardState, onLayoutBoards: onLayoutBoards, onTogglePin: onTogglePin
                )
                .frame(width: PairHeaderControls.boardControlWidth, height: PairHeaderControls.segmentedSize.height)
            }

            if shows(.equalize) {
                Button(action: onEqualize) {
                    Image(systemName: PairHeaderControls.equalizeSymbolName(for: orientation))
                        .font(.system(size: 12 * iconScale))
                        .frame(width: PairHeaderControls.glyphButtonWidth, height: barHeight)
                        .contentShape(Rectangle())
                        .accessibilityLabel(tooltips.pairEqualize)
                }
                .buttonStyle(PairEqualizeButtonStyle(appearance: appearance))
                .safeHelp(tooltips.pairEqualize)
                .accessibilityIdentifier("paneTabBarControl.pairEqualize")
            }

            // cmux-rbf #cm-73.16: native control permits the same runtime press test as the segmented control.
            PairHeaderIconButton(
                symbolName: "arrow.down.right.and.arrow.up.left", identifier: "paneTabBarControl.pairExit",
                tooltip: tooltips.pairExit, appearance: appearance, iconScale: iconScale, onPress: onExit
            )
                .frame(width: PairHeaderControls.glyphButtonWidth, height: barHeight)
        }
        .padding(.trailing, PairHeaderControls.buttonTrailingPadding)
        .frame(height: barHeight)
        .tabBarButtonAnimationsDisabled()
    }
}

private struct PairEqualizeButtonStyle: ButtonStyle {
    let appearance: BonsplitConfiguration.Appearance

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(TabBarColors.splitActionIcon(for: appearance, isPressed: configuration.isPressed))
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}

/// An AppKit small segmented control: side by side and stacked, the showing arrangement selected.
private struct PairArrangementSegmentedControl: NSViewRepresentable {
    let selected: SplitOrientation
    let sideBySideTooltip: String
    let stackedTooltip: String
    let symbolPointSize: CGFloat
    /// The arrangement the host shows right now, read after a click so a refused choice snaps back.
    let liveSelected: () -> SplitOrientation?
    let onChoose: (SplitOrientation) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .selectOne
        control.controlSize = .small
        control.segmentStyle = .automatic
        control.target = context.coordinator
        control.action = #selector(Coordinator.segmentChosen(_:))
        control.setWidth(PairHeaderControls.segmentedSize.width / 2, forSegment: 0)
        control.setWidth(PairHeaderControls.segmentedSize.width / 2, forSegment: 1)
        apply(to: control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        apply(to: control)
    }

    private func apply(to control: NSSegmentedControl) {
        let configuration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
        let segments: [(symbol: String, tooltip: String)] = [
            ("rectangle.split.2x1", sideBySideTooltip),
            ("rectangle.split.1x2", stackedTooltip)
        ]
        for (index, segment) in segments.enumerated() {
            let image = NSImage(systemSymbolName: segment.symbol, accessibilityDescription: segment.tooltip)?
                .withSymbolConfiguration(configuration)
            image?.isTemplate = true
            control.setImage(image, forSegment: index)
            control.setImageScaling(.scaleNone, forSegment: index)
            control.setToolTip(segment.tooltip, forSegment: index)
        }
        control.selectedSegment = PairHeaderControls.segmentIndex(for: selected)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PairArrangementSegmentedControl

        init(parent: PairArrangementSegmentedControl) {
            self.parent = parent
        }

        @objc func segmentChosen(_ sender: NSSegmentedControl) {
            let chosen = PairHeaderControls.orientation(forSegment: sender.selectedSegment)
            parent.onChoose(chosen)
            // The host decides. If it kept the arrangement, put the selection back on what it shows.
            let showing = parent.liveSelected() ?? parent.selected
            sender.selectedSegment = PairHeaderControls.segmentIndex(for: showing)
        }
    }
}
