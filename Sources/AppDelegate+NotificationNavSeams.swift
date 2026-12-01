import AppKit
import Bonsplit
import CmuxNotifications
import Foundation

/// App-side adapter that lets the `CmuxNotifications` navigation seams reach
/// `AppDelegate` WITHOUT forming a retain cycle. The coordinator (and the
/// `NotificationClickPerformer`) store their seams as strong `any …` refs, so if
/// `AppDelegate` injected `self` the graph would be
/// `AppDelegate → coordinator → AppDelegate` (a strong cycle). Production is a
/// forever-singleton, but the app-host tests create/replace `AppDelegate`, so a
/// cycle pins the test instance and it can never deallocate.
///
/// The fix: this adapter holds a `weak var owner: AppDelegate?` and conforms to
/// every seam by forwarding to internal `AppDelegate` helpers. `AppDelegate`
/// builds the coordinator and click performer from the adapter, so the graph is
/// `AppDelegate → {adapter, coordinator}; coordinator → adapter (strong);
/// adapter → AppDelegate (weak)` — no strong path back to `AppDelegate`.
///
/// The package keeps STRONG seam storage on purpose: its own tests pass fakes
/// that are only retained by the coordinator. Weakness is introduced here, on
/// the app side, exactly at the `owner` edge. When the owner is alive (the only
/// case that occurs in production and in the package tests) every method is
/// byte-identical to the old `AppDelegate` conformance; when it has deallocated
/// each method degrades to the same empty/no-op/false/nil the seams already use
/// for missing late-bound state.
///
/// Legal per CONVENTIONS §6: the adapter is app-target-owned and keeps the window
/// mechanics, `#if DEBUG` UI-test recorders, and Combine app-side while the
/// orchestration stays in the package.
@MainActor
final class NotificationNavSeamAdapter:
    NotificationNavigationStoreReading,
    MainWindowContextResolving,
    UnreadWorkspaceTargeting,
    NotificationOpenRouting,
    FinderRevealing,
    FocusedNotificationResolving
{
    weak var owner: AppDelegate?

    init(owner: AppDelegate) {
        self.owner = owner
    }

    // MARK: NotificationNavigationStoreReading

    var orderedNotifications: [NotificationNavSnapshot] {
        owner?.orderedNotificationsForNav ?? []
    }

    var workspaceUnreadIndicatorIds: Set<UUID> {
        owner?.workspaceUnreadIndicatorIdsForNav ?? []
    }

    var windowDockUnreadTargets: [WindowDockUnreadTarget] {
        owner?.windowDockUnreadTargetsForNav ?? []
    }

    var unreadMarks: [UnreadQueueMark] { // (cm-128.23)
        owner?.notificationStore?.unreadMarks() ?? []
    }

    func hasManualUnread(forTabId tabId: UUID) -> Bool {
        owner?.navStoreHasManualUnread(forTabId: tabId) ?? false
    }

    func hasRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool {
        owner?.navStoreHasRestoredUnreadIndicator(forTabId: tabId) ?? false
    }

    func markRead(id: UUID) {
        owner?.navMarkRead(id: id)
    }

    func clearWindowDockUnread(_ target: WindowDockUnreadTarget) {
        owner?.navClearWindowDockUnread(target)
    }

    // MARK: MainWindowContextResolving

    var orderedTargetsForUnreadJump: [MainWindowTarget] {
        owner?.orderedTargetsForUnreadJump ?? []
    }

    var activeWorkspaceIdsForUnreadJump: [UUID] {
        owner?.activeWorkspaceIdsForUnreadJump ?? []
    }

    // MARK: UnreadWorkspaceTargeting

    func preferredUnreadPanelIdForJump(workspaceId: UUID) -> UUID? {
        owner?.preferredUnreadPanelIdForJump(workspaceId: workspaceId) ?? nil
    }

    func shouldTriggerManualUnreadJumpFlash(workspaceId: UUID, panelId: UUID) -> Bool {
        owner?.shouldTriggerManualUnreadJumpFlash(workspaceId: workspaceId, panelId: panelId) ?? false
    }

    func triggerUnreadIndicatorDismissFlash(workspaceId: UUID, panelId: UUID) {
        owner?.triggerUnreadIndicatorDismissFlash(workspaceId: workspaceId, panelId: panelId)
    }

    func clearUnreadAfterJump(workspaceId: UUID, panelId: UUID?) {
        owner?.clearUnreadAfterJump(workspaceId: workspaceId, panelId: panelId)
    }

    func representativePanelIdForWorkspaceManualUnread(workspaceId: UUID) -> UUID? { // (cm-128.23)
        owner?.representativePanelIdForWorkspaceManualUnread(workspaceId: workspaceId) ?? nil
    }

    func clearWorkspaceMarkAfterJump(workspaceId: UUID) { // (cm-128.23)
        owner?.notificationStore?.clearWorkspaceMarkAfterJump(forTabId: workspaceId)
    }

    func frontmostFocusedPane() -> UnreadQueueTarget? {
        owner?.frontmostFocusedPane() ?? nil
    }

    func owningPanelId(workspaceId: UUID, surfaceId: UUID) -> UUID {
        owner?.owningPanelId(workspaceId: workspaceId, surfaceId: surfaceId) ?? surfaceId
    }

    func cacheWarnsFirst(_ stop: UnreadQueueStop) -> Bool { // (cm-128.22)
        owner?.cacheWarnsFirst(stop) ?? false
    }

    // MARK: NotificationOpenRouting

    func openRouted(
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        retargetsToLiveSurfaceOwner: Bool,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        owner?.openRouted(
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner,
            notificationId: notificationId,
            scrollRow: scrollRow,
            scrollTotalRows: scrollTotalRows,
            scrollRowSpaceRevision: scrollRowSpaceRevision
        ) ?? false
    }

    func openInWindow(
        windowId: UUID,
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        owner?.openInWindow(
            windowId: windowId,
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            notificationId: notificationId,
            scrollRow: scrollRow,
            scrollTotalRows: scrollTotalRows,
            scrollRowSpaceRevision: scrollRowSpaceRevision
        ) ?? false
    }

    func openInActiveWindowFallback(
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        owner?.openInActiveWindowFallback(
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            notificationId: notificationId,
            scrollRow: scrollRow,
            scrollTotalRows: scrollTotalRows,
            scrollRowSpaceRevision: scrollRowSpaceRevision
        ) ?? false
    }

    func openWindowDockUnread(_ target: WindowDockUnreadTarget) -> Bool {
        owner?.openWindowDockUnread(target) ?? false
    }

    func tabTitle(forTabId tabId: UUID) -> String? {
        owner?.tabTitle(forTabId: tabId) ?? nil
    }

    // MARK: FinderRevealing

    func fileExists(atPath path: String) -> Bool {
        owner?.finderFileExists(atPath: path) ?? false
    }

    func selectFileInFinder(path: String) -> Bool {
        owner?.finderSelectFile(path: path) ?? false
    }

    func openDirectoryInFinder(path: String) -> Bool {
        owner?.finderOpenDirectory(path: path) ?? false
    }

    // MARK: FocusedNotificationResolving

    var hasNotificationStore: Bool {
        owner?.hasNotificationStore ?? false
    }

    func focusedTarget(preferredWindowToken: AnyObject?) -> FocusedNotificationTarget? {
        owner?.focusedTarget(preferredWindowToken: preferredWindowToken) ?? nil
    }

    func windowDockSurfaceIsUnread(_ target: WindowDockUnreadTarget) -> Bool {
        owner?.windowDockSurfaceIsUnread(target) ?? false
    }

    func markWindowDockSurfaceUnread(_ target: WindowDockUnreadTarget) {
        owner?.markWindowDockSurfaceUnread(target)
    }

    func clearWindowDockSurfaceUnread(_ target: WindowDockUnreadTarget) {
        owner?.clearWindowDockSurfaceUnread(target)
    }

    func focusedPanel(forTabId tabId: UUID, surfaceId: UUID?) -> FocusedPanel? {
        owner?.focusedPanel(forTabId: tabId, surfaceId: surfaceId) ?? nil
    }

    func panelHasRestoredUnread(_ panel: FocusedPanel) -> Bool {
        owner?.panelHasRestoredUnread(panel) ?? false
    }

    func workspaceHasContributingRestoredUnread(_ panel: FocusedPanel) -> Bool {
        owner?.workspaceHasContributingRestoredUnread(panel) ?? false
    }

    func panelIsManualUnread(_ panel: FocusedPanel) -> Bool {
        owner?.panelIsManualUnread(panel) ?? false
    }

    func panelIsRepresentativeForWorkspaceManualUnread(_ panel: FocusedPanel) -> Bool {
        owner?.panelIsRepresentativeForWorkspaceManualUnread(panel) ?? false
    }

    func hasVisibleNotificationIndicator(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        owner?.hasVisibleNotificationIndicator(forTabId: tabId, surfaceId: surfaceId) ?? false
    }

    func storeHasManualUnread(forTabId tabId: UUID) -> Bool {
        owner?.storeHasManualUnread(forTabId: tabId) ?? false
    }

    func storeHasRestoredUnread(forTabId tabId: UUID) -> Bool {
        owner?.storeHasRestoredUnread(forTabId: tabId) ?? false
    }

    func workspaceIsUnread(forTabId tabId: UUID) -> Bool {
        owner?.workspaceIsUnread(forTabId: tabId) ?? false
    }

    func storeMarkRead(forTabId tabId: UUID) {
        owner?.storeMarkRead(forTabId: tabId)
    }

    func storeMarkUnread(forTabId tabId: UUID) {
        owner?.storeMarkUnread(forTabId: tabId)
    }

    func storeClearManualUnread(forTabId tabId: UUID) {
        owner?.storeClearManualUnread(forTabId: tabId)
    }

    func markPanelRead(_ panel: FocusedPanel) {
        owner?.markPanelRead(panel)
    }

    func markPanelUnread(_ panel: FocusedPanel) {
        owner?.markPanelUnread(panel)
    }

    // (cm-128.11) Replaces upstream's `markLatestNotificationAsOldestUnread` adapter.
    func sendToBack(_ target: UnreadQueueTarget) -> Bool {
        owner?.sendToBack(target) ?? false
    }

    func storeMarkUnreadAtFormerPlace(_ target: UnreadQueueTarget) -> Bool { // (cm-128.13)
        owner?.storeMarkUnreadAtFormerPlace(target) ?? false
    }
}

