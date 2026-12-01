import CmuxNotifications
import Foundation

/// One of his marks' two times in ⌘⇧U's queue (cm-128.23, Tom "Same rule"), as a notification has `createdAt` and `queuedAt`: when
/// he set it, and its place. Setting a mark sets both; only Send to Back moves the place, so a place later than the marked time reads
/// as sent back (``UnreadQueueMark/wasSentBack``).
struct UnreadMarkTimes: Equatable, Sendable {
    let markedAt: Date
    var queuedAt: Date

    init(markedAt: Date, queuedAt: Date) {
        self.markedAt = markedAt
        self.queuedAt = queuedAt
    }

    /// A mark set at `date`: both times the same.
    init(at date: Date) { self.init(markedAt: date, queuedAt: date) }

    static func now() -> UnreadMarkTimes { UnreadMarkTimes(at: Date()) }

    /// A mark Send to Back itself sets, on a pane with nothing to send (⌘⌃U's fallback): its place at `date` and its marked time
    /// 1 ms before, so it reads as sent back and never goes first (the lead's call, Scenario 253).
    static func sentBack(at date: Date) -> UnreadMarkTimes {
        UnreadMarkTimes(markedAt: date.addingTimeInterval(-0.001), queuedAt: date)
    }

    func mark(on target: UnreadQueueTarget) -> UnreadQueueMark {
        UnreadQueueMark(target: target, queuedAt: queuedAt, markedAt: markedAt)
    }
}

/// The launch stamps a restore pass gives his saved marks and restored hints in ⌘⇧U's queue (cm-128.23; Q2, Tom: "Start time").
/// One instant L is taken when a pass opens, and the n keys that need a stamp, counted in the snapshot's own order (each window; its
/// workspaces in sidebar order, each workspace's own mark or hint before its panels as saved; then the window's Dock panels), take
/// L − (n − 1 − i) ms, the spacing Send to Back gives its stamps, so they keep sidebar order and the last lands at L. A pass opened
/// inside another joins it, so a launch is one pass whatever order its windows, workspaces and Docks restore in; a workspace
/// restored on its own opens a pass of its own. Keys are the snapshot's own ids: a workspace's `workspaceId`, a panel's `id`.
@MainActor
final class UnreadMarkLaunchStamps {
    static let shared = UnreadMarkLaunchStamps()

    private var depth = 0
    private var stamps: [UUID: Date] = [:]

    /// Opens a pass. The keys not stamped yet take stamps ending at `now`; a key an outer pass stamped keeps its stamp.
    func beginPass(keys: [UUID], at now: Date = Date()) {
        depth += 1
        var seen = Set(stamps.keys)
        let fresh = keys.filter { seen.insert($0).inserted }
        for (index, key) in fresh.enumerated() {
            stamps[key] = now.addingTimeInterval(-Double(fresh.count - 1 - index) / 1000)
        }
    }

    func endPass() {
        depth -= 1
        guard depth <= 0 else { return }
        depth = 0
        stamps = [:]
    }

    /// The stamp the open pass gave `key`, or `nil` outside a pass or for a key it didn't count.
    func stamp(for key: UUID?) -> Date? {
        key.flatMap { stamps[$0] }
    }

    static func keys(windows: [SessionWindowSnapshot]) -> [UUID] {
        windows.flatMap(keys(window:))
    }

    static func keys(window: SessionWindowSnapshot) -> [UUID] {
        keys(workspaces: window.tabManager.workspaces) + (window.dock.map(keys(dock:)) ?? [])
    }

    static func keys(workspaces: [SessionWorkspaceSnapshot]) -> [UUID] {
        workspaces.flatMap(keys(workspace:))
    }

    /// The workspace's own mark with no saved time, or its restored hint, then each panel's.
    static func keys(workspace: SessionWorkspaceSnapshot) -> [UUID] {
        let ownMark = workspace.isManuallyUnread == true
            && workspace.manualUnreadMarkedAt == nil && workspace.manualUnreadQueuedAt == nil
        let ownHint = workspace.hasUnreadIndicator == true && workspace.notifications?.contains { !$0.isRead } != true
        var keys: [UUID] = []
        if ownMark || ownHint, let id = workspace.workspaceId { keys.append(id) }
        for panel in workspace.panels where markNeedsStamp(panel) || hintNeedsStamp(panel) {
            keys.append(panel.id)
        }
        return keys
    }

    /// A window Dock restores marks, never hints.
    static func keys(dock: SessionSplitContainerSnapshot) -> [UUID] {
        dock.panels.filter(markNeedsStamp).map(\.id)
    }

    private static func markNeedsStamp(_ panel: SessionPanelSnapshot) -> Bool {
        panel.isManuallyUnread && panel.manualUnreadMarkedAt == nil && panel.manualUnreadQueuedAt == nil
    }

    private static func hintNeedsStamp(_ panel: SessionPanelSnapshot) -> Bool {
        panel.hasUnreadIndicator == true && panel.notifications?.contains { !$0.isRead } != true
    }
}

extension UnreadMarkTimes {
    /// A saved mark's two times (cm-128.23): both as saved; one saved time copied to the other, so it reads as not sent back, as a
    /// notification's `createdAt` defaults to its `queuedAt`; neither (a file saved before `.23`) at the pass's `stamp`.
    static func restored(markedAt: TimeInterval?, queuedAt: TimeInterval?, stamp: Date?) -> UnreadMarkTimes {
        switch (markedAt, queuedAt) {
        case let (markedAt?, queuedAt?):
            return UnreadMarkTimes(markedAt: Date(timeIntervalSince1970: markedAt), queuedAt: Date(timeIntervalSince1970: queuedAt))
        case let (markedAt?, nil):
            return UnreadMarkTimes(at: Date(timeIntervalSince1970: markedAt))
        case let (nil, queuedAt?):
            return UnreadMarkTimes(at: Date(timeIntervalSince1970: queuedAt))
        case (nil, nil):
            return UnreadMarkTimes(at: stamp ?? Date())
        }
    }

    /// The two times a session snapshot saves, seconds since 1970 as a notification's `queuedAt` is saved.
    var savedMarkedAt: TimeInterval { markedAt.timeIntervalSince1970 }
    var savedQueuedAt: TimeInterval { queuedAt.timeIntervalSince1970 }
}
