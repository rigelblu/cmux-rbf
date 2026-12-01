import Foundation
import Testing
@testable import CmuxNotifications

// MARK: - Fakes

/// Scriptable notification store: an ordered snapshot list, his marks with their places, and the two unread predicates, with a log
/// of every `markRead`. (cm-128.23) The marks are the one input: the workspace-indicator set and the Dock list `.11`'s walk read
/// are derived from them, so a test states one queue and the walk of either build reads it.
@MainActor
private final class FakeStore: NotificationNavigationStoreReading {
    var orderedNotifications: [NotificationNavSnapshot] = []
    var unreadMarks: [UnreadQueueMark] = []
    var workspaceUnreadIndicatorIds: Set<UUID> {
        Set(unreadMarks.compactMap { if case .workspace(let tabId, _) = $0.target { return tabId } else { return nil } })
    }
    var windowDockUnreadTargets: [WindowDockUnreadTarget] {
        unreadMarks.sorted { $0.queuedAt < $1.queuedAt }
            .compactMap { if case .windowDock(let dock) = $0.target { return dock } else { return nil } }
    }
    var manualUnreadTabs: Set<UUID> = []
    var restoredUnreadTabs: Set<UUID> = []
    private(set) var markedReadIds: [UUID] = []
    private(set) var clearedWindowDockTargets: [WindowDockUnreadTarget] = []

    func hasManualUnread(forTabId tabId: UUID) -> Bool { manualUnreadTabs.contains(tabId) }
    func hasRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool { restoredUnreadTabs.contains(tabId) }
    func markRead(id: UUID) { markedReadIds.append(id) }
    func clearWindowDockUnread(_ target: WindowDockUnreadTarget) {
        clearedWindowDockTargets.append(target)
        unreadMarks.removeAll { $0.target == .windowDock(target) }
    }

    /// Reads a notification the way the app's routed open does on success (cm-128.23).
    func readNotification(_ id: UUID?) {
        orderedNotifications = orderedNotifications.map { n in
            guard n.id == id else { return n }
            return NotificationNavSnapshot(id: n.id, tabId: n.tabId, surfaceId: n.surfaceId, panelId: n.panelId, isRead: true,
                                           queuedAt: n.queuedAt, createdAt: n.createdAt, clickAction: n.clickAction)
        }
    }

    /// Reads every notification on the pane or, with no panel, the workspace, as the app's pane and workspace reads do (cm-128.23).
    func readNotifications(tabId: UUID, panelId: UUID?) {
        for n in orderedNotifications where n.tabId == tabId && (panelId == nil || n.surfaceId == panelId) { readNotification(n.id) }
    }
}

/// Scriptable window resolver: an ordered target list for the unread jump.
@MainActor
private final class FakeWindows: MainWindowContextResolving {
    var orderedTargetsForUnreadJump: [MainWindowTarget] = []
    var activeWorkspaceIdsForUnreadJump: [UUID] = []
}

/// Scriptable unread targeting: a per-workspace preferred panel and flash
/// predicate, with a log of flash + clear calls. (cm-128.23) With `store` set, each read changes the fake store as the app's does:
/// a pane read takes that pane's mark and notifications, a workspace-wide read every mark and notification of the workspace, and the
/// narrow workspace read only the workspace's own mark.
@MainActor
private final class FakeUnreadTargeting: UnreadWorkspaceTargeting {
    var preferredPanelByWorkspace: [UUID: UUID] = [:]
    var representativePanelByWorkspace: [UUID: UUID] = [:]
    var shouldFlashByWorkspacePanel: Set<PanelKey> = []
    private(set) var flashedPanels: [PanelKey] = []
    private(set) var clearedJumps: [(UUID, UUID?)] = []
    private(set) var clearedWorkspaceMarks: [UUID] = []
    weak var store: FakeStore?
    /// Panes the fake reports as "the pane he's on" (focused pane of the key window, app frontmost).
    var frontmostFocusedPanes: [FocusedNotificationTarget] = []

    struct PanelKey: Hashable { let workspaceId: UUID; let panelId: UUID }

    /// As `Workspace.preferredUnreadPanelIdForJump()`: the newest pane mark, else the representative panel.
    func preferredUnreadPanelIdForJump(workspaceId: UUID) -> UUID? {
        if let explicit = preferredPanelByWorkspace[workspaceId] { return explicit }
        let paneMarks = (store?.unreadMarks ?? []).compactMap { mark -> (UUID, Date)? in
            guard case .workspace(let tabId, let panelId?) = mark.target, tabId == workspaceId else { return nil }
            return (panelId, mark.queuedAt)
        }
        return paneMarks.max { $0.1 < $1.1 }?.0 ?? representativePanelByWorkspace[workspaceId]
    }

    func representativePanelIdForWorkspaceManualUnread(workspaceId: UUID) -> UUID? {
        representativePanelByWorkspace[workspaceId]
    }

    func shouldTriggerManualUnreadJumpFlash(workspaceId: UUID, panelId: UUID) -> Bool {
        shouldFlashByWorkspacePanel.contains(PanelKey(workspaceId: workspaceId, panelId: panelId))
    }

    func triggerUnreadIndicatorDismissFlash(workspaceId: UUID, panelId: UUID) {
        flashedPanels.append(PanelKey(workspaceId: workspaceId, panelId: panelId))
    }

    func clearUnreadAfterJump(workspaceId: UUID, panelId: UUID?) {
        clearedJumps.append((workspaceId, panelId))
        guard let store else { return }
        if let panelId, store.unreadMarks.contains(where: { $0.target == .workspace(tabId: workspaceId, surfaceId: panelId) }) {
            store.unreadMarks.removeAll { $0.target == .workspace(tabId: workspaceId, surfaceId: panelId) }
            store.readNotifications(tabId: workspaceId, panelId: panelId)
            return
        }
        store.unreadMarks.removeAll { if case .workspace(let tabId, _) = $0.target { return tabId == workspaceId } else { return false } }
        store.readNotifications(tabId: workspaceId, panelId: nil)
    }

    func clearWorkspaceMarkAfterJump(workspaceId: UUID) {
        clearedWorkspaceMarks.append(workspaceId)
        store?.unreadMarks.removeAll { $0.target == .workspace(tabId: workspaceId, surfaceId: nil) }
    }

    func frontmostFocusedPane() -> UnreadQueueTarget? {
        frontmostFocusedPanes.first
    }

    /// Surfaces whose cache warning sends their pane first (cm-128.22).
    var warnsFirst: Set<UUID> = []
    /// Every stop the walk asked about going first (cm-128.23).
    private(set) var askedGoesFirst: [UnreadQueueStop] = []

    func cacheWarnsFirst(_ stop: UnreadQueueStop) -> Bool {
        askedGoesFirst.append(stop)
        guard case .workspace(_, let surfaceId?) = stop.target else { return false }
        return warnsFirst.contains(surfaceId)
    }

    /// Surfaces whose owning panel differs from the surface id (a remote tmux pane in a container panel).
    var owningPanels: [UUID: UUID] = [:]

    func owningPanelId(workspaceId: UUID, surfaceId: UUID) -> UUID {
        owningPanels[surfaceId] ?? surfaceId
    }
}

/// Recording click router: scriptable success plus a log of performed actions.
@MainActor
private final class FakeClickRouting: NotificationClickRouting {
    var succeeds = true
    private(set) var performed: [NotificationNavClickAction] = []

    func perform(_ action: NotificationNavClickAction) -> Bool {
        performed.append(action)
        return succeeds
    }
}

@MainActor
private func makeCoordinator(
    store: FakeStore = FakeStore(),
    windows: FakeWindows = FakeWindows(),
    unreadTargeting: FakeUnreadTargeting = FakeUnreadTargeting(),
    openRouting: FakeOpenRouting = FakeOpenRouting(),
    clickRouting: FakeClickRouting = FakeClickRouting(),
    focusedResolving: FakeFocusedResolving = FakeFocusedResolving()
) -> NotificationNavigationCoordinator {
    NotificationNavigationCoordinator(
        store: store,
        windows: windows,
        unreadTargeting: unreadTargeting,
        openRouting: openRouting,
        clickRouting: clickRouting,
        focusedResolving: focusedResolving
    )
}

private func mark(_ target: UnreadQueueTarget, at seconds: Int) -> UnreadQueueMark {
    UnreadQueueMark(target: target, queuedAt: Date(timeIntervalSince1970: Double(seconds)))
}

private func short(_ id: UUID?) -> String { id.map { String($0.uuidString.prefix(4)) } ?? "nil" }

private func snapshot(
    tabId: UUID,
    surfaceId: UUID? = nil,
    panelId: UUID? = nil,
    retargetsToLiveSurfaceOwner: Bool = true,
    isRead: Bool = false,
    clickAction: NotificationNavClickAction? = nil,
    scrollRow: Int? = nil,
    scrollTotalRows: Int? = nil,
    scrollRowSpaceRevision: UInt64? = nil,
    queuedAt: Int = 0,
    id: UUID = UUID()
) -> NotificationNavSnapshot {
    NotificationNavSnapshot(
        id: id,
        tabId: tabId,
        surfaceId: surfaceId,
        panelId: panelId,
        retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner,
        isRead: isRead,
        queuedAt: Date(timeIntervalSince1970: Double(queuedAt)),
        clickAction: clickAction,
        scrollRow: scrollRow,
        scrollTotalRows: scrollTotalRows,
        scrollRowSpaceRevision: scrollRowSpaceRevision
    )
}