/// Internal helpers the `NotificationNavSeamAdapter` forwards to. These are the
/// original seam bodies, lifted off the protocol conformances (which now live on
/// the adapter) and kept on `AppDelegate` so they retain access to the
/// late-bound window/tab/store state. Behavior is byte-identical to the previous
/// `AppDelegate: <seam>` conformances.
extension AppDelegate {
    // MARK: NotificationNavigationStoreReading helpers

    var orderedNotificationsForNav: [NotificationNavSnapshot] {
        guard let notificationStore else { return [] }
        return notificationStore.notifications.map { notification in
            notification.notificationNavigationSnapshot
        }
    }

    var workspaceUnreadIndicatorIdsForNav: Set<UUID> {
        notificationStore?.workspaceUnreadIndicatorIds ?? []
    }

    var windowDockUnreadTargetsForNav: [WindowDockUnreadTarget] {
        notificationStore?.windowDockUnreadTargets ?? []
    }

    func navStoreHasManualUnread(forTabId tabId: UUID) -> Bool {
        notificationStore?.hasManualUnread(forTabId: tabId) ?? false
    }

    func navStoreHasRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool {
        notificationStore?.hasRestoredUnreadIndicator(forTabId: tabId) ?? false
    }

    func navMarkRead(id: UUID) {
        notificationStore?.markRead(id: id)
    }

