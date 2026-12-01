public import Foundation

/// One pane in the unread queue: its place and the notification a ⌘⇧U press opens (cm-128.11, moved here by cm-128.13).
public struct UnreadQueueStop: Sendable, Equatable {
    /// The pane: its workspace and surface, or a workspace alone for a workspace-level notification.
    public let target: UnreadQueueTarget
    /// The pane's place: the earliest `queuedAt` among its unread, openable notifications and its mark (`cm-128.23`).
    public let queuedAt: Date
    /// The id of that earliest notification, or the mark's ``UnreadQueueMark/tieBreakId``: the tie-break between two panes queued at
    /// the same time.
    public let tieBreakId: UUID
    /// The pane's newest unread, openable notification: store order is newest first. `nil` for a stop that holds only a mark
    /// (`cm-128.23`).
    public let newest: NotificationNavSnapshot?
    /// Every unread, openable notification of the pane, in the order given.
    public let memberIds: [UUID]
    /// Whether the caller named this stop to go before every other (`cm-128.22`).
    public let goesFirst: Bool
    /// His mark on the pane, if any (`cm-128.23`). A Dock mark makes the stop's target `.windowDock`.
    public let mark: UnreadQueueMark?
}

/// The one copy of the unread queue's grouping and order (cm-128.13, F2). The walk
/// (``NotificationNavigationCoordinator``) and the store's Send to Back both call it, and share its grouping and its tie-break. The
/// walk also names the stops that go first (`cm-128.22`); Send to Back names none, so a menu sends panes back in `.11`'s order.
public enum UnreadQueue {
    /// The queue: unread, openable notifications grouped by pane, with his marks among them (`cm-128.23`), oldest place first, ties
    /// by notification id (a mark's surface id, else its workspace id). The stop is the pane, not the workspace (Tom, grill Q92). A notification with no
    /// surface groups by its workspace.
    /// - Parameters:
    ///   - notifications: the notifications in display order (newest first).
    ///   - excludedPane: a pane whose notifications are left out (⌘⌃U's sent-back pane, or the pane he's on when it holds a
    ///     notification he put back), or `nil`.
    ///   - owningPanelId: maps a surface to the panel that owns it (a remote tmux pane's container), asked one side at a time
    ///     (cm-128.13, step 4b R1). The default, a surface owns itself, matches ids as they are.
    ///   - marks: his marks with their places (`cm-128.23`). Each joins its pane's stop or makes a stop of its own; the default, none,
    ///     is the queue of notifications alone.
    ///   - groupingPanelId: maps a notification's surface to the panel a mark on that pane is kept under (`cm-128.23`), always the
    ///     real owning panel, unlike `owningPanelId`, which is the exclusion's map and nothing else.
    ///   - goesFirst: names the stops that go before every other (`cm-128.22`). It takes the built stop, so it reads the stop's target,
    ///     place and newest notification without a second store lookup. The named stops keep the queue's order among themselves, and
    ///     so do the rest. The default names none, which is `.11`'s order.
    public static func stops(
        in notifications: [NotificationNavSnapshot],
        marks: [UnreadQueueMark] = [], // (cm-128.23)
        excludingPane excludedPane: UnreadQueueTarget? = nil,
        owningPanelId: (_ workspaceId: UUID, _ surfaceId: UUID) -> UUID = { _, surfaceId in surfaceId }, // (cm-128.13)
        groupingPanelId: (_ workspaceId: UUID, _ surfaceId: UUID) -> UUID = { _, surfaceId in surfaceId }, // (cm-128.23)
        goesFirst: ((_ stop: UnreadQueueStop) -> Bool)? = nil // (cm-128.22)
    ) -> [UnreadQueueStop] {
        struct Key: Hashable { let tabId: UUID; let surfaceId: UUID? }
        var order: [Key] = []
        var members: [Key: [NotificationNavSnapshot]] = [:]
        for notification in notifications
        where notification.isOpenableForJump(excludingNotificationId: nil, excludingWorkspaceId: nil)
            && !notification.isOnPane(excludedPane, owningPanelId: owningPanelId) { // (cm-128.13)
            let key = Key(tabId: notification.tabId, surfaceId: notification.surfaceId)
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(notification)
        }
        func earliestNotification(_ key: Key) -> NotificationNavSnapshot? {
            members[key]?.min(by: { lhs, rhs in
                lhs.queuedAt != rhs.queuedAt ? lhs.queuedAt < rhs.queuedAt : lhs.id.uuidString < rhs.id.uuidString
            })
        }

        // (cm-128.23) Each mark joins the stop of the pane it sits on, the notification's surface mapped through `groupingPanelId`
        // (a remote tmux pane's mark is kept under its container panel), or makes a stop of its own. It leaves with the excluded pane
        // through the same map. A stop keeps its earliest mark.
        var markByKey: [Key: UnreadQueueMark] = [:]
        var markOnlyKeys: [Key] = []
        for mark in marks.sorted(by: { $0.queuedAt != $1.queuedAt ? $0.queuedAt < $1.queuedAt : $0.tieBreakId.uuidString < $1.tieBreakId.uuidString })
        where !mark.isOnPane(excludedPane, owningPanelId: groupingPanelId) {
            let key: Key
            switch mark.target {
            case .windowDock(let dock):
                // A global Dock's notification carries the Dock's window id as its workspace id.
                key = Key(tabId: dock.windowId, surfaceId: dock.surfaceId)
            case .workspace(let tabId, let panelId):
                let joined = order.filter { candidate in
                    guard candidate.tabId == tabId else { return false }
                    guard let panelId else { return candidate.surfaceId == nil }
                    guard let surfaceId = candidate.surfaceId else { return false }
                    return surfaceId == panelId || groupingPanelId(tabId, surfaceId) == panelId
                }
                .min { lhs, rhs in
                    guard let l = earliestNotification(lhs), let r = earliestNotification(rhs) else { return false }
                    return l.queuedAt != r.queuedAt ? l.queuedAt < r.queuedAt : l.id.uuidString < r.id.uuidString
                }
                key = joined ?? Key(tabId: tabId, surfaceId: panelId)
            }
            guard markByKey[key] == nil else { continue }
            markByKey[key] = mark
            if members[key] == nil { markOnlyKeys.append(key) }
        }

        return (order + markOnlyKeys).compactMap { key -> UnreadQueueStop? in
            let group = members[key] ?? []
            let mark = markByKey[key]
            let earliest = earliestNotification(key)
            let place: (queuedAt: Date, id: UUID)
            switch (earliest, mark) {
            case (nil, nil):
                return nil
            case (let earliest?, nil):
                place = (earliest.queuedAt, earliest.id)
            case (nil, let mark?):
                place = (mark.queuedAt, mark.tieBreakId)
            case (let earliest?, let mark?):
                let markFirst = mark.queuedAt != earliest.queuedAt
                    ? mark.queuedAt < earliest.queuedAt
                    : mark.tieBreakId.uuidString < earliest.id.uuidString
                place = markFirst ? (mark.queuedAt, mark.tieBreakId) : (earliest.queuedAt, earliest.id)
            }
            let target: UnreadQueueTarget
            if case .windowDock(let dock)? = mark?.target {
                target = .windowDock(dock)
            } else {
                target = .workspace(tabId: key.tabId, surfaceId: key.surfaceId)
            }
            return UnreadQueueStop(
                target: target,
                queuedAt: place.queuedAt,
                tieBreakId: place.id,
                newest: group.first,
                memberIds: group.map(\.id),
                goesFirst: false,
                mark: mark
            )
        }
        .map { stop in
            guard let goesFirst, goesFirst(stop) else { return stop }
            return UnreadQueueStop(target: stop.target, queuedAt: stop.queuedAt, tieBreakId: stop.tieBreakId,
                                   newest: stop.newest, memberIds: stop.memberIds, goesFirst: true, mark: stop.mark)
        }
        .sorted { lhs, rhs in
            if lhs.goesFirst != rhs.goesFirst { return lhs.goesFirst }
            return lhs.queuedAt != rhs.queuedAt
                ? lhs.queuedAt < rhs.queuedAt
                : lhs.tieBreakId.uuidString < rhs.tieBreakId.uuidString
        }
    }
}