// MARK: - Jump selection

@Suite(.serialized)
@MainActor
struct NotificationNavigationCoordinatorTests {
    @Test("jumpToOldestUnread opens the only openable unread, skipping a read one")
    func picksTheOpenableUnread() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), tabB = UUID()
        // First (latest) is read, second is the latest *openable* unread.
        let read = snapshot(tabId: tabA, isRead: true)
        let openable = snapshot(tabId: tabB)
        store.orderedNotifications = [read, openable]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        let openedId = coordinator.jumpToOldestUnread()

        #expect(openedId == openable.id)
        // Only the openable one was routed (the read one is skipped); it routes
        // through the full app-side `openNotification` (openRouted) with the
        // notification id, which marks read on success app-side.
        #expect(openRouting.log == ["routed(tab=\(short(tabB)),surf=nil,notif=\(short(openable.id)),row=nil,total=nil)"])
    }

    @Test("jumpToOldestUnread skips notifications with a click action in the scan")
    func skipsClickActionInScan() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let tab = UUID()
        // A click-action notification is not openable-for-jump; with no other
        // unread and no unread-workspace fallback, the jump opens nothing.
        store.orderedNotifications = [snapshot(tabId: tab, clickAction: .revealInFinder(path: "/tmp/x"))]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        let openedId = coordinator.jumpToOldestUnread()

        #expect(openedId == nil)
        #expect(openRouting.log.isEmpty)
    }

    // (cm-128.11) Changed on purpose: the exclusion is the pane, not one notification id, so two
    // notifications on the excluded pane are both skipped and the walk opens another pane.
    @Test("jumpToOldestUnread skips every notification on the excluded pane")
    func honorsExcludedPane() {
        let store = FakeStore()
        let tab = UUID(), surface = UUID()
        let excluded = snapshot(tabId: tab, surfaceId: surface, queuedAt: 1)
        let alsoExcluded = snapshot(tabId: tab, surfaceId: surface, queuedAt: 2)
        let next = snapshot(tabId: UUID(), surfaceId: UUID(), queuedAt: 3)
        store.orderedNotifications = [next, alsoExcluded, excluded]
        let coordinator = makeCoordinator(store: store)

        let openedId = coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: surface))

        #expect(openedId == next.id)
    }

    // MARK: - Window Dock unread fallback

    @Test("window Dock unread opens before workspace fallback and clears only its surface")
    func windowDockUnreadOpensBeforeWorkspaceFallback() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let target = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let workspaceID = UUID()
        store.unreadMarks = [mark(.windowDock(target), at: 1), mark(.workspace(tabId: workspaceID, surfaceId: nil), at: 2)]
        // (cm-128.23) The Dock mark joined first: it opens first, and the workspace mark waits its turn.
        windows.orderedTargetsForUnreadJump = [
            MainWindowTarget(windowId: UUID(), workspaceIds: [workspaceID]),
        ]
        let coordinator = makeCoordinator(
            store: store,
            windows: windows,
            unreadTargeting: unread,
            openRouting: openRouting
        )

        let openedID = coordinator.jumpToOldestUnread()

        #expect(openedID == nil)
        #expect(store.clearedWindowDockTargets == [target])
        #expect(unread.clearedJumps.isEmpty)
        #expect(openRouting.log == [
            "windowDock(window=\(short(target.windowId)),surf=\(short(target.surfaceId)))",
        ])
    }

    // (cm-128.11) Changed on purpose: the Dock target is the one exclusion; the workspace parameter is gone.
    @Test("a Dock surface exclusion does not suppress a sibling window Dock surface")
    func dockExclusionDoesNotSuppressSiblingWindowDockSurface() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let windowID = UUID()
        let focusedTarget = WindowDockUnreadTarget(
            windowId: windowID,
            surfaceId: UUID()
        )
        let siblingTarget = WindowDockUnreadTarget(
            windowId: windowID,
            surfaceId: UUID()
        )
        store.unreadMarks = [mark(.windowDock(focusedTarget), at: 1), mark(.windowDock(siblingTarget), at: 2)]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        _ = coordinator.jumpToOldestUnread(excludingPane: .windowDock(focusedTarget))

        #expect(store.clearedWindowDockTargets == [siblingTarget])
        #expect(openRouting.log == [
            "windowDock(window=\(short(windowID)),surf=\(short(siblingTarget.surfaceId)))",
        ])
    }

    @Test("mark-oldest skips both unread forms on the focused Dock surface")
    func markOldestSkipsNotificationAndManualUnreadForFocusedDockSurface() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let focusedResolving = FakeFocusedResolving()
        let windowID = UUID()
        let focusedTarget = WindowDockUnreadTarget(
            windowId: windowID,
            surfaceId: UUID()
        )
        let siblingTarget = WindowDockUnreadTarget(
            windowId: windowID,
            surfaceId: UUID()
        )
        let focusedNotification = snapshot(
            tabId: windowID,
            surfaceId: focusedTarget.surfaceId
        )
        store.orderedNotifications = [focusedNotification]
        store.unreadMarks = [mark(.windowDock(focusedTarget), at: 1), mark(.windowDock(siblingTarget), at: 2)]
        focusedResolving.focusedTargetValue = .windowDock(focusedTarget)
        focusedResolving.targetsWithNotifications = [.windowDock(focusedTarget)]
        let coordinator = makeCoordinator(
            store: store,
            openRouting: openRouting,
            focusedResolving: focusedResolving
        )

        _ = coordinator.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread()

        #expect(store.markedReadIds.isEmpty)
        #expect(store.clearedWindowDockTargets == [siblingTarget])
        #expect(openRouting.log == [
            "windowDock(window=\(short(windowID)),surf=\(short(siblingTarget.surfaceId)))",
        ])
    }

    @Test("failed window Dock unread open falls through without clearing it")
    func failedWindowDockUnreadFallsThrough() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let target = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let workspaceID = UUID()
        let workspacePanelID = UUID()
        let workspaceWindowID = UUID()
        store.unreadMarks = [mark(.windowDock(target), at: 1), mark(.workspace(tabId: workspaceID, surfaceId: workspacePanelID), at: 2)]
        // (cm-128.23) the workspace pane's mark joined after the Dock mark
        windows.orderedTargetsForUnreadJump = [
            MainWindowTarget(
                windowId: workspaceWindowID,
                workspaceIds: [workspaceID]
            ),
        ]
        unread.preferredPanelByWorkspace[workspaceID] = workspacePanelID
        openRouting.windowDockSucceeds = false
        let coordinator = makeCoordinator(
            store: store,
            windows: windows,
            unreadTargeting: unread,
            openRouting: openRouting
        )

        _ = coordinator.jumpToOldestUnread()

        #expect(store.clearedWindowDockTargets.isEmpty)
        #expect(openRouting.log == [
            "windowDock(window=\(short(target.windowId)),surf=\(short(target.surfaceId)))",
            "window(\(short(workspaceWindowID)),tab=\(short(workspaceID)),surf=\(short(workspacePanelID)),notif=nil,row=nil,total=nil)",
        ])
    }

    // MARK: - Workspace-unread fallback + flash/clear

    @Test("falls back to unread-workspace jump and clears unread, flashing when manual")
    func fallbackJumpFlashesAndClears() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), panel = UUID(), windowId = UUID()
        // No openable notifications, but the workspace carries an unread indicator.
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: windowId, workspaceIds: [tab])]
        unread.preferredPanelByWorkspace[tab] = panel
        unread.shouldFlashByWorkspacePanel = [.init(workspaceId: tab, panelId: panel)]
        let coordinator = makeCoordinator(
            store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting
        )

        let openedId = coordinator.jumpToOldestUnread()

        #expect(openedId == nil) // workspace-unread fallback returns nil notification id
        #expect(openRouting.log == ["window(\(short(windowId)),tab=\(short(tab)),surf=\(short(panel)),notif=nil,row=nil,total=nil)"])
        #expect(unread.flashedPanels == [.init(workspaceId: tab, panelId: panel)])
        #expect(unread.clearedJumps.count == 1)
        #expect(unread.clearedJumps.first?.0 == tab)
        #expect(unread.clearedJumps.first?.1 == panel)
    }

    @Test("workspace-unread jump does NOT flash when not manual, but still clears")
    func fallbackJumpClearsWithoutFlashWhenNotManual() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), panel = UUID(), windowId = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: windowId, workspaceIds: [tab])]
        unread.preferredPanelByWorkspace[tab] = panel
        // shouldFlash is empty → no flash.
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread)

        _ = coordinator.jumpToOldestUnread()

        #expect(unread.flashedPanels.isEmpty)
        #expect(unread.clearedJumps.count == 1)
    }

    @Test("workspace-unread jump that fails to open does not clear or flash")
    func failedWorkspaceJumpDoesNotClear() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        openRouting.windowSucceeds = false
        openRouting.fallbackSucceeds = false
        let tab = UUID()
        let panel = UUID()
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: [tab])]
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        let coordinator = makeCoordinator(
            store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting
        )

        _ = coordinator.jumpToOldestUnread()

        #expect(unread.clearedJumps.isEmpty)
        #expect(unread.flashedPanels.isEmpty)
    }

    @Test("workspace-unread jump falls back to the active tab manager when the window-context registry is empty (early-startup/VM timing)")
    func workspaceUnreadFallsBackToActiveManagerWhenRegistryEmpty() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), panel = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        // Registry lags during early startup: no targets...
        windows.orderedTargetsForUnreadJump = []
        // ...but the active tab manager already owns the unread workspace.
        windows.activeWorkspaceIdsForUnreadJump = [tab]
        unread.preferredPanelByWorkspace[tab] = panel
        let coordinator = makeCoordinator(
            store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting
        )

        _ = coordinator.jumpToOldestUnread()

        // The active-window fallback opened it (the registry loop had nothing).
        #expect(openRouting.log.contains { $0.hasPrefix("fallback(tab=\(String(tab.uuidString.prefix(4)))") })
        #expect(unread.clearedJumps.count == 1)
        #expect(unread.clearedJumps.first?.0 == tab)
    }

    // MARK: - Click action

    @Test("openNotification performs the click action and marks read on success")
    func clickActionMarksReadOnSuccess() {
        let store = FakeStore()
        let click = FakeClickRouting()
        let openRouting = FakeOpenRouting()
        let notif = snapshot(tabId: UUID(), clickAction: .revealInFinder(path: "/tmp/file"))
        let coordinator = makeCoordinator(store: store, openRouting: openRouting, clickRouting: click)

        let opened = coordinator.openNotification(notif)

        #expect(opened)
        #expect(click.performed == [.revealInFinder(path: "/tmp/file")])
        #expect(store.markedReadIds == [notif.id])
        // No window routing for a click-action notification.
        #expect(openRouting.log.isEmpty)
    }

    @Test("openNotification does NOT mark read when the click action fails")
    func clickActionNotMarkedReadOnFailure() {
        let store = FakeStore()
        let click = FakeClickRouting()
        click.succeeds = false
        let notif = snapshot(tabId: UUID(), clickAction: .revealInFinder(path: "/tmp/file"))
        let coordinator = makeCoordinator(store: store, clickRouting: click)

        let opened = coordinator.openNotification(notif)

        #expect(!opened)
        #expect(store.markedReadIds.isEmpty)
    }

    // MARK: - Open routing

    @Test("open delegates to the app-side routed open (which owns window/fallback choice)")
    func openDelegatesToRoutedOpen() {
        let openRouting = FakeOpenRouting()
        let tab = UUID(), surface = UUID(), notifId = UUID()
        let coordinator = makeCoordinator(openRouting: openRouting)

        let opened = coordinator.open(tabId: tab, surfaceId: surface, notificationId: notifId)

        #expect(opened)
        #expect(openRouting.log == ["routed(tab=\(short(tab)),surf=\(short(surface)),notif=\(short(notifId)),row=nil,total=nil)"])
    }

    @Test("openNotification without a click action routes through the app-side routed open")
    func openNotificationWithoutClickActionRoutes() {
        let openRouting = FakeOpenRouting()
        let click = FakeClickRouting()
        let notif = snapshot(tabId: UUID(), surfaceId: UUID())
        let coordinator = makeCoordinator(openRouting: openRouting, clickRouting: click)

        let opened = coordinator.openNotification(notif)

        #expect(opened)
        #expect(click.performed.isEmpty)
        #expect(openRouting.log == ["routed(tab=\(short(notif.tabId)),surf=\(short(notif.surfaceId)),notif=\(short(notif.id)),row=nil,total=nil)"])
    }

    @Test("openNotification routes captured scroll row for terminal notifications")
    func openNotificationRoutesCapturedScrollRow() {
        let openRouting = FakeOpenRouting()
        let panelId = UUID()
        let notif = snapshot(tabId: UUID(), surfaceId: UUID(), panelId: panelId, scrollRow: 42, scrollTotalRows: 100)
        let coordinator = makeCoordinator(openRouting: openRouting)

        let opened = coordinator.openNotification(notif)

        #expect(opened)
        #expect(openRouting.log == ["routed(tab=\(short(notif.tabId)),surf=\(short(notif.surfaceId)),panel=\(short(panelId)),notif=\(short(notif.id)),row=42,total=100)"])
    }

    @Test("openNotification preserves captured row-space revision")
    func openNotificationPreservesCapturedRowSpaceRevision() {
        let openRouting = FakeOpenRouting()
        let notif = snapshot(
            tabId: UUID(),
            surfaceId: UUID(),
            scrollRow: 42,
            scrollTotalRows: 100,
            scrollRowSpaceRevision: 7
        )
        let coordinator = makeCoordinator(openRouting: openRouting)

        #expect(coordinator.openNotification(notif))
        #expect(openRouting.receivedRowSpaceRevisions == [7])
    }

    @Test("source-confined notification navigation preserves its workspace boundary")
    func sourceConfinedNotificationDoesNotEnableLiveRetargeting() {
        let openRouting = FakeOpenRouting()
        let notification = snapshot(
            tabId: UUID(),
            surfaceId: UUID(),
            retargetsToLiveSurfaceOwner: false
        )
        let coordinator = makeCoordinator(openRouting: openRouting)

        #expect(coordinator.openNotification(notification))
        #expect(openRouting.routedRetargetingValues == [false])
    }

    @Test("openNotification by id preserves stored panel and scroll context")
    func openNotificationByIdPreservesStoredContext() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let fallbackTabId = UUID()
        let fallbackSurfaceId = UUID()
        let panelId = UUID()
        let notif = snapshot(tabId: UUID(), surfaceId: UUID(), panelId: panelId, scrollRow: 42, scrollTotalRows: 100)
        store.orderedNotifications = [notif]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        let opened = coordinator.openNotification(
            id: notif.id,
            fallbackTabId: fallbackTabId,
            fallbackSurfaceId: fallbackSurfaceId
        )

        #expect(opened)
        #expect(openRouting.log == ["routed(tab=\(short(notif.tabId)),surf=\(short(notif.surfaceId)),panel=\(short(panelId)),notif=\(short(notif.id)),row=42,total=100)"])
    }

    @Test("openNotification by id falls back when stored notification is missing")
    func openNotificationByIdFallsBackToUserInfoTarget() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let fallbackTabId = UUID()
        let fallbackSurfaceId = UUID()
        let notificationId = UUID()
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        let opened = coordinator.openNotification(
            id: notificationId,
            fallbackTabId: fallbackTabId,
            fallbackSurfaceId: fallbackSurfaceId,
            fallbackRetargetsToLiveSurfaceOwner: false
        )

        #expect(opened)
        #expect(openRouting.log == ["routed(tab=\(short(fallbackTabId)),surf=\(short(fallbackSurfaceId)),notif=\(short(notificationId)),row=nil,total=nil)"])
        #expect(openRouting.routedRetargetingValues == [false])
    }

    // MARK: - Focus signal (the #if DEBUG recorder hook)

    @Test("a successful workspace-unread jump signals onDidFocusForJumpUnread")
    func successfulJumpSignalsFocus() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), panel = UUID(), windowId = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: windowId, workspaceIds: [tab])]
        unread.preferredPanelByWorkspace[tab] = panel
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread)
        var signalled: [(UUID, UUID?)] = []
        coordinator.onDidFocusForJumpUnread = { signalled.append(($0, $1)) }

        _ = coordinator.jumpToOldestUnread()

        #expect(signalled.count == 1)
        #expect(signalled.first?.0 == tab)
        #expect(signalled.first?.1 == panel)
    }

    // MARK: - tabTitle

    @Test("tabTitle forwards to the open router")
    func tabTitleForwards() {
        let openRouting = FakeOpenRouting()
        let tab = UUID()
        openRouting.titles[tab] = "My Workspace"
        let coordinator = makeCoordinator(openRouting: openRouting)

        #expect(coordinator.tabTitle(forTabId: tab) == "My Workspace")
    }

    private func short(_ id: UUID?) -> String { id.map { String($0.uuidString.prefix(4)) } ?? "nil" }
}

