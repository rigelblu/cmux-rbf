import CmuxAppKitSupportUI
import CmuxFoundation
import CmuxNotifications
import CmuxWorkspaces
import CoreGraphics
import Foundation
import SwiftUI

/// Immutable render input for one pure-AppKit sidebar workspace row.
///
/// Carries the existing row snapshot plus the row-level values TabItemView
/// received as parameters; the view derives every color/font/visibility from
/// these values only (snapshot-boundary discipline in AppKit form).
struct SidebarWorkspaceRowModel: Equatable {
    let workspaceId: UUID
    // `var` only so `hasHeightEquivalentContent` can compare
    // position-neutralized copies; the stored value stays authoritative.
    var index: Int
    let snapshot: SidebarWorkspaceSnapshotBuilder.Snapshot
    let settings: SidebarTabItemSettingsSnapshot
    // `var` (not `let`) so the optimistic press/deselect paint can apply a
    // selection-flipped copy of the model; the stored model stays
    // authoritative and reconciles on the next configure.
    var isActive: Bool
    var isMultiSelected: Bool
    /// Whether the workspace already has a user-owned custom title; baseline
    /// input for the inline-rename commit policy (committing an unchanged
    /// automatic title must not convert it into a user title, which would
    /// freeze auto-naming).
    let hasUserCustomTitle: Bool
    let canCloseWorkspace: Bool
    let accessibilityWorkspaceCount: Int
    var unreadCount: Int
    var markedUnread: Bool = false
    var latestNotificationText: String?
    let showsAgentActivity: Bool
    let rowSpacing: CGFloat
    let isBeingDragged: Bool
    let topDropIndicatorVisible: Bool
    let bottomDropIndicatorVisible: Bool
    let isGrouped: Bool
    /// Whether this row sits under a generated color-section header (`#cm-56`).
    /// Kept separate from `isGrouped`, which stays truthful about real
    /// `WorkspaceGroup` membership; only the indent treats the two alike.
    let isColorSectionMember: Bool
    // `var` only for `hasHeightEquivalentContent` (see `index`).
    var isFirstRow: Bool
    /// Resolved modifier-hold hint text (nil hides the pill).
    let shortcutHintText: String?
    let showsShortcutHints: Bool
    let colorSchemeIsDark: Bool
    var contrastBackgroundHex: String? = nil // (#cm-109.7)
    /// Hex of the opaque terminal-matched backdrop (secondary text holds a
    /// contrast floor over it), or `nil` over the sidebar material.
    var readabilityBackdropHex: String? = nil
    let globalFontMagnificationPercent: Int
    let isChecklistExpanded: Bool
    let checklistAddFieldActivationToken: Int
    /// Whether the container presents this row's checklist popover
    /// (`checklistPopoverWorkspaceId == workspaceId`) — container-owned, like
    /// the legacy row's `isChecklistPopoverPresented`, so context-menu and
    /// palette "Add Checklist Item…" requests can open the popover.
    let isChecklistPopoverPresented: Bool
    /// The checklist item currently in tap-to-edit, container-owned so the
    /// prototype height measurement sees the same edit-field swap as the
    /// live cell.
    let editingChecklistItemId: UUID?
    /// `WorkspaceTodoFeature.isEnabled`, projected at model-build time so a
    /// remote rollout / local opt-in flip changes the model (and therefore
    /// reconfigures and re-measures rows) instead of being read as a live
    /// global inside the cell where nothing observes it.
    let todoControlsEnabled: Bool
    /// Parity with legacy SidebarMetadataRows / markdown blocks: collapsed
    /// shows 3 entries / 1 block with a Show more toggle; expansion state is
    /// container-owned so the toggle re-measures heights through the normal
    /// apply pass.
    let isMetadataExpanded: Bool
    let isMarkdownExpanded: Bool
    /// How many groups hold this row; 0 in a window with no nested group (#cm-106).
    var depth: Int = 0
    /// The cache clocks that show, `snapshot.agentLists.cacheCandidates` filtered at the unread boundary: set when the model is
    /// built and again by `unreadRebuild`, so reading a turn takes the mark off at once. (cm-128.21)
    var shownCacheCandidates: [SidebarAgentCacheCandidate] = []

    /// The cache mark's state, or nil while no mark shows. (cm-128.21)
    var cacheMarkState: AgentCacheClockState? { SidebarAgentCacheMark.rowState(of: shownCacheCandidates) }

    /// The model after an unread snapshot lands (the AppKit list's fast path, `unreadRebuild`): the workspace's news, and the cache
    /// clocks that show, since reading a pane's turn takes its mark off at once and Mark as Unread brings it back. (cm-128.21)
    func rebuiltForUnread(_ unread: SidebarUnreadSnapshot, showsNotificationMessage: Bool) -> SidebarWorkspaceRowModel {
        let summary = unread.summary(forWorkspaceId: workspaceId)
        var fresh = self
        fresh.unreadCount = summary.unreadCount
        fresh.markedUnread = summary.markedUnread
        fresh.latestNotificationText = showsNotificationMessage ? summary.latestNotificationText : nil
        fresh.shownCacheCandidates = SidebarAgentCacheMark.shown(snapshot.agentLists.cacheCandidates) {
            unread.hasUnreadNotification(forWorkspaceId: workspaceId, surfaceId: $0)
        }
        return fresh
    }

    /// Mirrors `SidebarWorkspaceRowSnapshot.isIndentedUnderHeader` so both
    /// renderers inset a row under a header — real group or color section —
    /// by the same rule rather than by two independent conditions.
    var isIndentedUnderHeader: Bool {
        SidebarWorkspaceColorSectionDropPolicy.indentsUnderHeader(
            isGrouped: isGrouped,
            isColorSectionMember: isColorSectionMember
        )
    }

