public import Foundation

/// Read/mutate seam over the app-target `TerminalNotificationStore`, scoped to
/// what notification navigation needs: the ordered notification list (newest
/// first, as the store maintains it), the set of workspaces that carry an
/// unread indicator, the two manual/restored unread predicates the jump-flash
/// decision consults, and the `markRead(id:)` mutation that confirms an open.
///
/// All methods are synchronous because every navigation flow is one MainActor
/// turn that reads the store and then mutates it without an intervening
/// suspension, exactly like the legacy inline code. A missing store makes every
/// read empty/`false` and `markRead` a no-op (mirroring the legacy
/// `guard let notificationStore` / `notificationStore?` chains).
@MainActor
public protocol NotificationNavigationStoreReading: AnyObject {
    /// The store's notifications in display order (newest first), reduced to
    /// navigation snapshots. Mirrors iterating `notificationStore.notifications`.
    var orderedNotifications: [NotificationNavSnapshot] { get }

    /// The set of workspace ids that currently carry an unread indicator.
    /// Mirrors `notificationStore.workspaceUnreadIndicatorIds`.
    /// cmux-rbf (cm-128.23): the walk no longer reads this; it reads `unreadMarks`. Kept because it is upstream's; a cut would conflict at every sync.
    var workspaceUnreadIndicatorIds: Set<UUID> { get }

    /// Surface-scoped unread targets owned by per-window Docks, oldest first: the order the marks were
    /// set, which was the order the unread walk took them before cm-128.23 (cm-128.11, Tom grill Q94).
    /// cmux-rbf (cm-128.23): the walk no longer reads this; it orders Dock marks by place through `unreadMarks`. Kept because it is
    /// upstream's; a cut would conflict at every sync.
    var windowDockUnreadTargets: [WindowDockUnreadTarget] { get }

    /// Every mark in the unread queue with its place (`cm-128.23`): each workspace pane's mark and contributing restored hint, each
    /// workspace's own mark and restored hint, and each window-Dock surface's mark. The walk orders them among the notifications.
    var unreadMarks: [UnreadQueueMark] { get }

    /// Whether the workspace carries a manually-set unread indicator.
    func hasManualUnread(forTabId tabId: UUID) -> Bool

    /// Whether the workspace carries a session-restored unread indicator.
    func hasRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool

    /// Marks the single notification read after a successful open.
    func markRead(id: UUID)

    /// Clears only the opened per-window Dock surface's manual unread state.
    func clearWindowDockUnread(_ target: WindowDockUnreadTarget)
}
