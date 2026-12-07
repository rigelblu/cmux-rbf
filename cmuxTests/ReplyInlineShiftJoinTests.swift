import AppKit
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// `cm-136.10` Scenario 46, the pure half: whether a drag that started without
/// `⇧` and ends with it held is selected by cmux, and which cells it maps to.
///
/// One case per refusal: each is a Decision in the brief, and a wrong answer is
/// either a selection nobody asked for or a plain drag taken from Claude Code.
@Suite
struct ReplyInlineShiftJoinTests {
    /// Counts how far `span` read, so the order is a tested fact and not a
    /// reading of the code.
    private final class Calls {
        var settingEnabled = 0
        var hasSelection = 0
        var mouseCaptured = 0
        var isAgentPane = 0
        var pressCell = 0
        var releaseCell = 0
        var total: Int { settingEnabled + hasSelection + mouseCaptured + isAgentPane + pressCell + releaseCell }
    }

    private typealias Cell = (column: UInt16, row: UInt16)

    private func input(
        press: NSEvent.ModifierFlags = [],
        release: NSEvent.ModifierFlags = [.shift],
        didDrag: Bool = true,
        settingEnabled: Bool = true,
        hasSelection: Bool = false,
        mouseCaptured: Bool = true,
        isAgentPane: Bool = true,
        pressCell: Cell? = (column: 2, row: 3),
        releaseCell: Cell? = (column: 9, row: 5),
        calls: Calls = Calls()
    ) -> ReplyInlineShiftJoinInput {
        ReplyInlineShiftJoinInput(
            pressFlags: press,
            releaseFlags: release,
            didDrag: didDrag,
            settingEnabled: { calls.settingEnabled += 1; return settingEnabled },
            hasSelection: { calls.hasSelection += 1; return hasSelection },
            mouseCaptured: { calls.mouseCaptured += 1; return mouseCaptured },
            isAgentPane: { calls.isAgentPane += 1; return isAgentPane },
            pressCell: { calls.pressCell += 1; return pressCell },
            releaseCell: { calls.releaseCell += 1; return releaseCell }
        )
    }

    private static let span = ReplyInlineShiftJoinSpan(startColumn: 2, startRow: 3, endColumn: 9, endRow: 5)

    // MARK: the rule

    @Test("A drag that started plain and ends with ⇧ held, in a captured agent pane, selects the two cells")
    func theRuleHolds() {
        #expect(ReplyInlineShiftJoin.span(input()) == Self.span)
    }

    @Test("Caps Lock, at the press or the let-go, changes nothing")
    func capsLockIsIgnored() {
        #expect(ReplyInlineShiftJoin.span(input(press: [.capsLock], release: [.shift, .capsLock])) == Self.span)
        #expect(ReplyInlineShiftJoin.span(input(release: [.shift, .capsLock])) == Self.span)
        #expect(ReplyInlineShiftJoin.span(input(press: [.capsLock])) == Self.span)
    }

    @Test("A backward drag keeps its own order: the span starts where the press was")
    func backwardDragKeepsItsOrder() {
        let result = ReplyInlineShiftJoin.span(input(pressCell: (column: 9, row: 5), releaseCell: (column: 2, row: 3)))
        #expect(result == ReplyInlineShiftJoinSpan(startColumn: 9, startRow: 5, endColumn: 2, endRow: 3))
    }

    @Test("Each flag refusal, with the control above passing")
    func flagRefusals() {
        #expect(ReplyInlineShiftJoin.span(input()) != nil, "control")
        #expect(ReplyInlineShiftJoin.span(input(release: [])) == nil, "⇧ let go before the mouse")
        #expect(ReplyInlineShiftJoin.span(input(release: [.command, .shift])) == nil, "⌘⇧ is #cm-89's")
        #expect(ReplyInlineShiftJoin.span(input(release: [.option, .shift])) == nil, "⌥⇧")
        #expect(ReplyInlineShiftJoin.span(input(release: [.control, .shift])) == nil, "⌃⇧")
        #expect(ReplyInlineShiftJoin.span(input(release: [.command])) == nil, "⌘ alone")
        #expect(ReplyInlineShiftJoin.span(input(press: [.shift])) == nil, "⇧ from the press is today's ⇧-drag")
        #expect(ReplyInlineShiftJoin.span(input(press: [.command])) == nil, "⌘ at the press")
        #expect(ReplyInlineShiftJoin.span(input(press: [.option])) == nil, "⌥ at the press")
        #expect(ReplyInlineShiftJoin.span(input(press: [.control])) == nil, "⌃ at the press")
        #expect(ReplyInlineShiftJoin.span(input(didDrag: false)) == nil, "a click, not a drag")
    }

