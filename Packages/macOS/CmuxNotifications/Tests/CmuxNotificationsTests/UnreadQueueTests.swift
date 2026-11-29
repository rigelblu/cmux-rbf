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
        #expect(stops[0].newest.id == a2.id, "the stop opens the newest one: store order is newest first")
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

        #expect(UnreadQueue.stops(in: [read, click, plain]).map(\.newest.id) == [plain.id])
    }

    @Test("the excluded pane's stop is left out, workspace-level notifications of its workspace with it")
    func excludedPaneLeavesItsStopOut() {
        let tab = UUID(), pane = UUID()
        let own = snapshot(tab, pane, at: 1)
        let workspaceLevel = snapshot(tab, nil, at: 2)
        let other = snapshot(UUID(), UUID(), at: 3)

        let stops = UnreadQueue.stops(in: [other, workspaceLevel, own], excludingPane: .workspace(tabId: tab, surfaceId: pane))

        #expect(stops.map(\.newest.id) == [other.id])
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
        _ = UnreadQueue.stops(in: notifications, goesFirst: { stop in seen.append(stop.queuedAt); return stop.newest.surfaceId == new })
        #expect(Set(seen) == [Date(timeIntervalSince1970: 900), Date(timeIntervalSince1970: 100)])
        let first = UnreadQueue.stops(in: notifications, goesFirst: { $0.newest.surfaceId == new }).first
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
