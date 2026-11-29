import AppKit
import SwiftUI
import Testing
#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.21 (Scenario 229): the row's cache mark. Which pane decides, which panes count, the exact words, the glyph and inks,
/// and the mark on `.9`'s line, through the same seams `.6`'s tests use. The SwiftUI row is held to the same builder
/// (`SidebarAgentMarkTooltip.Texts.cache`) and the same `SidebarAgentCacheMark` rules; a hosted SwiftUI row shows unit tests no
/// accessibility tree, so its drawing is a code read.
@MainActor
@Suite("Sidebar agent cache mark")
struct SidebarAgentCacheMarkTests {
    private let one = UUID(), two = UUID(), three = UUID()
    private let locale = Locale(identifier: "en_US")
    private let zone = TimeZone(identifier: "America/New_York")!
    private let noon = Date(timeIntervalSince1970: 1_780_000_000)

    private func candidate(
        _ panel: UUID, _ state: AgentCacheClockState, waits: Bool = true, lifetime: TimeInterval = 3600, expiresIn seconds: TimeInterval = 600
    ) -> SidebarAgentCacheCandidate {
        SidebarAgentCacheCandidate(panelId: panel, agentKey: "claude_code", waitsForInput: waits, state: state,
                                   expiresAt: noon.addingTimeInterval(seconds), lifetime: lifetime)
    }

    private func clock(
        _ panel: UUID, state: AgentCacheClockState = .orange, lifetime: TimeInterval = 3600, waits: Bool = true
    ) -> AgentCacheClockEntry {
        AgentCacheClockEntry(panelId: panel, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t", waitsForInput: waits,
                             requestStartedAt: noon, lifetime: lifetime, state: state)
    }

    private func time(_ seconds: TimeInterval) -> String {
        SidebarAgentCacheMark.timeText(noon.addingTimeInterval(seconds), locale: locale, timeZone: zone)
    }

    // MARK: Which panes are candidates

