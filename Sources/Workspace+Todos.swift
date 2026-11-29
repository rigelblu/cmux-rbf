import CmuxAgentJournal
import CmuxSidebar
import CmuxWorkspaces
import Foundation

/// Workspace-level todo logic: sampling the live signals that drive
/// task-status inference, resolving the effective status against the manual
/// override, and the shared checklist mutation entry points used by the
/// socket verbs, the CLI, and the sidebar UI.
extension Workspace {
    // MARK: - Status signals

    /// Samples the live signals that drive task-status inference: the five agent signals (needs-input, waiting, error,
    /// running, monitoring), read from the per-agent states of `agentPaneStates(panelIds:)` for panels that still exist
    /// (a Feed slot stands in for its agent, a loader counts as running; cm-128.6), the sidebar pull-request rows, and git
    /// working-tree dirtiness.
    ///
    /// Takes the panel order **once** and hands it to both sidebar queries.
    /// Each of them otherwise calls `sidebarOrderedPanelIds()` itself, and that
    /// is not a cheap read — it snapshots the bonsplit tree and builds a
    /// dictionary per pane, so the no-argument forms sampled it twice per call.
    /// `#cm-28` made this path hotter (the sidebar now resolves shortcut
    /// eligibility for every workspace on every render pass, on top of the
    /// per-row sampling that was already there), which is what surfaced the
    /// duplication in a cold review.
    func taskStatusSignals(orderedPanelIds: [UUID]? = nil) -> WorkspaceTaskStatusSignals {
        taskStatusSignals(orderedPanelIds: sidebarOrderedPanelIds())
    }

    /// The sampling above, for a caller that already holds the panel order.
    func taskStatusSignals(orderedPanelIds: [UUID]) -> WorkspaceTaskStatusSignals {
        // cm-128.6: the five agent signals read the per-agent states the row reads, so the hand, Auto's status, Cycle Status
        // and the socket cannot disagree. cm-128.5: an error is its own value; every needs-you reader counts it, only the hand
        // does not. A running loader still counts as running.
        let paneStates = agentPaneStates(panelIds: Array(agentLifecycleStatesByPanelId.keys))
        let anyAgentWaiting = paneStates.entries.contains { $0.state == .needsInput }
        let anyAgentError = paneStates.entries.contains { $0.state == .error }
        let anyAgentNeedsInput = anyAgentWaiting || anyAgentError
        let anyAgentRunning = paneStates.loaderCount > 0 || paneStates.entries.contains { $0.state == .running }
        let anyAgentMonitoring = paneStates.entries.contains { $0.state == .monitoring }
        let orderedPanelIds = orderedPanelIds ?? sidebarOrderedPanelIds()
        let pullRequests = sidebarPullRequestsInDisplayOrder(orderedPanelIds: orderedPanelIds)
        return WorkspaceTaskStatusSignals(
            anyAgentNeedsInput: anyAgentNeedsInput,
            anyAgentRunning: anyAgentRunning,
            anyOpenPullRequest: pullRequests.contains { $0.status == .open },
            hasPullRequests: !pullRequests.isEmpty,
            allPullRequestsMergedOrClosed: !pullRequests.isEmpty
                && pullRequests.allSatisfy { $0.status != .open },
            isGitDirty: sidebarGitBranchesInDisplayOrder(orderedPanelIds: orderedPanelIds)
                .contains { $0.isDirty },
            anyAgentMonitoring: anyAgentMonitoring,
            anyAgentWaiting: anyAgentWaiting,
            anyAgentError: anyAgentError
        )
    }

    // MARK: - Per-agent states

