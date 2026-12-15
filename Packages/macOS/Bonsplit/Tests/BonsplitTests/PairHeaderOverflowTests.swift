// cmux-rbf #cm-73.30: Scenario 429, the fold table, every row of both width tables.
import CoreGraphics
import Testing
@testable import Bonsplit

struct PairHeaderOverflowTests {
    typealias C = PairHeaderControl

    /// One row of `16_expected-results.md`'s width tables.
    struct Row: CustomTestStringConvertible, Sendable {
        let width: CGFloat
        let visible: [PairHeaderControl]
        let folded: [PairHeaderControl]
        let slide: CGFloat?
        let cutTo: CGFloat?
        let pane: String
        var testDescription: String { "\(pane) \(Int(width)) pt" }
    }

    // MARK: The caption's numbers, as the build reports them for these titles

    /// The Figma pair, `Figma (cm 73 figma native pane)`: a 220 pt frame, drawing from 6 pt inside it, 205.5 pt wide, the
    /// close button's slot (22 pt) included.
    /// `PairHeaderOverflowRenderTests` asserts the build still reports exactly this.
    static let figmaMeasure = PairHeaderOverflow.CaptionMeasure(frameWidth: 220, leadingOffset: 6, drawnWidth: 205.5)
    static let figmaControls: [C] = [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize, .exit]
    @Sendable static func figmaExtent(_ width: CGFloat) -> (CGFloat, CGFloat) {
        let e = PairHeaderOverflow.captionExtent(measure: figmaMeasure, containerWidth: width)
        return (e.minX, e.maxX)
    }
    /// The Agent Pane pair, `Agent Pane`: a 114 pt frame, drawing from 6 pt inside it, 102 pt wide, slot included.
    static let agentMeasure = PairHeaderOverflow.CaptionMeasure(frameWidth: 114, leadingOffset: 6, drawnWidth: 102)
    static let agentControls: [C] = [.openInBrowser, .arrangement, .equalize, .exit]
    @Sendable static func agentExtent(_ width: CGFloat) -> (CGFloat, CGFloat) {
        let e = PairHeaderOverflow.captionExtent(measure: agentMeasure, containerWidth: width)
        return (e.minX, e.maxX)
    }

    static let allSix: [C] = figmaControls
    static let noBoards: [C] = [.openInBrowser, .figmaPage, .arrangement, .equalize, .exit]
    static let noBoardsOrOpen: [C] = [.figmaPage, .arrangement, .equalize, .exit]
    static let pageEqualizeExit: [C] = [.figmaPage, .equalize, .exit]
    static let equalizeExit: [C] = [.equalize, .exit]
    static let exitOnly: [C] = [.exit]

    static let figmaRows: [Row] = {
        func r(_ w: CGFloat, _ v: [C], _ f: [C], slide: CGFloat) -> Row {
            Row(width: w, visible: v, folded: f, slide: slide, cutTo: nil, pane: "Figma")
        }
        func cut(_ w: CGFloat, _ to: CGFloat) -> Row {
            Row(width: w, visible: exitOnly, folded: [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize],
                slide: nil, cutTo: to, pane: "Figma")
        }
        let board: [C] = [.boards]
        let boardOpen: [C] = [.openInBrowser, .boards]
        let fiveBelow: [C] = [.openInBrowser, .figmaPage, .arrangement, .boards]
        let all5: [C] = [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize]
        let boardOpenArr: [C] = [.openInBrowser, .arrangement, .boards]
        return [
            r(900, allSix, [], slide: 0), r(760, allSix, [], slide: 3.5), r(720, allSix, [], slide: 23.5),
            r(700, allSix, [], slide: 33.5), r(620, allSix, [], slide: 73.5), r(607, allSix, [], slide: 80),
            r(600, noBoards, board, slide: 24.5), r(560, noBoards, board, slide: 44.5),
            r(550, noBoards, board, slide: 49.5),
            r(480, noBoardsOrOpen, boardOpen, slide: 60), r(460, noBoardsOrOpen, boardOpen, slide: 70),
            r(442, noBoardsOrOpen, boardOpen, slide: 79), r(440, noBoardsOrOpen, boardOpen, slide: 80),
            r(400, pageEqualizeExit, boardOpenArr, slide: 43.5), r(393, pageEqualizeExit, boardOpenArr, slide: 47),
            r(390, pageEqualizeExit, boardOpenArr, slide: 48.5), r(380, pageEqualizeExit, boardOpenArr, slide: 53.5),
            r(340, equalizeExit, fiveBelow, slide: 17), r(320, equalizeExit, fiveBelow, slide: 27),
            r(280, exitOnly, all5, slide: 22.5),
            cut(260, 192.5), cut(248, 180.5), cut(240, 172.5), cut(220, 152.5), cut(200, 132.5), cut(150, 82.5),
            cut(100, 32.5)
        ]
    }()