    @Test("Each remaining refusal, with the control passing")
    func otherRefusals() {
        #expect(ReplyInlineShiftJoin.span(input()) != nil, "control")
        #expect(ReplyInlineShiftJoin.span(input(settingEnabled: false)) == nil, "setting off")
        #expect(ReplyInlineShiftJoin.span(input(hasSelection: true)) == nil, "Ghostty already has a selection")
        #expect(ReplyInlineShiftJoin.span(input(mouseCaptured: false)) == nil, "the program doesn't have the mouse")
        #expect(ReplyInlineShiftJoin.span(input(isAgentPane: false)) == nil, "not an agent pane")
        #expect(ReplyInlineShiftJoin.span(input(pressCell: (column: 4, row: 4), releaseCell: (column: 4, row: 4))) == nil,
                "a drag inside one cell")
        #expect(ReplyInlineShiftJoin.span(input(pressCell: nil)) == nil, "no press cell")
        #expect(ReplyInlineShiftJoin.span(input(releaseCell: nil)) == nil, "no release cell")
    }

    @Test("Two cells in the same column or the same row are still a span")
    func oneAxisDiffering() {
        #expect(ReplyInlineShiftJoin.span(input(pressCell: (column: 4, row: 1), releaseCell: (column: 4, row: 2))) != nil)
        #expect(ReplyInlineShiftJoin.span(input(pressCell: (column: 4, row: 1), releaseCell: (column: 7, row: 1))) != nil)
    }

    // MARK: the cost order

    @Test("A plain click reads none of the closures")
    func aPlainClickReadsNothing() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(release: [], didDrag: false, calls: calls)) == nil)
        #expect(calls.total == 0)
    }

    @Test("A release without ⇧, a ⌘⇧ release and a plain drag read none of them either")
    func flagsRefuseBeforeAnyRead() {
        for release: NSEvent.ModifierFlags in [[], [.command, .shift], [.option, .shift], [.control, .shift]] {
            let calls = Calls()
            #expect(ReplyInlineShiftJoin.span(input(release: release, calls: calls)) == nil)
            #expect(calls.total == 0, "release \(release.rawValue)")
        }
        let shiftPress = Calls()
        #expect(ReplyInlineShiftJoin.span(input(press: [.shift], calls: shiftPress)) == nil)
        #expect(shiftPress.total == 0)
    }

    @Test("Setting off stops at the setting")
    func settingStops() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(settingEnabled: false, calls: calls)) == nil)
        #expect(calls.settingEnabled == 1)
        #expect(calls.hasSelection + calls.mouseCaptured + calls.isAgentPane + calls.pressCell + calls.releaseCell == 0)
    }

    @Test("A selection stops before the mouse is asked")
    func selectionStops() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(hasSelection: true, calls: calls)) == nil)
        #expect(calls.settingEnabled == 1 && calls.hasSelection == 1)
        #expect(calls.mouseCaptured + calls.isAgentPane + calls.pressCell + calls.releaseCell == 0)
    }

    @Test("A program without the mouse stops before the agent lookup")
    func mouseStops() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(mouseCaptured: false, calls: calls)) == nil)
        #expect(calls.settingEnabled == 1 && calls.hasSelection == 1 && calls.mouseCaptured == 1)
        #expect(calls.isAgentPane + calls.pressCell + calls.releaseCell == 0)
    }

    @Test("A non-agent pane stops before the cells are mapped")
    func agentStops() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(isAgentPane: false, calls: calls)) == nil)
        #expect(calls.isAgentPane == 1)
        #expect(calls.pressCell + calls.releaseCell == 0)
    }

    @Test("A span that holds reads each closure once")
    func eachReadOnce() {
        let calls = Calls()
        #expect(ReplyInlineShiftJoin.span(input(calls: calls)) == Self.span)
        #expect(calls.settingEnabled == 1 && calls.hasSelection == 1 && calls.mouseCaptured == 1)
        #expect(calls.isAgentPane == 1 && calls.pressCell == 1 && calls.releaseCell == 1)
    }

    // MARK: the cell

    /// 80 × 24 cells of 8 × 16 points, inside a padding of 4 left and 2 top.
    private static let metrics = ReplyInlineShiftJoin.Metrics(
        columns: 80, rows: 24, cellWidth: 8, cellHeight: 16, paddingLeft: 4, paddingTop: 2
    )

    private func cell(_ x: Double, _ y: Double, _ metrics: ReplyInlineShiftJoin.Metrics = ReplyInlineShiftJoinTests.metrics) -> Cell? {
        ReplyInlineShiftJoin.cell(at: CGPoint(x: x, y: y), metrics: metrics)
    }

    private func expectCell(_ result: Cell?, _ column: UInt16, _ row: UInt16, _ note: Comment) {
        guard let result else { Issue.record("expected a cell for \(note), got nil"); return }
        #expect(result.column == column && result.row == row, note)
    }

    @Test("A point inside a cell maps to it; the left and top edges belong to that cell")
    func pointsInsideCells() {
        expectCell(cell(8, 10), 0, 0, "inside the first cell")
        expectCell(cell(4, 2), 0, 0, "the first cell's left and top edge")
        expectCell(cell(11.9, 17.9), 0, 0, "just inside the first cell's far corner")
        expectCell(cell(12, 18), 1, 1, "the second cell's left and top edge")
        expectCell(cell(4 + 8 * 40 + 3, 2 + 16 * 10 + 7), 40, 10, "a cell in the middle")
    }

    @Test("A column and a row are not swapped")
    func columnAndRowAreDistinct() {
        expectCell(cell(4 + 8 * 7 + 1, 2 + 16 * 2 + 1), 7, 2, "column 7, row 2")
    }

    @Test("A point in the padding is clamped to the first cell")
    func paddingClamps() {
        expectCell(cell(0, 0), 0, 0, "the corner")
        expectCell(cell(3.9, 50), 0, 3, "left of the grid, row 3")
        expectCell(cell(50, 1.9), 5, 0, "above the grid, column 5")
        expectCell(cell(-100, -100), 0, 0, "far outside")
    }

    @Test("A point past the last column and row is clamped to them")
    func pastTheEndClamps() {
        expectCell(cell(4 + 8 * 80, 10), 79, 0, "just past the last column")
        expectCell(cell(10, 2 + 16 * 24), 0, 23, "just past the last row")
        expectCell(cell(100_000, 100_000), 79, 23, "far past both")
    }

    @Test("A grid that can't place a point gives no cell")
    func invalidMetricsGiveNoCell() {
        func with(
            columns: UInt16 = 80, rows: UInt16 = 24, width: Double = 8, height: Double = 16,
            left: Double = 4, top: Double = 2
        ) -> ReplyInlineShiftJoin.Metrics {
            ReplyInlineShiftJoin.Metrics(
                columns: columns, rows: rows, cellWidth: width, cellHeight: height, paddingLeft: left, paddingTop: top
            )
        }
        expectCell(cell(20, 20, with()), 2, 1, "control")
        #expect(cell(20, 20, with(columns: 0)) == nil, "0 columns")
        #expect(cell(20, 20, with(rows: 0)) == nil, "0 rows")
        #expect(cell(20, 20, with(width: 0)) == nil, "cell width 0")
        #expect(cell(20, 20, with(height: 0)) == nil, "cell height 0")
        #expect(cell(20, 20, with(width: -8)) == nil, "negative cell width")
        #expect(cell(20, 20, with(height: -16)) == nil, "negative cell height")
        #expect(cell(20, 20, with(width: .nan)) == nil, "NaN cell width")
        #expect(cell(20, 20, with(width: .infinity)) == nil, "infinite cell width")
        #expect(cell(20, 20, with(height: .nan)) == nil, "NaN cell height")
        #expect(cell(20, 20, with(height: .infinity)) == nil, "infinite cell height")
        #expect(cell(20, 20, with(left: .nan)) == nil, "NaN left padding")
        #expect(cell(20, 20, with(left: .infinity)) == nil, "infinite left padding")
        #expect(cell(20, 20, with(top: .nan)) == nil, "NaN top padding")
        #expect(cell(20, 20, with(top: .infinity)) == nil, "infinite top padding")
    }

    @Test("A point that isn't finite gives no cell")
    func nonFinitePointGivesNoCell() {
        #expect(cell(.nan, 20) == nil)
        #expect(cell(20, .nan) == nil)
        #expect(cell(.infinity, 20) == nil)
        #expect(cell(20, -.infinity) == nil)
    }
}
