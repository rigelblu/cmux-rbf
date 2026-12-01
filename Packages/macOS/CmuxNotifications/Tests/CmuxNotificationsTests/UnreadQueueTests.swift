import Foundation
import Testing
@testable import CmuxNotifications

/// The one copy of the unread queue's grouping and order (cm-128.13, F2): the walk and the store's
/// Send to Back both call `UnreadQueue.stops`. The walk's own behaviour stays in
/// `NotificationNavigationCoordinatorTests`; this suite pins the function directly.
@Suite("UnreadQueue")
struct UnreadQueueTests {
    private func snapshot(
        _ tab: UUID,
        _ surface: UUID?,
        at seconds: TimeInterval,
        id: UUID = UUID(),
        isRead: Bool = false,
        clickAction: NotificationNavClickAction? = nil
    ) -> NotificationNavSnapshot {
        NotificationNavSnapshot(
            id: id, tabId: tab, surfaceId: surface, isRead: isRead,
            queuedAt: Date(timeIntervalSince1970: seconds), clickAction: clickAction
        )
    }

    @Test("panes are grouped by workspace and surface, oldest earliest-queuedAt first")
    func groupsByPaneAndOrdersByEarliestQueuedAt() {
        let tab = UUID(), s1 = UUID(), s2 = UUID()
        let a1 = snapshot(tab, s1, at: 10)
        let a2 = snapshot(tab, s1, at: 40)
        let b = snapshot(tab, s2, at: 20)
        let w = snapshot(tab, nil, at: 30)

        let stops = UnreadQueue.stops(in: [a2, w, b, a1])

        #expect(stops.map(\.target) == [
            .workspace(tabId: tab, surfaceId: s1),
            .workspace(tabId: tab, surfaceId: s2),
            .workspace(tabId: tab, surfaceId: nil)
        ])
        #expect(stops[0].queuedAt == a1.queuedAt, "a pane's place is its earliest unread notification")
        #expect(stops[0].newest?.id == a2.id, "the stop opens the newest one: store order is newest first")
        #expect(stops[0].memberIds == [a2.id, a1.id])
    }

    @Test("two panes queued at the same time: the lower notification id goes first")
    func tieIsBrokenByNotificationId() {
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFE")!
        let first = snapshot(UUID(), UUID(), at: 5, id: high)
        let second = snapshot(UUID(), UUID(), at: 5, id: low)

        #expect(UnreadQueue.stops(in: [first, second]).map(\.tieBreakId) == [low, high])
    }

    @Test("read notifications and click-action notifications make no stop")
    func readAndClickActionNotificationsMakeNoStop() {
        let tab = UUID()
        let read = snapshot(tab, UUID(), at: 1, isRead: true)
        let click = snapshot(tab, UUID(), at: 2, clickAction: .revealInFinder(path: "/tmp"))
        let plain = snapshot(tab, UUID(), at: 3)

        #expect(UnreadQueue.stops(in: [read, click, plain]).map(\.newest?.id) == [plain.id])
    }

    @Test("the excluded pane's stop is left out, workspace-level notifications of its workspace with it")
    func excludedPaneLeavesItsStopOut() {
        let tab = UUID(), pane = UUID()
        let own = snapshot(tab, pane, at: 1)
        let workspaceLevel = snapshot(tab, nil, at: 2)
        let other = snapshot(UUID(), UUID(), at: 3)

        let stops = UnreadQueue.stops(in: [other, workspaceLevel, own], excludingPane: .workspace(tabId: tab, surfaceId: pane))

        #expect(stops.map(\.newest?.id) == [other.id])
    }
}

/// cm-128.22 (Scenario 233): the app names panes that go first; every other pane keeps `.11`'s order.
@Suite("UnreadQueue goes first")
struct UnreadQueueGoesFirstTests {
    private func snapshot(_ tab: UUID, _ surface: UUID, at seconds: TimeInterval) -> NotificationNavSnapshot {
        NotificationNavSnapshot(id: UUID(), tabId: tab, surfaceId: surface, isRead: false,
                                queuedAt: Date(timeIntervalSince1970: seconds), clickAction: nil)
    }