    static let agentRows: [Row] = {
        func r(_ w: CGFloat, _ v: [C], _ f: [C], slide: CGFloat) -> Row {
            Row(width: w, visible: v, folded: f, slide: slide, cutTo: nil, pane: "Agent Pane")
        }
        func cut(_ w: CGFloat, _ to: CGFloat) -> Row {
            Row(width: w, visible: exitOnly, folded: [.openInBrowser, .arrangement, .equalize],
                slide: nil, cutTo: to, pane: "Agent Pane")
        }
        let all4 = agentControls
        let openArr: [C] = [.openInBrowser, .arrangement]
        return [
            r(420, all4, [], slide: 0), r(340, all4, [], slide: 23), r(300, all4, [], slide: 43),
            r(260, all4, [], slide: 63), r(251, all4, [], slide: 67.5),
            r(250, equalizeExit, openArr, slide: 11.5), r(240, equalizeExit, openArr, slide: 16.5),
            r(225, equalizeExit, openArr, slide: 24), r(224, equalizeExit, openArr, slide: 24.5),
            r(200, equalizeExit, openArr, slide: 36.5),
            r(170, exitOnly, [.openInBrowser, .arrangement, .equalize], slide: 27),
            cut(168, 100.5), cut(150, 82.5),
            cut(143, 75.5), cut(100, 32.5)
        ]
    }()