    func navClearWindowDockUnread(_ target: WindowDockUnreadTarget) {
        notificationStore?.clearWindowDockSurfaceUnread(
            windowId: target.windowId,
            surfaceId: target.surfaceId
        )
    }

    /// Whether `notification` is openable by the jump-to-latest scan. A thin
    /// shim over `NotificationNavSnapshot.isOpenableForJump`, kept so the legacy
    /// predicate name and its unit test remain valid (and prove the package
    /// predicate matches the original contract). The coordinator itself uses the
    /// snapshot predicate directly; this is not on its hot path.
    static func shouldOpenFromJumpToLatestUnread(
        _ notification: TerminalNotification,
        excludingNotificationId excludedNotificationId: UUID? = nil,
        excludingWorkspaceId excludedWorkspaceId: UUID? = nil
    ) -> Bool {
        notification.notificationNavigationSnapshot
        .isOpenableForJump(
            excludingNotificationId: excludedNotificationId,
            excludingWorkspaceId: excludedWorkspaceId
        )
    }

    // MARK: MainWindowContextResolving helpers

    var orderedTargetsForUnreadJump: [MainWindowTarget] {
        // Mirrors the ordering `openLatestWorkspaceUnread` built inline: the
        // preferred registered context (from the key/main window) first, then
        // the session-snapshot ordering, de-duplicated by window id.
        var seenWindowIds = Set<UUID>()
        let preferredContext = preferredRegisteredMainWindowContext(
            preferredWindow: NSApp.keyWindow ?? NSApp.mainWindow
        )
        let orderedContexts = ([preferredContext].compactMap { $0 }
            + sortedMainWindowContextsForSessionSnapshot())
            .filter { seenWindowIds.insert($0.windowId).inserted }
        return orderedContexts.map { context in
            MainWindowTarget(
                windowId: context.windowId,
                workspaceIds: context.tabManager.tabs.map(\.id)
            )
        }
    }