// MARK: - The unread queue (cm-128.11)

private func queued(
    _ tab: UUID,
    _ surface: UUID?,
    at t: Int,
    read: Bool = false,
    clickAction: NotificationNavClickAction? = nil,
    id: UUID = UUID()
) -> NotificationNavSnapshot {
    snapshot(
        tabId: tab,
        surfaceId: surface,
        isRead: read,
        clickAction: clickAction,
        queuedAt: t,
        id: id
    )
}

private func asRead(_ s: NotificationNavSnapshot) -> NotificationNavSnapshot {
    queued(s.tabId, s.surfaceId, at: 0, read: true, id: s.id)
}

@Suite(.serialized)
@MainActor
struct UnreadQueueWalkTests {
    private func routedPrefix(_ s: NotificationNavSnapshot) -> String {
        "routed(tab=\(String(s.tabId.uuidString.prefix(4))),surf=\(s.surfaceId.map { String($0.uuidString.prefix(4)) } ?? "nil"),notif=\(String(s.id.uuidString.prefix(4)))"
    }

    // Scenario 150
    @Test("walk opens the pane unread longest first, then the next as each is read")
    func walkOpensOldestQueuedPaneFirst() {
        let store = FakeStore()
        let a = queued(UUID(), UUID(), at: 1)
        let b = queued(UUID(), UUID(), at: 2)
        let c = queued(UUID(), UUID(), at: 3)
        store.orderedNotifications = [c, b, a] // the store is newest first
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == a.id)
        store.orderedNotifications = [c, b, asRead(a)]
        #expect(coordinator.jumpToOldestUnread() == b.id)
        store.orderedNotifications = [c, asRead(b), asRead(a)]
        #expect(coordinator.jumpToOldestUnread() == c.id)
    }

    // Scenario 151
    @Test("a pane that goes unread meanwhile waits behind every one already unread")
    func newArrivalJoinsTheBack() {
        let store = FakeStore()
        let a = queued(UUID(), UUID(), at: 1)
        let b = queued(UUID(), UUID(), at: 2)
        let d = queued(UUID(), UUID(), at: 4)
        store.orderedNotifications = [d, b, a]
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == a.id)
        store.orderedNotifications = [d, b, asRead(a)]
        #expect(coordinator.jumpToOldestUnread() == b.id)
        store.orderedNotifications = [d, asRead(b), asRead(a)]
        #expect(coordinator.jumpToOldestUnread() == d.id)
    }

    // Scenario 152 (walk half): a pane that notifies again keeps its place and opens at its newest text
    @Test("a pane that notified again keeps its place and opens its newest notification")
    func paneThatNotifiedAgainKeepsPlaceAndOpensNewestText() {
        let store = FakeStore()
        let tabA = UUID(), surfaceA = UUID()
        let b = queued(UUID(), UUID(), at: 2)
        let c = queued(UUID(), UUID(), at: 3)
        // t=4: A's new notification replaced its t=1 one and inherited t=1.
        let aNew = queued(tabA, surfaceA, at: 1)
        store.orderedNotifications = [aNew, c, b]
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == aNew.id)
        store.orderedNotifications = [asRead(aNew), c, b]
        #expect(coordinator.jumpToOldestUnread() == b.id)
        store.orderedNotifications = [asRead(aNew), c, asRead(b)]
        #expect(coordinator.jumpToOldestUnread() == c.id)
    }

    // Scenario 153
    @Test("a pane with two unread turns is one stop, opened at its newest")
    func paneWithTwoUnreadTurnsIsOneStop() {
        let store = FakeStore()
        let tabA = UUID(), surfaceA = UUID()
        let aOld = queued(tabA, surfaceA, at: 1)
        let b = queued(UUID(), UUID(), at: 2)
        let aNew = queued(tabA, surfaceA, at: 3)
        store.orderedNotifications = [aNew, b, aOld]
        let openRouting = FakeOpenRouting()
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == aNew.id)
        // The visit reads the whole pane (app side); the next press goes to B.
        store.orderedNotifications = [asRead(aNew), b, asRead(aOld)]
        #expect(coordinator.jumpToOldestUnread() == b.id)
    }

    @Test("two panes of one workspace are two stops")
    func twoPanesOfOneWorkspaceAreTwoStops() {
        let store = FakeStore()
        let tab = UUID()
        let first = queued(tab, UUID(), at: 1)
        let second = queued(tab, UUID(), at: 2)
        store.orderedNotifications = [second, first]
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == first.id)
        store.orderedNotifications = [second, asRead(first)]
        #expect(coordinator.jumpToOldestUnread() == second.id)
    }

    // Scenario 154
    @Test("the pane he's on is read and passed; the press opens the next stop")
    func focusedPaneIsReadAndPassed() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tabA = UUID(), surfaceA = UUID()
        let a = queued(tabA, surfaceA, at: 1)
        let b = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [b, a]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        // A real open moves focus: after B opens, B is the pane he's on, and the press must still end there.
        openRouting.onRoutedOpen = { tab, surface in unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: surface)] }
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == b.id)
        // His pane was opened (which reads it), then B.
        #expect(openRouting.log.count == 2)
        #expect(openRouting.log.first?.hasPrefix(routedPrefix(a)) == true)
        #expect(openRouting.log.last?.hasPrefix(routedPrefix(b)) == true)
    }

    @Test("with only marks left after his pane, the press opens the first mark")
    func focusedPaneThenFirstMark() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), surfaceA = UUID()
        let markedTab = UUID(), markedPanel = UUID(), windowId = UUID()
        store.orderedNotifications = [queued(tabA, surfaceA, at: 1)]
        store.unreadMarks = [mark(.workspace(tabId: markedTab, surfaceId: markedPanel), at: 2)] // (cm-128.23) after A's news
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: windowId, workspaceIds: [markedTab])]
        unread.preferredPanelByWorkspace[markedTab] = markedPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nil)
        #expect(unread.clearedJumps.count == 1)
        #expect(unread.clearedJumps.first?.0 == markedTab)
    }

    @Test("when the next stop is his own pane's mark, the press clears it and opens the next mark")
    func ownPaneMarkIsClearedThenNextMark() {
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let store = FakeStore()
        let ownTab = UUID(), ownPanel = UUID(), otherTab = UUID(), otherPanel = UUID(), windowId = UUID()
        store.unreadMarks = [mark(.workspace(tabId: ownTab, surfaceId: ownPanel), at: 1), mark(.workspace(tabId: otherTab, surfaceId: otherPanel), at: 2)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: windowId, workspaceIds: [ownTab, otherTab])]
        unread.preferredPanelByWorkspace[ownTab] = ownPanel
        unread.preferredPanelByWorkspace[otherTab] = otherPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: ownTab, surfaceId: ownPanel)]
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nil)
        #expect(unread.clearedJumps.map(\.0) == [ownTab, otherTab])
    }

    @Test("with nothing else unread, the press reads his pane and stays")
    func focusedPaneAloneReadsAndStays() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tabA = UUID(), surfaceA = UUID()
        let a = queued(tabA, surfaceA, at: 1)
        store.orderedNotifications = [a]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == a.id)
        #expect(openRouting.log.count == 1)
    }

    // Scenario 155
    @Test("a click-action notification is skipped; a read one is skipped")
    func clickActionAndReadAreSkipped() {
        let store = FakeStore()
        let click = queued(UUID(), UUID(), at: 1, clickAction: .revealInFinder(path: "/tmp/x"))
        let read = queued(UUID(), UUID(), at: 2, read: true)
        let ok = queued(UUID(), UUID(), at: 3)
        store.orderedNotifications = [ok, read, click]
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == ok.id)
    }

    // (cm-128.23) Rewritten on purpose: `.11` asserted news before every mark, whatever its age. With `.23` a mark takes its place in
    // the one line: a Dock mark older than the news opens first, a workspace mark newer than it waits.
    @Test("news and marks take one line by place: an older mark opens before newer news")
    func newsAndMarksTakeOneLineByPlace() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let news = queued(UUID(), UUID(), at: 9)
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let markedTab = UUID()
        store.orderedNotifications = [news]
        store.unreadMarks = [mark(.windowDock(dock), at: 5), mark(.workspace(tabId: markedTab, surfaceId: nil), at: 11)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: [markedTab])]
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nil, "the Dock mark at 5 joined before the news at 9")
        #expect(openRouting.log == ["windowDock(window=\(short(dock.windowId)),surf=\(short(dock.surfaceId)))"])
    }

    // (cm-128.23) Renamed: a Dock mark's order is its place, not the store's list.
    @Test("Dock marks are taken by place, earliest first")
    func dockMarksTakeTheStoreListFromTheFront() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let windowId = UUID()
        let x = WindowDockUnreadTarget(windowId: windowId, surfaceId: UUID())
        let y = WindowDockUnreadTarget(windowId: windowId, surfaceId: UUID())
        store.unreadMarks = [mark(.windowDock(y), at: 2), mark(.windowDock(x), at: 1)]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        _ = coordinator.jumpToOldestUnread()

        #expect(store.clearedWindowDockTargets == [x])
    }

    // The one pane exclusion (⌘⌃U)
    @Test("the excluded pane's notifications are skipped, all of them")
    func excludedPaneSkipsEveryNotificationOnIt() {
        let store = FakeStore()
        let tabA = UUID(), surfaceA = UUID()
        let a1 = queued(tabA, surfaceA, at: 1)
        let a2 = queued(tabA, surfaceA, at: 2)
        let b = queued(UUID(), UUID(), at: 3)
        store.orderedNotifications = [b, a2, a1]
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tabA, surfaceId: surfaceA)) == b.id)
    }

    // (cm-128.13, Scenario 191) The pane he's on holds a notification he put back, so the app passes it as the one exclusion. The
    // coordinator's part is that the exclusion beats the pane-he's-on read: the pane is never opened, and so never read.
    @Test("with his pane excluded while he is on it, and another stop waiting, the press opens the other and never opens his pane")
    func excludedPaneWithAnotherStopWaiting() {
        let store = FakeStore()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), surfaceA = UUID()
        let a = queued(tabA, surfaceA, at: 1)
        let b = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [b, a]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tabA, surfaceId: surfaceA)) == b.id)
        #expect(openRouting.log.count == 1, "only B was opened: \(openRouting.log)")
        #expect(!openRouting.log.contains { $0.contains("tab=\(String(tabA.uuidString.prefix(4)))") }, "his pane was never opened")
    }

    @Test("with his pane excluded while he is on it and nothing else waiting, the press opens nothing")
    func excludedOnlyPaneStaysUnread() {
        let store = FakeStore()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), surfaceA = UUID()
        store.orderedNotifications = [queued(tabA, surfaceA, at: 1)]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tabA, surfaceId: surfaceA)) == nil)
        #expect(openRouting.log.isEmpty, "nothing was opened: \(openRouting.log)")
    }

    // Review R1 (cm-128.11): the tie-break
    @Test("two panes queued at the same time: the lower notification id goes first")
    func tieIsBrokenByNotificationId() {
        let store = FakeStore()
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFE")!
        let first = queued(UUID(), UUID(), at: 5, id: high)
        let second = queued(UUID(), UUID(), at: 5, id: low)
        store.orderedNotifications = [first, second] // the higher id is ahead in store order
        let coordinator = makeCoordinator(store: store)

        #expect(coordinator.jumpToOldestUnread() == low)
    }

    // Review R2 (cm-128.11): Scenario 154 and Q97 for a Dock surface
    @Test("a mark on the Dock surface he's on is cleared and passed; the press opens the next Dock mark")
    func ownDockMarkIsClearedThenNextDockMark() {
        let store = FakeStore()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let windowId = UUID()
        let own = WindowDockUnreadTarget(windowId: windowId, surfaceId: UUID())
        let next = WindowDockUnreadTarget(windowId: windowId, surfaceId: UUID())
        store.unreadMarks = [mark(.windowDock(own), at: 1), mark(.windowDock(next), at: 2)]
        unread.frontmostFocusedPanes = [.windowDock(own)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nil)
        #expect(store.clearedWindowDockTargets == [own, next])
    }

    // Review R3 (cm-128.11): the sent-back pane's mark is not opened again
    @Test("the sent-back pane's workspace mark is skipped; another pane's mark in that workspace is not")
    func sentBackPaneWorkspaceMarkIsExcluded() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), panel = UUID(), otherPanel = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: panel), at: 1)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: [tab])]
        unread.preferredPanelByWorkspace[tab] = panel
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: panel)) == nil)
        #expect(unread.clearedJumps.isEmpty)
        #expect(openRouting.log.isEmpty)

        // With no pane named, the whole workspace's mark is the sent-back one.
        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: nil)) == nil)
        #expect(unread.clearedJumps.isEmpty)

        // The mark belongs to another pane of that workspace: it still opens.
        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: otherPanel)) == nil)
        #expect(unread.clearedJumps.map(\.0) == [tab])
    }

    // Review R6 (cm-128.11, Tom's Q77/Q97, the lead's reading of Q6)
    @Test("a summary older than the pane he's on opens first and leaves that pane unread")
    func summaryOlderThanHisPaneOpensAndHisPaneStaysUnread() {
        let store = FakeStore()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), surfaceA = UUID()
        store.orderedNotifications = [queued(tabA, surfaceA, at: 100)]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let summaryAt = Date(timeIntervalSince1970: 50)
        var asked: [Date?] = []
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        let opened = coordinator.jumpToOldestUnread(openRestartSummary: { before in
            asked.append(before)
            return before.map { summaryAt <= $0 } ?? true
        })

        #expect(opened == nil)
        #expect(openRouting.log.isEmpty, "his pane was not the next stop: not opened, so not read")
        #expect(asked == [Date(timeIntervalSince1970: 100)])
    }

    @Test("a summary between the pane he's on and the next pane opens after his pane is read")
    func summaryAfterHisPaneOpensAfterHisPaneIsRead() {
        let store = FakeStore()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tabA = UUID(), surfaceA = UUID()
        store.orderedNotifications = [queued(UUID(), UUID(), at: 200), queued(tabA, surfaceA, at: 100)]
        unread.frontmostFocusedPanes = [.workspace(tabId: tabA, surfaceId: surfaceA)]
        let summaryAt = Date(timeIntervalSince1970: 150)
        var asked: [Date?] = []
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        let opened = coordinator.jumpToOldestUnread(openRestartSummary: { before in
            asked.append(before)
            return before.map { summaryAt <= $0 } ?? true
        })

        #expect(opened == nil)
        #expect(openRouting.log.count == 1, "his pane opened, which reads it; the next pane did not")
        #expect(asked == [Date(timeIntervalSince1970: 100), Date(timeIntervalSince1970: 200)])
    }

    // Review carry-over (b), cm-128.11: opening a workspace-level notification focuses the workspace's
    // focused pane, which is the pane ⌘⌃U just sent back, and the open reads it.
    @Test("a workspace-level notification in the sent-back pane's workspace is skipped; another workspace's is not")
    func workspaceLevelNotificationInTheSentBackPanesWorkspaceIsExcluded() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), sentBack = UUID(), otherTab = UUID()
        let inSameWorkspace = queued(tab, nil, at: 1)
        let elsewhere = queued(otherTab, nil, at: 2)
        store.orderedNotifications = [elsewhere, inSameWorkspace]
        let coordinator = makeCoordinator(store: store, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: sentBack)) == elsewhere.id)
        #expect(openRouting.log.count == 1, "the sent-back pane's workspace was not opened, so its pane was not read")
    }

    // Review finding 3 (cm-128.11, decision 02): a remote tmux pane is a surface X inside a container panel P.
    @Test("a mark on the container panel of the sent-back remote tmux pane is excluded, and the pane stays unread")
    func sentBackRemoteTmuxPaneMarkOnItsContainerIsExcluded() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), surfaceX = UUID(), containerP = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: containerP), at: 1)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: [tab])]
        unread.preferredPanelByWorkspace[tab] = containerP
        unread.owningPanels[surfaceX] = containerP
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: surfaceX)) == nil)
        #expect(unread.clearedJumps.isEmpty, "the mark on the container panel was read back")
        #expect(openRouting.log.isEmpty)
    }

    @Test("plain unread jump passes the mark on the container panel of the remote tmux pane he is on")
    func remoteTmuxPaneHeIsOnIsPassedWhenTheMarkIsOnItsContainer() {
        let store = FakeStore()
        let windows = FakeWindows()
        let unread = FakeUnreadTargeting()
        let openRouting = FakeOpenRouting()
        let tab = UUID(), surfaceX = UUID(), containerP = UUID()
        let otherTab = UUID(), otherPanel = UUID()
        store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: containerP), at: 1), mark(.workspace(tabId: otherTab, surfaceId: otherPanel), at: 2)]
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: [tab, otherTab])]
        unread.preferredPanelByWorkspace[tab] = containerP
        unread.preferredPanelByWorkspace[otherTab] = otherPanel
        unread.owningPanels[surfaceX] = containerP
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: surfaceX)]
        let coordinator = makeCoordinator(store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nil)
        #expect(unread.clearedJumps.map(\.0) == [tab, otherTab], "his own mark is cleared and passed; the next opens")
    }

    // Narrow check of the finding-3 round (cm-128.11): notifications from remote tmux panes are stored per pane,
    // so two panes in one container are two stops; only the container's own mark belongs to the pane he's on.
    @Test("a sibling remote tmux pane in the same container is its own stop, not the pane he is on")
    func siblingRemoteTmuxPaneInTheSameContainerIsItsOwnStop() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), paneX1 = UUID(), paneX2 = UUID(), containerP = UUID()
        let onX1 = queued(tab, paneX1, at: 1)
        let elsewhere = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [elsewhere, onX1]
        unread.owningPanels[paneX1] = containerP
        unread.owningPanels[paneX2] = containerP
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: paneX2)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == onX1.id, "he is on X2; X1's news is another pane, so it is the stop")
        #expect(openRouting.log.count == 1, "only X1 opens; X1 is not read and passed as his own pane")
    }

    // The stop's side of the mapping (cm-128.11): a stop whose surface is owned by the panel he's on
    // (a tab id inside it, as the app's step-3 mapping read) is his pane, so it is read and passed.
    @Test("a stop whose surface is owned by the panel he is on is his pane, read and passed")
    func stopOwnedByThePanelHeIsOnIsHisPane() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), innerSurface = UUID(), focusedPanel = UUID()
        let onHisPane = queued(tab, innerSurface, at: 1)
        let elsewhere = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [elsewhere, onHisPane]
        unread.owningPanels[innerSurface] = focusedPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: focusedPanel)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == elsewhere.id, "his own pane is read and passed; the next stop opens")
    }

    // cmux-rbf: (cm-128.13, step 4b R1) The exclusion the app derives for a put-back notification on the pane he's on maps one side
    // at a time, as `isFrontmostFocusedPane` does (02_decisions.md, 2026-11-16): a remote tmux pane keyed by its inner surface is the
    // container pane he's on, and the walk must pass it by, never open it (an open reads it).
    @Test("the exclusion reaches a put-back notification keyed by the inner surface of the container he is on")
    func exclusionMapsTheStopsSideThroughItsOwningPanel() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), innerSurface = UUID(), containerPanel = UUID()
        let putBack = queued(tab, innerSurface, at: 1)
        let elsewhere = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [elsewhere, putBack]
        unread.owningPanels[innerSurface] = containerPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: containerPanel)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        let opened = coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: containerPanel), mapsExclusionThroughOwningPanel: true)

        #expect(opened == elsewhere.id, "the press opened the next stop")
        #expect(!openRouting.log.contains { $0.contains("tab=\(String(tab.uuidString.prefix(4)))") }, "his put-back pane was opened, so the app reads it: \(openRouting.log)")
    }

    @Test("the exclusion reaches a put-back notification keyed by the container while he is on its inner surface")
    func exclusionMapsTheFocusedSideThroughItsOwningPanel() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), innerSurface = UUID(), containerPanel = UUID()
        let putBack = queued(tab, containerPanel, at: 1)
        let elsewhere = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [elsewhere, putBack]
        unread.owningPanels[innerSurface] = containerPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: innerSurface)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        let opened = coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: innerSurface), mapsExclusionThroughOwningPanel: true)

        #expect(opened == elsewhere.id, "the press opened the next stop")
        #expect(!openRouting.log.contains { $0.contains("tab=\(String(tab.uuidString.prefix(4)))") }, "his put-back pane was opened, so the app reads it: \(openRouting.log)")
    }

    // cmux-rbf: (cm-128.13, step 7 R3) ⌘⌃U's own exclusion, the pane it just sent back, stays UNMAPPED, as `.11` had it: the store's Send to
    // Back matches a target without the owning-panel map, so mapping the follow-on walk's exclusion would skip a notification ⌘⌃U never
    // sent back. On an inner remote-tmux surface I, N1 keyed by I is sent back; N2, keyed by the container C, is not, and the walk reaches it
    // (it is the pane he's on, so `.11`'s "read it and go on" applies, as before 4b).
    @Test("the exclusion of the pane ⌘⌃U sent back is not mapped: a notification keyed by the container is still a stop")
    func sentBackExclusionDoesNotMapThroughTheOwningPanel() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let focusedResolving = FakeFocusedResolving()
        let tab = UUID(), innerSurface = UUID(), containerPanel = UUID()
        let sentBack = queued(tab, innerSurface, at: 1)
        let notSentBack = queued(tab, containerPanel, at: 2)
        let elsewhere = queued(UUID(), UUID(), at: 3)
        store.orderedNotifications = [elsewhere, notSentBack, sentBack]
        unread.owningPanels[innerSurface] = containerPanel
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: innerSurface)]
        focusedResolving.focusedTargetValue = .workspace(tabId: tab, surfaceId: innerSurface)
        focusedResolving.targetsWithNotifications = [.workspace(tabId: tab, surfaceId: innerSurface)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting, focusedResolving: focusedResolving)

        let opened = coordinator.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread()

        #expect(opened == elsewhere.id, "the press opened the next stop after reading the pane he is on")
        #expect(openRouting.log.contains { $0.contains("notif=\(String(notSentBack.id.uuidString.prefix(4)))") },
                "the notification keyed by the container was skipped, though ⌘⌃U never sent it back: \(openRouting.log)")
        #expect(!openRouting.log.contains { $0.contains("notif=\(String(sentBack.id.uuidString.prefix(4)))") },
                "the notification ⌘⌃U sent back was opened: \(openRouting.log)")
    }

    @Test("control: the same keys on both sides, the exclusion passes his pane by")
    func exclusionWithTheSameKeysPassesHisPaneBy() {
        let store = FakeStore()
        let openRouting = FakeOpenRouting()
        let unread = FakeUnreadTargeting()
        let tab = UUID(), surface = UUID()
        let putBack = queued(tab, surface, at: 1)
        let elsewhere = queued(UUID(), UUID(), at: 2)
        store.orderedNotifications = [elsewhere, putBack]
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: surface)]
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        let opened = coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: surface), mapsExclusionThroughOwningPanel: true)

        #expect(opened == elsewhere.id)
        #expect(!openRouting.log.contains { $0.contains("tab=\(String(tab.uuidString.prefix(4)))") }, "control: his pane is never opened")
    }
}