    private func check(_ row: Row, controls: [C], extent: (CGFloat, CGFloat)) {
        let layout = PairHeaderOverflow.layout(
            headerWidth: row.width, captionMinX: extent.0, captionMaxX: extent.1, controls: controls
        )
        #expect(layout.visible == row.visible, "visible at \(row.width)")
        #expect(layout.folded == row.folded, "folded at \(row.width)")
        if let slide = row.slide {
            #expect(abs((layout.captionShift ?? -999) - slide) < 0.01, "slide at \(row.width): \(String(describing: layout.captionShift))")
            #expect(layout.captionWidthLimit == nil)
            #expect(layout.captionLeadingEdge == nil)
        } else {
            #expect(layout.captionShift == nil, "a cut row gives no shift")
            #expect(abs((layout.captionWidthLimit ?? -999) - (row.cutTo ?? -1)) < 0.01,
                    "cut at \(row.width): \(String(describing: layout.captionWidthLimit))")
            #expect(layout.captionLeadingEdge == 6.5)
        }
    }

    @Test("the Figma pair's width table", arguments: PairHeaderOverflowTests.figmaRows)
    func figmaTable(row: Row) {
        check(row, controls: Self.figmaControls, extent: Self.figmaExtent(row.width))
    }

    @Test("the Agent Pane pair's width table", arguments: PairHeaderOverflowTests.agentRows)
    func agentTable(row: Row) {
        check(row, controls: Self.agentControls, extent: Self.agentExtent(row.width))
    }

    // MARK: Walks

    private func walk(controls: [C], extent: (CGFloat) -> (CGFloat, CGFloat)) -> [PairHeaderOverflow.Layout] {
        stride(from: CGFloat(900), through: 100, by: -1).map { width in
            let e = extent(width)
            return PairHeaderOverflow.layout(headerWidth: width, captionMinX: e.0, captionMaxX: e.1, controls: controls)
        }
    }

    struct PaneSet: CustomTestStringConvertible, Sendable {
        let name: String
        let controls: [PairHeaderControl]
        var extent: @Sendable (CGFloat) -> (CGFloat, CGFloat) {
            name == "Figma" ? PairHeaderOverflowTests.figmaExtent : PairHeaderOverflowTests.agentExtent
        }
        var testDescription: String { name }
    }
    static let sets = [PaneSet(name: "Figma", controls: figmaControls), PaneSet(name: "Agent Pane", controls: agentControls)]

    @Test(arguments: PairHeaderOverflowTests.sets)
    func foldedSetNeverShrinksAsTheHeaderNarrows(set: PaneSet) {
        let layouts = walk(controls: set.controls, extent: set.extent)
        for (previous, next) in zip(layouts, layouts.dropFirst()) {
            #expect(Set(next.folded).isSuperset(of: Set(previous.folded)), "\(set.name): a control came back out of … while narrowing")
        }
        #expect(layouts.last?.folded.isEmpty == false)
    }

    @Test(arguments: PairHeaderOverflowTests.sets)
    func theRowIsNeverCoveredAndNeverPastTheEdge(set: PaneSet) {
        let extent = set.extent
        for (offset, layout) in walk(controls: set.controls, extent: extent).enumerated() {
            let width = CGFloat(900 - offset)
            let (minX, maxX) = extent(width)
            let rowStart = width - PairHeaderOverflow.span(of: layout.visible, showsMore: layout.showsMore)
            if let shift = layout.captionShift {
                #expect(shift >= 0 && shift <= PairHeaderOverflow.maxCaptionShift, "\(set.name) \(width): slide \(shift)")
                #expect(maxX - shift + PairHeaderOverflow.captionClear <= rowStart + 0.001, "\(set.name) \(width): covered")
                #expect(shift == 0 || minX - shift >= PairHeaderOverflow.captionLeadingLimit - 0.001, "\(set.name) \(width): off the edge")
            } else {
                let limit = layout.captionWidthLimit ?? -1
                #expect(PairHeaderOverflow.captionLeadingLimit + limit + PairHeaderOverflow.captionClear <= rowStart + 0.001,
                        "\(set.name) \(width): the cut caption still reaches the row")
            }
            #expect(layout.visible.contains(.exit), "Exit never folds")
            #expect(layout.showsMore == !layout.folded.isEmpty)
        }
    }

    // MARK: The inputs never feed back

    private var figmaMeasure: PairHeaderOverflow.CaptionMeasure { Self.figmaMeasure }

    @Test func theCaptionsRestExtentIsDerivedFromItsReportedNumbers() {
        let extent = PairHeaderOverflow.captionExtent(measure: figmaMeasure, containerWidth: 900)
        #expect(extent.minX == CGFloat(346))
        #expect(extent.maxX == CGFloat(551.5))
        // Wider than the pane: still centred, so it overflows both edges.
        let narrow = PairHeaderOverflow.captionExtent(measure: figmaMeasure, containerWidth: 200)
        #expect(narrow.minX == CGFloat(-4))
        #expect(narrow.maxX == CGFloat(201.5))
    }

    @Test func aCutCaptionIsPinnedAtTheLeadingLimitWhereverTheRowWouldCentreIt() {
        for width in [240, 220, 200, 150, 100] as [CGFloat] {
            let measure = figmaMeasure
            let extent = PairHeaderOverflow.captionExtent(measure: measure, containerWidth: width)
            let layout = PairHeaderOverflow.layout(
                headerWidth: width, captionMinX: extent.minX, captionMaxX: extent.maxX, controls: Self.figmaControls
            )
            let limit = layout.captionWidthLimit ?? -1
            let frame = PairHeaderOverflow.narrowedFrameWidth(limit: limit, measure: measure)
            let atRest = PairHeaderOverflow.restFrameMinX(frameWidth: frame, containerWidth: width) + measure.leadingOffset
            let offset = PairHeaderOverflow.captionOffset(layout: layout, measure: measure, containerWidth: width)
            #expect(abs(atRest + offset - 6.5) < 0.001, "\(width): the drawing lands at \(atRest + offset)")
        }
    }

    @Test func aSlidingCaptionOffsetIsTheNegativeShift() {
        let extent = PairHeaderOverflow.captionExtent(measure: figmaMeasure, containerWidth: 607)
        let layout = PairHeaderOverflow.layout(
            headerWidth: 607, captionMinX: extent.minX, captionMaxX: extent.maxX, controls: Self.figmaControls
        )
        #expect(PairHeaderOverflow.captionOffset(layout: layout, measure: figmaMeasure, containerWidth: 607) == CGFloat(-80))
    }

    // MARK: Constants the layout counts

    @Test func theLayoutCountsTheWidthsTheRowDraws() {
        #expect(PairHeaderControl.allCases == [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize, .exit])
        #expect(PairHeaderControl.allCases.map(\.width) == [22, 54, 54, 81, 22, 22])
        #expect(PairHeaderOverflow.moreWidth == 22)
        #expect(PairHeaderOverflow.span(of: PairHeaderControl.allCases, showsMore: false) == 274)
        #expect(PairHeaderOverflow.foldOrder == [.boards, .openInBrowser, .arrangement, .figmaPage, .equalize])
    }

    // MARK: Scenario 432

    @Test func reduceMotionTurnsOffTheSlideAndTheFade() {
        #expect(PairHeaderOverflow.motion(reduceMotion: true) == .init(captionSlide: nil, rowFade: nil))
        #expect(PairHeaderOverflow.motion(reduceMotion: false) == .init(captionSlide: 0.14, rowFade: 0.12))
    }
}