    @Test func onlyAWaitingOrIdleClaudePaneWithAClockIsACandidateInPaneOrder() {
        let states = WorkspaceAgentPaneStates(
            entries: [
                WorkspaceAgentPaneState(panelId: one, agentKey: "claude_code", state: .needsInput, usageLimit: false),
                WorkspaceAgentPaneState(panelId: two, agentKey: "claude_code", state: .idle, usageLimit: false),
                WorkspaceAgentPaneState(panelId: three, agentKey: "claude_code", state: .running, usageLimit: false),
                WorkspaceAgentPaneState(panelId: UUID(), agentKey: "codex", state: .needsInput, usageLimit: false),
                WorkspaceAgentPaneState(panelId: UUID(), agentKey: "claude_code", state: .error, usageLimit: false),
            ],
            cacheClocks: [clock(one), clock(two, state: .red, waits: false), clock(three, waits: false)])
        let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true, paneStates: states)
        #expect(lists.cacheCandidates.map(\.panelId) == [one, two])
        #expect(lists.cacheCandidates.map(\.waitsForInput) == [true, false])
        #expect(lists.cacheCandidates.map(\.state) == [.orange, .red])
    }

    /// A relaunch restores no idle lifecycle state, so a replayed finished turn is a pane with a clock and no state at all.
    @Test func aReplayedFinishedTurnIsACandidateWithNoLifecycleStateButAReplayedWaitIsNot() {
        let states = WorkspaceAgentPaneStates(
            entries: [WorkspaceAgentPaneState(panelId: one, agentKey: "claude_code", state: .needsInput, usageLimit: false)],
            cacheClocks: [clock(one), clock(two, waits: false), clock(three, waits: true)])
        let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true, paneStates: states)
        #expect(lists.cacheCandidates.map(\.panelId) == [one, two], "the replayed idle pane two counts, the replayed wait three does not")
    }

    /// A pane that works, stopped on an error, or runs another agent never has a candidate, whatever clock it still holds.
    @Test func anErrorPaneACodexPaneAndARunningPaneNeverHaveACandidate() {
        let error = UUID(), codex = UUID(), running = UUID(), monitoring = UUID()
        let states = WorkspaceAgentPaneStates(
            entries: [
                WorkspaceAgentPaneState(panelId: error, agentKey: "claude_code", state: .error, usageLimit: false),
                WorkspaceAgentPaneState(panelId: codex, agentKey: "codex", state: .needsInput, usageLimit: false),
                WorkspaceAgentPaneState(panelId: running, agentKey: "claude_code", state: .running, usageLimit: false),
                WorkspaceAgentPaneState(panelId: monitoring, agentKey: "claude_code", state: .monitoring, usageLimit: false),
            ],
            cacheClocks: [clock(error), clock(running), clock(monitoring)])
        let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true, paneStates: states)
        #expect(lists.cacheCandidates.isEmpty)
        #expect(SidebarAgentMarkTooltip.cacheText(SidebarAgentCacheMark.shown(lists.cacheCandidates) { _ in true }) == "")
    }

    @Test func theMarkSitsBehindTheHandsSetting() {
        let states = WorkspaceAgentPaneStates(
            entries: [WorkspaceAgentPaneState(panelId: one, agentKey: "claude_code", state: .needsInput, usageLimit: false)],
            cacheClocks: [clock(one)])
        #expect(SidebarAgentActivitySummary.lists(showsNeedsYouMarks: false, showsAgentActivity: true, paneStates: states)
            .cacheCandidates.isEmpty)
    }

    // MARK: The unread boundary

    @Test func aFinishedTurnShowsWhileUnreadAndAWaitShowsEvenWhenRead() {
        let wait = candidate(one, .orange, waits: true)
        let finished = candidate(two, .orange, waits: false)
        #expect(SidebarAgentCacheMark.shown([wait, finished], isUnread: { _ in false }).map(\.panelId) == [one])
        #expect(SidebarAgentCacheMark.shown([wait, finished], isUnread: { _ in true }).map(\.panelId) == [one, two])
        #expect(SidebarAgentCacheMark.shown([wait, finished], isUnread: { $0 == two }).map(\.panelId) == [one, two])
    }

    // MARK: Which pane decides the row

    @Test func redOutranksOrangeOutranksColdAndAllWarmShowsNothing() {
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .red), candidate(two, .cold)]) == .red)
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .cold), candidate(two, .red)]) == .red)
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .orange), candidate(two, .cold)]) == .orange)
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .cold), candidate(two, .cold)]) == .cold)
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .warm), candidate(two, .warm)]) == nil)
        #expect(SidebarAgentCacheMark.rowState(of: [candidate(one, .warm), candidate(two, .cold)]) == .cold)
        #expect(SidebarAgentCacheMark.rowState(of: []) == nil)
    }

    // MARK: The words

    @Test func oneLinePerPaneInPaneOrderWarmOnesIncluded() {
        let lines = SidebarAgentMarkTooltip.cacheLines(
            [candidate(one, .red, expiresIn: 3_600), candidate(two, .cold, expiresIn: -2_400), candidate(three, .warm, expiresIn: 2_400)],
            locale: locale, timeZone: zone)
        #expect(lines == [
            "Claude Code's cache goes cold at \(time(3_600))",
            "Claude Code's cache went cold at \(time(-2_400))",
            "Claude Code's cache goes cold at \(time(2_400))",
        ])
    }

    @Test func aFiveMinuteCacheSaysSoUntilItIsCold() {
        let lines = SidebarAgentMarkTooltip.cacheLines(
            [candidate(one, .orange, lifetime: 300, expiresIn: 200), candidate(two, .cold, lifetime: 300, expiresIn: -10)],
            locale: locale, timeZone: zone)
        #expect(lines == [
            "Claude Code's cache goes cold at \(time(200)) (5-minute cache)",
            "Claude Code's cache went cold at \(time(-10))",
        ])
    }

    @Test func theTimeIsInTheUsersShortFormat() {
        #expect(SidebarAgentCacheMark.timeText(noon, locale: Locale(identifier: "en_US"), timeZone: zone)
            .replacingOccurrences(of: "\u{202F}", with: " ") == "4:26 PM")
        #expect(SidebarAgentCacheMark.timeText(noon, locale: Locale(identifier: "de_DE"), timeZone: zone) == "16:26")
    }

    @Test func nothingShownGivesNoLinesAndNoText() {
        #expect(SidebarAgentMarkTooltip.cacheLines([], locale: locale, timeZone: zone).isEmpty)
        #expect(SidebarAgentMarkTooltip.cacheText([]) == "")
    }

    // MARK: .9's line

    @Test func aCacheMarkBringsTheLineAndReplacesTheIdleWordWithABadgeOnTheRight() {
        let lists = SidebarAgentStateLists(idle: [SidebarAgentStateEntry(statusKey: "claude_code", displayName: "Claude Code",
                                                                         paneCount: 1, usageLimit: false)])
        func line(_ showsCacheMark: Bool) -> (line: Bool, idle: Bool) {
            (SidebarWorkspaceSlotResolution.showsMarkLine(
                agentLists: lists, showsAgentActivity: true, loadingSpinnerPosition: .trailing, notificationBadgePosition: .trailing,
                unreadCount: 1, markedUnread: false, showsCacheMark: showsCacheMark),
             SidebarWorkspaceSlotResolution.showsIdleWord(
                agentLists: lists, showsAgentActivity: true, loadingSpinnerPosition: .trailing, notificationBadgePosition: .trailing,
                unreadCount: 1, markedUnread: false, showsCacheMark: showsCacheMark))
        }
        #expect(line(false) == (true, true), "no cache mark: today's quiet Idle word")
        #expect(line(true) == (true, false), "a cache mark brings the line and replaces Idle")
    }

    @Test func aCacheMarkAloneBringsTheLine() {
        #expect(!SidebarWorkspaceSlotResolution.showsMarkLine(
            agentLists: SidebarAgentStateLists(), showsAgentActivity: false, loadingSpinnerPosition: .trailing,
            notificationBadgePosition: .trailing, unreadCount: 0, markedUnread: false))
        #expect(SidebarWorkspaceSlotResolution.showsMarkLine(
            agentLists: SidebarAgentStateLists(), showsAgentActivity: false, loadingSpinnerPosition: .trailing,
            notificationBadgePosition: .trailing, unreadCount: 0, markedUnread: false, showsCacheMark: true))
    }

    // MARK: The glyphs and inks

    @Test func theGlyphIsTheSandOnTopThenAtTheBottomThenEmpty() {
        #expect(SidebarAgentCacheMark.symbolName(.orange) == "hourglass.tophalf.filled")
        #expect(SidebarAgentCacheMark.symbolName(.red) == "hourglass.bottomhalf.filled")
        #expect(SidebarAgentCacheMark.symbolName(.cold) == "hourglass")
    }

    @Test func theInksAreRender81sAndColdHasNone() throws {
        func hex(_ color: NSColor?) -> String? {
            guard let rgb = color?.usingColorSpace(.sRGB) else { return nil }
            return String(format: "%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                          Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
        }
        #expect(hex(SidebarAgentCacheMark.ink(.orange, colorScheme: .light)) == "E65100")
        #expect(hex(SidebarAgentCacheMark.ink(.red, colorScheme: .light)) == "B71C1C")
        #expect(hex(SidebarAgentCacheMark.ink(.orange, colorScheme: .dark)) == "FB923C")
        #expect(hex(SidebarAgentCacheMark.ink(.red, colorScheme: .dark)) == "EF4444")
        #expect(SidebarAgentCacheMark.ink(.cold, colorScheme: .light) == nil)
        #expect(SidebarAgentCacheMark.ink(.cold, colorScheme: .dark) == nil)
    }

    // MARK: The AppKit cell

    private func cell(
        _ shown: [SidebarAgentCacheCandidate], isActive: Bool = false, dark: Bool = false, hand: Bool = false, triangle: Bool = false
    ) -> (SidebarWorkspaceRowTableCellView, SidebarWorkspaceRowModel) {
        var snapshot = SidebarAppKitRowCellTests.makeModel().snapshot
        snapshot.agentLists.cacheCandidates = shown
        if hand {
            snapshot.agentLists.waiting = [SidebarAgentStateEntry(statusKey: "claude_code", displayName: "Claude Code",
                                                                  paneCount: 1, usageLimit: false)]
        }
        if triangle {
            snapshot.agentLists.error = [SidebarAgentStateEntry(statusKey: "claude_code", displayName: "Claude Code",
                                                                paneCount: 1, usageLimit: false)]
        }
        var model = SidebarAppKitRowCellTests.makeModel(isActive: isActive, colorSchemeIsDark: dark, snapshot: snapshot)
        model.shownCacheCandidates = shown
        let cell = SidebarAppKitRowCellTests.configuredCell(model: model)
        _ = cell.layoutContent(model: model, width: 420, apply: true)
        return (cell, model)
    }

    @Test(arguments: [AgentCacheClockState.orange, .red, .cold])
    func theCellDrawsTheMarkWithTheBuildersTextAsToolTipAndLabel(_ state: AgentCacheClockState) throws {
        let shown = [candidate(one, state, expiresIn: 900)]
        let (cell, model) = cell(shown)
        let mark = try #require(cell.cacheMarkForTesting)
        #expect(!mark.isHidden)
        let words = SidebarAgentMarkTooltip.cacheText(shown)
        #expect(!words.isEmpty)
        #expect(mark.toolTip == words)
        #expect(mark.accessibilityLabel() == words)
        let expected = NSImage(systemSymbolName: SidebarAgentCacheMark.symbolName(state), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: max(10, 12 * model.indicatorScale), weight: .regular))
        let expectedBytes = try #require(expected?.tiffRepresentation, "the expected symbol did not render")
        #expect(try #require(mark.image?.tiffRepresentation) == expectedBytes, "the mark must draw \(SidebarAgentCacheMark.symbolName(state)) at .regular")
    }

    @Test func theCellDrawsNoMarkWhileEveryShownPaneIsWarmOrNothingShows() {
        #expect(cell([]).0.cacheMarkForTesting?.isHidden ?? true)
        #expect(cell([candidate(one, .warm)]).0.cacheMarkForTesting?.isHidden ?? true)
    }

    @Test func orangeAndRedDrawInTheRowsSolvedInkAndColdTakesTheSpinnersGrey() throws {
        func rgb(_ color: NSColor?) -> [Int] {
            guard let c = color?.usingColorSpace(.sRGB) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        // A fill every design ink clears, so the solved ink is the design ink.
        func cellOn(_ hex: String, _ state: AgentCacheClockState, dark: Bool = false) throws -> NSImageView {
            var model = SidebarAppKitRowCellTests.makeModel(colorSchemeIsDark: dark, snapshot: nil)
            model.contrastBackgroundHex = hex
            model.shownCacheCandidates = [candidate(one, state)]
            let cell = SidebarAppKitRowCellTests.configuredCell(model: model)
            return try #require(cell.cacheMarkForTesting)
        }
        let light = try #require(try cellOn("#F3F4F6", .orange).contentTintColor)
        #expect(rgb(light) == rgb(SidebarAgentCacheMark.ink(.orange, colorScheme: .light)))
        let dark = try #require(try cellOn("#31303D", .red, dark: true).contentTintColor)
        #expect(rgb(dark) == rgb(SidebarAgentCacheMark.ink(.red, colorScheme: .dark)))
        let cold = try #require(try cellOn("#F3F4F6", .cold).contentTintColor?.usingColorSpace(.sRGB))
        #expect(abs(cold.redComponent - cold.greenComponent) < 0.02 && abs(cold.greenComponent - cold.blueComponent) < 0.02,
                "cold on an unselected row is the spinner's grey, not orange or red")
    }

    /// Scenario 240's real measure: Tom's Light sidebar fill is `#C0B6CC`, where the design orange reads 1.94:1. The cell draws the
    /// solved ink, so the mark itself clears 3:1 there.
    @Test func onTomsRealLightSidebarTheDrawnOrangeClearsThreeToOne() throws {
        var model = SidebarAppKitRowCellTests.makeModel(colorSchemeIsDark: false)
        model.contrastBackgroundHex = "#C0B6CC"
        model.shownCacheCandidates = [candidate(one, .orange)]
        let cell = SidebarAppKitRowCellTests.configuredCell(model: model)
        let mark = try #require(cell.cacheMarkForTesting)
        let tint = try #require(mark.contentTintColor)
        let fill = try #require(NSColor(hex: "#C0B6CC"))
        #expect(SidebarAgentCacheInkTests.contrast(tint, fill) >= 3, "the drawn orange reads \(SidebarAgentCacheInkTests.contrast(tint, fill)):1")
    }

    @Test func theSelectedRowOutlinesOrangeAndRedByOnePointAndLeavesColdBare() throws {
        for state in [AgentCacheClockState.orange, .red] {
            let outline = try #require(cell([candidate(one, state)], isActive: true).0.cacheMarkOutlineForTesting)
            #expect(!outline.isHidden, "\(state) on the selected row takes the outline")
            let copies = outline.subviews.compactMap { $0 as? NSImageView }
            #expect(copies.count == 8)
        }
        let resting = cell([candidate(one, .red)], isActive: false).0.cacheMarkOutlineForTesting
        #expect(resting?.isHidden ?? true, "no outline off the selected row")
        let cold = cell([candidate(one, .cold)], isActive: true).0.cacheMarkOutlineForTesting
        #expect(cold?.isHidden ?? true, "cold takes the spinner's colour on the selected row, with no outline")
    }

    @Test func theOutlineCopiesSitOnePointOffTheGlyph() {
        let outline = WaitingHandOutlineView(distance: SidebarAgentCacheMark.selectedOutlineDistance, ink: .white)
        outline.frame = NSRect(x: 0, y: 0, width: 12, height: 12)
        outline.layoutSubtreeIfNeeded()
        let offsets = Set(outline.subviews.map { [Int($0.frame.origin.x), Int($0.frame.origin.y)] })
        #expect(offsets == [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, 1], [-1, 1], [1, -1]])
    }

    @Test func theMarkSitsAfterTheHandAndBeforeTheTriangle() throws {
        let (cell, _) = cell([candidate(one, .red)], hand: true, triangle: true)
        let hand = try #require(cell.handForTesting), mark = try #require(cell.cacheMarkForTesting)
        let triangle = try #require(cell.errorTriangleForTesting)
        #expect(hand.frame.maxX <= mark.frame.minX, "the hand first")
        #expect(mark.frame.maxX <= triangle.frame.minX, "then the cache mark, then the triangle")
        #expect(mark.frame.size == triangle.frame.size, "the triangle's size")
    }

    // MARK: The SwiftUI row reads the same builder

    @Test func theSwiftUIRowsTextIsTheBuildersText() {
        let shown = [candidate(one, .red, expiresIn: 3_600), candidate(two, .warm, expiresIn: 2_400)]
        let texts = SidebarAgentMarkTooltip.Texts(SidebarAgentStateLists(), shownCache: shown)
        #expect(texts.cache == SidebarAgentMarkTooltip.cacheText(shown))
        #expect(SidebarAgentMarkTooltip.Texts(SidebarAgentStateLists()).cache.isEmpty)
    }
}


