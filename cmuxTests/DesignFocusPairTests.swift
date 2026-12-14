// cmux-rbf #cm-73.2a
import CoreGraphics
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite("DesignFocusPair")
struct DesignFocusPairTests {

    private func makeTab(
        id: UUID = UUID(),
        paneId: UUID,
        isTerminal: Bool,
        isFigma: Bool,
        stableSurfaceId: UUID? = nil,
        owner: UUID? = nil
    ) -> DesignFocusPair.Tab {
        DesignFocusPair.Tab(
            id: id,
            paneId: paneId,
            isTerminal: isTerminal,
            isFigma: isFigma,
            stableSurfaceId: stableSurfaceId,
            ownerTerminalSurfaceId: owner
        )
    }

    private func makePane(
        id: UUID = UUID(),
        frame: CGRect,
        tabs: [DesignFocusPair.Tab],
        selectedTabId: UUID? = nil
    ) -> DesignFocusPair.Pane {
        DesignFocusPair.Pane(
            id: id,
            frame: frame,
            tabs: tabs,
            selectedTabId: selectedTabId ?? tabs.first?.id
        )
    }

    @Test("Refusal: canvas layout returns canvasLayout refusal")
    func canvasLayoutRefusal() {
        let paneId = UUID()
        let tTab = makeTab(paneId: paneId, isTerminal: true, isFigma: false)
        let fTab = makeTab(paneId: paneId, isTerminal: false, isFigma: true)
        let pane = makePane(id: paneId, frame: CGRect(x: 0, y: 0, width: 800, height: 600), tabs: [tTab, fTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: true,
            focusedPaneId: paneId,
            panes: [pane]
        )
        #expect(result == .failure(.canvasLayout))
    }

    @Test("Refusal: no Figma tab in workspace")
    func noFigmaTabRefusal() {
        let paneId = UUID()
        let tTab = makeTab(paneId: paneId, isTerminal: true, isFigma: false)
        let pane = makePane(id: paneId, frame: CGRect(x: 0, y: 0, width: 800, height: 600), tabs: [tTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: paneId,
            panes: [pane]
        )
        #expect(result == .failure(.noPageTab))
    }

    @Test("Refusal: no terminal tab in workspace")
    func noTerminalTabRefusal() {
        let paneId = UUID()
        let fTab = makeTab(paneId: paneId, isTerminal: false, isFigma: true)
        let pane = makePane(id: paneId, frame: CGRect(x: 0, y: 0, width: 800, height: 600), tabs: [fTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: paneId,
            panes: [pane]
        )
        #expect(result == .failure(.noTerminalTab))
    }

    // cmux-rbf #cm-73.2a
    @Test("Orientation entry: 1518x2822 (portrait window) -> below")
    func orientationEntry_1518x2822_below() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 1518, height: 2822)) == .below)
    }

    @Test("Orientation entry: 1272x917 (MacBook full screen) -> beside")
    func orientationEntry_1272x917_beside() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 1272, height: 917)) == .beside)
    }

    @Test("Orientation entry: 1000x1000 (exactly 1.0) -> beside")
    func orientationEntry_1000x1000_beside() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 1000, height: 1000)) == .beside)
    }

    @Test("Orientation entry: 990x1000 -> below")
    func orientationEntry_990x1000_below() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 990, height: 1000)) == .below)
    }

    @Test("Orientation entry: 4880x2850 (5K full) -> beside")
    func orientationEntry_4880x2850_beside() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 4880, height: 2850)) == .beside)
    }

    @Test("Orientation band: from below, 1.05 (1050x1000) stays below")
    func orientationBand_fromBelow_1050x1000_below() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 1050, height: 1000), current: .below) == .below)
    }

    @Test("Orientation band: from below, 1.10 (1100x1000) goes beside")
    func orientationBand_fromBelow_1100x1000_beside() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 1100, height: 1000), current: .below) == .beside)
    }

    @Test("Orientation band: from beside, 0.95 (950x1000) stays beside")
    func orientationBand_fromBeside_950x1000_beside() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 950, height: 1000), current: .beside) == .beside)
    }

    @Test("Orientation band: from beside, 0.89 (890x1000) goes below")
    func orientationBand_fromBeside_890x1000_below() {
        #expect(DesignFocusPair.orientation(areaSize: CGSize(width: 890, height: 1000), current: .beside) == .below)
    }

    @Test("Pick: focused Figma pane wins over other Figma panes")
    func focusedFigmaPaneWins() {
        let figmaPane1Id = UUID()
        let figmaPane2Id = UUID()
        let terminalPaneId = UUID()

        let fTab1 = makeTab(paneId: figmaPane1Id, isTerminal: false, isFigma: true)
        let fTab2 = makeTab(paneId: figmaPane2Id, isTerminal: false, isFigma: true)
        let tTab = makeTab(paneId: terminalPaneId, isTerminal: true, isFigma: false)

        let fPane1 = makePane(id: figmaPane1Id, frame: CGRect(x: 0, y: 0, width: 400, height: 600), tabs: [fTab1])
        let fPane2 = makePane(id: figmaPane2Id, frame: CGRect(x: 400, y: 0, width: 400, height: 600), tabs: [fTab2])
        let tPane = makePane(id: terminalPaneId, frame: CGRect(x: 800, y: 0, width: 400, height: 600), tabs: [tTab])

        // Focus is on figmaPane2
        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: figmaPane2Id,
            panes: [fPane1, fPane2, tPane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.pageTab.id == fTab2.id)
        #expect(selection.terminalTab.id == tTab.id)
    }

    @Test("Pick: Figma pane nearest the focused terminal wins")
    func nearestFigmaPaneToFocusedTerminalWins() {
        let termPaneId = UUID()
        let nearFigmaId = UUID()
        let farFigmaId = UUID()

        let tTab = makeTab(paneId: termPaneId, isTerminal: true, isFigma: false)
        let nearFTab = makeTab(paneId: nearFigmaId, isTerminal: false, isFigma: true)
        let farFTab = makeTab(paneId: farFigmaId, isTerminal: false, isFigma: true)

        let tPane = makePane(id: termPaneId, frame: CGRect(x: 0, y: 0, width: 300, height: 600), tabs: [tTab])
        let nearFPane = makePane(id: nearFigmaId, frame: CGRect(x: 350, y: 0, width: 300, height: 600), tabs: [nearFTab])
        let farFPane = makePane(id: farFigmaId, frame: CGRect(x: 1000, y: 0, width: 300, height: 600), tabs: [farFTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: termPaneId,
            panes: [farFPane, nearFPane, tPane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.pageTab.id == nearFTab.id)
        #expect(selection.terminalTab.id == tTab.id)
    }

    @Test("Pick: terminal nearest the chosen Figma side wins when focus is in Figma")
    func terminalNearestFigmaSideWins() {
        let figmaPaneId = UUID()
        let nearTermId = UUID()
        let farTermId = UUID()

        let fTab = makeTab(paneId: figmaPaneId, isTerminal: false, isFigma: true)
        let nearTTab = makeTab(paneId: nearTermId, isTerminal: true, isFigma: false)
        let farTTab = makeTab(paneId: farTermId, isTerminal: true, isFigma: false)

        let fPane = makePane(id: figmaPaneId, frame: CGRect(x: 0, y: 0, width: 300, height: 600), tabs: [fTab])
        let nearTPane = makePane(id: nearTermId, frame: CGRect(x: 320, y: 0, width: 300, height: 600), tabs: [nearTTab])
        let farTPane = makePane(id: farTermId, frame: CGRect(x: 1200, y: 0, width: 300, height: 600), tabs: [farTTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: figmaPaneId,
            panes: [farTPane, nearTPane, fPane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.pageTab.id == fTab.id)
        #expect(selection.terminalTab.id == nearTTab.id)
    }

    @Test("Pick: both terminal and Figma tab in the same pane")
    func bothTabsInSamePane() {
        let paneId = UUID()
        let tTab = makeTab(paneId: paneId, isTerminal: true, isFigma: false)
        let fTab = makeTab(paneId: paneId, isTerminal: false, isFigma: true)
        let pane = makePane(id: paneId, frame: CGRect(x: 0, y: 0, width: 800, height: 600), tabs: [tTab, fTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: paneId,
            panes: [pane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.terminalTab.id == tTab.id)
        #expect(selection.pageTab.id == fTab.id)
        #expect(selection.terminalTab.paneId == selection.pageTab.paneId)
    }

    @Test("Pick: nearest calculation uses pane frame centres")
    func nearestByFrameCentres() {
        // Pane 1: center (100, 100)
        // Pane 2: center (100, 250), distance to center is 150
        // Pane 3: center (200, 100), distance to center is 100 (closer!)
        let focusId = UUID()
        let closerId = UUID()
        let fartherId = UUID()

        let tTab = makeTab(paneId: focusId, isTerminal: true, isFigma: false)
        let closerFTab = makeTab(paneId: closerId, isTerminal: false, isFigma: true)
        let fartherFTab = makeTab(paneId: fartherId, isTerminal: false, isFigma: true)

        let tPane = makePane(id: focusId, frame: CGRect(x: 50, y: 50, width: 100, height: 100), tabs: [tTab])
        let closerFPane = makePane(id: closerId, frame: CGRect(x: 150, y: 50, width: 100, height: 100), tabs: [closerFTab])
        let fartherFPane = makePane(id: fartherId, frame: CGRect(x: 50, y: 200, width: 100, height: 100), tabs: [fartherFTab])

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: focusId,
            panes: [fartherFPane, closerFPane, tPane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.pageTab.id == closerFTab.id)
    }

    @Test("Pick: focus on pane holding [Figma (selected), shell] picks the shell in the same pane (distance 0)")
    func figmaSelectedInMixedPanePicksSamePaneShell() {
        let mixedPaneId = UUID()
        let separateTerminalPaneId = UUID()

        let fTab = makeTab(paneId: mixedPaneId, isTerminal: false, isFigma: true)
        let sTab = makeTab(paneId: mixedPaneId, isTerminal: true, isFigma: false)
        let tTab = makeTab(paneId: separateTerminalPaneId, isTerminal: true, isFigma: false)

        let mixedPane = makePane(
            id: mixedPaneId,
            frame: CGRect(x: 0, y: 0, width: 400, height: 600),
            tabs: [fTab, sTab],
            selectedTabId: fTab.id
        )
        let tPane = makePane(
            id: separateTerminalPaneId,
            frame: CGRect(x: 400, y: 0, width: 400, height: 600),
            tabs: [tTab],
            selectedTabId: tTab.id
        )

        let result = DesignFocusPair.pick(
            isCanvasLayout: false,
            focusedPaneId: mixedPaneId,
            panes: [mixedPane, tPane]
        )

        guard case .success(let selection) = result else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(selection.pageTab.id == fTab.id)
        #expect(selection.terminalTab.id == sTab.id)
        #expect(selection.terminalTab.paneId == mixedPaneId)
    }

    // MARK: - cm-73.45: the owner, then the terminal Tom was last in (Scenario 273)

    /// Three panes left to right: agent A, free terminal B (the nearest to F), Figma F.
    /// `owner` is what F's tab names; `aBehind` puts A behind another tab in its pane.
    private struct Row {
        let panes: [DesignFocusPair.Pane]
        let a: DesignFocusPair.Tab
        let b: DesignFocusPair.Tab
        let f: DesignFocusPair.Tab
        let aPane: UUID
        let bPane: UUID
        let fPane: UUID
        let aStable: UUID
    }

    private func row(owner: UUID?, aBehind: Bool = false, withTerminals: Bool = true, ownerIsA: Bool = false) -> Row {
        let aPane = UUID(), bPane = UUID(), fPane = UUID()
        let aStable = UUID(), bStable = UUID()
        let a = makeTab(paneId: aPane, isTerminal: true, isFigma: false, stableSurfaceId: aStable)
        let b = makeTab(paneId: bPane, isTerminal: true, isFigma: false, stableSurfaceId: bStable)
        let f = makeTab(paneId: fPane, isTerminal: false, isFigma: true, owner: ownerIsA ? aStable : owner)
        var aTabs = [a]
        var aSelected = a.id
        if aBehind {
            let front = makeTab(paneId: aPane, isTerminal: true, isFigma: false, stableSurfaceId: UUID())
            aTabs = [a, front]
            aSelected = front.id
        }
        let panes = [
            makePane(id: aPane, frame: CGRect(x: 0, y: 0, width: 300, height: 600), tabs: aTabs, selectedTabId: aSelected),
            makePane(id: bPane, frame: CGRect(x: 300, y: 0, width: 300, height: 600), tabs: [b]),
            makePane(id: fPane, frame: CGRect(x: 600, y: 0, width: 300, height: 600), tabs: [f])
        ]
        return Row(panes: panes, a: a, b: b, f: f, aPane: aPane, bPane: bPane, fPane: fPane, aStable: aStable)
    }

    private func picked(
        _ r: Row, focused: UUID, last: UUID? = nil
    ) -> (terminal: UUID, rule: DesignFocusPair.TerminalRule)? {
        guard case .success(let picked) = DesignFocusPair.pickWithRule(
            isCanvasLayout: false, focusedPaneId: focused, panes: r.panes, lastTerminalTabId: last
        ) else { return nil }
        return (picked.selection.terminalTab.id, picked.rule)
    }

    @Test("273 (1) keyboard in F, F owned by A: A's tab, though B is nearer")
    func ownerBeatsNearest() {
        let r = row(owner: nil, ownerIsA: true)
        let result = picked(r, focused: r.fPane)
        #expect(result?.terminal == r.a.id)
        #expect(result?.rule == .owner)
    }

    @Test("273 (2) keyboard in B, F owned by A: B, as today")
    func focusedTerminalBeatsOwner() {
        let r = row(owner: nil, ownerIsA: true)
        let result = picked(r, focused: r.bPane)
        #expect(result?.terminal == r.b.id)
        #expect(result?.rule == .focused)
    }

    @Test("273 (3) F owned by A, A a background tab behind another tab in its pane: A's tab, not that pane's selected tab")
    func ownerInABackgroundTab() {
        let r = row(owner: nil, aBehind: true, ownerIsA: true)
        let result = picked(r, focused: r.fPane)
        #expect(result?.terminal == r.a.id)
        #expect(result?.rule == .owner)
    }

    @Test("273 (4) F's owner matches no tab, last terminal A: A")
    func staleOwnerFallsToLast() {
        let r = row(owner: UUID())
        let result = picked(r, focused: r.fPane, last: r.a.id)
        #expect(result?.terminal == r.a.id)
        #expect(result?.rule == .last)
    }

    @Test("273 (5) no owner, last A, which is not the nearest: A")
    func lastBeatsNearest() {
        let r = row(owner: nil)
        let result = picked(r, focused: r.fPane, last: r.a.id)
        #expect(result?.terminal == r.a.id)
        #expect(result?.rule == .last)
    }

    @Test("273 (6) no owner, no last: B, the nearest, as today")
    func nothingNamedPairsTheNearest() {
        let r = row(owner: nil)
        let result = picked(r, focused: r.fPane)
        #expect(result?.terminal == r.b.id)
        #expect(result?.rule == .nearest)
    }

    @Test("273 (7) owner and last both stale: the nearest")
    func staleOwnerAndLastFallToNearest() {
        let r = row(owner: UUID())
        let result = picked(r, focused: r.fPane, last: UUID())
        #expect(result?.terminal == r.b.id)
        #expect(result?.rule == .nearest)
    }

    @Test("273 (8) A and F in one pane, F owned by A: A")
    func ownerInTheFigmaPanesOwnPane() {
        let shared = UUID(), bPane = UUID()
        let aStable = UUID()
        let a = makeTab(paneId: shared, isTerminal: true, isFigma: false, stableSurfaceId: aStable)
        let f = makeTab(paneId: shared, isTerminal: false, isFigma: true, owner: aStable)
        let b = makeTab(paneId: bPane, isTerminal: true, isFigma: false, stableSurfaceId: UUID())
        let panes = [
            makePane(id: shared, frame: CGRect(x: 0, y: 0, width: 400, height: 600), tabs: [a, f], selectedTabId: f.id),
            makePane(id: bPane, frame: CGRect(x: 400, y: 0, width: 400, height: 600), tabs: [b])
        ]
        guard case .success(let picked) = DesignFocusPair.pickWithRule(
            isCanvasLayout: false, focusedPaneId: shared, panes: panes
        ) else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(picked.selection.terminalTab.id == a.id)
        #expect(picked.selection.terminalTab.paneId == shared)
        #expect(picked.rule == .owner)
    }

    @Test("273 (9) canvas layout, and no terminal, still refuse, owner and last or not")
    func refusalsAreUnchanged() {
        let r = row(owner: nil, ownerIsA: true)
        #expect(DesignFocusPair.pick(isCanvasLayout: true, focusedPaneId: r.fPane, panes: r.panes, lastTerminalTabId: r.a.id)
            == .failure(.canvasLayout))
        let onlyFigma = [r.panes[2]]
        #expect(DesignFocusPair.pick(isCanvasLayout: false, focusedPaneId: r.fPane, panes: onlyFigma, lastTerminalTabId: r.a.id)
            == .failure(.noTerminalTab))
    }

    @Test("a terminal tab that is not a terminal never matches an owner, even with the same stable id")
    func ownerMustBeATerminalTab() {
        let r = row(owner: nil, ownerIsA: true)
        // F's own stable id equal to the owner must not make the Figma tab the terminal side.
        let fPane = r.panes[2]
        let f2 = makeTab(id: r.f.id, paneId: r.fPane, isTerminal: false, isFigma: true, stableSurfaceId: r.aStable, owner: r.aStable)
        let panes = [r.panes[0], r.panes[1], makePane(id: fPane.id, frame: fPane.frame, tabs: [f2])]
        guard case .success(let picked) = DesignFocusPair.pickWithRule(isCanvasLayout: false, focusedPaneId: r.fPane, panes: panes) else {
            Issue.record("Expected successful selection")
            return
        }
        #expect(picked.selection.terminalTab.isTerminal)
        #expect(picked.selection.terminalTab.id == r.a.id)
    }
}

// cmux-rbf #cm-126.12: the picker chooses an outie too (Scenario 171, cases (a) to (m)).
extension DesignFocusPairTests {

    private func term(_ pane: UUID, stable: UUID = UUID()) -> DesignFocusPair.Tab {
        DesignFocusPair.Tab(id: UUID(), paneId: pane, isTerminal: true, isFigma: false, stableSurfaceId: stable)
    }

    private func outie(_ pane: UUID, owner: UUID?, lastIn: TimeInterval? = nil) -> DesignFocusPair.Tab {
        DesignFocusPair.Tab(
            id: UUID(), paneId: pane, isTerminal: false, isFigma: false, isAgentPane: true,
            ownerTerminalSurfaceId: owner, lastInAt: lastIn
        )
    }

    private func board(_ pane: UUID, owner: UUID? = nil, lastIn: TimeInterval? = nil) -> DesignFocusPair.Tab {
        DesignFocusPair.Tab(
            id: UUID(), paneId: pane, isTerminal: false, isFigma: true,
            ownerTerminalSurfaceId: owner, lastInAt: lastIn
        )
    }

    private func plain(_ pane: UUID) -> DesignFocusPair.Tab {
        DesignFocusPair.Tab(id: UUID(), paneId: pane, isTerminal: false, isFigma: false)
    }

    /// A pane in column `x`, 100 wide, in pane order as given.
    private func column(_ x: Int, _ id: UUID, _ tabs: [DesignFocusPair.Tab], selected: DesignFocusPair.Tab? = nil) -> DesignFocusPair.Pane {
        DesignFocusPair.Pane(
            id: id,
            frame: CGRect(x: x * 100, y: 0, width: 100, height: 100),
            tabs: tabs,
            selectedTabId: (selected ?? tabs.first)?.id
        )
    }

    private func pick(
        focused: UUID?, _ panes: [DesignFocusPair.Pane], last: UUID? = nil
    ) -> Result<(selection: DesignFocusPair.Selection, rule: DesignFocusPair.TerminalRule), DesignFocusPair.Refusal> {
        DesignFocusPair.pickWithRule(isCanvasLayout: false, focusedPaneId: focused, panes: panes, lastTerminalTabId: last)
    }

    @Test("171 (a) focus in an outie: that outie and its own terminal, even with a nearer terminal and a Figma pane")
    func s171a_focusInAnOutiePicksItAndItsTerminal() throws {
        let a = UUID(), b = UUID()
        let (pA, pB, pF, pO) = (UUID(), UUID(), UUID(), UUID())
        let tA = term(pA, stable: a), tB = term(pB, stable: b)
        let f = board(pF), o = outie(pO, owner: a)
        let panes = [column(0, pA, [tA]), column(2, pF, [f]), column(3, pB, [tB]), column(4, pO, [o])]

        let picked = try pick(focused: pO, panes).get()

        #expect(picked.selection.pageTab.id == o.id)
        #expect(picked.selection.terminalTab.id == tA.id)
        #expect(picked.rule == .owner)
    }

    @Test("171 (b) focus in a Figma pane: that pane, even when the outie was used later")
    func s171b_focusInAFigmaPaneWinsOverALaterOutie() throws {
        let a = UUID()
        let (pT, pO, pF) = (UUID(), UUID(), UUID())
        let t = term(pT, stable: a), o = outie(pO, owner: a, lastIn: 100), f = board(pF, owner: a, lastIn: 1)
        let panes = [column(0, pT, [t]), column(1, pO, [o]), column(2, pF, [f])]

        let picked = try pick(focused: pF, panes).get()

        #expect(picked.selection.pageTab.id == f.id)
    }

    @Test("171 (c) from a terminal with both: the later last-in time wins, each way round")
    func s171c_laterLastInWinsEachWay() throws {
        let a = UUID()
        for (outieAt, boardAt, winner) in [(10.0, 5.0, "outie"), (5.0, 10.0, "board")] {
            let (pT, pO, pF) = (UUID(), UUID(), UUID())
            let t = term(pT, stable: a), o = outie(pO, owner: a, lastIn: outieAt), f = board(pF, owner: a, lastIn: boardAt)
            // The Figma pane is the nearer, so only the time can pick the outie.
            let panes = [column(0, pT, [t]), column(1, pF, [f]), column(5, pO, [o])]

            let picked = try pick(focused: pT, panes).get()

            #expect(picked.selection.pageTab.id == (winner == "outie" ? o.id : f.id), "winner should be the \(winner)")
            #expect(picked.selection.terminalTab.id == t.id)
        }
    }

    @Test("171 (d) none has a last-in time: the nearest wins, and Figma wins a tie")
    func s171d_nearestWinsAndFigmaWinsATie() throws {
        let a = UUID()
        do { // the outie is nearer
            let (pT, pO, pF) = (UUID(), UUID(), UUID())
            let t = term(pT, stable: a), o = outie(pO, owner: a), f = board(pF, owner: a)
            let picked = try pick(focused: pT, [column(0, pT, [t]), column(1, pO, [o]), column(4, pF, [f])]).get()
            #expect(picked.selection.pageTab.id == o.id)
        }
        do { // the board is nearer
            let (pT, pO, pF) = (UUID(), UUID(), UUID())
            let t = term(pT, stable: a), o = outie(pO, owner: a), f = board(pF, owner: a)
            let picked = try pick(focused: pT, [column(0, pT, [t]), column(1, pF, [f]), column(4, pO, [o])]).get()
            #expect(picked.selection.pageTab.id == f.id)
        }
        do { // the same distance either side of the terminal
            let (pT, pO, pF) = (UUID(), UUID(), UUID())
            let t = term(pT, stable: a), o = outie(pO, owner: a), f = board(pF, owner: a)
            let picked = try pick(focused: pT, [column(1, pO, [o]), column(2, pT, [t]), column(3, pF, [f])]).get()
            #expect(picked.selection.pageTab.id == f.id, "a tie went to the outie")
        }
    }

    @Test("171 (e) two agents each with an outie and a board, B's board nearer: from A's terminal never B's")
    func s171e_anotherAgentsPagesNeverWin() throws {
        let a = UUID(), b = UUID()
        for (outieAt, boardAt) in [(nil, 10.0), (10.0, nil), (nil, nil)] as [(TimeInterval?, TimeInterval?)] {
            let (pA, pB, pOA, pFA, pOB, pFB) = (UUID(), UUID(), UUID(), UUID(), UUID(), UUID())
            let tA = term(pA, stable: a), tB = term(pB, stable: b)
            let oA = outie(pOA, owner: a, lastIn: outieAt), fA = board(pFA, owner: a, lastIn: boardAt)
            let oB = outie(pOB, owner: b, lastIn: 999), fB = board(pFB, owner: b, lastIn: 999)
            let panes = [
                column(0, pA, [tA]), column(1, pFB, [fB]), column(2, pOB, [oB]), column(3, pB, [tB]),
                column(8, pOA, [oA]), column(9, pFA, [fA])
            ]

            let picked = try pick(focused: pA, panes).get()

            // With no time at all, the nearest of A's own two is the outie.
            let expected = boardAt != nil ? fA.id : oA.id
            #expect(picked.selection.pageTab.id == expected, "last in: outie \(String(describing: outieAt)), board \(String(describing: boardAt))")
            #expect(picked.selection.terminalTab.id == tA.id)
        }
    }

    @Test("171 (f) one agent with two boards and an outie: the one of the three he was last in, the farther board included")
    func s171f_theFartherBoardCanWin() throws {
        let a = UUID()
        let (pT, pO, pF1, pF2) = (UUID(), UUID(), UUID(), UUID())
        let t = term(pT, stable: a), o = outie(pO, owner: a, lastIn: 5)
        let f1 = board(pF1, owner: a, lastIn: 6), f2 = board(pF2, owner: a, lastIn: 7)
        let panes = [column(0, pT, [t]), column(1, pO, [o]), column(2, pF1, [f1]), column(9, pF2, [f2])]

        let picked = try pick(focused: pT, panes).get()

        #expect(picked.selection.pageTab.id == f2.id)
    }

    @Test("171 (g) a board nobody owns can win")
    func s171g_aBoardNobodyOwnsCanWin() throws {
        let a = UUID()
        let (pT, pO, pF) = (UUID(), UUID(), UUID())
        let t = term(pT, stable: a), o = outie(pO, owner: a, lastIn: 1), f = board(pF, owner: nil, lastIn: 2)
        let panes = [column(0, pT, [t]), column(1, pO, [o]), column(6, pF, [f])]

        let picked = try pick(focused: pT, panes).get()

        #expect(picked.selection.pageTab.id == f.id)
    }

    @Test("171 (h) from a terminal with no outie, another agent's outie is never picked: no page, so a refusal")
    func s171h_anotherAgentsOutieIsNeverPicked() {
        let a = UUID(), b = UUID()
        let (pA, pB, pO) = (UUID(), UUID(), UUID())
        let tA = term(pA, stable: a), tB = term(pB, stable: b), oB = outie(pO, owner: b, lastIn: 50)

        let result = pick(focused: pA, [column(0, pA, [tA]), column(1, pO, [oB]), column(2, pB, [tB])])

        #expect(result.isFailure(.noPageTab), "got \(result)")
    }

    @Test("171 (i) two outies of one terminal: the first in pane order, whatever their times")
    func s171i_theFirstOutieInPaneOrder() throws {
        let a = UUID()
        let (pT, pO1, pO2) = (UUID(), UUID(), UUID())
        let t = term(pT, stable: a), o1 = outie(pO1, owner: a, lastIn: 1), o2 = outie(pO2, owner: a, lastIn: 100)

        let picked = try pick(focused: pT, [column(0, pT, [t]), column(1, pO1, [o1]), column(2, pO2, [o2])]).get()

        #expect(picked.selection.pageTab.id == o1.id)
    }

    @Test("171 (j) an outie whose terminal closed, focused: the terminal he was last in, else the nearest")
    func s171j_anOutieWhoseTerminalClosed() throws {
        let gone = UUID()
        let (pT1, pT2, pO) = (UUID(), UUID(), UUID())
        let t1 = term(pT1), t2 = term(pT2), o = outie(pO, owner: gone)
        let panes = [column(0, pT1, [t1]), column(5, pT2, [t2]), column(6, pO, [o])]

        let withLast = try pick(focused: pO, panes, last: t1.id).get()
        #expect(withLast.selection.pageTab.id == o.id)
        #expect(withLast.selection.terminalTab.id == t1.id)
        #expect(withLast.rule == .last)

        let none = try pick(focused: pO, panes).get()
        #expect(none.selection.terminalTab.id == t2.id)
        #expect(none.rule == .nearest)
    }

    @Test("171 (k) from a notes pane: the latest last-in time among every outie and board, else the nearest, with that outie's own terminal")
    func s171k_fromANotesPane() throws {
        let a = UUID(), b = UUID()
        let (pN, pA, pOA, pB, pOB) = (UUID(), UUID(), UUID(), UUID(), UUID())
        let notes = plain(pN)
        let tA = term(pA, stable: a), tB = term(pB, stable: b)
        for (atA, atB) in [(nil, 9.0), (9.0, nil), (nil, nil)] as [(TimeInterval?, TimeInterval?)] {
            let oA = outie(pOA, owner: a, lastIn: atA), oB = outie(pOB, owner: b, lastIn: atB)
            let panes = [column(0, pN, [notes]), column(1, pOA, [oA]), column(2, pA, [tA]), column(5, pOB, [oB]), column(6, pB, [tB])]

            let picked = try pick(focused: pN, panes).get()

            let expectOutie = atB != nil ? oB : oA
            #expect(picked.selection.pageTab.id == expectOutie.id, "times \(String(describing: atA)) / \(String(describing: atB))")
            #expect(picked.selection.terminalTab.id == (expectOutie.id == oB.id ? tB.id : tA.id))
        }
    }

    @Test("171 from a notes pane, an outie whose terminal closed is never picked, however near and late")
    func s171_aClosedTerminalsOutieIsNotPickedFromANotesPane() throws {
        let a = UUID(), gone = UUID()
        let (pN, pGone, pA, pOA) = (UUID(), UUID(), UUID(), UUID())
        let notes = plain(pN), orphan = outie(pGone, owner: gone, lastIn: 99)
        let tA = term(pA, stable: a), oA = outie(pOA, owner: a, lastIn: 1)
        let panes = [column(0, pN, [notes]), column(1, pGone, [orphan]), column(5, pOA, [oA]), column(6, pA, [tA])]

        let picked = try pick(focused: pN, panes).get()

        #expect(picked.selection.pageTab.id == oA.id, "the outie of a closed terminal was picked")
        #expect(picked.selection.terminalTab.id == tA.id)
    }

    @Test("171 (l) an outie as a tab behind its terminal, and nothing focused, each give an answer")
    func s171l_anOutieBehindItsTerminal() throws {
        let a = UUID()
        let pP = UUID()
        let t = term(pP, stable: a), o = outie(pP, owner: a)
        let pane = column(0, pP, [t, o], selected: t)

        for focused in [pP, nil] as [UUID?] {
            let picked = try pick(focused: focused, [pane]).get()
            #expect(picked.selection.pageTab.id == o.id, "focused: \(String(describing: focused))")
            #expect(picked.selection.terminalTab.id == t.id)
        }
    }

    @Test("171 (m) with no outie anywhere, a Figma pair is chosen as before: focus, owner, last terminal, nearest, another agent's board too")
    func s171m_noOutieChangesNothing() throws {
        let a = UUID(), b = UUID()
        let (pA, pB, pF1, pF2) = (UUID(), UUID(), UUID(), UUID())
        let tA = term(pA, stable: a), tB = term(pB, stable: b)
        let f1 = board(pF1, owner: b), f2 = board(pF2, owner: nil)
        let panes = [column(0, pA, [tA]), column(1, pF1, [f1]), column(2, pB, [tB]), column(3, pF2, [f2])]

        // From A's terminal the nearest board wins, though B owns it: today's rule, which has no outie to protect.
        let fromTerminal = try pick(focused: pA, panes).get()
        #expect(fromTerminal.selection.pageTab.id == f1.id)
        #expect(fromTerminal.selection.terminalTab.id == tA.id)
        #expect(fromTerminal.rule == .focused)
        // From a focused board: that board, and its owner's terminal.
        let fromBoard = try pick(focused: pF1, panes).get()
        #expect(fromBoard.selection.pageTab.id == f1.id)
        #expect(fromBoard.selection.terminalTab.id == tB.id)
        #expect(fromBoard.rule == .owner)
        // An unowned board takes the terminal he was last in.
        let unowned = try pick(focused: pF2, panes, last: tA.id).get()
        #expect(unowned.selection.terminalTab.id == tA.id)
        #expect(unowned.rule == .last)
        // Nothing focused: the first board in pane order.
        let nothing = try pick(focused: nil, panes).get()
        #expect(nothing.selection.pageTab.id == f1.id)
    }
}

extension DesignFocusPairTests {

    @Test("171 with nothing focused and no last-in time, the first pane's candidates compete and Figma wins there")
    func s171_noFocusFigmaWinsInTheFirstPane() throws {
        let a = UUID()
        let pP = UUID(), pO = UUID()
        let t = term(pP, stable: a), o = outie(pP, owner: a), f = board(pP, owner: a)
        let far = outie(pO, owner: a)
        // The Agent Pane is listed before the Figma tab in the first pane; a farther pane holds another Agent Pane.
        let panes = [column(0, pP, [t, o, f], selected: t), column(5, pO, [far])]

        let picked = try pick(focused: nil, panes).get()

        #expect(picked.selection.pageTab.id == f.id, "the Agent Pane beat Figma in the first pane")
    }

    @Test("171 with no last-in times, the nearest pane's selected Figma tab wins over a farther Agent Pane")
    func s171_theNearestPanesSelectedFigmaTabWins() throws {
        let a = UUID()
        let (pT, pF, pO) = (UUID(), UUID(), UUID())
        let t = term(pT, stable: a), f1 = board(pF, owner: a), f2 = board(pF, owner: a), o = outie(pO, owner: a)
        let panes = [column(0, pT, [t]), column(1, pF, [f1, f2], selected: f2), column(9, pO, [o])]

        let picked = try pick(focused: pT, panes).get()

        #expect(picked.selection.pageTab.id == f2.id)
    }
}

private extension Result {
    /// Whether this is a failure carrying `error`.
    func isFailure(_ error: Failure) -> Bool where Failure: Equatable {
        if case .failure(let e) = self { return e == error }
        return false
    }
}
