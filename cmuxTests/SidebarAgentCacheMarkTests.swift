import CmuxAgentJournal
import AppKit
import CmuxAppKitSupportUI
import CmuxNotifications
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
        _ panel: UUID, _ state: AgentCacheClockState, lifetime: TimeInterval = 3600, expiresIn seconds: TimeInterval = 600
    ) -> SidebarAgentCacheCandidate {
        SidebarAgentCacheCandidate(panelId: panel, agentKey: "claude_code", state: state,
                                   expiresAt: noon.addingTimeInterval(seconds), lifetime: lifetime)
    }

    private func clock(
        _ panel: UUID, state: AgentCacheClockState = .orange, lifetime: TimeInterval = 3600, phase: AgentLifecyclePhase = .needsInput
    ) -> AgentCacheClockEntry {
        AgentCacheClockEntry(panelId: panel, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t", phase: phase,
                             requestStartedAt: noon, lifetime: lifetime, state: state)
    }

    /// A row snapshot holding `candidates`: the only place either renderer reads its cache mark from.
    private func snapshot(_ candidates: [SidebarAgentCacheCandidate]) -> SidebarWorkspaceSnapshotBuilder.Snapshot {
        var snapshot = SidebarAppKitRowCellTests.makeModel().snapshot
        snapshot.agentLists.cacheCandidates = candidates
        return snapshot
    }

    private func time(_ seconds: TimeInterval) -> String {
        SidebarAgentCacheMark.timeText(noon.addingTimeInterval(seconds), locale: locale, timeZone: zone)
    }

    // MARK: Which panes are candidates

    /// Scenario 248: a Claude pane with a clock is a candidate in every live phase, `unknown` included (Clear Agent State, Esc, a new
    /// session and a restart of an ended one write it), in pane order: "a stale cache is a stale cache".
    @Test func everyLivePhaseOfAClaudePaneWithAClockIsACandidateInPaneOrder() {
        let phases: [AgentHibernationLifecycleState] = [.needsInput, .idle, .running, .backgroundWorkPending, .monitoring, .error, .unknown]
        let panels = phases.map { _ in UUID() }
        let states = WorkspaceAgentPaneStates(
            entries: zip(panels, phases).map { WorkspaceAgentPaneState(panelId: $0, agentKey: "claude_code", state: $1, usageLimit: false) }
                + [WorkspaceAgentPaneState(panelId: UUID(), agentKey: "codex", state: .needsInput, usageLimit: false)],
            cacheClocks: panels.map { clock($0, phase: .idle) })
        let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true, paneStates: states)
        #expect(lists.cacheCandidates.map(\.panelId) == panels, "a live phase dropped its pane's candidate")
        #expect(lists.cacheCandidates.allSatisfy { $0.state == .orange })
    }

    /// A relaunch restores no idle lifecycle state, so a replayed finished turn is a pane with a clock and no state at all.
    @Test func aReplayedFinishedTurnIsACandidateWithNoLifecycleStateButAReplayedWaitIsNot() {
        let states = WorkspaceAgentPaneStates(
            entries: [WorkspaceAgentPaneState(panelId: one, agentKey: "claude_code", state: .needsInput, usageLimit: false)],
            cacheClocks: [clock(one), clock(two, phase: .idle), clock(three, phase: .needsInput)]
                + [AgentLifecyclePhase.running, .error, .unknown].map { clock(UUID(), phase: $0) })
        let lists = SidebarAgentActivitySummary.lists(showsNeedsYouMarks: true, showsAgentActivity: true, paneStates: states)
        #expect(lists.cacheCandidates.map(\.panelId) == [one, two],
                "with no lifecycle state only a stored idle phase counts (a replayed finished turn): not a wait, work, an error or unknown")
    }

    @Test func theMarkSitsBehindTheHandsSetting() {
        let states = WorkspaceAgentPaneStates(
            entries: [WorkspaceAgentPaneState(panelId: one, agentKey: "claude_code", state: .needsInput, usageLimit: false)],
            cacheClocks: [clock(one)])
        #expect(SidebarAgentActivitySummary.lists(showsNeedsYouMarks: false, showsAgentActivity: true, paneStates: states)
            .cacheCandidates.isEmpty)
    }

    // MARK: No unread boundary (fix pass M, Scenario 246)

    /// Tom, 2026-11-30: "a stale cache is a stale cache". The AppKit row model shows an idle pane's mark whether its turn is read or
    /// not, before and after an unread snapshot lands, and a read pane's cold mark too.
    @Test func aReadIdlePaneShowsItsMarkInTheAppKitRowModelReadOrUnread() {
        let workspaceId = UUID()
        func model(_ state: AgentCacheClockState) -> SidebarWorkspaceRowModel {
            var snapshot = SidebarAppKitRowCellTests.makeModel().snapshot
            snapshot.agentLists.cacheCandidates = [candidate(one, state)]
            return SidebarAppKitRowCellTests.makeModel(workspaceId: workspaceId, snapshot: snapshot)
        }
        func unread(_ panels: [UUID]) -> SidebarUnreadSnapshot {
            let source = SidebarUnreadModel()
            source.apply(
                totalUnreadCount: panels.count,
                summaries: panels.isEmpty ? [:] : [workspaceId: SidebarWorkspaceUnreadSummary(
                    unreadCount: panels.count, latestNotificationText: nil, markedUnread: false)],
                unreadSurfaceKeys: Set(panels.map { SidebarSurfaceUnreadKey(workspaceId: workspaceId, surfaceId: $0) }),
                focusedReadIndicatorByWorkspaceId: [:], manualUnreadWorkspaceIds: [])
            return source.snapshot
        }
        let orange = model(.orange)
        #expect(orange.rebuiltForUnread(unread([one]), showsNotificationMessage: false).cacheMarkState == .orange, "unread")
        #expect(orange.rebuiltForUnread(unread([]), showsNotificationMessage: false).cacheMarkState == .orange,
                "read: the mark went with the notification")
        #expect(orange.rebuiltForUnread(unread([one]), showsNotificationMessage: false)
            .rebuiltForUnread(unread([]), showsNotificationMessage: false).cacheMarkState == .orange, "read after unread")
        #expect(model(.cold).rebuiltForUnread(unread([]), showsNotificationMessage: false).cacheMarkState == .cold,
                "a read pane's cold mark went")
    }

    /// The SwiftUI row reads the same state from its row input, whose snapshot holds the candidates, read or not.
    @Test func aReadIdlePaneShowsItsMarkInTheSwiftUIRow() throws {
        let suite = "SidebarAgentCacheMarkTests.swiftUI.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func row(_ state: AgentCacheClockState) -> TabItemView {
            var snapshot = SidebarAppKitRowCellTests.makeModel().snapshot
            snapshot.agentLists.cacheCandidates = [candidate(one, state)]
            let entrances = WorkspaceStatusEntrancesTests()
            let input = entrances.rowInput(snapshot, settings: SidebarTabItemSettingsSnapshot(defaults: defaults))
            #expect(input.unreadCount == 0, "control: the row is read")
            return TabItemView(snapshot: entrances.rowSnapshot(input),
                               actions: SidebarWorkspaceContextMenuWindowTargetsTests.actions(currentWindowMoveTargets: { [] }))
        }
        let orange = row(.orange)
        #expect(orange.cacheMarkState == .orange, "a read idle pane shows no mark in the SwiftUI row")
        #expect(orange.agentMarkTooltips.cache == SidebarAgentMarkTooltip.cacheText([candidate(one, .orange)]))
        #expect(!orange.agentMarkTooltips.cache.isEmpty)
        #expect(row(.cold).cacheMarkState == .cold)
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
        func cellOn(_ hex: String, _ state: AgentCacheClockState, dark: Bool = false) throws -> NSImageView {
            var model = SidebarAppKitRowCellTests.makeModel(colorSchemeIsDark: dark, snapshot: snapshot([candidate(one, state)]))
            model.contrastBackgroundHex = hex
            let cell = SidebarAppKitRowCellTests.configuredCell(model: model)
            return try #require(cell.cacheMarkForTesting)
        }
        // Light and unselected, the mark is drawn like the hand: the system colour, outlined where it misses 3:1 (below).
        let light = try #require(try cellOn("#F3F4F6", .orange).contentTintColor)
        #expect(rgb(light) == rgb(WindowAppearanceSnapshot.resolvedColor(.systemOrange, for: .light)))
        let dark = try #require(try cellOn("#31303D", .red, dark: true).contentTintColor)
        #expect(rgb(dark) == rgb(SidebarAgentCacheMark.ink(.red, colorScheme: .dark)))
        let cold = try #require(try cellOn("#F3F4F6", .cold).contentTintColor?.usingColorSpace(.sRGB))
        #expect(abs(cold.redComponent - cold.greenComponent) < 0.02 && abs(cold.greenComponent - cold.blueComponent) < 0.02,
                "cold on an unselected row is the spinner's grey, not orange or red")
    }

    // MARK: Light, unselected: drawn like the hand (Tom, Scenario 242, 2026-11-29)

    private func lightCell(on hex: String, _ state: AgentCacheClockState) throws -> SidebarWorkspaceRowTableCellView {
        var model = SidebarAppKitRowCellTests.makeModel(colorSchemeIsDark: false, snapshot: snapshot([candidate(one, state)]))
        model.contrastBackgroundHex = hex
        let cell = SidebarAppKitRowCellTests.configuredCell(model: model)
        _ = cell.layoutContent(model: model, width: 420, apply: true)
        return cell
    }

    private func rgbInts(_ color: NSColor?) -> [Int] {
        guard let c = color?.usingColorSpace(.sRGB) else { return [] }
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    private func system(_ state: AgentCacheClockState) -> NSColor {
        WindowAppearanceSnapshot.resolvedColor(state == .orange ? .systemOrange : .systemRed, for: .light)
    }

    private func solverInk(_ state: AgentCacheClockState, on hex: String) throws -> NSColor {
        let palette = SidebarWorkspaceRowVisualPalette(isActive: false, isMultiSelected: false, isHovered: false, isEditing: false,
            customColorHex: nil, colorScheme: .light, selectionColorHex: nil, notificationBadgeColorHex: nil, attentionTaskStatus: nil)
        let standIn = try #require(NSColor(hex: hex))
        return try #require(SidebarAgentCacheMark.rowInk(state, colorScheme: .light, palette: palette, sidebarStandIn: standIn))
    }

    /// On Tom's real Light sidebar both system colours read under 3:1, so each is drawn with the hand's 0.5-pt outline in the ink the
    /// solver draws (the pair that clears 3:1 and stays 1.6:1 apart).
    @Test(arguments: [AgentCacheClockState.orange, .red])
    func lightUnselectedDrawsTheSystemColourOutlinedInTheSolverInk(_ state: AgentCacheClockState) throws {
        let cell = try lightCell(on: "#C0B6CC", state)
        let mark = try #require(cell.cacheMarkForTesting)
        #expect(rgbInts(mark.contentTintColor) == rgbInts(system(state)), "the fill is the system colour, never adjusted")
        let fill = try #require(NSColor(hex: "#C0B6CC"))
        #expect(SidebarAgentCacheInkTests.contrast(system(state), fill) < 3, "control: the system colour alone misses 3:1 here")
        let outline = try #require(cell.cacheMarkOutlineForTesting)
        #expect(!outline.isHidden, "the system colour misses 3:1, so it takes the outline")
        let copies = outline.subviews.compactMap { $0 as? NSImageView }
        #expect(copies.count == 8)
        let solver = try solverInk(state, on: "#C0B6CC")
        #expect(copies.allSatisfy { rgbInts($0.contentTintColor) == rgbInts(solver) }, "the outline is the solver's ink")
        #expect(SidebarAgentCacheInkTests.contrast(solver, fill) >= 3)
        outline.layoutSubtreeIfNeeded()
        let halfPoints = Set(copies.map { [Int(($0.frame.origin.x * 2).rounded()), Int(($0.frame.origin.y * 2).rounded())] })
        #expect(halfPoints == [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, 1], [-1, 1], [1, -1]], "half a point off the glyph, as the hand's")
    }

    /// One cell serves a row that is selected and then not: its outline moves from the selected row's point back to the hand's half point.
    @Test func aRowThatIsSelectedAndThenNotTakesTheHalfPointOutlineAgain() throws {
        func model(selected: Bool) -> SidebarWorkspaceRowModel {
            var model = SidebarAppKitRowCellTests.makeModel(isActive: selected, colorSchemeIsDark: false, snapshot: snapshot([candidate(one, .orange)]))
            model.contrastBackgroundHex = "#C0B6CC"
            return model
        }
        func halfPointOffsets(_ cell: SidebarWorkspaceRowTableCellView) throws -> Set<[Int]> {
            let outline = try #require(cell.cacheMarkOutlineForTesting)
            outline.layoutSubtreeIfNeeded()
            return Set(outline.subviews.compactMap { $0 as? NSImageView }
                .map { [Int(($0.frame.origin.x * 2).rounded()), Int(($0.frame.origin.y * 2).rounded())] })
        }
        func inks(_ cell: SidebarWorkspaceRowTableCellView) throws -> [[Int]] {
            try #require(cell.cacheMarkOutlineForTesting).subviews.compactMap { $0 as? NSImageView }.map { rgbInts($0.contentTintColor) }
        }
        let selected = model(selected: true)
        let cell = SidebarAppKitRowCellTests.configuredCell(model: selected)
        _ = cell.layoutContent(model: selected, width: 420, apply: true)
        #expect(try halfPointOffsets(cell).contains([2, 0]), "control: the selected row's outline sits a point off")
        let unselected = model(selected: false)
        cell.configure(model: unselected, actions: SidebarAppKitRowCellTests.makeActions(model: unselected),
                       isPointerHovering: false, contextMenuDidOpen: {}, contextMenuDidClose: {})
        _ = cell.layoutContent(model: unselected, width: 420, apply: true)
        #expect(try halfPointOffsets(cell) == [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, 1], [-1, 1], [1, -1]],
                "back to the hand's half point once the row isn't selected")
        let solver = try solverInk(.orange, on: "#C0B6CC")
        #expect(try inks(cell).allSatisfy { $0 == rgbInts(solver) }, "and to the solver's ink")
        cell.configure(model: selected, actions: SidebarAppKitRowCellTests.makeActions(model: selected),
                       isPointerHovering: false, contextMenuDidOpen: {}, contextMenuDidClose: {})
        _ = cell.layoutContent(model: selected, width: 420, apply: true)
        #expect(try halfPointOffsets(cell).contains([2, 0]), "selected again: a point off")
        let textColour = SidebarRowPalette(model: selected).primaryText
        #expect(try inks(cell).allSatisfy { $0 == rgbInts(textColour) }, "selected again: the row's text colour")
    }

    /// Where the system colour already clears 3:1 it is drawn bare: system red on white reads 3.55:1, system orange 2.2:1.
    @Test func aSystemColourThatClearsThreeToOneIsDrawnBareAndOneThatMissesIsOutlined() throws {
        let white = try #require(NSColor(hex: "#FFFFFF"))
        #expect(SidebarAgentCacheInkTests.contrast(system(.red), white) >= 3, "control: red clears 3:1 on white")
        #expect(SidebarAgentCacheInkTests.contrast(system(.orange), white) < 3, "control: orange misses it")
        let red = try lightCell(on: "#FFFFFF", .red)
        #expect(rgbInts(red.cacheMarkForTesting?.contentTintColor) == rgbInts(system(.red)))
        #expect(red.cacheMarkOutlineForTesting?.isHidden ?? true, "a system colour that clears 3:1 needs no outline")
        let orange = try lightCell(on: "#FFFFFF", .orange)
        #expect(rgbInts(orange.cacheMarkForTesting?.contentTintColor) == rgbInts(system(.orange)))
        #expect(orange.cacheMarkOutlineForTesting?.isHidden == false)
    }

    /// Dark and the selected row draw exactly as before: the design inks, with the 1-pt outline in the text colour on the selected row.
    @Test func darkUnselectedKeepsItsInksBareAndTheSelectedRowKeepsItsOutline() throws {
        var model = SidebarAppKitRowCellTests.makeModel(colorSchemeIsDark: true, snapshot: snapshot([candidate(one, .orange)]))
        model.contrastBackgroundHex = "#31303D"
        let dark = SidebarAppKitRowCellTests.configuredCell(model: model)
        #expect(rgbInts(dark.cacheMarkForTesting?.contentTintColor) == rgbInts(SidebarAgentCacheMark.ink(.orange, colorScheme: .dark)))
        #expect(dark.cacheMarkOutlineForTesting?.isHidden ?? true, "Dark unselected has no outline")
        var selectedModel = SidebarAppKitRowCellTests.makeModel(isActive: true, colorSchemeIsDark: false, snapshot: snapshot([candidate(one, .orange)]))
        selectedModel.contrastBackgroundHex = "#C0B6CC"
        let selected = SidebarAppKitRowCellTests.configuredCell(model: selectedModel)
        _ = selected.layoutContent(model: selectedModel, width: 420, apply: true)
        #expect(rgbInts(selected.cacheMarkForTesting?.contentTintColor) == rgbInts(SidebarAgentCacheMark.ink(.orange, colorScheme: .light)),
                "the selected row keeps the design ink")
        let outline = try #require(selected.cacheMarkOutlineForTesting)
        #expect(!outline.isHidden)
        outline.layoutSubtreeIfNeeded()
        let copies = outline.subviews.compactMap { $0 as? NSImageView }
        let halfPoints = Set(copies.map { [Int(($0.frame.origin.x * 2).rounded()), Int(($0.frame.origin.y * 2).rounded())] })
        #expect(halfPoints == [[-2, 0], [2, 0], [0, -2], [0, 2], [-2, -2], [2, 2], [-2, 2], [2, -2]], "one point off the glyph on the selected row")
        let textColour = SidebarRowPalette(model: selectedModel).primaryText
        #expect(copies.allSatisfy { rgbInts($0.contentTintColor) == rgbInts(textColour) }, "the selected row's outline is the row's text colour")
    }

    @Test func theSelectedRowOutlinesOrangeAndRedByOnePointAndLeavesColdBare() throws {
        for state in [AgentCacheClockState.orange, .red] {
            let outline = try #require(cell([candidate(one, state)], isActive: true).0.cacheMarkOutlineForTesting)
            #expect(!outline.isHidden, "\(state) on the selected row takes the outline")
            let copies = outline.subviews.compactMap { $0 as? NSImageView }
            #expect(copies.count == 8)
        }
        let resting = cell([candidate(one, .red)], isActive: false, dark: true).0.cacheMarkOutlineForTesting
        #expect(resting?.isHidden ?? true, "no outline on a Dark unselected row (Light's is the system colour's, tested above)")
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
        var lists = SidebarAgentStateLists()
        lists.cacheCandidates = shown
        let texts = SidebarAgentMarkTooltip.Texts(lists)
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