/// cm-128.21 (Scenario 240, the unselected rows): the cache mark's orange and red hold 3:1 over the row's own fill, whatever the
/// sidebar's theme paints, with red darker than orange.
@MainActor
@Suite("Sidebar agent cache mark inks")
struct SidebarAgentCacheInkTests {
    static func pixel(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return NSColor(srgbRed: (rgb.redComponent * 255).rounded() / 255, green: (rgb.greenComponent * 255).rounded() / 255,
                       blue: (rgb.blueComponent * 255).rounded() / 255, alpha: 1)
    }

    static func contrast(_ ink: NSColor, _ fill: NSColor) -> CGFloat {
        cmuxContrastRatio(foreground: pixel(ink), background: pixel(fill))
    }

    private func palette(_ scheme: ColorScheme, selected: Bool = false) -> SidebarWorkspaceRowVisualPalette {
        SidebarWorkspaceRowVisualPalette(isActive: selected, isMultiSelected: false, isHovered: false, isEditing: false,
            customColorHex: nil, colorScheme: scheme, selectionColorHex: nil, notificationBadgeColorHex: nil, attentionTaskStatus: nil)
    }

    private func inks(_ hex: String, _ scheme: ColorScheme) throws -> (orange: NSColor, red: NSColor, fill: NSColor) {
        let fill = try #require(NSColor(hex: hex))
        let palette = palette(scheme)
        let orange = try #require(SidebarAgentCacheMark.rowInk(.orange, colorScheme: scheme, palette: palette, sidebarStandIn: fill))
        let red = try #require(SidebarAgentCacheMark.rowInk(.red, colorScheme: scheme, palette: palette, sidebarStandIn: fill))
        return (orange, red, palette.contrastBackground(sidebarStandIn: fill))
    }