    /// Each live pane's per-agent states, in the given pane order (cm-128.6): one entry for each agent, its keys that pass
    /// ``isAgentMarkLifecycleKey(_:)``, with a Feed attention slot `cmux.feed.attention:<agent>` standing in for that agent's own
    /// key while it exists. A `cmux workspace loading` loader is no agent: a running one adds to `loaderCount`. Within one agent
    /// the journal reducer has already picked the newest session. The row's lists and ``taskStatusSignals(orderedPanelIds:)`` both
    /// read this, so they agree. Hibernation's `aggregate` keeps every key and does not read it.
    func agentPaneStates(panelIds: [UUID]) -> WorkspaceAgentPaneStates { // (cm-128.6)
        var result = WorkspaceAgentPaneStates()
        let slotPrefix = FeedCoordinator.attentionStatusKeyPrefix
        for panelId in panelIds where panels[panelId] != nil {
            guard let keyed = agentLifecycleStatesByPanelId[panelId] else { continue }
            var byAgent: [String: AgentHibernationLifecycleState] = [:]
            for (key, state) in keyed {
                // The one "is this an agent key" test (cm-128.6): a key that fails it is a loader.
                if !Self.isAgentMarkLifecycleKey(key) {
                    if state == .running { result.loaderCount += 1 }
                } else if !key.hasPrefix(slotPrefix) {
                    byAgent[key] = state
                }
            }
            // The slot stands in for its agent's own key, so it is read last.
            for (key, state) in keyed where key.hasPrefix(slotPrefix) {
                byAgent[String(key.dropFirst(slotPrefix.count))] = state
            }
            for agentKey in byAgent.keys.sorted() {
                guard let state = byAgent[agentKey] else { continue }
                result.entries.append(WorkspaceAgentPaneState(
                    panelId: panelId, agentKey: agentKey, state: state,
                    usageLimit: state == .error && agentUsageLimitKeysByPanelId[panelId]?.contains(agentKey) == true))
            }
        }
        result.cacheClocks = panelIds.compactMap { panels[$0] != nil ? agentCacheClocksByPanelId[$0] : nil } // (cm-128.21)
        return result
    }

    // MARK: - Status resolution

    /// The status inferred from live signals against `list`. (#cm-109.4)
    func inferredTaskStatus( // (#cm-109.4)
        list: WorkspaceStatusList, // (#cm-109.4)
        signals: WorkspaceTaskStatusSignals? = nil, // (#cm-109.4)
        decidingStatus: WorkspaceTaskStatus? = nil // (#cm-109.4)
    ) -> WorkspaceTaskStatus { // (#cm-109.4)
        WorkspaceTaskStatus.resolveInferred( // (#cm-109.4)
            from: signals ?? taskStatusSignals(), // (#cm-109.4)
            hasStatusList: list.source != .cmux, // (#cm-109.4)
            decidingStatus: decidingStatus ?? todoState.statusOverride?.status // (#cm-109.4)
        ) // (#cm-109.4)
    } // (#cm-109.4)

    /// The status inferred from the current live signals. // (#cm-109.4)
    var inferredTaskStatus: WorkspaceTaskStatus { // (#cm-109.4)
        inferredTaskStatus(list: AppDelegate.statusListInUse) // (#cm-109.4)
    } // (#cm-109.4)

    /// The status to display and report: the manual override while its
    /// recorded inference still matches, otherwise the live inference. Pure
    /// (never mutates state), so it is safe to read from view bodies; the
    /// expired-override cleanup happens in
    /// ``reconcileExpiredTaskStatusOverride()`` at mutation/read entry points.
    var effectiveTaskStatus: WorkspaceTaskStatus {
        statusResolution(list: AppDelegate.statusListInUse).effective // (#cm-109)
    }

    /// **The** definition of the "attention lane" — the value
    /// ``SidebarWorkspaceRowVisualPalette/suppressesAccentStrip(attentionTaskStatus:)``
    /// is asked about, and the one `#cm-28`'s `⌘1…9` numbering reads to decide
    /// which workspaces carry a digit.
    ///
    /// Two callers must never disagree — the sidebar factory draws the Accent
    /// Strip from it, the shortcut eligibility decides numbering from it, and
    /// the user need behind the numbering is literally "the ones with a strip".
    /// A striped row that carries no number is the drift a single definition
    /// exists to prevent. **It guarantees one rule, not one sampling instant:**
    /// the strip is drawn from a cached row snapshot whose `presentationKey`
    /// does not include task status, so within a refresh window an unrelated
    /// re-render can pair a stale strip with a fresh badge. Bounded and
    /// self-healing; do not "fix" it by feeding the numbering from the cached
    /// snapshots, which would move the skew onto badge-vs-key — the pair
    /// `#cm-28` deliberately keeps exact.
    ///
    /// **Deliberately ignores `statusHidden`**, unlike the status glyph: hiding
    /// the status is a display opt-out, not a statement that the workspace left
    /// play. `nil` means the todo feature is off, so nothing suppresses and
    /// every workspace stays numbered.
    ///
    /// Lives here, on `Workspace`, beside the `effectiveTaskStatus` it wraps
    /// behind one flag. It reached this file the long way: first as a private
    /// copy inside the shortcut eligibility (which let it drift from the
    /// factory silently), then on the row *palette* — a type that resolves
    /// colours from an immutable snapshot and never called this at all.
    func attentionTaskStatus(todoControlsEnabled: Bool) -> WorkspaceTaskStatus? {
        attentionTaskStatus(todoControlsEnabled: todoControlsEnabled, list: AppDelegate.statusListInUse) // (#cm-109.4)
    }

