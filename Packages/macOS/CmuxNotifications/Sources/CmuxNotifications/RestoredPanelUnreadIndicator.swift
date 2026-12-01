public import Foundation

/// How a panel's unread indicator restored from a session snapshot
/// participates in workspace-level unread state, and its place in ⌘⇧U's queue.
///
/// Formerly `Workspace.RestoredPanelUnreadIndicator`. (cm-128.23) A struct, where it was an enum of the two flag values, so it can
/// carry the hint's place.
public struct RestoredPanelUnreadIndicator: Equatable, Sendable {
    /// Whether the restored indicator also marks the owning workspace unread; when false it renders on the panel only, and is kept
    /// out of ⌘⇧U's queue.
    public let contributesToWorkspaceUnread: Bool
    /// The hint's place in ⌘⇧U's queue (`cm-128.23`): the restore's stamp, moved only by Send to Back.
    public var queuedAt: Date
    /// When the hint was set, the restore's stamp (`cm-128.23`): never moved, so a place later than it reads as sent back.
    public let markedAt: Date

    /// Maps the persisted `contributesToWorkspaceUnread` flag, with the hint's place; `markedAt` `nil` takes `queuedAt`.
    public init(contributesToWorkspaceUnread: Bool, queuedAt: Date, markedAt: Date? = nil) {
        self.contributesToWorkspaceUnread = contributesToWorkspaceUnread
        self.queuedAt = queuedAt
        self.markedAt = markedAt ?? queuedAt
    }
}
