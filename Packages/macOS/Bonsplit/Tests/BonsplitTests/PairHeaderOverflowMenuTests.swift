// cmux-rbf #cm-73.30: Scenario 431, each menu item does what its control does.
import AppKit
import Testing
@testable import Bonsplit

@MainActor
@Suite(.serialized)
struct PairHeaderOverflowMenuTests {
    typealias C = PairHeaderControl

    /// What the closures the row hands its controls were called with.
    final class Calls {
        var log: [String] = []
    }

    private func ready(lit: BoardLayoutOrientation? = .horizontal, pin: Bool = true) -> PairBoardControlState {
        .init(litOrientation: lit, pin: pin, boardEnabled: true, pinEnabled: true, unavailableReason: nil)
    }

    private func menu(
        folded: [C], calls: Calls = Calls(), page: PairFigmaPage? = .editor, arrangement: SplitOrientation? = .vertical,
        board: PairBoardControlState? = nil, tooltips: BonsplitConfiguration.SplitButtonTooltips = .init(),
        hasOpen: Bool = true
    ) -> NSMenu {
        let board = board ?? ready()
        return PairHeaderOverflowMenu(
            folded: folded, tooltips: tooltips,
            liveFigmaPage: { page }, liveOrientation: { arrangement }, liveBoardState: { board },
            onOpenInBrowser: hasOpen ? { calls.log.append("open") } : nil,
            onChooseFigmaPage: { calls.log.append("page:\($0)") },
            onChoose: { calls.log.append("arrangement:\($0)") },
            onLayoutBoards: { calls.log.append("boards:\($0)") },
            onTogglePin: { calls.log.append("pin") },
            onEqualize: { calls.log.append("equalize") }
        ).makeMenu()
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    // MARK: Which items, in which order

    @Test func theBoardControlAloneListsItsThreeChoices() {
        #expect(titles(menu(folded: [.boards])) == ["Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip"])
    }

    @Test func boardOpenAndArrangementAreListedInRowOrderWithSeparators() {
        // Folded in the order they fold, listed in the order the row draws them.
        #expect(titles(menu(folded: [.boards, .openInBrowser, .arrangement])) == [
            "Open in Default Browser", "-", "Side by Side", "Stacked", "-",
            "Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip"
        ])
        #expect(titles(menu(folded: [.openInBrowser, .arrangement, .boards])) == [
            "Open in Default Browser", "-", "Side by Side", "Stacked", "-",
            "Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip"
        ])
    }

    @Test func allFiveFoldedListEveryItemAndNeverExit() {
        let all = menu(folded: [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize])
        #expect(titles(all) == [
            "Open in Default Browser", "-", "Preview", "Editor", "-", "Side by Side", "Stacked", "-",
            "Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip", "-", "Equalize Splits"
        ])
        #expect(titles(menu(folded: [.exit])).isEmpty)
    }

    @Test func theEqualizeItemCarriesTheBareNameNotTheShortcut() {
        var tooltips = BonsplitConfiguration.SplitButtonTooltips()
        tooltips.pairEqualize = "Equalize Splits (⌃⌘=)"
        tooltips.pairEqualizeName = "Equalize Splits"
        #expect(titles(menu(folded: [.equalize], tooltips: tooltips)) == ["Equalize Splits"])
    }

    @Test func aRowWithNoOpenButtonLeavesTheOpenItemOut() {
        #expect(titles(menu(folded: [.openInBrowser, .equalize], hasOpen: false)) == ["Equalize Splits"])
    }

    // MARK: Checks

    private func onTitles(_ menu: NSMenu) -> [String] {
        menu.items.filter { $0.state == .on }.map(\.title)
    }

    @Test func aCheckMarksThePageTheArrangementTheLitBoardLayoutAndThePin() {
        let all: [C] = [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize]
        #expect(onTitles(menu(folded: all, page: .editor, arrangement: .vertical, board: ready(lit: .horizontal, pin: true)))
                == ["Editor", "Stacked", "Lay Boards in a Row", "Keep Board Layout on Flip"])
        #expect(onTitles(menu(folded: all, page: .preview, arrangement: .horizontal, board: ready(lit: .vertical, pin: false)))
                == ["Preview", "Side by Side", "Lay Boards in a Column"])
        #expect(onTitles(menu(folded: all, page: nil, arrangement: nil, board: ready(lit: nil, pin: false))).isEmpty)
    }

    // MARK: Greyed items

    @Test func aBusyAgentGreysColumnAndRowAndLeavesThePinWorking() {
        let tooltips = BonsplitConfiguration.SplitButtonTooltips()
        let busy = PairBoardControlState(litOrientation: .vertical, pin: false, boardEnabled: false, pinEnabled: true,
                                         unavailableReason: .busyAgent)
        let items = menu(folded: [.boards], board: busy).items
        #expect(items.map(\.isEnabled) == [false, false, true])
        #expect(items[0].toolTip == tooltips.boardBusy)
        #expect(items[1].toolTip == tooltips.boardBusy)
        #expect(items[2].toolTip == tooltips.boardPin)
    }

    @Test func aDesignNotLinkedToTheAgentGreysAllThree() {
        let tooltips = BonsplitConfiguration.SplitButtonTooltips()
        let items = menu(folded: [.boards], board: PairBoardControlState()).items
        #expect(items.map(\.isEnabled) == [false, false, false])
        #expect(items.map(\.toolTip) == [tooltips.boardUnmatched, tooltips.boardUnmatched, tooltips.boardUnmatched])
        #expect(onTitles(menu(folded: [.boards], board: PairBoardControlState())).isEmpty, "no displayed selection")
    }

    @Test func anEnabledBoardItemNamesItselfInItsTooltip() {
        let items = menu(folded: [.boards]).items
        #expect(items.map(\.isEnabled) == [true, true, true])
        #expect(items.map(\.toolTip) == ["Lay Boards in a Column", "Lay Boards in a Row", "Keep Board Layout on Flip"])
    }

    // MARK: Each item runs its control's closure once, with the right argument, and no other

    /// What the menu does when an enabled item is chosen.
    private func choose(_ item: NSMenuItem) {
        guard item.isEnabled, let action = item.action else { return }
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
    }

    private func perform(
        _ title: String, folded: [C], board: PairBoardControlState? = nil, page: PairFigmaPage? = .editor
    ) throws -> [String] {
        let calls = Calls()
        let menu = menu(folded: folded, calls: calls, page: page, board: board)
        let item = try #require(menu.items.first { $0.title == title }, "no item titled \(title)")
        choose(item)
        return calls.log
    }

    @Test func eachEnabledItemCallsItsControlsClosureOnce() throws {
        let all: [C] = [.openInBrowser, .figmaPage, .arrangement, .boards, .equalize]
        #expect(try perform("Open in Default Browser", folded: all) == ["open"])
        #expect(try perform("Preview", folded: all) == ["page:preview"])
        #expect(try perform("Editor", folded: all, page: .preview) == ["page:editor"])
        #expect(try perform("Side by Side", folded: all) == ["arrangement:horizontal"])
        #expect(try perform("Stacked", folded: all) == ["arrangement:vertical"])
        #expect(try perform("Lay Boards in a Column", folded: all, board: ready(lit: .horizontal)) == ["boards:vertical"])
        #expect(try perform("Lay Boards in a Row", folded: all, board: ready(lit: .vertical)) == ["boards:horizontal"])
        #expect(try perform("Keep Board Layout on Flip", folded: all) == ["pin"])
        #expect(try perform("Equalize Splits", folded: all) == ["equalize"])
    }

    @Test func theCurrentPageDoesNothingAndNoKnownPageGreysBothItems() throws {
        // The segment's rule: choosing the page already showing is not a switch, and with no page known it is off.
        #expect(try perform("Editor", folded: [.figmaPage], page: .editor) == [])
        #expect(try perform("Preview", folded: [.figmaPage], page: .preview) == [])
        #expect(try perform("Preview", folded: [.figmaPage], page: nil) == [])
        #expect(try perform("Editor", folded: [.figmaPage], page: nil) == [])
        #expect(menu(folded: [.figmaPage], page: nil).items.map(\.isEnabled) == [false, false])
        #expect(menu(folded: [.figmaPage], page: .preview).items.map(\.isEnabled) == [true, true])
        #expect(onTitles(menu(folded: [.figmaPage], page: nil)).isEmpty)
    }

    @Test func aPageItemRechecksTheLivePageWhenChosen() throws {
        let calls = Calls()
        var live: PairFigmaPage? = .preview
        let built = PairHeaderOverflowMenu(
            folded: [.figmaPage], tooltips: .init(), liveFigmaPage: { live }, liveOrientation: { nil },
            liveBoardState: { PairBoardControlState() }, onOpenInBrowser: nil,
            onChooseFigmaPage: { calls.log.append("page:\($0)") }, onChoose: { _ in }, onLayoutBoards: { _ in },
            onTogglePin: {}, onEqualize: {}
        ).makeMenu()
        live = .editor  // changed after the menu was built, before the click
        choose(built.items[1])
        #expect(calls.log.isEmpty, "Editor was already showing: \(calls.log)")
        live = nil
        choose(built.items[0])
        #expect(calls.log.isEmpty, "no page is known: \(calls.log)")
    }

    @Test func aBoardLayoutAlreadyLitDoesNothingAsItsSegmentDoesNothing() throws {
        let all: [C] = [.boards]
        #expect(try perform("Lay Boards in a Column", folded: all, board: ready(lit: .vertical)) == [])
        #expect(try perform("Lay Boards in a Row", folded: all, board: ready(lit: .horizontal)) == [])
    }

    @Test func aBoardItemRechecksTheLiveStateWhenChosen() throws {
        // The menu was built while the agent was waiting; by the time of the click it is busy.
        let calls = Calls()
        var live = ready(lit: .horizontal)
        let built = PairHeaderOverflowMenu(
            folded: [.boards], tooltips: .init(), liveFigmaPage: { nil }, liveOrientation: { nil },
            liveBoardState: { live }, onOpenInBrowser: nil, onChooseFigmaPage: { _ in }, onChoose: { _ in },
            onLayoutBoards: { calls.log.append("boards:\($0)") }, onTogglePin: { calls.log.append("pin") }, onEqualize: {}
        ).makeMenu()
        live = PairBoardControlState(litOrientation: .horizontal, pin: true, boardEnabled: false, pinEnabled: false,
                                     unavailableReason: .busyAgent)
        choose(built.items[0])
        choose(built.items[2])
        #expect(calls.log.isEmpty, "\(calls.log)")
    }

    @Test func theMenuReadsTheLiveStateWhenItIsBuilt() {
        var page: PairFigmaPage? = .preview
        let source = PairHeaderOverflowMenu(
            folded: [.figmaPage], tooltips: .init(), liveFigmaPage: { page }, liveOrientation: { nil },
            liveBoardState: { PairBoardControlState() }, onOpenInBrowser: nil, onChooseFigmaPage: { _ in },
            onChoose: { _ in }, onLayoutBoards: { _ in }, onTogglePin: {}, onEqualize: {}
        )
        #expect(onTitles(source.makeMenu()) == ["Preview"])
        page = .editor
        #expect(onTitles(source.makeMenu()) == ["Editor"])
    }
}