// MARK: - cm-128.22: a pane whose agent is about to go cold goes first

@Suite(.serialized)
@MainActor
struct NotificationNavigationGoesFirstTests {
    private func queued(_ tab: UUID, _ surface: UUID, at seconds: Int) -> NotificationNavSnapshot {
        snapshot(tabId: tab, surfaceId: surface, queuedAt: seconds)
    }

    @Test("the named pane opens before an older one; with none named the oldest opens")
    func namedPaneOpensFirst() {
        let tab = UUID(), a = UUID(), b = UUID(), c = UUID()
        let na = queued(tab, a, at: 100), nb = queued(tab, b, at: 200), nc = queued(tab, c, at: 300)
        let store = FakeStore()
        store.orderedNotifications = [nc, nb, na]
        let unread = FakeUnreadTargeting()
        #expect(makeCoordinator(store: store, unreadTargeting: unread).jumpToOldestUnread() == na.id)
        unread.warnsFirst = [b]
        #expect(makeCoordinator(store: store, unreadTargeting: unread).jumpToOldestUnread() == nb.id)
    }

    @Test("a restart summary older than the named pane does not open first")
    func summaryOlderThanTheNamedPaneIsNotAskedBeforeIt() {
        let tab = UUID(), a = UUID(), b = UUID()
        let store = FakeStore()
        store.orderedNotifications = [queued(tab, b, at: 200), queued(tab, a, at: 100)]
        let unread = FakeUnreadTargeting()
        unread.warnsFirst = [b]
        var asked: [Date?] = []
        let opened = makeCoordinator(store: store, unreadTargeting: unread).jumpToOldestUnread(openRestartSummary: { before in
            asked.append(before)
            return before.map { Date(timeIntervalSince1970: 50) <= $0 } ?? true
        })
        #expect(opened == store.orderedNotifications.first { $0.surfaceId == b }?.id, "an older summary opened ahead of the pane about to go cold")
        #expect(asked.isEmpty, "the walk asked about a summary before a pane that goes first: \(asked)")
    }