    func attentionTaskStatus( // (#cm-109.4)
        todoControlsEnabled: Bool, // (#cm-109.4)
        list: WorkspaceStatusList // (#cm-109.4)
    ) -> WorkspaceTaskStatus? { // (#cm-109.4)
        guard todoControlsEnabled else { return nil } // (#cm-109.4)
        let signals = taskStatusSignals() // (#cm-109.4)
        let inferred = inferredTaskStatus(list: list, signals: signals) // (#cm-109.4)
        let effective = statusResolution(list: list, inferred: inferred).effective // (#cm-109.4)
        if list.source != .cmux { // (#cm-109.4)
            if (effective == .todo || effective == .done) && signals.anyAgentNeedsInput { // (#cm-109.4)
                return .needsAttention // (#cm-109.4)
            } // (#cm-109.4)
        } // (#cm-109.4)
        return effective // (#cm-109.4)
    } // (#cm-109.4)

    /// Clears the stored override when the live inference has moved away from
    /// what it was at override time (anti-rot). Call from explicit entry
    /// points (socket verbs, CLI, user actions), never from view-body
    /// computations.
    func reconcileExpiredTaskStatusOverride() {
        guard WorkspaceTaskStatusOverride.effectiveStatus(
            override: todoState.statusOverride,
            inferred: inferredTaskStatus
        ).shouldClearOverride else { return }
        todoState.statusOverride = nil
        persistTodoState()
    }

    /// Applies a manual status override, recording the current inference so
    /// the override expires as soon as the live signals change lanes. Picking
    /// a lane re-engages the feature (clears any None opt-out).
    func setTaskStatusOverride(_ status: WorkspaceTaskStatus) { // (#cm-109.4)
        setTaskStatusOverride(status, list: AppDelegate.statusListInUse) // (#cm-109.4)
    } // (#cm-109.4)

    func setTaskStatusOverride(_ status: WorkspaceTaskStatus, list: WorkspaceStatusList) { // (#cm-109.4)
        todoState.ownStatus = nil // (#cm-109)
        todoState.statusHidden = false // (#cm-109.4)
        let inferred = inferredTaskStatus(list: list, decidingStatus: status) // (#cm-109.4)
        todoState.statusOverride = WorkspaceTaskStatusOverride( // (#cm-109.4)
            status: status, // (#cm-109.4)
            inferredAtOverride: inferred // (#cm-109.4)
        ) // (#cm-109.4)
        persistTodoState()
    } // (#cm-109.4)

    /// Returns the status to automatic by clearing the manual override (and
    /// any None opt-out), and clears its color for a Mac pick. (#cm-110.13)
    func clearTaskStatusOverride() {
        todoState.ownStatus = nil // (#cm-109)
        todoState.statusHidden = false
        todoState.statusOverride = nil
        clearPickedTaskStatusColor() // (#cm-110.13)
        persistTodoState()
    }

    /// Sets None: the neutral dot replaces the status glyph. Clears the override and, on this Mac, its color. (#cm-110.13)
    func hideTaskStatus() {
        todoState.ownStatus = nil // (#cm-109)
        todoState.statusOverride = nil
        todoState.statusHidden = true
        clearPickedTaskStatusColor() // (#cm-110.13)
        persistTodoState()
    }

    /// Every explicit None/Auto entrance reaches here; automatic lapse cleanup does not. (#cm-110.13)
    private func clearPickedTaskStatusColor() { // (#cm-110.13)
        guard WorkspaceStatusOrigin.current != .phone else { return } // (#cm-110.13)
        if let manager = AppDelegate.shared?.tabManagerFor(tabId: id) { // (#cm-110.13)
            manager.applyWorkspaceColor(nil, to: [self]) // (#cm-110.13)
        } else { // (#cm-110.13)
            setCustomColor(nil) // (#cm-110.13)
        } // (#cm-110.13)
    } // (#cm-110.13)