    @Test("named panes go first, oldest first among them; the rest follow in the old order")
    func namedPanesGoFirst() {
        let tab = UUID(), a = UUID(), b = UUID(), c = UUID()
        let notifications = [snapshot(tab, a, at: 601), snapshot(tab, b, at: 1_200), snapshot(tab, c, at: 1_800)]
        let named: Set<UUID> = [b, c]
        let stops = UnreadQueue.stops(in: notifications, goesFirst: { stop in
            if case .workspace(_, let surface) = stop.target, let surface { return named.contains(surface) }
            return false
        })
        #expect(stops.map(\.target) == [.workspace(tabId: tab, surfaceId: b), .workspace(tabId: tab, surfaceId: c),
                                        .workspace(tabId: tab, surfaceId: a)])
        #expect(stops.map(\.goesFirst) == [true, true, false])
    }

    @Test("none named: the order is oldest first, the same as without the argument")
    func noneNamedChangesNothing() {
        let tab = UUID()
        let notifications = [snapshot(tab, UUID(), at: 300), snapshot(tab, UUID(), at: 100), snapshot(tab, UUID(), at: 200)]
        let without = UnreadQueue.stops(in: notifications)
        let with = UnreadQueue.stops(in: notifications, goesFirst: { _ in false })
        #expect(with == without)
        #expect(with.map(\.queuedAt.timeIntervalSince1970) == [100, 200, 300])
        #expect(with.allSatisfy { !$0.goesFirst })
    }

    @Test("the closure reads the built stop: its newest notification and its place")
    func theClosureSeesTheStop() {
        let tab = UUID(), old = UUID(), new = UUID()
        let notifications = [snapshot(tab, new, at: 900), snapshot(tab, old, at: 100)]
        var seen: [Date] = []
        _ = UnreadQueue.stops(in: notifications, goesFirst: { stop in seen.append(stop.queuedAt); return stop.newest?.surfaceId == new })
        #expect(Set(seen) == [Date(timeIntervalSince1970: 900), Date(timeIntervalSince1970: 100)])
        let first = UnreadQueue.stops(in: notifications, goesFirst: { $0.newest?.surfaceId == new }).first
        #expect(first?.target == .workspace(tabId: tab, surfaceId: new))
    }

    @Test("a named pane with a tie keeps the old tie-break among the named")
    func tieAmongNamed() {
        let tab = UUID(), x = UUID(), y = UUID()
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFE")!
        let first = NotificationNavSnapshot(id: high, tabId: tab, surfaceId: x, isRead: false,
            queuedAt: Date(timeIntervalSince1970: 5), clickAction: nil)
        let second = NotificationNavSnapshot(id: low, tabId: tab, surfaceId: y, isRead: false,
            queuedAt: Date(timeIntervalSince1970: 5), clickAction: nil)
        let stops = UnreadQueue.stops(in: [first, second], goesFirst: { _ in true })
        #expect(stops.map(\.tieBreakId) == [low, high])
    }
}

/// cm-128.23: his marks take their places in the one line beside the notifications.
@Suite("UnreadQueue marks")
struct UnreadQueueMarkTests {
    private func note(_ tab: UUID, _ surface: UUID?, at seconds: TimeInterval, id: UUID = UUID()) -> NotificationNavSnapshot {
        NotificationNavSnapshot(id: id, tabId: tab, surfaceId: surface, isRead: false,
                                queuedAt: Date(timeIntervalSince1970: seconds), clickAction: nil)
    }

    private func mark(_ target: UnreadQueueTarget, at seconds: TimeInterval) -> UnreadQueueMark {
        UnreadQueueMark(target: target, queuedAt: Date(timeIntervalSince1970: seconds))
    }

    // Scenario 250, Tom's state before his fourth press
    @Test("Tom's case: fifo marked at 14:14:45 comes before skill at :47 and disk at :50; heading, sent back, is left out")
    func tomsCase() {
        let fifo = UUID(), fifoP = UUID(), skill = UUID(), disk = UUID(), heading = UUID(), headingS = UUID()
        let notes = [note(heading, headingS, at: 55), note(disk, UUID(), at: 50), note(skill, UUID(), at: 47)]
        let fifoMark = mark(.workspace(tabId: fifo, surfaceId: fifoP), at: 45)

        let stops = UnreadQueue.stops(in: notes, marks: [fifoMark], excludingPane: .workspace(tabId: heading, surfaceId: headingS))

        #expect(stops.map(\.target.tabIdForTest) == [fifo, skill, disk])
        #expect(stops.first?.newest == nil)
        #expect(stops.first?.mark == fifoMark)
        #expect(stops.first?.memberIds == [])
    }

    @Test("A notified at 10:01, B marked at 10:05, C notified at 10:09: A, B, C")
    func aMarkBetweenTwoNotifications() {
        let a = UUID(), b = UUID(), c = UUID()
        let stops = UnreadQueue.stops(in: [note(c, UUID(), at: 609), note(a, UUID(), at: 601)],
                                      marks: [mark(.workspace(tabId: b, surfaceId: UUID()), at: 605)])
        #expect(stops.map(\.target.tabIdForTest) == [a, b, c])
    }

