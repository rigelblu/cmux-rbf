// cmux-rbf #cm-73.30
import AppKit

/// The menu behind `…`: the hover row's folded controls, each item running the closure its control runs.
@MainActor
final class PairHeaderOverflowMenu: NSObject {
    let folded: [PairHeaderControl]
    let tooltips: BonsplitConfiguration.SplitButtonTooltips
    let liveFigmaPage: () -> PairFigmaPage?
    let liveOrientation: () -> SplitOrientation?
    let liveBoardState: () -> PairBoardControlState
    let onOpenInBrowser: (() -> Void)?
    let onChooseFigmaPage: (PairFigmaPage) -> Void
    let onChoose: (SplitOrientation) -> Void
    let onLayoutBoards: (BoardLayoutOrientation) -> Void
    let onTogglePin: () -> Void
    let onEqualize: () -> Void

    init(
        folded: [PairHeaderControl],
        tooltips: BonsplitConfiguration.SplitButtonTooltips,
        liveFigmaPage: @escaping () -> PairFigmaPage?,
        liveOrientation: @escaping () -> SplitOrientation?,
        liveBoardState: @escaping () -> PairBoardControlState,
        onOpenInBrowser: (() -> Void)?,
        onChooseFigmaPage: @escaping (PairFigmaPage) -> Void,
        onChoose: @escaping (SplitOrientation) -> Void,
        onLayoutBoards: @escaping (BoardLayoutOrientation) -> Void,
        onTogglePin: @escaping () -> Void,
        onEqualize: @escaping () -> Void
    ) {
        self.folded = folded
        self.tooltips = tooltips
        self.liveFigmaPage = liveFigmaPage
        self.liveOrientation = liveOrientation
        self.liveBoardState = liveBoardState
        self.onOpenInBrowser = onOpenInBrowser
        self.onChooseFigmaPage = onChooseFigmaPage
        self.onChoose = onChoose
        self.onLayoutBoards = onLayoutBoards
        self.onTogglePin = onTogglePin
        self.onEqualize = onEqualize
    }

    /// The items, built from the state as it is now.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var first = true
        // Row order, whatever order the caller folded them in.
        for control in PairHeaderControl.allCases where folded.contains(control) {
            let items = items(for: control)
            guard !items.isEmpty else { continue }
            if !first { menu.addItem(.separator()) }
            first = false
            items.forEach(menu.addItem)
        }
        return menu
    }

    /// Pops the menu just below the button's bottom-left corner; returns when it closes.
    func popUp(below button: NSView) {
        let origin = NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
        makeMenu().popUp(positioning: nil, at: origin, in: button)
    }

    // MARK: Items

    private func items(for control: PairHeaderControl) -> [NSMenuItem] {
        switch control {
        case .openInBrowser:
            guard let onOpenInBrowser else { return [] }
            return [item(tooltips.pairOpenInBrowser) { onOpenInBrowser() }]
        case .figmaPage:
            let current = liveFigmaPage()
            // The segment's own rule: off while no page is known, and the page already showing does nothing.
            func page(_ title: String, _ page: PairFigmaPage) -> NSMenuItem {
                item(title, on: current == page, enabled: current != nil) { [liveFigmaPage, onChooseFigmaPage] in
                    if let showing = liveFigmaPage(), showing != page { onChooseFigmaPage(page) }
                }
            }
            return [page(tooltips.figmaPreview, .preview), page(tooltips.figmaEditor, .editor)]
        case .arrangement:
            let current = liveOrientation()
            return [
                item(tooltips.pairSideBySide, on: current == .horizontal) { [onChoose] in onChoose(.horizontal) },
                item(tooltips.pairStacked, on: current == .vertical) { [onChoose] in onChoose(.vertical) }
            ]
        case .boards:
            return boardItems()
        case .equalize:
            return [item(tooltips.pairEqualizeName) { [onEqualize] in onEqualize() }]
        case .exit:
            return []
        }
    }

    /// The board control's three segments, greyed with the segment's own reason.
    private func boardItems() -> [NSMenuItem] {
        let state = liveBoardState()
        let reason: String?
        switch state.unavailableReason {
        case .unmatchedTarget: reason = tooltips.boardUnmatched
        case .busyAgent: reason = tooltips.boardBusy
        case nil: reason = nil
        }
        func board(_ title: String, _ orientation: BoardLayoutOrientation) -> NSMenuItem {
            // The same recheck the segment makes: the hover-time state is presentation only.
            item(title, on: state.litOrientation == orientation, enabled: state.boardEnabled,
                 toolTip: state.boardEnabled ? title : reason) { [liveBoardState, onLayoutBoards] in
                let live = liveBoardState()
                if live.boardEnabled && live.litOrientation != orientation { onLayoutBoards(orientation) }
            }
        }
        return [
            board(tooltips.boardColumn, .vertical),
            board(tooltips.boardRow, .horizontal),
            item(tooltips.boardPin, on: state.pin, enabled: state.pinEnabled,
                 toolTip: state.pinEnabled ? tooltips.boardPin : reason) { [liveBoardState, onTogglePin] in
                if liveBoardState().pinEnabled { onTogglePin() }
            }
        ]
    }

    private func item(
        _ title: String, on: Bool = false, enabled: Bool = true, toolTip: String? = nil,
        run: @escaping () -> Void
    ) -> NSMenuItem {
        let action = Action(run: run)
        let item = NSMenuItem(title: title, action: #selector(Action.invoke(_:)), keyEquivalent: "")
        // The item's target is weak: the representedObject keeps the action alive as long as the item is.
        item.target = action
        item.representedObject = action
        item.state = on ? .on : .off
        item.isEnabled = enabled
        item.toolTip = toolTip
        return item
    }

    @MainActor private final class Action: NSObject {
        let run: () -> Void
        init(run: @escaping () -> Void) { self.run = run }
        @objc func invoke(_ sender: Any?) { run() }
    }
}