    /// Scenario 234: a and c are older and newer than b; b and c warn. With him on b, the press reads b and opens c; with b and c
    /// read, the next press opens a. Without `goesFirst` the first press opens a.
    @Test("with him on a named pane the press reads it and opens the next named one, then the rest oldest first")
    func onTheNamedPanePassesToTheNextNamedOne() {
        let tab = UUID(), a = UUID(), b = UUID(), c = UUID()
        let na = queued(tab, a, at: 100), nb = queued(tab, b, at: 200), nc = queued(tab, c, at: 300)
        let store = FakeStore()
        store.orderedNotifications = [nc, nb, na]
        let unread = FakeUnreadTargeting()
        unread.warnsFirst = [b, c]
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: b)]
        let openRouting = FakeOpenRouting()
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting)

        #expect(coordinator.jumpToOldestUnread() == nc.id, "the press opened something other than the second warning pane")
        #expect(openRouting.log.count == 2, "it reads the pane he's on, then opens the next: \(openRouting.log)")
        #expect(openRouting.log[0].contains("notif=\(String(nb.id.uuidString.prefix(4)))"), "b was read first: \(openRouting.log)")
        #expect(openRouting.log[1].contains("notif=\(String(nc.id.uuidString.prefix(4)))"), "c was opened second: \(openRouting.log)")

        store.orderedNotifications = [na] // b and c are read now
        unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: c)]
        #expect(coordinator.jumpToOldestUnread() == na.id, "the next press opens the oldest of the rest")
    }

    @Test("the branch every entrance takes, with the exclusion mapped through the owning panel, sends the named pane first too")
    func namedPaneGoesFirstWhenTheExclusionMapsThroughTheOwningPanel() {
        let tab = UUID(), a = UUID(), b = UUID()
        let na = queued(tab, a, at: 100), nb = queued(tab, b, at: 200)
        let store = FakeStore()
        store.orderedNotifications = [nb, na]
        let unread = FakeUnreadTargeting()
        unread.warnsFirst = [b]
        #expect(makeCoordinator(store: store, unreadTargeting: unread).jumpToOldestUnread(mapsExclusionThroughOwningPanel: true) == nb.id)
        #expect(makeCoordinator(store: store, unreadTargeting: unread).jumpToOldestUnread(mapsExclusionThroughOwningPanel: false) == nb.id)
    }

    @Test("the observer is told once per walk how many stops go first and how many there are")
    func theObserverFiresOncePerWalk() {
        let tab = UUID(), a = UUID(), b = UUID(), c = UUID()
        let store = FakeStore()
        store.orderedNotifications = [queued(tab, c, at: 300), queued(tab, b, at: 200), queued(tab, a, at: 100)]
        let unread = FakeUnreadTargeting()
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread)
        var told: [[Int]] = []
        coordinator.queueObserver = { told.append([$0, $1, $2]) } // (cm-128.23) the third count, stops holding only a mark

        _ = coordinator.jumpToOldestUnread()
        unread.warnsFirst = [b, c]
        _ = coordinator.jumpToOldestUnread(mapsExclusionThroughOwningPanel: true)
        store.orderedNotifications = []
        _ = coordinator.jumpToOldestUnread()

        #expect(told == [[0, 3, 0], [2, 3, 0], [0, 0, 0]], "once per walk, with the counts of that walk: \(told)")
    }

    @Test("Ctrl+Cmd+U sends the focused warning pane back through the real marker, and the walk opens the next one, never the pane")
    func ctrlCmdUThroughTheMarkerNeverReopensTheWarningPane() {
        let tab = UUID(), a = UUID(), b = UUID()
        let na = queued(tab, a, at: 100), nb = queued(tab, b, at: 200)
        let store = FakeStore()
        store.orderedNotifications = [nb, na]
        let unread = FakeUnreadTargeting()
        unread.warnsFirst = [b]
        let focused = FakeFocusedResolving()
        focused.focusedTargetValue = .workspace(tabId: tab, surfaceId: b)
        focused.targetsWithNotifications = [.workspace(tabId: tab, surfaceId: b)]
        let openRouting = FakeOpenRouting()
        let coordinator = makeCoordinator(store: store, unreadTargeting: unread, openRouting: openRouting, focusedResolving: focused)

        let opened = coordinator.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread()

        #expect(opened == na.id, "the pane ⌘⌃U sent back opened again because it warns")
        #expect(!openRouting.log.contains { $0.contains("notif=\(String(nb.id.uuidString.prefix(4)))") }, "\(openRouting.log)")
    }

    @Test("Ctrl+Cmd+U's sent-back pane is excluded even while it warns")
    func theExcludedPaneStaysOut() {
        let tab = UUID(), a = UUID(), b = UUID()
        let na = queued(tab, a, at: 100), nb = queued(tab, b, at: 200)
        let store = FakeStore()
        store.orderedNotifications = [nb, na]
        let unread = FakeUnreadTargeting()
        unread.warnsFirst = [b]
        #expect(makeCoordinator(store: store, unreadTargeting: unread)
            .jumpToOldestUnread(excludingPane: .workspace(tabId: tab, surfaceId: b)) == na.id)
    }
}