    var activeWorkspaceIdsForUnreadJump: [UUID] {
        // The active (global) tab manager, independent of the window-context
        // registry. Mirrors the legacy `self.tabManager.tabs` fallback so an
        // unread workspace is still resolvable during early startup / VM timing
        // before any main window registers.
        tabManager?.tabs.map(\.id) ?? []
    }

    // MARK: UnreadWorkspaceTargeting helpers

    /// Resolves a workspace for unread-jump operations, falling back to the
    /// active tab manager when the window-context registry has not populated yet
    /// (early startup / VM timing). `workspaceFor(tabId:)` only consults
    /// registered/recoverable routes, so without this fallback the panel
    /// resolution and unread-clear would no-op for exactly the ids that
    /// `activeWorkspaceIdsForUnreadJump` supplies. Mirrors the legacy fallback,
    /// which operated on the concrete `tabManager.tabs` workspace directly.
    private func unreadJumpWorkspace(forTabId tabId: UUID) -> Workspace? {
        workspaceFor(tabId: tabId) ?? tabManager?.tabs.first(where: { $0.id == tabId })
    }

    func preferredUnreadPanelIdForJump(workspaceId: UUID) -> UUID? {
        unreadJumpWorkspace(forTabId: workspaceId)?.preferredUnreadPanelIdForJump()
    }

    func shouldTriggerManualUnreadJumpFlash(workspaceId: UUID, panelId: UUID) -> Bool {
        guard let workspace = unreadJumpWorkspace(forTabId: workspaceId) else { return false }
        return workspace.manualUnreadPanelIds.contains(panelId) ||
            workspace.hasRestoredUnreadIndicator(panelId: panelId) ||
            (notificationStore?.hasManualUnread(forTabId: workspaceId) ?? false) ||
            (notificationStore?.hasRestoredUnreadIndicator(forTabId: workspaceId) ?? false)
    }

    func triggerUnreadIndicatorDismissFlash(workspaceId: UUID, panelId: UUID) {
        if routeNotificationAttentionFlash(
            workspaceID: workspaceId,
            panelID: panelId,
            reason: .unreadIndicatorDismiss
        ) {
            return
        }
        unreadJumpWorkspace(forTabId: workspaceId)?
            .triggerUnreadIndicatorDismissFlash(panelId: panelId)
    }

    /// (cm-128.23) The walk reads a pane's mark or hint here after opening its stop, and that reads the pane only: opening it may
    /// already have dismissed a restored hint, and `Workspace.clearUnreadAfterJump`'s fallback would then read every notification
    /// and mark in the workspace, stops of their own. With no pane, upstream's workspace-wide read stays; the walk never passes none.
    func clearUnreadAfterJump(workspaceId: UUID, panelId: UUID?) {
        guard let workspace = unreadJumpWorkspace(forTabId: workspaceId) else { return }
        guard let panelId else {
            workspace.clearUnreadAfterJump(panelId: nil)
            return
        }
        workspace.markPanelRead(panelId)
    }

    /// The panel a workspace-level mark opens and belongs to (cm-128.23).
    func representativePanelIdForWorkspaceManualUnread(workspaceId: UUID) -> UUID? {
        unreadJumpWorkspace(forTabId: workspaceId)?.representativePanelIdForWorkspaceManualUnread()
    }

    /// The pane he's on: cmux is frontmost and this is the focused pane of the key window (cm-128.11,
    /// Tom grill Q77, Q97), or `nil`. The walk compares it with a stop after mapping both sides through
    /// `owningPanelId` (cm-128.11).
    func frontmostFocusedPane() -> UnreadQueueTarget? {
        guard AppFocusState.isAppFocused() else { return nil }
        return focusedTarget(preferredWindowToken: nil)
    }

    /// The workspace panel that owns `surfaceId` (cm-128.11): a remote tmux pane's container panel,
    /// else the panel itself; an unknown surface maps to itself.
    func owningPanelId(workspaceId: UUID, surfaceId: UUID) -> UUID {
        unreadJumpWorkspace(forTabId: workspaceId)?.surfaceOwnershipTarget(for: surfaceId)?.containerPanelID ?? surfaceId
    }