    @Test("control: with no marks the queue is the one `.11` returns")
    func noMarksIsTheOldQueue() {
        let tab = UUID()
        let notes = [note(tab, UUID(), at: 300), note(tab, UUID(), at: 100), note(tab, nil, at: 200)]
        #expect(UnreadQueue.stops(in: notes, marks: []) == UnreadQueue.stops(in: notes))
    }

    // Scenario 251
    @Test("a pane's notification and mark are one stop at the earlier place, whichever came first")
    func aNotificationAndAMarkOnOnePaneAreOneStop() throws {
        let tab = UUID(), pane = UUID(), other = UUID()
        let n = note(tab, pane, at: 605)
        let m = mark(.workspace(tabId: tab, surfaceId: pane), at: 601)
        let stops = UnreadQueue.stops(in: [n, note(other, UUID(), at: 603)], marks: [m])
        try #require(stops.count == 2)
        #expect(stops[0].target == .workspace(tabId: tab, surfaceId: pane))
        #expect(stops[0].queuedAt == m.queuedAt)
        #expect(stops[0].tieBreakId == pane, "the mark is the earliest, so its surface id breaks ties")
        #expect(stops[0].newest?.id == n.id)
        #expect(stops[0].mark == m)

        let swapped = UnreadQueue.stops(in: [note(tab, pane, at: 601)], marks: [mark(.workspace(tabId: tab, surfaceId: pane), at: 605)])
        try #require(swapped.count == 1)
        #expect(swapped[0].queuedAt == Date(timeIntervalSince1970: 601))
    }

    @Test("a Dock mark and a notification on the same Dock surface are one stop, whose target is the Dock surface")
    func aDockMarkAndItsNotificationAreOneStop() {
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let n = note(dock.windowId, dock.surfaceId, at: 605)
        let stops = UnreadQueue.stops(in: [n], marks: [mark(.windowDock(dock), at: 601)])
        #expect(stops.count == 1)
        #expect(stops.first?.target == .windowDock(dock))
        #expect(stops.first?.newest?.id == n.id)
        #expect(stops.first?.queuedAt == Date(timeIntervalSince1970: 601))

        let notificationOnly = UnreadQueue.stops(in: [n])
        #expect(notificationOnly.first?.target == .workspace(tabId: dock.windowId, surfaceId: dock.surfaceId), "`.11`'s target, kept")
    }

    @Test("two inner surfaces of one container stay two stops, and the container's mark joins the earlier one")
    func twoInnerSurfacesStayTwoStopsAndTheMarkJoinsTheEarlier() throws {
        let tab = UUID(), container = UUID(), s1 = UUID(), s2 = UUID()
        let owner: (UUID, UUID) -> UUID = { _, surface in surface == s1 || surface == s2 ? container : surface }
        let n1 = note(tab, s1, at: 700), n2 = note(tab, s2, at: 650)
        let m = mark(.workspace(tabId: tab, surfaceId: container), at: 800)

        let stops = UnreadQueue.stops(in: [n1, n2], marks: [m], groupingPanelId: owner)

        try #require(stops.count == 2)
        #expect(stops.map(\.target) == [.workspace(tabId: tab, surfaceId: s2), .workspace(tabId: tab, surfaceId: s1)])
        #expect(stops[0].mark == m, "the mark joined the stop with the earlier place")
        #expect(stops[1].mark == nil)
        #expect(stops[0].queuedAt == Date(timeIntervalSince1970: 650))

        let unmapped = UnreadQueue.stops(in: [n1, n2], marks: [m])
        #expect(unmapped.count == 3, "control: without the map the container's mark is a stop of its own")
    }

    // Scenario 252
    @Test("a workspace mark with no pane and a Dock mark are stops of their own, each at its place")
    func aWorkspaceMarkAndADockMarkAreStopsOfTheirOwn() throws {
        let ws = UUID(), newsTab = UUID()
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let stops = UnreadQueue.stops(in: [note(newsTab, UUID(), at: 603)],
                                      marks: [mark(.windowDock(dock), at: 604), mark(.workspace(tabId: ws, surfaceId: nil), at: 602)])
        #expect(stops.map(\.target.tabIdForTest) == [ws, newsTab, dock.windowId])
        try #require(stops.count == 3)
        #expect(stops[0].target == .workspace(tabId: ws, surfaceId: nil))
        #expect(stops[2].target == .windowDock(dock))
        #expect(stops[0].tieBreakId == ws)
        #expect(stops[2].tieBreakId == dock.surfaceId)
    }

