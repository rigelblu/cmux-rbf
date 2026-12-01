import CmuxAgentJournal
import CmuxNotifications
import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.23 (Scenarios 252, 254, 255, 257): each mark's place in ⌘⇧U's one first-in, first-out line, the store's half. Send to Back
/// through every entrance moves a mark to now with its notifications, a notification that lands on a workspace or Dock mark keeps the
/// mark's place, Mark as Unread hands no place on, and opening a workspace mark reads that mark only. The walk itself is
/// `UnreadQueueWalkTests` in `CmuxNotificationsTests`; the remote tmux grouping of the store's Send to Back is in
/// `RemoteTmuxNotificationLifecycleTests`.
@MainActor
final class UnreadQueueMarkPlaceTests: XCTestCase {
    private let store = TerminalNotificationStore.shared

    override func setUp() {
        super.setUp()
        store.replaceNotificationsForTesting([])
        store.configureNotificationDeliveryHandlerForTesting { _, _ in }
    }

    override func tearDown() {
        store.resetNotificationDeliveryHandlerForTesting()
        store.replaceNotificationsForTesting([])
        super.tearDown()
    }

    // MARK: Fixtures

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func notification(tab: UUID, surface: UUID?, queuedAt: TimeInterval, isRead: Bool = false) -> TerminalNotification {
        TerminalNotification(
            id: UUID(), tabId: tab, surfaceId: surface, title: "t", subtitle: "", body: "",
            createdAt: at(queuedAt), queuedAt: at(queuedAt), isRead: isRead, isPutBack: false
        )
    }

    private func stored(_ id: UUID) -> TerminalNotification? { store.notifications.first { $0.id == id } }

    /// The place the store's one builder gives the mark on `target`, the list the walk and Send to Back read.
    private func place(_ target: UnreadQueueTarget) -> Date? {
        store.unreadMarks().first { $0.target == target }?.queuedAt
    }

    /// When he set the mark on `target`, by the same builder (Tom, 2026-11-30 "Same rule": a mark keeps two times).
    private func markedAt(_ target: UnreadQueueTarget) -> Date? {
        store.unreadMarks().first { $0.target == target }?.markedAt
    }

    /// Gives `panelId` an orange cache clock with an idle agent, so `.22`'s rule names its stop to go first.
    private func makeWarn(_ ws: Workspace, _ panelId: UUID) {
        ws.setAgentLifecycle(key: "claude_code", panelId: panelId, lifecycle: .idle)
        ws.agentCacheClocksByPanelId[panelId] = AgentCacheClockEntry(
            panelId: panelId, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t", phase: .idle,
            requestStartedAt: Date().addingTimeInterval(-50 * 60), lifetime: 3600, state: .orange)
    }