    /// Cycles the effective status one lane forward (round-robin
    /// todo → working → needs-attention → review → done → todo) by pinning a
    /// manual override to the lane after the current effective status. Shared
    /// by the `cycleWorkspaceStatus` shortcut and `workspace.status.cycle`.
    func cycleTaskStatus() {
        cycleStatusThroughList() // (#cm-109)
    }

    // MARK: - Checklist entry points (shared by socket, CLI, UI)

    /// Appends a checklist item (trims text, rejects empty, caps count and
    /// length per `WorkspaceChecklistItem` limits).
    func addChecklistItem(
        text: String,
        state: WorkspaceChecklistItem.State = .pending,
        origin: WorkspaceChecklistItem.Origin = .user
    ) -> Result<WorkspaceChecklistItem, WorkspaceChecklistItem.AddError> {
        let result = notifyingChecklistCompletion {
            todoState.checklist.addChecklistItem(text, state: state, origin: origin)
        }
        if case .success = result {
            persistTodoState()
        }
        return result
    }

    /// Sets one checklist item's state (keeping completed items last in
    /// storage; see `Array.setChecklistItemState`).
    ///
    /// - Returns: `true` if the item existed.
    @discardableResult
    func setChecklistItemState(id: UUID, state: WorkspaceChecklistItem.State) -> Bool {
        let didSet = notifyingChecklistCompletion {
            todoState.checklist.setChecklistItemState(id: id, state: state)
        }
        if didSet {
            persistTodoState()
        }
        return didSet
    }

    /// Moves one checklist item toward a new 0-based position, staying within
    /// its completion partition (see `Array.moveChecklistItem`).
    ///
    /// - Returns: `true` if the item existed.
    @discardableResult
    func moveChecklistItem(id: UUID, toIndex: Int) -> Bool {
        let didMove = todoState.checklist.moveChecklistItem(id: id, toIndex: toIndex)
        if didMove {
            persistTodoState()
        }
        return didMove
    }

    /// Rewrites one checklist item's text (same normalization as add).
    ///
    /// - Returns: `true` if the item existed and the text was non-empty.
    @discardableResult
    func setChecklistItemText(id: UUID, text: String) -> Bool {
        let didSet = todoState.checklist.setChecklistItemText(id: id, text: text)
        if didSet {
            persistTodoState()
        }
        return didSet
    }

    /// Appends image attachment references to one checklist item.
    ///
    /// The referenced image files remain user-owned; removing checklist state
    /// deletes only these references, never the files on disk.
    @discardableResult
    func addChecklistAttachments(
        itemId: UUID,
        attachments: [WorkspaceChecklistAttachment]
    ) -> Bool {
        guard !attachments.isEmpty,
              let index = todoState.checklist.firstIndex(where: { $0.id == itemId }) else {
            return false
        }
        todoState.checklist[index].attachments.append(contentsOf: attachments)
        persistTodoState()
        return true
    }

    /// Removes one image attachment reference from one checklist item.
    ///
    /// - Returns: `true` if both the item and attachment reference existed.
    @discardableResult
    func removeChecklistAttachment(itemId: UUID, attachmentId: UUID) -> Bool {
        guard let itemIndex = todoState.checklist.firstIndex(where: { $0.id == itemId }),
              let attachmentIndex = todoState.checklist[itemIndex].attachments.firstIndex(where: { $0.id == attachmentId }) else {
            return false
        }
        todoState.checklist[itemIndex].attachments.remove(at: attachmentIndex)
        persistTodoState()
        return true
    }

    /// Removes one checklist item.
    ///
    /// - Returns: `true` if the item existed.
    @discardableResult
    func removeChecklistItem(id: UUID) -> Bool {
        let didRemove = notifyingChecklistCompletion {
            todoState.checklist.removeChecklistItem(id: id)
        }
        if didRemove {
            persistTodoState()
        }
        return didRemove
    }

    /// Removes every checklist item.
    ///
    /// - Returns: The number of items removed.
    @discardableResult
    func clearChecklist() -> Int {
        let removedCount = todoState.checklist.clearChecklist()
        if removedCount > 0 {
            persistTodoState()
        }
        return removedCount
    }

