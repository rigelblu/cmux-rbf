import CmuxNotifications
import Foundation

/// The app's one answer to "does ⌘⇧U open this pane before every older one" (cm-128.22): the pane waits for him or holds a
/// finished turn, its clock is orange or red (`Workspace.cacheWarns`), and Send to Back hasn't moved it. The row shows the clock in
/// every live phase; a working or errored pane still never goes first, since only his answer renews the panes this keeps. A stop
/// holds an unread notification or his mark (cm-128.23), so what is left to ask is the setting, the clock and the sent-back reading.
enum UnreadQueueCacheOrder {
    /// - Parameters:
    ///   - showsAgentActivity: The hand's setting, which the row's mark sits behind: with it off no pane shows a mark, so none goes first.
    ///   - owningPanelId: Maps the stop's surface to the panel that holds the clock, as the queue's exclusion does for a remote tmux pane.
    @MainActor
    static func warnsFirst(
        _ stop: UnreadQueueStop,
        in workspace: Workspace?,
        showsAgentActivity: Bool = true,
        owningPanelId: (_ workspaceId: UUID, _ surfaceId: UUID) -> UUID = { _, surfaceId in surfaceId }
    ) -> Bool {
        // (cm-128.23, Tom "Same rule") A stop that holds only his mark goes first by the same rule, read through the mark's two times;
        // a stop with a notification is read through its notification, as `.22` built it.
        let wasSentBack = stop.newest?.wasSentBack ?? stop.mark?.wasSentBack ?? true
        guard showsAgentActivity, let workspace, case .workspace(let tabId, let surfaceId?) = stop.target,
              !wasSentBack else { return false }
        return workspace.cacheWarns(panelId: owningPanelId(tabId, surfaceId))
    }
}
