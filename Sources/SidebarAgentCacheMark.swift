import AppKit
import CmuxAppKitSupportUI
import SwiftUI

/// One Claude pane's cache clock as the row reads it, built with the snapshot: every candidate shows, read or not. (cm-128.21)
struct SidebarAgentCacheCandidate: Equatable, Sendable {
    let panelId: UUID
    let agentKey: String
    let state: AgentCacheClockState
    let expiresAt: Date
    let lifetime: TimeInterval
}

/// The rules of the row's cache mark, shared by both renderers: which state the row takes, the glyph and the inks. (cm-128.21)
enum SidebarAgentCacheMark {
    /// The row's state: red over orange over cold, the most urgent pane deciding, and a pane already cold never outranking one
    /// that can still be saved. Nil while every pane is warm, so no mark.
    static func rowState(of candidates: [SidebarAgentCacheCandidate]) -> AgentCacheClockState? {
        for state in [AgentCacheClockState.red, .orange, .cold] where candidates.contains(where: { $0.state == state }) {
            return state
        }
        return nil
    }

    /// `hourglass.tophalf.filled` while orange (sand at the top), `hourglass.bottomhalf.filled` while red (the sand has run
    /// down), the empty `hourglass` once cold. Drawn monochrome in every state, so the empty chamber is a cutout.
    static func symbolName(_ state: AgentCacheClockState) -> String {
        switch state {
        case .warm, .orange: "hourglass.tophalf.filled"
        case .red: "hourglass.bottomhalf.filled"
        case .cold: "hourglass"
        }
    }

    /// Render 81 v5's inks: Tom's YMD orange and red in Light, a saturated pair in Dark. Cold has none of its own: it takes the
    /// spinner's grey, `agentActivityColor()`.
    static func ink(_ state: AgentCacheClockState, colorScheme: ColorScheme) -> NSColor? {
        switch (state, colorScheme) {
        case (.orange, .dark): NSColor(srgbRed: 0xFB / 255, green: 0x92 / 255, blue: 0x3C / 255, alpha: 1)
        case (.red, .dark): NSColor(srgbRed: 0xEF / 255, green: 0x44 / 255, blue: 0x44 / 255, alpha: 1)
        case (.orange, _): NSColor(srgbRed: 0xE6 / 255, green: 0x51 / 255, blue: 0x00 / 255, alpha: 1)
        case (.red, _): NSColor(srgbRed: 0xB7 / 255, green: 0x1C / 255, blue: 0x1C / 255, alpha: 1)
        case (.warm, _), (.cold, _): nil
        }
    }

    /// Orange and red sit at least this far apart in lightness, `(lighter + 0.05) / (darker + 0.05)` on their 8-bit pixels, on every
    /// row: the design's own pairs sit 1.66 to 1.74 apart, and YMD's Dark tints at 1.11 were rejected for differing by hue alone.
    /// 1.6, a margin so the drawn pair clears 1.5 on real rows: the screen pipeline moved a 1.515 pair to 1.477 on Tom's Light sidebar.
    static let minimumLightnessGap: CGFloat = 1.6

    private static func pixel(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return NSColor(srgbRed: (rgb.redComponent * 255).rounded() / 255, green: (rgb.greenComponent * 255).rounded() / 255,
                       blue: (rgb.blueComponent * 255).rounded() / 255, alpha: 1)
    }

    /// The solver's ink for an orange or red mark on this row: each ink held at 3:1 over the row's own fill through the palette's solver
    /// (the one the unread dot uses), since a real sidebar's fill is not the render's (`#E65100` measured 1.94:1 on Light's `#C0B6CC`),
    /// and the pair kept at least ``minimumLightnessGap`` apart in lightness, red the darker, so they differ in lightness and not only
    /// in hue; both moves only raise contrast. It is Dark's bare fill and Light's outline ink (``rowDrawing``). A selected row gets the
    /// design ink. Nil for warm and cold.
    static func rowInk(
        _ state: AgentCacheClockState, colorScheme: ColorScheme,
        palette: SidebarWorkspaceRowVisualPalette, sidebarStandIn: NSColor
    ) -> NSColor? {
        guard let design = ink(state, colorScheme: colorScheme) else { return nil }
        guard !palette.isActive, let designOrange = ink(.orange, colorScheme: colorScheme),
              let designRed = ink(.red, colorScheme: colorScheme) else { return design }
        var orange = palette.contrastMarkColor(designOrange, sidebarStandIn: sidebarStandIn)
        var red = palette.contrastMarkColor(designRed, sidebarStandIn: sidebarStandIn)
        func lightness(_ color: NSColor) -> CGFloat { cmuxColorRelativeLuminance(pixel(color)) }
        func separated() -> Bool {
            let lighter = lightness(orange), darker = lightness(red)
            return darker < lighter && (lighter + 0.05) / (darker + 0.05) >= minimumLightnessGap
        }
        if !separated() {
            let fill = palette.contrastBackground(sidebarStandIn: sidebarStandIn)
            let towardBlack = cmuxContrastRatio(foreground: .black, background: fill)
                > cmuxContrastRatio(foreground: .white, background: fill)
            let solvedOrange = orange, solvedRed = red
            for step in 1...100 {
                let fraction = CGFloat(step) / 100
                if towardBlack {
                    red = solvedRed.blended(withFraction: fraction, of: .black) ?? .black
                } else {
                    orange = solvedOrange.blended(withFraction: fraction, of: .white) ?? .white
                }
                if separated() { break }
            }
        }
        return state == .orange ? orange : red
    }