    /// Atomically replaces the checklist, preserving identity (and origin)
    /// for incoming items whose id matches an existing item. See
    /// `Array.replaceChecklist(with:)` in CmuxWorkspaces for the merge rules.
    ///
    /// - Parameter items: The full desired checklist.
    /// - Returns: The resulting checklist, or the rejection reason (nothing
    ///   is mutated on rejection).
    @discardableResult
    func replaceChecklist(
        with items: [WorkspaceChecklistReplacementItem]
    ) -> Result<[WorkspaceChecklistItem], WorkspaceChecklistReplaceError> {
        let result = notifyingChecklistCompletion {
            todoState.checklist.replaceChecklist(with: items)
        }
        if case .success = result {
            persistTodoState()
        }
        return result
    }

    /// The checklist item at a 0-based display index, if in bounds.
    func checklistItem(atIndex index: Int) -> WorkspaceChecklistItem? {
        guard todoState.checklist.indices.contains(index) else { return nil }
        return todoState.checklist[index]
    }

    /// The checklist progress readout (completed/total, first unchecked).
    var checklistProgressSummary: WorkspaceChecklistProgressSummary {
        todoState.checklist.checklistProgressSummary
    }

    // MARK: - Session persistence

    /// Folds the persisted todo fields into the session-autosave fingerprint
    /// so an override or checklist change triggers a save.
    func combineTodoStateIntoSessionAutosaveFingerprint(into hasher: inout Hasher) {
        hasher.combine(todoState.statusOverride)
        hasher.combine(todoState.ownStatus?.id) // (#cm-109)
        hasher.combine(todoState.statusHidden)
        hasher.combine(todoState.checklist)
    }

    /// Restores the todo fields from a session snapshot (absent fields, e.g.
    /// from manifests written before this feature, restore to empty state).
    func restoreTodoState(from snapshot: SessionWorkspaceSnapshot) {
        todoState.statusOverride = snapshot.restoredTaskStatusOverride
        restoreOwnStatus(from: snapshot) // (#cm-109)
        todoState.statusHidden = snapshot.taskStatusHidden ?? false
        todoState.checklist = snapshot.restoredChecklist
    }

    /// All callers, including CLI and UI edits, use the session persistence owner.
    /// Not `private`: the fork's own status writers in `Workspace+Statuses.swift` save through it too (cm-142 sync).
    func persistTodoState() {
        AppDelegate.shared?.saveTodoState(in: self)
    }
}

/// One agent's state on one pane. (cm-128.6)
struct WorkspaceAgentPaneState: Equatable, Sendable {
    let panelId: UUID
    /// The agent's key, a Feed slot's `cmux.feed.attention:` taken off.
    let agentKey: String
    let state: AgentHibernationLifecycleState
    /// Whether an `.error` is a typed usage limit.
    let usageLimit: Bool
}

/// A workspace's per-agent pane states and its running loaders, from ``Workspace/agentPaneStates(panelIds:)``. (cm-128.6)
struct WorkspaceAgentPaneStates: Equatable, Sendable {
    var entries: [WorkspaceAgentPaneState] = []
    var loaderCount = 0
    /// The Claude cache clocks of the panes listed, in the panes' order, which `SidebarAgentActivitySummary.lists` joins to their
    /// states. (cm-128.21)
    var cacheClocks: [AgentCacheClockEntry] = []

    /// Whether a clock's pane shows the cache mark, and the scheduler moves its clock: a pane with a live Claude state, in any
    /// phase, `unknown` included, or one with none whose clock says idle (a replayed finished turn, which a relaunch restores no
    /// lifecycle state for). (cm-128.21)
    func countsForCacheMark(_ clock: AgentCacheClockEntry) -> Bool {
        guard claudeState(of: clock) != nil else { return clock.phase == .idle }
        return true
    }

    /// Whether a clock's pane waits for him or holds a finished turn, ⌘⇧U's narrower rule (`Workspace.cacheWarns`): its live
    /// Claude state is needs-input or idle, or it holds none and the clock says idle. (cm-128.22)
    func countsAsWaiting(_ clock: AgentCacheClockEntry) -> Bool {
        guard let claude = claudeState(of: clock) else { return clock.phase == .idle }
        return claude == .needsInput || claude == .idle
    }

    private func claudeState(of clock: AgentCacheClockEntry) -> AgentHibernationLifecycleState? {
        entries.first { $0.panelId == clock.panelId && $0.agentKey == AgentCacheClockEntry.claudeAgentKey }?.state
    }
}