    /// The indent in points: its depth in a nested window, else one step under a header (#cm-106).
    func indentPoints(width: CGFloat) -> CGFloat {
        SidebarNestedIndent.points(levels: depth > 0 ? depth : (isIndentedUnderHeader ? 1 : 0), availableWidth: width)
    }
    /// macOS Display accessibility settings (Differentiate Without Color,
    /// Increase Contrast) the row paints with. Part of equality so a
    /// System Settings change repaints visible rows.
    var displayAccessibility: DisplayAccessibilityOptions = .standard

    var fontScale: CGFloat { settings.sidebarFontScale }

    /// Scaling for fixed-point indicators (unread badge, agent activity marks,
    /// task status glyph, close button, progress bar) that grow with Everything Zoom.
    /// Combines fontScale (the row's font-size scale) with globalFontMagnificationPercent.
    var indicatorScale: CGFloat {
        SidebarWorkspaceSlotResolution.indicatorScale(
            fontScale: fontScale,
            magnificationPercent: globalFontMagnificationPercent
        )
    } // (cm-128.16)

    func scaled(_ base: CGFloat) -> CGFloat {
        GlobalFontMagnification.scaledSize(base * fontScale, percent: globalFontMagnificationPercent)
    }

    /// Whether the line under the status-and-name line shows (cm-128.9).
    var showsMarkLine: Bool {
        SidebarWorkspaceSlotResolution.showsMarkLine(
            agentLists: snapshot.agentLists,
            showsAgentActivity: showsAgentActivity,
            loadingSpinnerPosition: settings.loadingSpinnerPosition,
            notificationBadgePosition: settings.notificationBadgePosition,
            unreadCount: unreadCount,
            markedUnread: markedUnread,
            showsCacheMark: cacheMarkState != nil // (cm-128.21)
        )
    }

    /// Whether the quiet "Idle" word shows on the mark line (cm-128.9).
    var showsIdleWord: Bool {
        SidebarWorkspaceSlotResolution.showsIdleWord(
            agentLists: snapshot.agentLists,
            showsAgentActivity: showsAgentActivity,
            loadingSpinnerPosition: settings.loadingSpinnerPosition,
            notificationBadgePosition: settings.notificationBadgePosition,
            unreadCount: unreadCount,
            markedUnread: markedUnread,
            showsCacheMark: cacheMarkState != nil // (cm-128.21)
        )
    }

    /// Equality over every field that can influence the measured row height.
    /// `index` feeds only the accessibility label and `isFirstRow` only the
    /// drop-indicator frame in the apply pass (`layoutContent(apply: true)`),
    /// so neither changes what `layoutContent(apply: false)` returns. Closing
    /// a workspace shifts both for every row below it; height caching keyed on
    /// full equality would re-measure that whole tail and lose its entries
    /// exactly when a stale-width fallback needs them.
    func hasHeightEquivalentContent(to other: Self) -> Bool {
        if self == other { return true }
        var normalizedSelf = self
        var normalizedOther = other
        normalizedSelf.index = 0
        normalizedOther.index = 0
        normalizedSelf.isFirstRow = false
        normalizedOther.isFirstRow = false
        return normalizedSelf == normalizedOther
    }
}

/// Behavior bundle for the row view; excluded from model equality.
@MainActor
struct SidebarAppKitRowActions {
    let commands: SidebarWorkspaceRowCommands
    let onOpenStatusURL: (URL) -> Void
    let onOpenWorkspaceDescriptionURL: (URL) -> Void
    let onOpenPullRequest: (URL) -> Void
    let onOpenPort: (Int) -> Void
    let onToggleChecklistExpansion: () -> Void
    let onToggleMetadataExpansion: () -> Void
    let onToggleMarkdownExpansion: () -> Void
    let onConsumeChecklistAddFieldActivation: () -> Void
    let checklistSetItemState: (UUID, WorkspaceChecklistItem.State) -> Void
    let checklistRemoveItem: (UUID) -> Void
    let checklistAddItem: (String) -> Void
    let checklistEditItem: (UUID, String) -> Void
    /// Moves one item toward a new 0-based position (within its completion
    /// partition; used by the checklist popover's todo-pane parity actions).
    let checklistMoveItem: (UUID, Int) -> Void
    /// Opens the workspace's todo pane (checklist popover footer).
    let checklistOpenPane: () -> Void
    let checklistAddAttachments: (UUID) -> Void
    let checklistRemoveAttachment: (UUID, UUID) -> Void
    let checklistOpenAttachments: (UUID, UUID?) -> Void
    /// Container write for `isChecklistPopoverPresented` (mirrors the legacy
    /// `onChecklistPopoverPresentedChange` action).
    let onChecklistPopoverPresentedChange: (Bool) -> Void
    /// Container write for `editingChecklistItemId` (`nil` ends editing).
    let onBeginChecklistItemEdit: (UUID?) -> Void
    /// Ends the edit session for ONE item — a no-op when the container has
    /// already moved on to another item (an old editor's teardown commit
    /// must not clear a newly selected item's session).
    let onEndChecklistItemEdit: (UUID) -> Void
    /// Applies a manual status override to this row's workspace (`nil`
    /// returns the status to automatic).
    let applyTodoStatus: (WorkspaceStatusPickAction) -> Void // (#cm-109)
    /// Opts this row's workspace out of the status feature (None).
    let hideTodoStatus: () -> Void
    let commitRename: (String) -> Void
}