    func cacheWarnsFirst(_ stop: UnreadQueueStop) -> Bool { // (cm-128.22)
        guard case .workspace(let tabId, _) = stop.target else { return false }
        return UnreadQueueCacheOrder.warnsFirst(
            stop, in: unreadJumpWorkspace(forTabId: tabId),
            showsAgentActivity: SidebarWorkspaceDetailSettings(defaults: .standard).showAgentActivity,
            owningPanelId: { [unowned self] in owningPanelId(workspaceId: $0, surfaceId: $1) })
    }

    // MARK: NotificationOpenRouting helpers

    func openRouted(
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        retargetsToLiveSurfaceOwner: Bool,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        openNotification(
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner,
            notificationId: notificationId,
            scrollPosition: navScrollPosition(
                row: scrollRow,
                totalRows: scrollTotalRows,
                rowSpaceRevision: scrollRowSpaceRevision
            )
        )
    }

    func openInWindow(
        windowId: UUID,
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        guard let context = mainWindowContexts.values.first(where: { $0.windowId == windowId }) else {
            return false
        }
        // openNotificationInContext takes the nested MainWindowContext directly.
        return openNotificationInContext(
            context,
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            notificationId: notificationId,
            scrollPosition: navScrollPosition(
                row: scrollRow,
                totalRows: scrollTotalRows,
                rowSpaceRevision: scrollRowSpaceRevision
            )
        )
    }

    func openInActiveWindowFallback(
        tabId: UUID,
        surfaceId: UUID?,
        panelId: UUID?,
        notificationId: UUID?,
        scrollRow: Int?,
        scrollTotalRows: Int?,
        scrollRowSpaceRevision: UInt64?
    ) -> Bool {
        openNotificationFallback(
            tabId: tabId,
            surfaceId: surfaceId,
            panelId: panelId,
            notificationId: notificationId,
            scrollPosition: navScrollPosition(
                row: scrollRow,
                totalRows: scrollTotalRows,
                rowSpaceRevision: scrollRowSpaceRevision
            )
        )
    }

    func openWindowDockUnread(_ target: WindowDockUnreadTarget) -> Bool {
        guard let dock = windowDockForRegisteredOwner(target.windowId),
              dock.containsPanel(target.surfaceId),
              let manager = tabManagerForWindowDockOwner(target.windowId) else {
            return false
        }
        guard TerminalController.shared.focusAndRevealWindowDock(
            for: dock,
            fallback: manager
        ) else {
            return false
        }
        dock.focusPanelFromDockInteraction(target.surfaceId, window: nil)
        return dock.focusedPanelId == target.surfaceId
    }

    func tabTitle(forTabId tabId: UUID) -> String? {
        tabTitle(for: tabId)
    }

    private func navScrollPosition(
        row: Int?,
        totalRows: Int?,
        rowSpaceRevision: UInt64?
    ) -> TerminalNotificationScrollPosition? {
        guard let row else { return nil }
        return TerminalNotificationScrollPosition(
            row: row,
            totalRows: totalRows,
            rowSpaceRevision: rowSpaceRevision
        )
    }

    // MARK: FinderRevealing helpers

    func finderFileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func finderSelectFile(path: String) -> Bool {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        // `activateFileViewerSelecting` returns no status; the legacy
        // `revealInFinder` returned `true` on this branch.
        return true
    }

    func finderOpenDirectory(path: String) -> Bool {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    // MARK: FocusedNotificationResolving helpers

    var hasNotificationStore: Bool {
        notificationStore != nil
    }

    func focusedTarget(preferredWindowToken: AnyObject?) -> FocusedNotificationTarget? {
        let preferredWindow = preferredWindowToken as? NSWindow
        if let dock = focusedDockStoreForShortcut(preferredWindow: preferredWindow),
           let surfaceId = dock.focusedPanelId,
           dock.containsPanel(surfaceId) {
            return .windowDock(
                WindowDockUnreadTarget(
                    windowId: dock.workspaceId,
                    surfaceId: surfaceId
                )
            )
        }

        // The opaque resolver token is the preferred `NSWindow` the legacy
        // workspace resolver took. It reaches the private first-responder /
        // `FocusedTerminalShortcutContext` resolver in `AppDelegate.swift`.
        guard let target = resolveFocusedNotificationTarget(preferredWindow: preferredWindow) else {
            return nil
        }
        return .workspace(tabId: target.tabId, surfaceId: target.surfaceId)
    }

}
