import CmuxCore
import CmuxSidebar
import CmuxWorkspaces
import Foundation

/// Immutable inputs used to assemble one workspace row when a lazy stack realizes it.
///
/// The sidebar owner resolves every live model read into this value before the
/// `LazyVStack`. Context-menu notifications and row-specific action closures
/// are intentionally assembled later so parent invalidations stay O(values),
/// not O(full row subtrees).
struct SidebarWorkspaceRowInput {
    let workspaceId: UUID
    let groupId: UUID?
    /// Whether this workspace is projected into a generated color section
    /// (`#cm-56`). Resolved once by the sidebar owner from the shared
    /// projection so both renderers indent from one answer.
    let isColorSectionMember: Bool
    let index: Int
    let workspaceCount: Int
    let workspace: SidebarWorkspaceSnapshotBuilder.Snapshot
    let isActive: Bool
    let isMultiSelected: Bool
    let hasUserCustomTitle: Bool
    let hasCustomTitle: Bool
    let hasCustomDescription: Bool
    let customTitle: String?
    let workspaceShortcutDigit: Int?
    let workspaceShortcutModifierSymbol: String
    let canCloseWorkspace: Bool
    let unreadCount: Int
    var markedUnread: Bool = false
    var unreadCountIncludingMarks: Int { unreadCount + (markedUnread ? 1 : 0) }
    let latestNotificationText: String?
    let showsAgentActivity: Bool
    let rowSpacing: CGFloat
    let showsModifierShortcutHints: Bool
    let isPointerHovering: Bool
    // Drop validation is owned by the parent overlay; rows carry only the
    // paint state needed for the dragged row and its indicator lines.
    let isBeingDragged: Bool
    let topDropIndicatorVisible: Bool
    let bottomDropIndicatorVisible: Bool
    let settings: SidebarTabItemSettingsSnapshot
    let isChecklistExpanded: Bool
    let checklistAddFieldActivationToken: Int
    let isChecklistPopoverPresented: Bool
    let isRemoteContextMenuEligible: Bool
    let remoteConnectionState: WorkspaceRemoteConnectionState
    let contextMenuPinState: WorkspaceActionDispatcher.PinState?
    let inferredTaskStatus: WorkspaceTaskStatus
    let activeTodoOverride: WorkspaceTaskStatus?
    let isTodoStatusHidden: Bool
    /// How many groups hold this row; 0 in a window with no nested group, where `groupId` alone says it (#cm-106).
    var depth: Int = 0
    /// The cache clocks that show: the snapshot's candidates filtered at the unread boundary (cm-128.21).
    var shownCacheCandidates: [SidebarAgentCacheCandidate] = []
    /// The level a reorder drop lands at, set only on a row that draws a drop line, for the line's indent (#cm-106).
    var dropLineLevel: Int? = nil
    /// The SwiftUI list's width, for the cap on the indent; nil in the AppKit list, which reads its own (#cm-106).
    var listWidth: CGFloat? = nil
    let hasManualCustomColor: Bool

    @MainActor
    func rowSnapshot(list: SidebarWorkspaceRowsSnapshot) -> SidebarWorkspaceRowSnapshot {
        let targetAggregate = list.contextMenuTargetAggregate(for: self)
        return SidebarWorkspaceRowSnapshot(
            workspaceId: workspaceId,
            groupId: groupId,
            isColorSectionMember: isColorSectionMember,
            index: index,
            workspaceCount: workspaceCount,
            workspace: workspace,
            isActive: isActive,
            isMultiSelected: isMultiSelected,
            hasUserCustomTitle: hasUserCustomTitle,
            hasCustomTitle: hasCustomTitle,
            hasCustomDescription: hasCustomDescription,
            customTitle: customTitle,
            workspaceShortcutDigit: workspaceShortcutDigit,
            workspaceShortcutModifierSymbol: workspaceShortcutModifierSymbol,
            canCloseWorkspace: canCloseWorkspace,
            unreadCount: unreadCount,
            markedUnread: markedUnread,
            latestNotificationText: latestNotificationText,
            showsAgentActivity: showsAgentActivity,
            rowSpacing: rowSpacing,
            showsModifierShortcutHints: showsModifierShortcutHints,
            isPointerHovering: isPointerHovering,
            isBeingDragged: isBeingDragged,
            topDropIndicatorVisible: topDropIndicatorVisible,
            bottomDropIndicatorVisible: bottomDropIndicatorVisible,
            settings: settings,
            isChecklistExpanded: isChecklistExpanded,
            checklistAddFieldActivationToken: checklistAddFieldActivationToken,
            isChecklistPopoverPresented: isChecklistPopoverPresented,
            contextMenu: SidebarWorkspaceContextMenuSnapshot(
                targetWorkspaceIds: targetAggregate.targetWorkspaceIds,
                remoteTargetWorkspaceIds: targetAggregate.remoteTargetWorkspaceIds,
                allRemoteTargetsConnecting: targetAggregate.allRemoteTargetsConnecting,
                allRemoteTargetsDisconnected: targetAggregate.allRemoteTargetsDisconnected,
                pinState: contextMenuPinState,
                groupMenuSnapshot: list.workspaceGroupMenuSnapshot,
                canCreateEmptyGroup: list.canCreateEmptyGroup,
                eligibleGroupTargetIds: targetAggregate.eligibleGroupTargetIds,
                allEligibleTargetsGroupId: targetAggregate.allEligibleTargetsGroupId,
                hasGroupedEligibleTarget: targetAggregate.hasGroupedEligibleTarget,
                // (#cm-109) The rows come from the picker's state in the snapshot; a row with none gets no status rows.
                todoStatusLanes: workspace.taskStatusInput.picker.map {
                    WorkspaceTodoStatusLane.lanes(picker: $0, colorHexes: workspace.taskStatusInput.colorHexes)
                } ?? [],
                canMarkRead: targetAggregate.canMarkRead,
                canMarkUnread: targetAggregate.canMarkUnread,
                hasLatestNotification: targetAggregate.hasLatestNotification,
                allNotificationsMuted: targetAggregate.allNotificationsMuted,
                hasManualCustomColor: targetAggregate.hasManualCustomColor,
                notifications: targetAggregate.notifications,
                targetColorHexes: targetAggregate.targetColorHexes
            ),
            depth: depth, // (#cm-106)
            shownCacheCandidates: shownCacheCandidates, // (cm-128.21)
            dropLineLevel: dropLineLevel, // (#cm-106)
            listWidth: listWidth
        )
    }
}