// MARK: - cm-128.23: one first-in, first-out line, news and marks

/// A walk whose reads change the fake store as the app's do: a routed open reads its notification and moves focus to its pane, and
/// each mark read takes the mark it names (`FakeUnreadTargeting.store`).
@MainActor
private final class MarkWalk {
    let store = FakeStore()
    let windows = FakeWindows()
    let unread = FakeUnreadTargeting()
    let openRouting = FakeOpenRouting()
    let focused = FakeFocusedResolving()
    private(set) lazy var coordinator = makeCoordinator(
        store: store, windows: windows, unreadTargeting: unread, openRouting: openRouting, focusedResolving: focused
    )

    init(windowHolding tabs: [UUID]) {
        unread.store = store
        windows.orderedTargetsForUnreadJump = [MainWindowTarget(windowId: UUID(), workspaceIds: tabs)]
        openRouting.onRoutedNotification = { [store] id in store.readNotification(id) }
        openRouting.onRoutedOpen = { [unread] tab, surface in unread.frontmostFocusedPanes = [.workspace(tabId: tab, surfaceId: surface)] }
    }

    func opened(_ tab: UUID, _ surface: UUID?) -> Bool {
        openRouting.log.last?.contains("tab=\(short(tab)),surf=\(short(surface))") == true
    }
}

