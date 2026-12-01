public import Foundation

/// One of his marks in ⌘⇧U's unread queue, with its place (`cm-128.23`): a workspace pane's mark or restored hint
/// (`.workspace(tabId:surfaceId: panelId)`), a workspace's own mark or restored hint (`.workspace(tabId:surfaceId: nil)`), or a
/// window-Dock surface's mark (`.windowDock`). A mark is a stop of its own unless a pane's notifications share its pane, and then
/// the stop's place is the earlier of the two.
public struct UnreadQueueMark: Sendable, Hashable {
    /// The pane the mark sits on, a workspace alone for a workspace-level mark, or a Dock surface.
    public let target: UnreadQueueTarget
    /// When the mark joined the queue, its place: set with the mark, moved to now only by Send to Back.
    public let queuedAt: Date
    /// When he set the mark, the role a notification's `createdAt` has (Tom, 2026-11-30 "Same rule"): Mark as Unread and a new mark
    /// set it; Send to Back never moves it.
    public let markedAt: Date

    /// - Parameter markedAt: when he set the mark; `nil` takes `queuedAt`, as ``NotificationNavSnapshot`` takes its `createdAt`.
    public init(target: UnreadQueueTarget, queuedAt: Date, markedAt: Date? = nil) {
        self.target = target
        self.queuedAt = queuedAt
        self.markedAt = markedAt ?? queuedAt
    }

    /// Whether Send to Back moved the mark's place later than when he set it: the sent-back predicate
    /// ``NotificationNavSnapshot/wasSentBack`` is for a notification, so a mark-only stop is read the same way (`cm-128.22`'s rule).
    public var wasSentBack: Bool { queuedAt > markedAt }

    /// The tie-break between two stops queued at the same time, in the role a notification's id has: the mark's surface id, else
    /// its workspace id.
    public var tieBreakId: UUID {
        switch target {
        case .workspace(let tabId, let surfaceId): return surfaceId ?? tabId
        case .windowDock(let dock): return dock.surfaceId
        }
    }

    /// Whether the mark sits on `pane`, one side at a time mapped through its owning panel, as
    /// ``NotificationNavSnapshot/isOnPane(_:owningPanelId:)`` reads a notification. A pane that names no surface holds every mark of
    /// its workspace. A workspace-level mark is on no single pane: which pane it belongs to is the representative panel's question,
    /// which the walk asks itself.
    public func isOnPane(_ pane: UnreadQueueTarget?, owningPanelId: (_ workspaceId: UUID, _ surfaceId: UUID) -> UUID) -> Bool {
        switch (target, pane) {
        case (_, nil):
            return false
        case (.windowDock(let own), .windowDock(let wanted)?):
            return own == wanted
        case (.workspace(let tabId, let surfaceId), .workspace(let paneTabId, let paneSurfaceId)?):
            guard tabId == paneTabId else { return false }
            guard let paneSurfaceId else { return true }
            guard let surfaceId else { return false }
            return surfaceId == paneSurfaceId
                || owningPanelId(tabId, surfaceId) == paneSurfaceId
                || surfaceId == owningPanelId(tabId, paneSurfaceId)
        default:
            return false
        }
    }
}
