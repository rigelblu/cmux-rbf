import AppKit
import SwiftUI

/// One Claude pane's cache clock as the row reads it: the candidate list is built unfiltered with the snapshot (which reads no
/// unread state), and the unread boundary decides which candidates show. (cm-128.21)
struct SidebarAgentCacheCandidate: Equatable, Sendable {
    let panelId: UUID
    let agentKey: String
    /// Whether the pane waits for him (the hand); otherwise it holds a finished turn, which shows only while it is unread.
    let waitsForInput: Bool
    let state: AgentCacheClockState
    let expiresAt: Date
    let lifetime: TimeInterval
}

/// The rules of the row's cache mark, shared by both renderers and by ⌘⇧U's order: which panes show, which state the row takes,
/// the glyph and the inks. (cm-128.21)
enum SidebarAgentCacheMark {
    /// The panes whose clock shows: one that waits for him, or holds a finished turn he hasn't read. A pane he has read and not
    /// answered shows nothing (a chosen limit), and Mark as Unread brings it back with no new read, since the clock stays.
    static func shown(
        _ candidates: [SidebarAgentCacheCandidate],
        isUnread: (UUID) -> Bool
    ) -> [SidebarAgentCacheCandidate] {
        candidates.filter { $0.waitsForInput || isUnread($0.panelId) }
    }

    /// The row's state: red over orange over cold, the most urgent pane deciding, and a pane already cold never outranking one
    /// that can still be saved. Nil while every shown pane is warm, so no mark.
    static func rowState(of shown: [SidebarAgentCacheCandidate]) -> AgentCacheClockState? {
        for state in [AgentCacheClockState.red, .orange, .cold] where shown.contains(where: { $0.state == state }) {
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

    /// The ink an orange or red mark draws in on this row. A selected row keeps the design ink and draws the outline. An unselected
    /// row holds each ink at 3:1 over its own fill through the palette's solver (the same one the unread dot uses), since a real
    /// sidebar's fill is not the render's: `#E65100` measured 1.94:1 on Light's `#C0B6CC`. The solved pair still keeps red darker
    /// than orange by at least ``minimumLightnessGap``, so the two differ in lightness and not only in hue; both moves only raise contrast.
    /// Nil for warm and cold.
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

/// The cache mark in the SwiftUI row: the hourglass through `CmuxSystemSymbolImage`, with the eight outline copies under it on
/// the selected row, as `WaitingHandView` does for the hand. (cm-128.21)
struct SidebarAgentCacheMarkView: View {
    let state: AgentCacheClockState
    let pointSize: CGFloat
    /// `SidebarAgentCacheMark.rowInk`: the design ink on the selected row, the solved one elsewhere; nil for cold.
    let ink: NSColor?
    let isSelected: Bool
    /// The row's text colour: the outline's ink.
    let outlineInk: NSColor
    /// The spinner's colour, which cold takes.
    let coldInk: NSColor

    var body: some View {
        let symbol = SidebarAgentCacheMark.symbolName(state)
        let offsets = cmuxOutlineOffsets(distance: SidebarAgentCacheMark.selectedOutlineDistance)
        ZStack {
            if isSelected, ink != nil {
                ForEach(0..<offsets.count, id: \.self) { index in
                    let offset = offsets[index]
                    CmuxSystemSymbolImage(systemName: symbol, pointSize: pointSize, weight: .regular, tint: Color(nsColor: outlineInk))
                        .offset(x: offset.width, y: offset.height)
                }
            }
            CmuxSystemSymbolImage(systemName: symbol, pointSize: pointSize, weight: .regular, tint: Color(nsColor: ink ?? coldInk))
        }
    }
}