private func at(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

extension UnreadQueueWalkTests {
    // Scenario 250, Tom's case: his fourth ⌘⌃U, on `heading`, after he marked `fifo` at 14:14:45 and sent `skill` back at 14:14:47.
    @Test("Tom's case: the press after a send-back opens the pane he marked first, before news that joined after it")
    func tomsFourthPressOpensHisMarkFirst() {
        let fifo = UUID(), skill = UUID(), disk = UUID(), heading = UUID()
        let fifoPanel = UUID(), skillS = UUID(), diskS = UUID(), headingS = UUID()
        let walk = MarkWalk(windowHolding: [fifo, skill, disk, heading])
        let skillN = queued(skill, skillS, at: 47), diskN = queued(disk, diskS, at: 50), headingN = queued(heading, headingS, at: 55)
        walk.store.orderedNotifications = [headingN, diskN, skillN]
        walk.store.unreadMarks = [mark(.workspace(tabId: fifo, surfaceId: fifoPanel), at: 45)]

        let opened = walk.coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: heading, surfaceId: headingS))

        #expect(opened == nil, "a mark opened, so no notification id comes back; got \(String(describing: opened)) (skill is \(skillN.id))")
        #expect(walk.opened(fifo, fifoPanel), "fifo's marked pane opened: \(walk.openRouting.log)")
    }

    // Scenario 250, second case, and Scenario 258's first staging through the walk: A notified, B marked, C notified.
    @Test("A notified at 10:01, B marked at 10:05, C notified at 10:09: the presses open A, B, C")
    func aMarkBetweenTwoNotificationsOpensBetweenThem() {
        let a = UUID(), b = UUID(), c = UUID(), aS = UUID(), bP = UUID(), cS = UUID()
        let walk = MarkWalk(windowHolding: [a, b, c])
        let na = queued(a, aS, at: 601), nc = queued(c, cS, at: 609)
        walk.store.orderedNotifications = [nc, na]
        walk.store.unreadMarks = [mark(.workspace(tabId: b, surfaceId: bP), at: 605)]

        #expect(walk.coordinator.jumpToOldestUnread() == na.id)
        #expect(walk.coordinator.jumpToOldestUnread() == nil, "B's mark is the second stop")
        #expect(walk.opened(b, bP), "\(walk.openRouting.log)")
        #expect(walk.coordinator.jumpToOldestUnread() == nc.id)
    }

    // Scenario 251
    @Test("a pane with a notification at 10:05 and his mark at 10:01 is one stop at 10:01, and one press reads both")
    func aPaneWithANotificationAndAMarkIsOneStopReadInOnePress() {
        let tab = UUID(), p1 = UUID(), other = UUID(), p2 = UUID()
        let walk = MarkWalk(windowHolding: [tab, other])
        let n1 = queued(tab, p1, at: 605), n2 = queued(other, p2, at: 603)
        walk.store.orderedNotifications = [n1, n2]
        walk.store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: p1), at: 601)]

        #expect(walk.coordinator.jumpToOldestUnread() == n1.id, "the marked pane's place is 10:01, ahead of the pane at 10:03")
        #expect(walk.unread.clearedJumps.count == 1, "the press read the pane's mark once: \(walk.unread.clearedJumps)")
        #expect(walk.unread.clearedJumps.first?.0 == tab && walk.unread.clearedJumps.first?.1 == p1)
        #expect(walk.store.unreadMarks.isEmpty)
        #expect(walk.coordinator.jumpToOldestUnread() == n2.id, "the second press opens the 10:03 pane")
        #expect(walk.unread.clearedJumps.count == 1, "nothing read the first pane again: \(walk.unread.clearedJumps)")
    }

    // Scenario 251, a remote tmux pane: the mark is kept under the container panel C, the notification names the inner surface S.
    @Test("a remote tmux pane's mark on its container and notification on its inner surface are one stop through the default walk")
    func aRemoteTmuxPaneIsOneStopThroughTheDefaultWalk() {
        let tab = UUID(), container = UUID(), inner = UUID(), other = UUID(), otherS = UUID()
        let walk = MarkWalk(windowHolding: [tab, other])
        walk.unread.owningPanels[inner] = container
        let onInner = queued(tab, inner, at: 605), elsewhere = queued(other, otherS, at: 603)
        walk.store.orderedNotifications = [onInner, elsewhere]
        walk.store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: container), at: 601)]

        #expect(walk.coordinator.jumpToOldestUnread() == onInner.id, "one stop at the mark's place, opened at its notification")
        #expect(walk.unread.clearedJumps.map(\.1) == [container], "the same press read the container's mark")
        #expect(walk.coordinator.jumpToOldestUnread() == elsewhere.id)
    }

    @Test("after Ctrl+Cmd+U's send-back the remote tmux pane is still one stop: the grouping map is real whatever the exclusion's")
    func aRemoteTmuxPaneIsOneStopAfterSendToBack() {
        let tab = UUID(), container = UUID(), inner = UUID(), sentTab = UUID(), sentS = UUID()
        let walk = MarkWalk(windowHolding: [tab, sentTab])
        walk.unread.owningPanels[inner] = container
        let onInner = queued(tab, inner, at: 605), sent = queued(sentTab, sentS, at: 700)
        walk.store.orderedNotifications = [sent, onInner]
        walk.store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: container), at: 601)]
        walk.focused.focusedTargetValue = .workspace(tabId: sentTab, surfaceId: sentS)
        walk.focused.targetsWithNotifications = [.workspace(tabId: sentTab, surfaceId: sentS)]

        let opened = walk.coordinator.markFocusedNotificationAsOldestUnreadAndJumpToNextLatestUnread()

        #expect(opened == onInner.id, "the walk split the pane into a mark stop and a news stop: \(walk.openRouting.log)")
        #expect(walk.unread.clearedJumps.map(\.1) == [container])
    }

    // Scenario 252
    @Test("a workspace mark at 10:02, news at 10:03 and a Dock mark at 10:04 open in that order, a summary asked at each place")
    func aWorkspaceMarkADockMarkAndNewsEachTakeTheirPlace() {
        let ws = UUID(), rep = UUID(), newsTab = UUID(), newsS = UUID()
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let walk = MarkWalk(windowHolding: [ws, newsTab])
        walk.unread.representativePanelByWorkspace[ws] = rep
        let news = queued(newsTab, newsS, at: 603)
        walk.store.orderedNotifications = [news]
        walk.store.unreadMarks = [mark(.windowDock(dock), at: 604), mark(.workspace(tabId: ws, surfaceId: nil), at: 602)]
        var asked: [Date?] = []
        let noSummary: (Date?) -> Bool = { asked.append($0); return false }

        #expect(walk.coordinator.jumpToOldestUnread(openRestartSummary: noSummary) == nil)
        #expect(walk.opened(ws, rep), "the workspace mark opened at its representative panel: \(walk.openRouting.log)")
        #expect(walk.coordinator.jumpToOldestUnread(openRestartSummary: noSummary) == news.id)
        #expect(walk.coordinator.jumpToOldestUnread(openRestartSummary: noSummary) == nil)
        #expect(walk.store.clearedWindowDockTargets == [dock])
        #expect(walk.coordinator.jumpToOldestUnread(openRestartSummary: noSummary) == nil)
        #expect(asked == [at(602), at(603), at(604), nil], "\(asked)")
    }

    @Test("a restart summary at 10:01 opens before a workspace mark at 10:02")
    func aSummaryOlderThanAMarkOpensFirst() {
        let ws = UUID()
        let walk = MarkWalk(windowHolding: [ws])
        walk.unread.representativePanelByWorkspace[ws] = UUID()
        walk.store.unreadMarks = [mark(.workspace(tabId: ws, surfaceId: nil), at: 602)]
        var asked: [Date?] = []

        let opened = walk.coordinator.jumpToOldestUnread(openRestartSummary: { before in
            asked.append(before)
            return before.map { at(601) <= $0 } ?? true
        })

        #expect(opened == nil)
        #expect(walk.openRouting.log.isEmpty, "the mark opened ahead of the older summary: \(walk.openRouting.log)")
        #expect(asked == [at(602)])
    }

    @Test("opening a workspace mark reads that mark only: another pane's mark in the workspace stays")
    func openingAWorkspaceMarkReadsThatMarkOnly() {
        let ws = UUID(), rep = UUID(), p2 = UUID()
        let walk = MarkWalk(windowHolding: [ws])
        walk.unread.representativePanelByWorkspace[ws] = rep
        walk.store.unreadMarks = [mark(.workspace(tabId: ws, surfaceId: nil), at: 602), mark(.workspace(tabId: ws, surfaceId: p2), at: 700)]

        _ = walk.coordinator.jumpToOldestUnread()

        #expect(walk.opened(ws, rep), "\(walk.openRouting.log)")
        #expect(walk.unread.clearedWorkspaceMarks == [ws])
        #expect(walk.unread.clearedJumps.isEmpty, "the workspace-wide read ran: \(walk.unread.clearedJumps)")
        #expect(walk.store.unreadMarks == [mark(.workspace(tabId: ws, surfaceId: p2), at: 700)])
    }

    // Scenario 253, the walk's half: the stop handed to the goes-first question carries both, and goes first by its notification.
    @Test("a stop with a notification and a mark on a warning pane goes first, and the question sees both")
    func aStopWithANotificationAndAMarkGoesFirstByItsNotification() {
        let tab = UUID(), warning = UUID(), older = UUID(), olderS = UUID()
        let walk = MarkWalk(windowHolding: [tab, older])
        walk.unread.warnsFirst = [warning]
        let onWarning = queued(tab, warning, at: 900), news = queued(older, olderS, at: 100)
        walk.store.orderedNotifications = [onWarning, news]
        walk.store.unreadMarks = [mark(.workspace(tabId: tab, surfaceId: warning), at: 800)]

        #expect(walk.coordinator.jumpToOldestUnread() == onWarning.id)
        let asked = walk.unread.askedGoesFirst.first { $0.target == .workspace(tabId: tab, surfaceId: warning) }
        #expect(asked?.newest?.id == onWarning.id)
        #expect(asked?.mark == mark(.workspace(tabId: tab, surfaceId: warning), at: 800))
        #expect(asked?.queuedAt == at(800))
    }

    // Scenario 254, the walk's half: the exclusion compares the workspace mark's representative panel, not the newest pane mark.
    @Test("Ctrl+Cmd+U on P2 with a newer pane mark leaves P1's workspace mark in the queue; on P1 it leaves it out")
    func theExclusionComparesTheRepresentativePanel() {
        let ws = UUID(), p1 = UUID(), p2 = UUID()
        let walk = MarkWalk(windowHolding: [ws])
        walk.unread.representativePanelByWorkspace[ws] = p1
        walk.store.unreadMarks = [mark(.workspace(tabId: ws, surfaceId: nil), at: 601), mark(.workspace(tabId: ws, surfaceId: p2), at: 603)]

        #expect(walk.coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: ws, surfaceId: p1)) == nil)
        #expect(walk.openRouting.log.count == 1 && walk.opened(ws, p2), "only P2's own mark is left to open: \(walk.openRouting.log)")

        let second = MarkWalk(windowHolding: [ws])
        second.unread.representativePanelByWorkspace[ws] = p1
        second.store.unreadMarks = [mark(.workspace(tabId: ws, surfaceId: nil), at: 601), mark(.workspace(tabId: ws, surfaceId: p2), at: 603)]
        #expect(second.coordinator.jumpToOldestUnread(excludingPane: .workspace(tabId: ws, surfaceId: p2)) == nil)
        #expect(second.opened(ws, p1), "P1's workspace mark was left out with P2: \(second.openRouting.log)")
        #expect(second.unread.clearedWorkspaceMarks == [ws])
    }

    // Scenario 258's second staging through the walk: D marked first and notified after, E notified after D.
    @Test("D marked then notified, E notified after: call 1 opens D and reads both, call 2 opens E, call 3 stays")
    func theFirstOpenReadsTheMarkSoTheThirdCallStays() {
        let d = UUID(), dP = UUID(), e = UUID(), eS = UUID()
        let walk = MarkWalk(windowHolding: [d, e])
        let nd = queued(d, dP, at: 2), ne = queued(e, eS, at: 3)
        walk.store.orderedNotifications = [ne, nd]
        walk.store.unreadMarks = [mark(.workspace(tabId: d, surfaceId: dP), at: 1)]

        #expect(walk.coordinator.jumpToOldestUnread() == nd.id)
        #expect(walk.store.unreadMarks.isEmpty, "D's row still shows his dot after call 1")
        #expect(walk.coordinator.jumpToOldestUnread() == ne.id)
        let opens = walk.openRouting.log.count
        #expect(walk.coordinator.jumpToOldestUnread() == nil)
        #expect(walk.openRouting.log.count == opens, "call 3 went back to D: \(walk.openRouting.log)")
    }

    @Test("the observer counts the stops that hold only a mark; each open reports its kind and place")
    func theObserversReportMarks() {
        let a = UUID(), aS = UUID(), b = UUID(), bP = UUID(), ws = UUID(), c = UUID(), cS = UUID()
        let dock = WindowDockUnreadTarget(windowId: UUID(), surfaceId: UUID())
        let walk = MarkWalk(windowHolding: [a, b, ws, c])
        walk.unread.representativePanelByWorkspace[ws] = UUID()
        walk.store.orderedNotifications = [queued(c, cS, at: 609), queued(a, aS, at: 601)]
        walk.store.unreadMarks = [mark(.workspace(tabId: b, surfaceId: bP), at: 605), mark(.workspace(tabId: ws, surfaceId: nil), at: 606),
                                  mark(.windowDock(dock), at: 607)]
        var told: [[Int]] = []
        var kinds: [String] = []
        walk.coordinator.queueObserver = { told.append([$0, $1, $2]) }
        walk.coordinator.openObserver = { kinds.append("\($0.rawValue)@\(Int($1.timeIntervalSince1970))") }

        for _ in 0..<5 { _ = walk.coordinator.jumpToOldestUnread() }

        #expect(told.first == [0, 5, 3], "\(told)")
        #expect(kinds == ["news@601", "mark@605", "workspace@606", "dock@607", "news@609"], "\(kinds)")
    }
}
