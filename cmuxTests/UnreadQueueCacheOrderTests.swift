import CmuxAgentJournal
import CmuxNotifications
import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cm-128.22 (Scenarios 233 and 235, the app's half): ⌘⇧U goes first to a pane whose agent's cache is about to go cold, and Send to
/// Back still wins, read from the fields already saved: a stop counts as sent back when its newest notification's `queuedAt` is later
/// than its `createdAt`. The package's own half is `UnreadQueueTests` and `NotificationNavigationGoesFirstTests`; ⌘⌃U's path is the package test
/// `ctrlCmdUThroughTheMarkerNeverReopensTheWarningPane`.
@MainActor
final class UnreadQueueCacheOrderTests: XCTestCase {
    private let store = TerminalNotificationStore.shared
    private var manager: TabManager!
    private var workspace: Workspace!
    private var a = UUID(), b = UUID(), c = UUID()

    override func setUp() async throws {
        try await super.setUp()
        store.replaceNotificationsForTesting([])
        store.configureNotificationDeliveryHandlerForTesting { _, _ in }
        manager = TabManager(autoWelcomeIfNeeded: false)
        workspace = manager.addWorkspace(select: true)
        let pane = try XCTUnwrap(workspace.bonsplitController.focusedPaneId)
        a = try XCTUnwrap(workspace.focusedPanelId)
        b = try XCTUnwrap(workspace.newTerminalSurface(inPane: pane, focus: false)).id
        c = try XCTUnwrap(workspace.newTerminalSurface(inPane: pane, focus: false)).id
        workspace.setAgentLifecycle(key: "claude_code", panelId: b, lifecycle: .idle)
        setClock(.orange)
    }

    override func tearDown() async throws {
        store.resetNotificationDeliveryHandlerForTesting()
        store.replaceNotificationsForTesting([])
        try await super.tearDown()
    }

    private func setClock(_ state: AgentCacheClockState?) {
        workspace.agentCacheClocksByPanelId[b] = state.map {
            AgentCacheClockEntry(panelId: b, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t", phase: .idle,
                                 requestStartedAt: Date().addingTimeInterval(-50 * 60), lifetime: 3600, state: $0)
        }
    }

    private func notification(surface: UUID, at seconds: TimeInterval, createdAt: TimeInterval? = nil, key: String? = nil) -> TerminalNotification {
        TerminalNotification(
            id: UUID(), tabId: workspace.id, surfaceId: surface, correlationKey: key, title: "t", subtitle: "", body: "",
            createdAt: Date(timeIntervalSince1970: createdAt ?? seconds), queuedAt: Date(timeIntervalSince1970: seconds),
            isRead: false, isPutBack: false)
    }

    private func seed() {
        store.replaceNotificationsForTesting([notification(surface: c, at: 300), notification(surface: b, at: 200), notification(surface: a, at: 100)])
    }

    /// The walk's order, through the one function and the app's one answer.
    private func order() -> [UUID] {
        UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            goesFirst: { [workspace] in UnreadQueueCacheOrder.warnsFirst($0, in: workspace) }
        ).compactMap { stop in
            if case .workspace(_, let surface) = stop.target { return surface }
            return nil
        }
    }

    private func pane(_ surface: UUID) -> UnreadQueueTarget { .workspace(tabId: workspace.id, surfaceId: surface) }

    // MARK: Scenario 233, the app's answer

    /// A remote tmux pane's notification names the inner surface while the clock lives on its container panel; the queue's own
    /// exclusion maps through the same `owningPanelId`, so the clock is asked through it too.
    func testARemoteTmuxPaneGoesFirstThroughItsContainerPanel() {
        let inner = UUID()
        store.replaceNotificationsForTesting([notification(surface: c, at: 300), notification(surface: inner, at: 200), notification(surface: a, at: 100)])
        let stops = UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            goesFirst: { [workspace, b] in
                UnreadQueueCacheOrder.warnsFirst($0, in: workspace, owningPanelId: { _, surface in surface == inner ? b : surface })
            })
        XCTAssertEqual(stops.first?.target, .workspace(tabId: workspace.id, surfaceId: inner),
                       "the inner surface's pane was passed over: its clock is on the container B")
        let unmapped = UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            goesFirst: { [workspace] in UnreadQueueCacheOrder.warnsFirst($0, in: workspace) })
        XCTAssertEqual(unmapped.first?.target, .workspace(tabId: workspace.id, surfaceId: a), "control: with no mapping nothing warns")
    }

    /// The row's mark sits behind the hand's setting; with it off no pane shows one, so ⌘⇧U opens exactly what `.11` opens.
    func testWithTheHandsSettingOffNoPaneGoesFirst() {
        seed()
        let on = UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            goesFirst: { [workspace] in UnreadQueueCacheOrder.warnsFirst($0, in: workspace, showsAgentActivity: true) })
        XCTAssertEqual(on.first?.target, pane(b), "control: with the setting on B goes first")
        let off = UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            goesFirst: { [workspace] in UnreadQueueCacheOrder.warnsFirst($0, in: workspace, showsAgentActivity: false) })
        XCTAssertEqual(off.map(\.target), [pane(a), pane(b), pane(c)], "the setting is off: .11's order")
    }

    func testAnOrangeOrRedClockPutsItsPaneFirstAndNothingElseMoves() {
        seed()
        XCTAssertEqual(order(), [b, a, c], "orange: B first, the rest oldest first")
        setClock(.red)
        XCTAssertEqual(order(), [b, a, c], "red: the same")
        setClock(.cold)
        XCTAssertEqual(order(), [a, b, c], "cold keeps .11's order: nothing is left to save")
        setClock(.warm)
        XCTAssertEqual(order(), [a, b, c], "warm: not yet")
        setClock(nil)
        XCTAssertEqual(order(), [a, b, c], "no clock: .11's order")
    }

    func testAPaneThatWorksAgainNeverGoesFirstWhateverClockItStillHolds() {
        seed()
        workspace.setAgentLifecycle(key: "claude_code", panelId: b, lifecycle: .running)
        XCTAssertEqual(order(), [a, b, c], "a working pane renewed its cache: the clock is stale")
    }

    // MARK: Scenario 235, Send to Back still wins

    func testSendToBackWinsOverTheWarning() {
        seed()
        XCTAssertEqual(store.sendToBack([pane(b)]), [true])
        XCTAssertEqual(order(), [a, c, b], "a sent-back pane stays at the back even while it warns")
    }

    func testASentBackWarningPaneIsReadAsSentBackThroughTheStopTheWalkBuilds() throws {
        seed()
        XCTAssertEqual(store.sendToBack([pane(b)]), [true])
        let stopB = try XCTUnwrap(UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot)).first { $0.target == pane(b) })
        XCTAssertFalse(UnreadQueueCacheOrder.warnsFirst(stopB, in: workspace))
    }

    /// Edge (a), recorded as designed: any new notification on the pane ends the sent-back reading, so after a notification that
    /// comes with no new request the pane can go first again while it still warns.
    func testANewNotificationEndsTheSentBackReading() {
        seed()
        store.sendToBack([pane(b)])
        XCTAssertEqual(order(), [a, c, b])
        store.addNotification(tabId: workspace.id, surfaceId: b, title: "t", subtitle: "", body: "",
                              retargetsToLiveSurfaceOwner: false, correlationKey: nil)
        XCTAssertEqual(order().first, b, "a notification with no correlation key inherits the place and ends the reading")
        seed()
        store.sendToBack([pane(b)])
        store.addNotification(tabId: workspace.id, surfaceId: b, title: "t", subtitle: "", body: "",
                              retargetsToLiveSurfaceOwner: false, correlationKey: "another-turn")
        XCTAssertEqual(order().first, b, "a notification with another correlation key is the pane's newest, at its own time")
    }

    /// Edge (b), recorded as designed: several panes sent back at once take stamps a millisecond apart, so a notification created
    /// inside those milliseconds is not read as sent back.
    func testANotificationCreatedInsideTheStampMillisecondsIsNotReadAsSentBack() {
        let base = Date()
        let early = base.timeIntervalSince1970
        store.replaceNotificationsForTesting([
            notification(surface: c, at: early - 0.0005, createdAt: early - 0.0005),
            notification(surface: a, at: early - 0.0010, createdAt: early - 0.0010),
            notification(surface: b, at: early - 0.0015, createdAt: early - 0.0015),
        ])
        store.sendToBack([pane(a), pane(b), pane(c)], now: base)
        // B was first in the queue, so it took `base - 2 ms`: earlier than its own creation.
        let stops = UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot))
        let stopB = stops.first { $0.target == pane(b) }
        XCTAssertEqual(stopB?.newest?.wasSentBack, false)
        XCTAssertEqual(order().first, b)
    }

    // MARK: Scenario 253, a stop with only a mark (cm-128.23; Tom, 2026-11-30 "Same rule", replacing R9)

    /// A mark follows the notification's rule: B's pane, orange and idle, goes first on his mark alone, and not once Send to Back moved
    /// the mark's place past when he set it. With a notification the stop is read through the notification, as `.22` built it.
    func testAStopWithOnlyAMarkOnAWarningPaneGoesFirstUnlessSentBack() throws {
        let fresh = UnreadQueueMark(target: pane(b), queuedAt: Date(timeIntervalSince1970: 50))
        let markOnly = try XCTUnwrap(UnreadQueue.stops(in: [], marks: [fresh]).first)
        XCTAssertNil(markOnly.newest)
        XCTAssertTrue(UnreadQueueCacheOrder.warnsFirst(markOnly, in: workspace), "a stop holding only his mark was held back")

        let moved = UnreadQueueMark(target: pane(b), queuedAt: Date(timeIntervalSince1970: 900), markedAt: Date(timeIntervalSince1970: 50))
        let sentBack = try XCTUnwrap(UnreadQueue.stops(in: [], marks: [moved]).first)
        XCTAssertFalse(UnreadQueueCacheOrder.warnsFirst(sentBack, in: workspace), "a mark Send to Back moved went first")

        setClock(nil)
        XCTAssertFalse(UnreadQueueCacheOrder.warnsFirst(markOnly, in: workspace), "control: with no clock the mark does not go first")
        setClock(.orange)

        store.replaceNotificationsForTesting([notification(surface: b, at: 200)])
        let both = try XCTUnwrap(UnreadQueue.stops(in: store.notifications.map(\.notificationNavigationSnapshot), marks: [moved]).first)
        XCTAssertEqual(both.mark, moved)
        XCTAssertTrue(UnreadQueueCacheOrder.warnsFirst(both, in: workspace), "with a notification the stop is read through it")
    }

    /// The walk's order: the mark-only stop on the warning pane at 10:05 goes ahead of news at 10:01 on a pane with no warning.
    func testAMarkOnlyStopOnAWarningPaneGoesAheadOfOlderNews() {
        store.replaceNotificationsForTesting([notification(surface: a, at: 601)])
        let stops = UnreadQueue.stops(
            in: store.notifications.map(\.notificationNavigationSnapshot),
            marks: [UnreadQueueMark(target: pane(b), queuedAt: Date(timeIntervalSince1970: 605))],
            goesFirst: { [workspace] in UnreadQueueCacheOrder.warnsFirst($0, in: workspace) })
        XCTAssertEqual(stops.map(\.target), [pane(b), pane(a)])
        XCTAssertEqual(stops.map(\.goesFirst), [true, false])
    }

    /// The workspace's own pane mark, through the times it keeps: Send to Back's place moves only the place, so the mark reads sent
    /// back and its stop no longer goes first.
    func testAPaneMarkMovedBySendToBacksPlaceNoLongerGoesFirst() throws {
        workspace.markPanelUnread(b)
        workspace.manualUnreadMarkedAt[b] = Date(timeIntervalSince1970: 50)
        func stop() throws -> UnreadQueueStop {
            try XCTUnwrap(UnreadQueue.stops(in: [], marks: workspace.unreadQueueMarks()).first { $0.target == pane(b) })
        }
        XCTAssertTrue(UnreadQueueCacheOrder.warnsFirst(try stop(), in: workspace), "setup: the fresh mark goes first")

        XCTAssertTrue(workspace.setManualUnreadPlace(panelId: b, at: Date(timeIntervalSince1970: 900)))

        XCTAssertEqual(workspace.manualUnreadMarkedAt[b], Date(timeIntervalSince1970: 50), "Send to Back's place moved when he marked it")
        XCTAssertFalse(UnreadQueueCacheOrder.warnsFirst(try stop(), in: workspace), "the mark Send to Back moved still goes first")
    }

    /// Scenario 253: with the hand's setting off, a stop holding only a mark on a warning pane doesn't go first either.
    func testWithTheHandsSettingOffAMarkOnlyStopDoesNotGoFirst() throws {
        let markOnly = try XCTUnwrap(UnreadQueue.stops(in: [], marks: [UnreadQueueMark(target: pane(b), queuedAt: Date(timeIntervalSince1970: 50))]).first)
        XCTAssertTrue(UnreadQueueCacheOrder.warnsFirst(markOnly, in: workspace), "control: with the setting on it goes first")
        XCTAssertFalse(UnreadQueueCacheOrder.warnsFirst(markOnly, in: workspace, showsAgentActivity: false),
                       "the setting is off and a mark-only stop still went first")
    }

    /// A workspace-level mark and a Dock mark never go first, as before.
    func testAWorkspaceMarkAndADockMarkNeverGoFirst() {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: b)
        let stops = UnreadQueue.stops(in: [], marks: [
            UnreadQueueMark(target: .workspace(tabId: workspace.id, surfaceId: nil), queuedAt: Date(timeIntervalSince1970: 1)),
            UnreadQueueMark(target: .windowDock(dock), queuedAt: Date(timeIntervalSince1970: 2)),
        ])
        XCTAssertEqual(stops.count, 2)
        XCTAssertFalse(stops.contains { UnreadQueueCacheOrder.warnsFirst($0, in: workspace) })
    }

    // MARK: The seam the coordinator holds

    /// The coordinator holds the adapter, not `UnreadQueueCacheOrder`: the adapter asks the app, which resolves the stop's workspace and
    /// answers. A window registered on its own delegate stands for the app. (A line held back here is mut-42 and mut-43.)
    func testTheAdapterAnswersFromTheWorkspaceTheStopNames() async throws {
        try await ClearAgentStateHarness.run { harness in
            let workspace = harness.workspace
            let tabId = workspace.id
            let pane = try XCTUnwrap(workspace.bonsplitController.focusedPaneId)
            let warning = try XCTUnwrap(workspace.newTerminalSurface(inPane: pane, focus: false)).id
            let quiet = try XCTUnwrap(workspace.newTerminalSurface(inPane: pane, focus: false)).id
            workspace.setAgentLifecycle(key: "claude_code", panelId: warning, lifecycle: .idle)
            workspace.agentCacheClocksByPanelId[warning] = AgentCacheClockEntry(
                panelId: warning, agentKey: "claude_code", sessionId: "s", transcriptPath: "/t", phase: .idle,
                requestStartedAt: Date().addingTimeInterval(-50 * 60), lifetime: 3600, state: .orange)
            func stop(_ surface: UUID) throws -> UnreadQueueStop {
                let notification = TerminalNotification(
                    id: UUID(), tabId: tabId, surfaceId: surface, title: "t", subtitle: "", body: "",
                    createdAt: Date(timeIntervalSince1970: 100), queuedAt: Date(timeIntervalSince1970: 100), isRead: false, isPutBack: false)
                return try XCTUnwrap(UnreadQueue.stops(in: [notification.notificationNavigationSnapshot]).first)
            }
            // The coordinator holds the seam as `any UnreadWorkspaceTargeting`, so only a call through the protocol proves the
            // adapter's method is the witness and not the extension's `false` default.
            let adapter = NotificationNavSeamAdapter(owner: harness.appDelegate)
            let targeting: any UnreadWorkspaceTargeting = adapter
            XCTAssertTrue(targeting.cacheWarnsFirst(try stop(warning)), "the adapter did not reach the app's answer for a warning pane")
            XCTAssertFalse(targeting.cacheWarnsFirst(try stop(quiet)), "a pane with no clock went first")
            // The app reads the hand's setting where the row does: off, and no pane goes first.
            let defaults = UserDefaults.standard
            let key = SidebarWorkspaceDetailDefaults.showAgentActivityKey
            let previous = defaults.object(forKey: key)
            defer { if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) } }
            defaults.set(false, forKey: key)
            XCTAssertFalse(targeting.cacheWarnsFirst(try stop(warning)), "the setting is off: the app still sent a pane first")
            defaults.set(true, forKey: key)
            XCTAssertTrue(targeting.cacheWarnsFirst(try stop(warning)), "control: the setting on, the same pane goes first")
            let gone = NotificationNavSeamAdapter(owner: harness.appDelegate)
            gone.owner = nil
            let goneTargeting: any UnreadWorkspaceTargeting = gone
            XCTAssertFalse(goneTargeting.cacheWarnsFirst(try stop(warning)), "an adapter whose app is gone must answer no pane")
        }
    }

    func testAPaneCreatedBeforeSendToBackReadsSentBackForSeveralPanes() {
        seed()
        store.sendToBack([pane(a), pane(b), pane(c)], now: Date())
        XCTAssertEqual(order().last, c)
        XCTAssertFalse(order().first == b, "B's creation is long before the stamps: it reads sent back and does not go first")
    }
}