    @Test("the excluded pane drops its mark with its notifications, a container's mark for its inner surface included")
    func theExcludedPaneDropsItsMark() {
        let tab = UUID(), pane = UUID(), container = UUID(), inner = UUID(), other = UUID()
        let owner: (UUID, UUID) -> UUID = { _, surface in surface == inner ? container : surface }
        let marks = [mark(.workspace(tabId: tab, surfaceId: pane), at: 1), mark(.workspace(tabId: tab, surfaceId: container), at: 2),
                     mark(.workspace(tabId: other, surfaceId: UUID()), at: 3)]

        let paneOut = UnreadQueue.stops(in: [], marks: marks, excludingPane: .workspace(tabId: tab, surfaceId: pane), groupingPanelId: owner)
        #expect(paneOut.map(\.queuedAt.timeIntervalSince1970) == [2, 3])
        let innerOut = UnreadQueue.stops(in: [], marks: marks, excludingPane: .workspace(tabId: tab, surfaceId: inner), groupingPanelId: owner)
        #expect(innerOut.map(\.queuedAt.timeIntervalSince1970) == [1, 3])
        let workspaceOut = UnreadQueue.stops(in: [], marks: marks, excludingPane: .workspace(tabId: tab, surfaceId: nil))
        #expect(workspaceOut.map(\.queuedAt.timeIntervalSince1970) == [3])
    }

    @Test("a mark is on its own pane, on its container's inner surface, and a workspace mark is on no single pane")
    func aMarksPaneTest() {
        let tab = UUID(), container = UUID(), inner = UUID()
        let owner: (UUID, UUID) -> UUID = { _, surface in surface == inner ? container : surface }
        let paneMark = mark(.workspace(tabId: tab, surfaceId: container), at: 1)
        #expect(paneMark.isOnPane(.workspace(tabId: tab, surfaceId: container), owningPanelId: owner))
        #expect(paneMark.isOnPane(.workspace(tabId: tab, surfaceId: inner), owningPanelId: owner))
        #expect(!paneMark.isOnPane(.workspace(tabId: tab, surfaceId: inner), owningPanelId: { _, s in s }))
        #expect(paneMark.isOnPane(.workspace(tabId: tab, surfaceId: nil), owningPanelId: owner))
        #expect(!paneMark.isOnPane(nil, owningPanelId: owner))
        let workspaceMark = mark(.workspace(tabId: tab, surfaceId: nil), at: 1)
        #expect(!workspaceMark.isOnPane(.workspace(tabId: tab, surfaceId: container), owningPanelId: owner))
        #expect(workspaceMark.isOnPane(.workspace(tabId: tab, surfaceId: nil), owningPanelId: owner))
        let dock = WindowDockUnreadTarget(windowId: tab, surfaceId: container)
        #expect(mark(.windowDock(dock), at: 1).isOnPane(.windowDock(dock), owningPanelId: owner))
        #expect(!mark(.windowDock(dock), at: 1).isOnPane(.workspace(tabId: tab, surfaceId: container), owningPanelId: owner))
    }

    // Tom, 2026-11-30 "Same rule": a mark keeps two times, as a notification does, and reads as sent back the same way.
    @Test("a mark is sent back only when its place is later than when he marked it; with no marked time given, it is not")
    func aMarksTwoTimes() {
        let target = UnreadQueueTarget.workspace(tabId: UUID(), surfaceId: UUID())
        let fresh = UnreadQueueMark(target: target, queuedAt: Date(timeIntervalSince1970: 600))
        #expect(fresh.markedAt == fresh.queuedAt)
        #expect(!fresh.wasSentBack)
        let moved = UnreadQueueMark(target: target, queuedAt: Date(timeIntervalSince1970: 900), markedAt: Date(timeIntervalSince1970: 600))
        #expect(moved.wasSentBack)
        #expect(moved.markedAt == Date(timeIntervalSince1970: 600))
        let restored = UnreadQueueMark(target: target, queuedAt: Date(timeIntervalSince1970: 600), markedAt: Date(timeIntervalSince1970: 600))
        #expect(!restored.wasSentBack)
        // The stop carries the mark whole, so the app's goes-first rule reads its two times.
        #expect(UnreadQueue.stops(in: [], marks: [moved]).first?.mark?.wasSentBack == true)
    }
}

private extension UnreadQueueTarget {
    var tabIdForTest: UUID {
        switch self {
        case .workspace(let tabId, _): return tabId
        case .windowDock(let dock): return dock.windowId
        }
    }
}