    /// How a state's mark is drawn on one row: its fill, and the outline copies under it when there is one.
    struct RowDrawing: Equatable {
        let fill: NSColor
        let outlineInk: NSColor?
        let outlineDistance: CGFloat
    }

    /// The outline of an unselected row's mark: the hand's half point.
    static let unselectedOutlineDistance: CGFloat = 0.5

    /// What an orange or red mark draws on a row (nil for warm and cold). The selected row keeps the design ink and takes a 1-pt
    /// outline in its text colour. In Light an unselected row draws like the hand (Tom, Scenario 242, 2026-11-29): the system orange
    /// or red, never adjusted, with the hand's half-point outline in the solver's ink (`rowInk`: 3:1 and 1.6:1 apart) only where the
    /// system colour misses 3:1 on the row's fill. In Dark an unselected row keeps the solved design ink, bare: the system pair there
    /// is another pair of colours.
    static func rowDrawing(
        _ state: AgentCacheClockState, colorScheme: ColorScheme,
        palette: SidebarWorkspaceRowVisualPalette, sidebarStandIn: NSColor
    ) -> RowDrawing? {
        guard let design = ink(state, colorScheme: colorScheme),
              let solved = rowInk(state, colorScheme: colorScheme, palette: palette, sidebarStandIn: sidebarStandIn) else { return nil }
        if palette.isActive {
            return RowDrawing(fill: design, outlineInk: palette.primaryTextColor, outlineDistance: selectedOutlineDistance)
        }
        guard colorScheme == .light else {
            return RowDrawing(fill: solved, outlineInk: nil, outlineDistance: unselectedOutlineDistance)
        }
        let system = WindowAppearanceSnapshot.resolvedColor(state == .orange ? .systemOrange : .systemRed, for: colorScheme)
        let rowFill = palette.contrastBackground(sidebarStandIn: sidebarStandIn)
        return RowDrawing(
            fill: system,
            outlineInk: handNeedsOutline(yellow: system, on: rowFill, drawnAt: 1) ? solved : nil,
            outlineDistance: unselectedOutlineDistance)
    }

    /// On the selected row orange and red read 1.0 to 1.6:1 on the accent, so they keep their colour and take a 1-pt outline in
    /// the row's text colour (the hand's precedent). Cold takes the spinner's colour there, with no outline.
    static let selectedOutlineDistance: CGFloat = 1

    /// The tooltip's time: the user's short time format, in the user's time zone. One formatter per locale and zone, since a row
    /// builds this text on every render.
    static func timeText(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let key = "\(locale.identifier)|\(timeZone.identifier)"
        timeFormattersLock.lock()
        defer { timeFormattersLock.unlock() }
        let formatter: DateFormatter
        if let cached = timeFormatters[key] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            timeFormatters[key] = formatter
        }
        return formatter.string(from: date)
    }

    private static let timeFormattersLock = NSLock()
    private static var timeFormatters: [String: DateFormatter] = [:]
}

/// The cache mark in the SwiftUI row: the hourglass through `CmuxSystemSymbolImage`, with the eight outline copies under it where
/// `SidebarAgentCacheMark.rowDrawing` gives an outline, as `WaitingHandView` does for the hand. (cm-128.21)
struct SidebarAgentCacheMarkView: View {
    let state: AgentCacheClockState
    let pointSize: CGFloat
    /// The row's drawing, or nil for cold, which takes the spinner's colour with no outline.
    let drawing: SidebarAgentCacheMark.RowDrawing?
    let coldInk: NSColor

    var body: some View {
        let symbol = SidebarAgentCacheMark.symbolName(state)
        ZStack {
            if let drawing, let outlineInk = drawing.outlineInk {
                let offsets = cmuxOutlineOffsets(distance: drawing.outlineDistance)
                ForEach(0..<offsets.count, id: \.self) { index in
                    let offset = offsets[index]
                    CmuxSystemSymbolImage(systemName: symbol, pointSize: pointSize, weight: .regular, tint: Color(nsColor: outlineInk))
                        .offset(x: offset.width, y: offset.height)
                }
            }
            CmuxSystemSymbolImage(systemName: symbol, pointSize: pointSize, weight: .regular, tint: Color(nsColor: drawing?.fill ?? coldInk))
        }
    }
}