    /// How far apart two inks sit in lightness as 8-bit pixels: `(lighter + 0.05) / (darker + 0.05)`.
    static func apart(_ first: NSColor, _ second: NSColor) -> CGFloat {
        let a = cmuxColorRelativeLuminance(pixel(first)), b = cmuxColorRelativeLuminance(pixel(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `#6B6B6B` in Dark is the fill where the solver blends both inks toward white and orange has to climb past red.
    @Test(arguments: [("#C0B6CC", ColorScheme.light), ("#F3F4F6", .light), ("#31303D", .dark), ("#7A7A7A", .light),
                      ("#8A8A8A", .dark), ("#FFFFFF", .light), ("#000000", .dark), ("#6B6B6B", .dark), ("#4A4A55", .dark)])
    func bothInksClearThreeToOneAsPixelsAndStayApartInLightness(_ hex: String, _ scheme: ColorScheme) throws {
        let (orange, red, fill) = try inks(hex, scheme)
        #expect(Self.contrast(orange, fill) >= 3, "orange on \(hex) reads \(Self.contrast(orange, fill)):1")
        #expect(Self.contrast(red, fill) >= 3, "red on \(hex) reads \(Self.contrast(red, fill)):1")
        #expect(cmuxColorRelativeLuminance(Self.pixel(red)) < cmuxColorRelativeLuminance(Self.pixel(orange)),
                "red must stay darker than orange on \(hex), as pixels")
        #expect(Self.apart(orange, red) >= 1.6, "orange and red are \(Self.apart(orange, red)):1 apart in lightness on \(hex)")
    }

    @Test func aFillTheDesignInksClearLeavesThemUnchanged() throws {
        let (orange, red, _) = try inks("#F3F4F6", .light)
        #expect(orange == SidebarAgentCacheMark.ink(.orange, colorScheme: .light))
        #expect(red == SidebarAgentCacheMark.ink(.red, colorScheme: .light))
    }

    @Test func aMidGreyFillMovesBothInksAndTheDesignOrangeFailsThereFirst() throws {
        let (orange, red, fill) = try inks("#7A7A7A", .light)
        let designOrange = try #require(SidebarAgentCacheMark.ink(.orange, colorScheme: .light))
        let designRed = try #require(SidebarAgentCacheMark.ink(.red, colorScheme: .light))
        #expect(Self.contrast(designOrange, fill) < 3 && Self.contrast(designRed, fill) < 3, "control: both design inks fail here")
        #expect(orange != designOrange && red != designRed)
    }

    @Test func tomsRealLightFillFailsTheDesignOrangeAndPassesTheSolvedOne() throws {
        let fill = try #require(NSColor(hex: "#C0B6CC"))
        let designOrange = try #require(SidebarAgentCacheMark.ink(.orange, colorScheme: .light))
        #expect(Self.contrast(designOrange, fill) < 3, "control: the design orange reads \(Self.contrast(designOrange, fill)):1 on #C0B6CC")
        #expect(try Self.contrast(inks("#C0B6CC", .light).orange, fill) >= 3)
    }

    @Test func theSelectedRowKeepsTheDesignInksAndColdHasNone() throws {
        let fill = try #require(NSColor(hex: "#3B6EA5"))
        let selected = palette(.light, selected: true)
        #expect(SidebarAgentCacheMark.rowInk(.orange, colorScheme: .light, palette: selected, sidebarStandIn: fill)
            == SidebarAgentCacheMark.ink(.orange, colorScheme: .light))
        #expect(SidebarAgentCacheMark.rowInk(.red, colorScheme: .light, palette: selected, sidebarStandIn: fill)
            == SidebarAgentCacheMark.ink(.red, colorScheme: .light))
        #expect(SidebarAgentCacheMark.rowInk(.cold, colorScheme: .light, palette: palette(.light), sidebarStandIn: fill) == nil)
    }

    @Test func theUnreadDotKeepsItsSolverThroughTheSharedFunction() throws {
        let fill = try #require(NSColor(hex: "#C0B6CC"))
        let palette = palette(.light)
        #expect(palette.unreadMarkColor(sidebarStandIn: fill)
            == palette.contrastMarkColor(cmuxAccentNSColor(for: .light), sidebarStandIn: fill))
    }
}
