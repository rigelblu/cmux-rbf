import AppKit
import Foundation

/// The two cells `⇧` joining a drag selects, press and release (`cm-136.10`).
struct ReplyInlineShiftJoinSpan: Equatable {
    let startColumn: UInt16
    let startRow: UInt16
    let endColumn: UInt16
    let endRow: UInt16
}

/// What the release hook knows when it asks whether a drag the program kept
/// should be selected by cmux. Judged by ``ReplyInlineShiftJoin``.
///
/// **The closures are the cost order.** `span` calls them only as far as it
/// needs to, cheapest first: the two lock-taking Ghostty reads and the
/// agent-pane lookup run only for a release that already passed the flags and
/// the setting, so a plain click reads none of them (`CLAUDE.md`: typing
/// latency). The caller passes closures over the live surface; a test passes
/// counters.
struct ReplyInlineShiftJoinInput {
    /// The flags `mouseDown` saw at the press.
    let pressFlags: NSEvent.ModifierFlags
    /// `event.modifierFlags` at mouse-up.
    let releaseFlags: NSEvent.ModifierFlags
    /// The pointer moved between press and release.
    let didDrag: Bool
    /// `reply.inline.enabled`.
    let settingEnabled: () -> Bool
    /// `ghostty_surface_has_selection`.
    let hasSelection: () -> Bool
    /// `ghostty_surface_mouse_captured`.
    let mouseCaptured: () -> Bool
    /// `registry.liveSession(surfaceID:) != nil`, plus the shell-state rule.
    let isAgentPane: () -> Bool
    /// The cell under the press point; `nil` when the grid can't say.
    let pressCell: () -> (column: UInt16, row: UInt16)?
    /// The cell under the release point.
    let releaseCell: () -> (column: UInt16, row: UInt16)?
}

/// Whether a drag that started without `⇧` and ended with `⇧` held is selected
/// by cmux over its whole span, and the cell a point maps to (`cm-136.10`).
enum ReplyInlineShiftJoin {
    /// `ghostty_surface_grid_metrics`, logical points, top-left origin: the
    /// space `surfacePoint` is in.
    struct Metrics: Equatable {
        let columns: UInt16
        let rows: UInt16
        let cellWidth: Double
        let cellHeight: Double
        let paddingLeft: Double
        let paddingTop: Double
    }

    /// The modifiers that make a gesture someone else's: `⌘⇧` is `#cm-89`'s,
    /// and `⌥` (block selection) and `⌃` (a context click) mean other things.
    private static let foreign: NSEvent.ModifierFlags = [.command, .option, .control]

    /// The two cells to select, or `nil`. Order, which is also the cost order:
    /// flags and drag → setting → no selection → mouse captured → agent pane →
    /// the cells differ.
    static func span(_ input: ReplyInlineShiftJoinInput) -> ReplyInlineShiftJoinSpan? {
        guard input.didDrag,
              input.releaseFlags.contains(.shift), input.releaseFlags.isDisjoint(with: foreign),
              input.pressFlags.isDisjoint(with: foreign.union(.shift)) else { return nil }
        guard input.settingEnabled() else { return nil }
        guard !input.hasSelection() else { return nil }
        guard input.mouseCaptured() else { return nil }
        guard input.isAgentPane() else { return nil }
        guard let start = input.pressCell(), let end = input.releaseCell(),
              start.column != end.column || start.row != end.row else { return nil }
        return ReplyInlineShiftJoinSpan(
            startColumn: start.column, startRow: start.row,
            endColumn: end.column, endRow: end.row
        )
    }

    /// The cell under `point`: column `floor((x − paddingLeft) / cellWidth)`,
    /// row `floor((y − paddingTop) / cellHeight)`, clamped into the grid.
    /// `nil` when the grid is empty, a cell size isn't finite and above 0, or a
    /// padding or the point isn't finite, so `floor` never meets a non-finite value.
    static func cell(at point: CGPoint, metrics: Metrics) -> (column: UInt16, row: UInt16)? {
        guard metrics.columns > 0, metrics.rows > 0,
              metrics.cellWidth.isFinite, metrics.cellWidth > 0,
              metrics.cellHeight.isFinite, metrics.cellHeight > 0,
              metrics.paddingLeft.isFinite, metrics.paddingTop.isFinite,
              point.x.isFinite, point.y.isFinite else { return nil }
        let column = ((point.x - metrics.paddingLeft) / metrics.cellWidth).rounded(.down)
        let row = ((point.y - metrics.paddingTop) / metrics.cellHeight).rounded(.down)
        return (
            column: UInt16(min(max(column, 0), Double(metrics.columns - 1))),
            row: UInt16(min(max(row, 0), Double(metrics.rows - 1)))
        )
    }
}