    /// The order a ⌘⇧U walk takes the stops in, marks included.
    private func walkTargets() -> [UnreadQueueTarget] {
        UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot), marks: store.unreadMarks()).map(\.target)
    }

    /// Records through the store's real path and returns the notification it stored.
    private func record(tab: UUID, surface: UUID) throws -> TerminalNotification {
        let before = Set(store.notifications.map(\.id))
        store.addNotification(tabId: tab, surfaceId: surface, title: "t", subtitle: "", body: "", retargetsToLiveSurfaceOwner: false)
        return try XCTUnwrap(store.notifications.first { !before.contains($0.id) }, "the store kept no notification")
    }

    private func withMainWindow(_ body: (AppDelegate, TabManager, NSWindow) throws -> Void) throws {
        try withMainWindowContext { appDelegate, manager, window, _ in try body(appDelegate, manager, window) }
    }

    private func withMainWindowContext(_ body: (AppDelegate, TabManager, NSWindow, UUID) throws -> Void) throws {
        let appDelegate = AppDelegate.shared ?? AppDelegate()
        let originalStore = appDelegate.notificationStore
        let originalTabManager = appDelegate.tabManager
        let originalFocus = AppFocusState.overrideIsFocused
        appDelegate.notificationStore = store
        AppFocusState.overrideIsFocused = true
        let windowId = appDelegate.createMainWindow(shouldActivate: false)
        defer {
#if DEBUG
            debugShortcutRoutingFocusedWindowOverrideForTesting.window = nil
#endif
            appDelegate.windowForMainWindowId(windowId)?.performClose(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            store.replaceNotificationsForTesting([])
            appDelegate.notificationStore = originalStore
            appDelegate.tabManager = originalTabManager
            AppFocusState.overrideIsFocused = originalFocus
        }
        let window = try XCTUnwrap(appDelegate.windowForMainWindowId(windowId))
        let manager = try XCTUnwrap(appDelegate.tabManagerFor(windowId: windowId))
        appDelegate.tabManager = manager
#if DEBUG
        debugShortcutRoutingFocusedWindowOverrideForTesting.window = window
#endif
        try body(appDelegate, manager, window, windowId)
    }

    // MARK: Scenario 254: ⌘⌃U moves a mark to now, an existing one included

    func testCtrlCmdUOnAPaneAlreadyMarkedMovesItsMarkToNow() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let other = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let q = try XCTUnwrap(other.focusedPanelId)
            store.replaceNotificationsForTesting([notification(tab: other.id, surface: q, queuedAt: 602)])
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(601)
            XCTAssertEqual(place(.workspace(tabId: ws.id, surfaceId: p)), at(601), "setup: the mark is at 10:01")
            let pressAt = Date()

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            let moved = try XCTUnwrap(ws.manualUnreadQueuedAt[p], "the mark is gone")
            XCTAssertGreaterThanOrEqual(moved, pressAt, "the mark kept 10:01: ⌘⌃U did not move it")
            XCTAssertEqual(ws.manualUnreadMarkedAt[p], at(601), "⌘⌃U moved when he marked it, where it moves only the place")
            XCTAssertTrue(ws.manualUnreadPanelIds.contains(p))
        }
    }

    /// The workspace's mark belongs to its focused panel (`WorkspaceSurfaceListModel.representativePanelIdForWorkspaceManualUnread`), so
    /// ⌘⌃U on the pane he's on moves that mark, and the pane gets no second mark.
    func testCtrlCmdUOnThePaneAWorkspaceMarkBelongsToMovesTheWorkspaceMark() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            XCTAssertEqual(ws.representativePanelIdForWorkspaceManualUnread(), p, "setup: the focused pane is the mark's")
            store.markUnread(forTabId: ws.id)
            let marked = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: nil)))
            let pressAt = Date()

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            let moved = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: nil)), "the workspace mark is gone")
            XCTAssertGreaterThanOrEqual(moved, pressAt, "the workspace mark kept its place \(marked)")
            XCTAssertEqual(markedAt(.workspace(tabId: ws.id, surfaceId: nil)), marked, "⌘⌃U moved when he marked the workspace")
            XCTAssertFalse(ws.manualUnreadPanelIds.contains(p), "the pane got a second mark beside the workspace's")
        }
    }

    func testCtrlCmdUOnAPaneWithARestoredHintMovesTheHintsPlace() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            ws.restorePanelUnreadIndicator(p, contributesToWorkspaceUnread: true, at: UnreadMarkTimes(at: at(601)))
            XCTAssertEqual(place(.workspace(tabId: ws.id, surfaceId: p)), at(601), "setup: the hint is in the queue at 10:01")
            let pressAt = Date()

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            let moved = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: p)), "the hint is gone")
            XCTAssertGreaterThanOrEqual(moved, pressAt, "the hint kept 10:01")
            XCTAssertEqual(markedAt(.workspace(tabId: ws.id, surfaceId: p)), at(601), "⌘⌃U moved the hint's restore stamp")
        }
    }

    /// The follow-on walk excludes the workspace mark ⌘⌃U just sent back by its representative panel, the pane he's on. P3 holds a
    /// restored hint that doesn't count (a notification read while focused), which `preferredUnreadPanelIdForJump` still names, so
    /// comparing that panel left the mark in and the walk read it as the pane he's on.
    func testTheWalkAfterCtrlCmdUExcludesTheWorkspaceMarkByItsRepresentativePanel() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p2 = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p3 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            ws.restorePanelUnreadIndicator(p3, contributesToWorkspaceUnread: false, at: UnreadMarkTimes(at: at(5)))
            store.markUnread(forTabId: ws.id)
            XCTAssertEqual(ws.representativePanelIdForWorkspaceManualUnread(), p2, "setup: the mark is the pane he's on")
            XCTAssertEqual(ws.preferredUnreadPanelIdForJump(), p3, "setup: the preferred panel is P3's hint")

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            XCTAssertTrue(store.hasManualUnread(forTabId: ws.id), "the walk read the workspace mark ⌘⌃U had just sent back")
            XCTAssertFalse(ws.manualUnreadPanelIds.contains(p2), "the pane got a second mark beside the workspace's")
        }
    }

    // MARK: Scenario 254: the tab menu and the row menus

    func testTabMenuSendToBackStampsThePanesMarkWithItsNotification() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let n = notification(tab: ws.id, surface: p, queuedAt: 601)
            store.replaceNotificationsForTesting([n])
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(600)

            XCTAssertTrue(ws.sendPanelToBack(p))

            let stamp = try XCTUnwrap(stored(n.id)?.queuedAt)
            XCTAssertGreaterThan(stamp, at(601))
            XCTAssertEqual(ws.manualUnreadQueuedAt[p], stamp, "the mark kept 10:00: the pane's place is still its mark's")
            XCTAssertEqual(ws.manualUnreadMarkedAt[p], at(600), "Send to Back moved when he marked it")
        }
    }

    /// Q106 in `.23`'s order: pane 1 (mark 10:00, notification 10:05) joined before pane 2 (notification 10:02), so it goes back first.
    func testRowSendToBackSendsAPaneBackByItsMarksPlace() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p1 = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let n1 = notification(tab: ws.id, surface: p1, queuedAt: 605)
            let n2 = notification(tab: ws.id, surface: p2, queuedAt: 602)
            store.replaceNotificationsForTesting([n1, n2])
            ws.markPanelUnread(p1)
            ws.manualUnreadMarkedAt[p1] = at(600)

            XCTAssertTrue(store.sendRowsToBack(forWorkspaceIds: [ws.id]))

            let s1 = try XCTUnwrap(stored(n1.id)?.queuedAt), s2 = try XCTUnwrap(stored(n2.id)?.queuedAt)
            XCTAssertLessThan(s1, s2, "pane 2 went back ahead of pane 1, whose mark joined first")
            XCTAssertEqual(ws.manualUnreadQueuedAt[p1], s1, "pane 1's mark took its stop's stamp")
            XCTAssertEqual(ws.manualUnreadMarkedAt[p1], at(600))
        }
    }

    func testSendToBackMovesAnAlreadySetDockMarkToItsStamp() throws {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        XCTAssertTrue(store.markWindowDockSurfaceUnread(windowId: dock.windowId, surfaceId: dock.surfaceId))
        let marked = try XCTUnwrap(place(.windowDock(dock)))
        let sentAt = marked.addingTimeInterval(3600)

        XCTAssertEqual(store.sendToBack([.windowDock(dock)], now: sentAt), [false])

        XCTAssertEqual(place(.windowDock(dock)), sentAt, "a stop holding only a Dock mark was not stamped")
        XCTAssertEqual(markedAt(.windowDock(dock)), marked, "Send to Back moved when he set the Dock mark")
        XCTAssertEqual(store.unreadMarks().first { $0.target == .windowDock(dock) }?.wasSentBack, true)
    }

    func testMarkWorkspaceAsUnreadOnAMarkedWorkspaceLeavesItsPlace() throws {
        let tab = UUID()
        store.markUnread(forTabId: tab)
        let marked = try XCTUnwrap(place(.workspace(tabId: tab, surfaceId: nil)))

        XCTAssertEqual(store.markUnreadAtFormerPlace([.workspace(tabId: tab, surfaceId: nil)]), [false])

        XCTAssertEqual(place(.workspace(tabId: tab, surfaceId: nil)), marked, "setting a mark again moved it")
    }

    // Tom, 2026-11-30 (Q109 narrowed): the menus' Send to Back turns on for a pane or a row holding only his mark, and moves it.

    func testTheTabMenuSendToBackTurnsOnForAPaneWithOnlyAMarkAndMovesItToNow() throws {
        try withMainWindow { appDelegate, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let other = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let news = notification(tab: other.id, surface: try XCTUnwrap(other.focusedPanelId), queuedAt: 602)
            store.replaceNotificationsForTesting([news])
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(601)
            XCTAssertTrue(store.canSendToBack([.workspace(tabId: ws.id, surfaceId: p)]), "the tab menu's Send to Back is grey on his mark")
            let pressAt = Date()

            XCTAssertFalse(ws.sendPanelToBack(p), "a mark alone is no notification sent")

            let moved = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: p)), "the mark is gone")
            XCTAssertGreaterThanOrEqual(moved, pressAt, "the tab menu left the mark at 10:01")
            XCTAssertEqual(markedAt(.workspace(tabId: ws.id, surfaceId: p)), at(601))
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, news.id, "the next walk did not open the 10:02 pane first")
        }
    }

    func testTheDockTabMenuSendToBackTurnsOnForADockSurfaceWithOnlyAMark() throws {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        XCTAssertFalse(store.canSendToBack([.windowDock(dock)]), "control: a Dock surface with nothing is grey")
        XCTAssertTrue(store.markWindowDockSurfaceUnread(windowId: dock.windowId, surfaceId: dock.surfaceId))
        XCTAssertTrue(store.canSendToBack([.windowDock(dock)]), "the Dock tab menu's Send to Back is grey on his mark")
    }

    func testTheRowMenusSendToBackTurnsOnForARowWithOnlyAPaneMarkAndMovesItWithoutMarkingTheWorkspace() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(600)
            XCTAssertTrue(store.canSendToBack(forWorkspaceIds: [ws.id]), "the row menus' Send to Back is grey on his pane mark")
            let pressAt = Date()

            XCTAssertTrue(store.sendRowsToBack(forWorkspaceIds: [ws.id]))

            XCTAssertGreaterThanOrEqual(try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: p))), pressAt, "the row left the mark")
            XCTAssertEqual(markedAt(.workspace(tabId: ws.id, surfaceId: p)), at(600))
            XCTAssertFalse(store.hasManualUnread(forTabId: ws.id), "sending a row back set a workspace mark it never held")
        }
    }

    /// A row whose workspace holds a workspace mark (10:00) and a pane mark (10:01) on a pane that isn't the mark's representative:
    /// both take stamps in their order, each sent once.
    func testTheRowMenusSendToBackSendsAWorkspaceMarkAndAPaneMarkOnceEachInTheirOrder() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p1 = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            XCTAssertEqual(ws.representativePanelIdForWorkspaceManualUnread(), p1, "setup: the workspace mark is P1's")
            store.markUnread(forTabId: ws.id)
            ws.markPanelUnread(p2)
            ws.manualUnreadMarkedAt[p2] = Date().addingTimeInterval(60)
            XCTAssertEqual(store.rowTargetsToSendBack(forWorkspaceIds: [ws.id]),
                           [.workspace(tabId: ws.id, surfaceId: p2), .workspace(tabId: ws.id, surfaceId: nil)],
                           "the row's targets are not each mark once")
            let now = Date().addingTimeInterval(3600)

            store.sendToBack(store.rowTargetsToSendBack(forWorkspaceIds: [ws.id]), now: now)

            let workspacePlace = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: nil)))
            let panePlace = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: p2)))
            XCTAssertEqual(panePlace, now, "the pane mark, which joined last, is not last")
            XCTAssertEqual(workspacePlace, now.addingTimeInterval(-0.001), "the workspace mark did not go back just ahead of it")
        }
    }

    /// `.13`'s read-target rule gives way to a mark: a row with a read notification and his mark sends the mark, not the read one.
    func testTheRowMenusSendToBackOnARowWithAReadNotificationAndAMarkSendsTheMarkOnly() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p1 = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let read = notification(tab: ws.id, surface: p1, queuedAt: 500, isRead: true)
            store.replaceNotificationsForTesting([read])
            ws.markPanelUnread(p2)

            XCTAssertTrue(store.sendRowsToBack(forWorkspaceIds: [ws.id]))

            XCTAssertEqual(stored(read.id)?.isRead, true, "the read notification came back unread beside his mark")
            XCTAssertEqual(stored(read.id)?.queuedAt, at(500))
        }
    }

    func testTheRowMenusSendToBackTurnsOnForARowWithOnlyItsWorkspaceMarkAndMovesIt() throws {
        let tab = UUID()
        store.markUnread(forTabId: tab)
        let marked = try XCTUnwrap(place(.workspace(tabId: tab, surfaceId: nil)))
        XCTAssertTrue(store.canSendToBack(forWorkspaceIds: [tab]), "the row menus' Send to Back is grey on his workspace mark")

        XCTAssertTrue(store.sendRowsToBack(forWorkspaceIds: [tab]))

        XCTAssertGreaterThan(try XCTUnwrap(place(.workspace(tabId: tab, surfaceId: nil))), marked, "the row left the workspace mark")
        XCTAssertEqual(markedAt(.workspace(tabId: tab, surfaceId: nil)), marked)
    }

    /// The lead's call (Scenario 253): a Dock mark or a workspace mark Send to Back sets on a target holding nothing reads as sent
    /// back, as a pane's does.
    func testAMarkSendToBackSetsOnADockSurfaceOrAWorkspaceReadsSentBack() throws {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let tab = UUID()

        XCTAssertEqual(store.sendToBack([.windowDock(dock), .workspace(tabId: tab, surfaceId: nil)], now: at(1_000)), [false, false])

        XCTAssertEqual(place(.windowDock(dock)), at(1_000), "setup: Send to Back set a Dock mark at now")
        XCTAssertEqual(store.unreadMarks().first { $0.target == .windowDock(dock) }?.wasSentBack, true, "the Dock mark reads as new")
        XCTAssertEqual(place(.workspace(tabId: tab, surfaceId: nil)), at(1_000), "setup: Send to Back set a workspace mark at now")
        XCTAssertEqual(store.unreadMarks().first { $0.target == .workspace(tabId: tab, surfaceId: nil) }?.wasSentBack, true,
                       "the workspace mark reads as new")
    }

    func testTheMenusStayGreyOnAPaneAndARowWithNothing() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            XCTAssertFalse(store.canSendToBack([.workspace(tabId: ws.id, surfaceId: p)]), "an empty pane's Send to Back is on")
            XCTAssertFalse(store.canSendToBack(forWorkspaceIds: [ws.id]), "an empty row's Send to Back is on")
            XCTAssertFalse(ws.sendPanelToBack(p))
            XCTAssertFalse(store.sendRowsToBack(forWorkspaceIds: [ws.id]))
            XCTAssertTrue(store.unreadMarks().isEmpty, "Send to Back on nothing left a mark")
        }
    }

    // MARK: Tom, 2026-11-30 "Same rule": a mark-only stop on a warning pane goes first, unless Send to Back moved it

    /// The stops in the walk's order with `.22`'s goes-first rule, read from the store as the walk reads it.
    private func warnedStops(_ ws: Workspace) -> [UnreadQueueStop] {
        UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot), marks: store.unreadMarks(),
                          goesFirst: { [ws] in UnreadQueueCacheOrder.warnsFirst($0, in: ws) })
    }

    /// News A (8:20) in one workspace and B (8:30) in another, the warning pane `p` in the selected one.
    private func twoOlderNewsStops(_ manager: TabManager) throws -> (a: TerminalNotification, b: TerminalNotification) {
        let wa = manager.addWorkspace(select: false, eagerLoadTerminal: false)
        let wb = manager.addWorkspace(select: false, eagerLoadTerminal: false)
        let a = notification(tab: wa.id, surface: try XCTUnwrap(wa.focusedPanelId), queuedAt: 500)
        let b = notification(tab: wb.id, surface: try XCTUnwrap(wb.focusedPanelId), queuedAt: 510)
        store.replaceNotificationsForTesting([b, a])
        return (a, b)
    }

    func testAMarkOnlyStopOnAWarningPaneGoesFirstAndAfterCtrlCmdUOnItItDoesNot() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            makeWarn(ws, p)
            let (a, b) = try twoOlderNewsStops(manager)
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(600)
            XCTAssertEqual(warnedStops(ws).first?.target, .workspace(tabId: ws.id, surfaceId: p),
                           "the mark-only stop on the warning pane waited behind older news")

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            XCTAssertEqual(stored(a.id)?.isRead, true, "setup: the follow-on walk opened A")
            XCTAssertEqual(markedAt(.workspace(tabId: ws.id, surfaceId: p)), at(600), "setup: the mark stays, marked at 10:00")
            let sentBack = try XCTUnwrap(warnedStops(ws).first { $0.target == .workspace(tabId: ws.id, surfaceId: p) }, "the mark is gone")
            XCTAssertEqual(sentBack.mark?.wasSentBack, true, "⌘⌃U did not read as Send to Back on the mark")
            XCTAssertFalse(sentBack.goesFirst, "the mark ⌘⌃U sent back goes first again")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, b.id, "the next ⌘⇧U went back to the pane ⌘⌃U sent back: a loop")
        }
    }

    /// The lead's call (Scenario 253): a mark ⌘⌃U sets on a pane holding nothing is Send to Back's, marked 1 ms before its place,
    /// so it never goes first; Mark as Unread's mark on the same pane has both times equal and does.
    func testCtrlCmdUOnAWarningPaneHoldingNothingSetsAMarkThatReadsSentBack() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            makeWarn(ws, p)
            let (_, b) = try twoOlderNewsStops(manager)

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            let place = try XCTUnwrap(ws.manualUnreadQueuedAt[p], "⌘⌃U set no mark on the pane holding nothing")
            XCTAssertEqual(try XCTUnwrap(ws.manualUnreadMarkedAt[p]).timeIntervalSince(place), -0.001, accuracy: 0.000_01,
                           "⌘⌃U's mark is not marked 1 ms before its place")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, b.id, "the mark ⌘⌃U set went first")
        }
    }

    func testMarkAsUnreadOnAWarningPaneHoldingNothingSetsEqualTimesAndGoesFirst() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            makeWarn(ws, p)
            _ = try twoOlderNewsStops(manager)

            XCTAssertFalse(ws.markPanelUnreadAtFormerPlace(p))

            XCTAssertEqual(ws.manualUnreadMarkedAt[p], ws.manualUnreadQueuedAt[p], "Mark as Unread's mark is not at now twice")
            XCTAssertEqual(warnedStops(ws).first?.target, .workspace(tabId: ws.id, surfaceId: p), "Mark as Unread's mark did not go first")
        }
    }

    // MARK: Scenario 255: a notification that lands on a mark keeps the mark's place

    func testANotificationOnAMarkedWorkspaceKeepsTheMarksPlace() throws {
        let tab = UUID(), pane = UUID()
        store.markUnread(forTabId: tab)
        let marked = try XCTUnwrap(place(.workspace(tabId: tab, surfaceId: nil)))

        let n = try record(tab: tab, surface: pane)

        XCTAssertEqual(n.queuedAt, marked, "the notification took its own time, not the mark's")
        XCTAssertFalse(store.hasManualUnread(forTabId: tab), "the mark gives way to the notification, as today")
    }

    func testADockNotificationOnAMarkedDockSurfaceKeepsTheMarksPlace() throws {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        XCTAssertTrue(store.markWindowDockSurfaceUnread(windowId: dock.windowId, surfaceId: dock.surfaceId))
        let marked = try XCTUnwrap(place(.windowDock(dock)))

        let n = try record(tab: dock.windowId, surface: dock.surfaceId)

        XCTAssertEqual(n.queuedAt, marked)
        XCTAssertFalse(store.hasManualUnread(forTabId: dock.windowId, surfaceId: dock.surfaceId), "the Dock mark gives way, as today")
    }

    func testANotificationOnAMarkedWorkspacePaneKeepsItsOwnTimeAndThePaneStopIsAtTheMark() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(600)

            let n = try record(tab: ws.id, surface: p)

            XCTAssertGreaterThan(n.queuedAt, at(600), "the pane's own mark handed its place to the notification")
            XCTAssertTrue(ws.manualUnreadPanelIds.contains(p), "the pane mark stays")
            let stop = UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot), marks: store.unreadMarks()).first
            XCTAssertEqual(stop?.target, .workspace(tabId: ws.id, surfaceId: p))
            XCTAssertEqual(stop?.queuedAt, at(600), "the pane's stop is at its mark's place")
        }
    }

    func testANotificationOnAnotherWorkspaceKeepsItsOwnTime() throws {
        let marked = UUID(), other = UUID()
        store.markUnread(forTabId: marked)
        let before = Date()

        let n = try record(tab: other, surface: UUID())

        XCTAssertGreaterThanOrEqual(n.queuedAt, before)
        XCTAssertTrue(store.hasManualUnread(forTabId: marked))
    }

    // Scenario 255's last case and Scenario 257: only the record path hands a place on.
    func testMarkAsUnreadDropsAWorkspaceMarkAndHandsNoPlaceOn() throws {
        let tab = UUID(), pane = UUID()
        // Its old place is after the mark's, so a place handed on would show.
        let oldPlace = Date().addingTimeInterval(3600).timeIntervalSince1970
        let n = notification(tab: tab, surface: pane, queuedAt: oldPlace, isRead: true)
        store.replaceNotificationsForTesting([n])
        store.markUnread(forTabId: tab)
        let marked = try XCTUnwrap(place(.workspace(tabId: tab, surfaceId: nil)))
        XCTAssertLessThan(marked, at(oldPlace), "setup: the mark is earlier than the notification's old place")

        store.markUnread(id: n.id)

        XCTAssertEqual(stored(n.id)?.queuedAt, at(oldPlace), "Mark as Unread took the mark's place, not its old one")
        XCTAssertFalse(store.hasManualUnread(forTabId: tab), "the mark gives way to the notification, as today")
    }

    // MARK: Scenario 257: Mark as Unread keeps `.13`'s places

    func testMarkAsUnreadOnAPaneWithNoNotificationMarksItAtNowAndOnAMarkedPaneChangesNothing() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let before = Date()

            XCTAssertFalse(ws.markPanelUnreadAtFormerPlace(p))

            let marked = try XCTUnwrap(place(.workspace(tabId: ws.id, surfaceId: p)), "the pane got no mark")
            XCTAssertGreaterThanOrEqual(marked, before, "a new mark is at now")
            ws.manualUnreadMarkedAt[p] = at(600)
            XCTAssertFalse(ws.markPanelUnreadAtFormerPlace(p))
            XCTAssertEqual(place(.workspace(tabId: ws.id, surfaceId: p)), at(600), "marking a marked pane moved its place")
        }
    }

    // MARK: Scenario 252, the store's half: opening a workspace mark reads that mark only

    func testClearWorkspaceMarkAfterJumpReadsTheMarkAndTheRestoredHintOnly() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p1 = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let n2 = notification(tab: ws.id, surface: p2, queuedAt: 5)
            store.replaceNotificationsForTesting([n2])
            store.markUnread(forTabId: ws.id)
            store.restoreUnreadIndicator(forTabId: ws.id)
            ws.markPanelUnread(p2)

            store.clearWorkspaceMarkAfterJump(forTabId: ws.id)

            XCTAssertFalse(store.hasManualUnread(forTabId: ws.id), "the workspace mark stayed")
            XCTAssertFalse(store.hasRestoredUnreadIndicator(forTabId: ws.id), "the workspace's restored hint stayed")
            XCTAssertTrue(ws.manualUnreadPanelIds.contains(p2), "another pane's mark was read with it")
            XCTAssertEqual(stored(n2.id)?.isRead, false, "another pane's notification was read with it")
            XCTAssertNotEqual(p1, p2)
        }
    }

    // MARK: A pane moved to another workspace keeps its mark's place (the lead's call, 2026-11-30)

    func testAMarkedPaneMovedToAnotherWorkspaceKeepsItsMarksPlace() throws {
        let source = Workspace()
        let destination = Workspace()
        let firstPanelId = try XCTUnwrap(source.focusedPanelId)
        let moved = try XCTUnwrap(source.newTerminalSplit(from: firstPanelId, orientation: .horizontal, focus: false))
        source.markPanelUnread(moved.id)
        source.manualUnreadMarkedAt[moved.id] = at(600)
        XCTAssertTrue(source.setManualUnreadPlace(panelId: moved.id, at: at(900)), "setup: Send to Back moved the mark")

        let detached = try XCTUnwrap(source.detachSurface(panelId: moved.id))
        let destinationPane = try XCTUnwrap(destination.bonsplitController.allPaneIds.first)
        _ = try XCTUnwrap(destination.attachDetachedSurface(detached, inPane: destinationPane, focus: false))

        XCTAssertTrue(destination.manualUnreadPanelIds.contains(moved.id), "setup: the mark moved with the pane")
        XCTAssertEqual(destination.manualUnreadQueuedAt[moved.id], at(900), "the moved mark lost its place")
        XCTAssertEqual(destination.manualUnreadMarkedAt[moved.id], at(600), "the moved mark lost when he marked it")
        XCTAssertEqual(destination.unreadQueueMarks().map(\.queuedAt), [at(900)])
        XCTAssertEqual(destination.unreadQueueMarks().map(\.wasSentBack), [true])
    }

    /// Scenario 264: a pane moved into the window Dock and back keeps its mark's two times, a mark sent back before the move included.
    func testAMarkedPaneMovedIntoAndOutOfTheWindowDockKeepsBothTimes() throws {
        try withMainWindowContext { appDelegate, manager, _, windowId in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let first = try XCTUnwrap(ws.focusedPanelId)
            let moved = try XCTUnwrap(ws.newTerminalSplit(from: first, orientation: .horizontal, focus: false))
            ws.markPanelUnread(moved.id)
            ws.manualUnreadMarkedAt[moved.id] = at(600)
            XCTAssertTrue(ws.setManualUnreadPlace(panelId: moved.id, at: at(900)), "setup: Send to Back moved the mark")
            let dock = appDelegate.windowDock(forWindowId: windowId)
            XCTAssertEqual(dock.scope, .global, "setup: the window Dock")
            let hostId = UUID()
            dock.setVisibleInUI(true, hostId: hostId)
            defer { dock.setVisibleInUI(false, hostId: hostId) }
            let dockPane = try XCTUnwrap(dock.bonsplitController.allPaneIds.first, "setup: the Dock has no pane")

            let intoDock = try XCTUnwrap(ws.detachSurface(panelId: moved.id))
            _ = try XCTUnwrap(dock.attachDetachedSurface(intoDock, inPane: dockPane, focus: false), "setup: the Dock refused the pane")

            let dockTarget = UnreadQueueTarget.windowDock(WindowDockUnreadTarget(windowId: dock.workspaceId, surfaceId: moved.id))
            XCTAssertEqual(place(dockTarget), at(900), "the pane moved into the Dock lost its mark's place")
            XCTAssertEqual(markedAt(dockTarget), at(600), "the pane moved into the Dock lost when he marked it")

            let outOfDock = try XCTUnwrap(dock.detachSurface(panelId: moved.id))
            let wsPane = try XCTUnwrap(ws.bonsplitController.allPaneIds.first)
            _ = try XCTUnwrap(ws.attachDetachedSurface(outOfDock, inPane: wsPane, focus: false), "setup: the workspace refused the pane")

            XCTAssertEqual(ws.manualUnreadQueuedAt[moved.id], at(900), "the pane moved out of the Dock lost its mark's place")
            XCTAssertEqual(ws.manualUnreadMarkedAt[moved.id], at(600), "the pane moved out of the Dock lost when he marked it")
        }
    }

    // MARK: Review finding 1: reading a stop's pane mark reads that pane only

    /// The walk reads a pane's mark through the navigation seam after it opens the stop. A pane holding nothing by then (opening a
    /// restored hint's pane can dismiss the hint) must not fall back to the workspace-wide read.
    func testReadingAPaneMarkStopThroughTheSeamNeverReadsTheWholeWorkspace() throws {
        try withMainWindow { appDelegate, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p1 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let p3 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let news = notification(tab: ws.id, surface: p3, queuedAt: 3)
            store.replaceNotificationsForTesting([news])
            ws.markPanelUnread(p2)

            NotificationNavSeamAdapter(owner: appDelegate).clearUnreadAfterJump(workspaceId: ws.id, panelId: p1)

            XCTAssertTrue(ws.manualUnreadPanelIds.contains(p2), "reading P1's stop read another pane's mark")
            XCTAssertEqual(stored(news.id)?.isRead, false, "reading P1's stop read another pane's notification")
        }
    }

    /// The same through ⌘⇧U's real walk: a counting restored hint on P1 (oldest), his mark on P2, a notification on P3. The first
    /// press opens P1; P2 and P3 stay unread and open on the next two presses.
    func testOpeningARestoredHintStopLeavesTheWorkspacesOtherStopsForTheirPresses() throws {
        try withMainWindow { appDelegate, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p1 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let p3 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            // Notifications first: `replaceNotificationsForTesting` also clears the store's index of workspaces with pane marks.
            let news = notification(tab: ws.id, surface: p3, queuedAt: 3)
            store.replaceNotificationsForTesting([news])
            ws.restorePanelUnreadIndicator(p1, contributesToWorkspaceUnread: true, at: UnreadMarkTimes(at: at(1)))
            ws.markPanelUnread(p2)
            ws.manualUnreadMarkedAt[p2] = at(2)

            XCTAssertNil(appDelegate.jumpToOldestUnread(), "setup: the first press opens P1's hint, a mark stop")

            XCTAssertTrue(ws.manualUnreadPanelIds.contains(p2), "opening P1 read P2's mark")
            XCTAssertEqual(stored(news.id)?.isRead, false, "opening P1 read P3's notification")
            XCTAssertNil(appDelegate.jumpToOldestUnread(), "the second press did not open P2's mark")
            XCTAssertFalse(ws.manualUnreadPanelIds.contains(p2), "the second press did not read P2's mark")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, news.id, "the third press did not open P3's notification")
        }
    }

    // MARK: The lead's ruling (step 6b): opening a workspace-level stop reads what's on the pane it lands on

    /// W (not the window's selected workspace) holds a workspace-level stop at 10:01 whose representative pane P has a notification
    /// at 10:02; V has a notification at 10:03. Press 1 opens W on P and reads the stop and P's notification; press 2 opens V, not P
    /// again; press 3 opens nothing.
    private func assertOpeningAWorkspaceStopReadsItsPanesNotification(
        setStop: (Workspace) -> Void,
        stopIsRead: (Workspace) -> Bool
    ) throws {
        try withMainWindow { appDelegate, manager, _ in
            let w = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let p = try XCTUnwrap(w.focusedPanelId)
            XCTAssertEqual(w.representativePanelIdForWorkspaceManualUnread(), p, "setup: the stop belongs to P")
            let v = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let onP = notification(tab: w.id, surface: p, queuedAt: 602)
            let onV = notification(tab: v.id, surface: try XCTUnwrap(v.focusedPanelId), queuedAt: 603)
            // Notifications first: `replaceNotificationsForTesting` also clears the store's marks.
            store.replaceNotificationsForTesting([onV, onP])
            setStop(w)
            defer { store.markRead(forTabId: w.id) }

            // (cm-128.23) the open reads what's on the pane it lands on.
            XCTAssertNil(appDelegate.jumpToOldestUnread(), "setup: press 1 opens the workspace-level stop")
            XCTAssertTrue(stopIsRead(w), "press 1 left the workspace-level stop unread")
            XCTAssertEqual(stored(onP.id)?.isRead, true, "press 1 landed on P and left P's notification unread")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, onV.id, "press 2 went back to P instead of opening V")
            XCTAssertNil(appDelegate.jumpToOldestUnread(), "press 3 opened something")
            XCTAssertTrue(store.notifications.allSatisfy(\.isRead), "press 3 left something unread")
        }
    }

    func testOpeningAWorkspaceMarkReadsTheNotificationOnThePaneItLandsOn() throws {
        try assertOpeningAWorkspaceStopReadsItsPanesNotification(
            setStop: { store.markUnread(forTabId: $0.id, at: UnreadMarkTimes(at: at(601))) },
            stopIsRead: { !store.hasManualUnread(forTabId: $0.id) }
        )
    }

    func testOpeningARestoredWorkspaceHintReadsTheNotificationOnThePaneItLandsOn() throws {
        try assertOpeningAWorkspaceStopReadsItsPanesNotification(
            setStop: { store.restoreUnreadIndicator(forTabId: $0.id, at: UnreadMarkTimes(at: at(601))) },
            stopIsRead: { !store.hasRestoredUnreadIndicator(forTabId: $0.id) }
        )
    }

    // MARK: Scenario gaps (step 6)

    /// Scenario 254: after ⌘⌃U on a pane he marked at 10:01, news that joined at 10:03 opens before that mark.
    func testAfterCtrlCmdUOnAnAlreadyMarkedPaneTheNextPressOpensNewsThatJoinedAfterTheMark() throws {
        try withMainWindow { appDelegate, manager, window in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let a = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let b = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let first = notification(tab: a.id, surface: try XCTUnwrap(a.focusedPanelId), queuedAt: 602)
            let later = notification(tab: b.id, surface: try XCTUnwrap(b.focusedPanelId), queuedAt: 603)
            store.replaceNotificationsForTesting([later, first])
            ws.markPanelUnread(p)
            ws.manualUnreadMarkedAt[p] = at(601)

            _ = appDelegate.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread(preferredWindow: window)

            XCTAssertEqual(stored(first.id)?.isRead, true, "setup: the follow-on walk opened the 10:02 news")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, later.id, "the next press opened the mark ⌘⌃U sent back, ahead of 10:03")
        }
    }

    /// Scenario 256: ⌘⇧U never opens a restored hint that doesn't count; the workspace also holds a pane mark, so the store reads it.
    func testThePressesNeverOpenARestoredHintThatDoesNotCount() throws {
        try withMainWindow { appDelegate, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let hinted = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            let marked = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            // Notifications first: `replaceNotificationsForTesting` also clears the store's index of workspaces with pane marks.
            let other = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let news = notification(tab: other.id, surface: try XCTUnwrap(other.focusedPanelId), queuedAt: 5)
            store.replaceNotificationsForTesting([news])
            ws.restorePanelUnreadIndicator(hinted, contributesToWorkspaceUnread: false, at: UnreadMarkTimes(at: at(1)))
            ws.markPanelUnread(marked)
            ws.manualUnreadMarkedAt[marked] = at(6)

            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, news.id, "the first press opened the hint that doesn't count")
            XCTAssertNil(appDelegate.jumpToOldestUnread(), "setup: the second press opens the pane mark")
            XCTAssertFalse(ws.manualUnreadPanelIds.contains(marked), "setup: the pane mark was read")
            _ = appDelegate.jumpToOldestUnread()
            XCTAssertTrue(ws.hasRestoredUnreadIndicator(panelId: hinted), "a press opened and read the hint that doesn't count")
        }
    }

    /// Scenario 264: a pane marked at 10:05 and moved to another workspace keeps its place among news at 10:01 and 10:09.
    func testAMarkedPaneMovedToAnotherWorkspaceOpensInItsPlace() throws {
        try withMainWindow { appDelegate, manager, _ in
            let source = try XCTUnwrap(manager.selectedWorkspace)
            let firstPanelId = try XCTUnwrap(source.focusedPanelId)
            let moved = try XCTUnwrap(source.newTerminalSplit(from: firstPanelId, orientation: .horizontal, focus: false))
            source.markPanelUnread(moved.id)
            source.manualUnreadMarkedAt[moved.id] = at(605)
            let destination = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let a = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let c = manager.addWorkspace(select: false, eagerLoadTerminal: false)
            let early = notification(tab: a.id, surface: try XCTUnwrap(a.focusedPanelId), queuedAt: 601)
            let late = notification(tab: c.id, surface: try XCTUnwrap(c.focusedPanelId), queuedAt: 609)
            store.replaceNotificationsForTesting([late, early])

            let detached = try XCTUnwrap(source.detachSurface(panelId: moved.id))
            let destinationPane = try XCTUnwrap(destination.bonsplitController.allPaneIds.first)
            _ = try XCTUnwrap(destination.attachDetachedSurface(detached, inPane: destinationPane, focus: false))
            XCTAssertTrue(destination.manualUnreadPanelIds.contains(moved.id), "setup: the mark moved with the pane")

            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, early.id, "the moved mark opened ahead of 10:01")
            XCTAssertNil(appDelegate.jumpToOldestUnread(), "the second press did not open the moved mark")
            XCTAssertFalse(destination.manualUnreadPanelIds.contains(moved.id), "the second press did not read the moved mark")
            XCTAssertEqual(appDelegate.jumpToOldestUnread()?.id, late.id)
        }
    }

    /// Scenario 264: a pane moved out of a Dock that keeps its unread state locally carries no times, so its mark takes now for both.
    func testAMarkedPaneMovedOutOfALocalDockTakesNowForBothTimes() throws {
        let workspace = Workspace()
        let dock = DockSplitStore(workspaceId: workspace.id, scope: .workspace, baseDirectoryProvider: { nil })
        dock.hasLoadedConfiguration = true
        defer { dock.closeAllPanels() }
        let dockPane = try XCTUnwrap(dock.bonsplitController.allPaneIds.first)
        let panelId = try XCTUnwrap(dock.newSurface(kind: .terminal, inPane: dockPane, focus: false))
        dock.adoptManualUnreadState(true, panelId: panelId)
        XCTAssertTrue(dock.manualUnreadPanelIds.contains(panelId), "setup: the local Dock holds the mark")
        let before = Date()

        let detached = try XCTUnwrap(dock.detachSurface(panelId: panelId))
        XCTAssertNil(detached.manualUnreadTimes, "setup: a local Dock keeps no times")
        let workspacePane = try XCTUnwrap(workspace.bonsplitController.allPaneIds.first)
        _ = try XCTUnwrap(workspace.attachDetachedSurface(detached, inPane: workspacePane, focus: false))

        let markedAt = try XCTUnwrap(workspace.manualUnreadMarkedAt[panelId], "the mark did not move with the pane")
        XCTAssertGreaterThanOrEqual(markedAt, before, "a mark with no kept times did not take now")
        XCTAssertEqual(workspace.manualUnreadQueuedAt[panelId], markedAt, "its place is not its marked time")
    }

    // MARK: `13`/`15` cases the store builds

    func testAMarkOnAPaneThatClosesLeavesTheQueue() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let p2 = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            ws.markPanelUnread(p2)
            XCTAssertNotNil(place(.workspace(tabId: ws.id, surfaceId: p2)), "setup: the mark is in the queue")

            XCTAssertTrue(ws.closePanel(p2, force: true))

            XCTAssertNil(place(.workspace(tabId: ws.id, surfaceId: p2)))
        }
    }

    /// The store's list asks a workspace for its marks only while the workspace counts as unread through a pane, which a hint that
    /// doesn't count never makes it. So a pane mark on another pane makes the workspace count, and the hint filter in
    /// `Workspace.unreadQueueMarks()` is then the only thing that keeps the non-counting hint out of the store's list.
    func testARestoredHintThatDoesNotCountStaysOutOfTheQueue() throws {
        try withMainWindow { _, manager, _ in
            let ws = try XCTUnwrap(manager.selectedWorkspace)
            let p = try XCTUnwrap(ws.focusedPanelId)
            let pane = try XCTUnwrap(ws.bonsplitController.focusedPaneId)
            let marked = try XCTUnwrap(ws.newTerminalSurface(inPane: pane, focus: false)).id
            ws.markPanelUnread(marked)
            ws.restorePanelUnreadIndicator(p, contributesToWorkspaceUnread: false, at: UnreadMarkTimes(at: at(5)))
            XCTAssertNotNil(place(.workspace(tabId: ws.id, surfaceId: marked)), "setup: the store reads this workspace's marks")
            XCTAssertNil(place(.workspace(tabId: ws.id, surfaceId: p)), "a hint for a notification read while focused is in the queue")
            ws.clearRestoredUnreadIndicator(panelId: p)
            ws.restorePanelUnreadIndicator(p, contributesToWorkspaceUnread: true, at: UnreadMarkTimes(at: at(5)))
            XCTAssertEqual(place(.workspace(tabId: ws.id, surfaceId: p)), at(5), "control: a counting hint is in the queue")
        }
    }
}
