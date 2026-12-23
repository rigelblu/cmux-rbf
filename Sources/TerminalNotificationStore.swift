import CmuxCloud
import CmuxFoundation
import AppKit
import Combine
import Foundation
import os
import UserNotifications
import Bonsplit
import CmuxSettings
import CmuxNotifications

nonisolated private let terminalNotificationLogger = Logger(
    subsystem: "com.cmuxterm.app",
    category: "notification"
)

extension TerminalNotificationStore {
    nonisolated static func shouldAttemptPhoneForward(
        effects _: TerminalNotificationPolicyEffects,
        phoneForwardingEnabled: Bool,
        categoryAllowsDelivery: Bool
    ) -> Bool {
        phoneForwardingEnabled && categoryAllowsDelivery
    }
}
@MainActor
final class TerminalNotificationStore: ObservableObject {
    private struct TabSurfaceKey: Hashable {
        let tabId: UUID
        let surfaceId: UUID?
    }

    private struct AgentAttentionIndexKey: Hashable {
        let surfaceId: UUID
        let agentKind: String
        let sessionId: String
    }

    private struct NotificationIndexes {
        var notificationIDs: Set<UUID> = []
        var unreadCount = 0
        var unreadCountByTabId: [UUID: Int] = [:]
        var unreadByTabSurface = Set<TabSurfaceKey>()
        var unreadNewsByTabSurface = Set<TabSurfaceKey>() // (cm-128.13) the same, without put-back notifications
        var putBackTabIds = Set<UUID>() // (cm-128.13) workspaces holding an unread put-back notification: his mark, in no number
        var latestUnreadByTabId: [UUID: TerminalNotification] = [:]
        var latestByTabId: [UUID: TerminalNotification] = [:]
        var notificationByID: [UUID: TerminalNotification] = [:]
        var unreadAgentAttentionIDsBySurface: [UUID: [UUID]] = [:]
        var unreadAgentAttentionIDsByIdentity: [AgentAttentionIndexKey: [UUID]] = [:]
    }

    static let shared = TerminalNotificationStore(
        userNotificationCenter: UserNotificationCenterService(
            center: UNUserNotificationCenter.current()
        )
    )
    let notificationHookCache = CmuxNotificationHookCache()
    // cmux-rbf (#cm-128.4): unattended-turn reminders and phone forwarding are the fork's own; upstream has neither.
    lazy var unattendedNudges = AgentUnattendedNudgeDelivery(store: self, clock: ContinuousClock())
    private var phoneForwardingEnabledProvider: () -> Bool = {
        PhonePushClient.shared.configuration().forwardingEnabled
    }
    private var notificationPhoneForwarder: (TerminalNotification, Int) -> Void = { notification, badge in
        PhonePushClient.shared.forward(notification, badgeCount: badge)
    }

    static let authorizationStatusDidChangeNotification = Notification.Name("cmux.terminalNotificationAuthorizationStatusDidChange")
    static let categoryIdentifier = "com.cmuxterm.app.userNotification"
    static let textReplyCategoryIdentifier = "com.cmuxterm.app.userNotification.textReply"
    static let actionShowIdentifier = "com.cmuxterm.app.userNotification.show"
    static let actionReplyIdentifier = "terminal.reply"
    nonisolated static let retargetsToLiveSurfaceOwnerUserInfoKey = "retargetsToLiveSurfaceOwner"
    /// Mobile-host event topic the Mac emits when one or more delivered
    /// notifications are dismissed/cleared on this Mac, so an attached phone can
    /// clear the matching banners it is mirroring. Payload carries the stable
    /// notification ids plus the authoritative unread count
    /// (`["ids": [String], "unread_count": Int]`) — never any terminal content —
    /// so dismiss-sync is safe even with phone-forward hideContent on.
    static let dismissedEventTopic = "notification.dismissed"

    /// Mobile-host event topic carrying the authoritative unread-notification
    /// count (`["unread_count": Int]`) whenever it changes. The phone SETS its
    /// app-icon badge to this absolute total (never local ±1 arithmetic), so any
    /// drift self-heals on the next event. Emitted from the same chokepoint that
    /// refreshes the Mac Dock badge, so every mutation lane is covered.
    static let badgeEventTopic = "notification.badge"

    /// Invalidates the paired phone's notification feed without sending any
    /// notification content in the event frame. The phone fetches the
    /// authoritative snapshot through `notification.feed.list`.
    static let feedChangedEventTopic = "notification.feed.changed"

    /// Durable chronological history for the paired-phone notification feed.
    private(set) var notificationFeedHistory: NotificationFeedHistoryStore

    /// The number of unread notification *entries* — the count the iOS app icon
    /// badge mirrors. The phone's banners mirror notification entries, so its
    /// badge counts exactly those, matching the Mac's displayed numbers.
    var unreadNotificationCount: Int { indexes.unreadCount }

    /// Recently dismissed/cleared notification ids, kept so the phone's
    /// foreground reconcile sweep can classify a delivered banner as "handled
    /// here" even after the entry left the store entirely (remove / clear-all
    /// paths). Bounded ring: oldest evicted past ``dismissedTombstoneCapacity``.
    /// Holds opaque UUIDs only, never content.
    ///
    /// Write-through persisted to `UserDefaults` (lazy-loaded on first use) so
    /// the reconcile lane survives a Mac relaunch: session restore keeps
    /// notification ids stable, so a phone that reconnects after this app
    /// restarted must still learn that a banner it holds was dismissed here
    /// even when the silent dismiss push never reached it.
    private var dismissedTombstoneIDs = Set<UUID>()
    private var dismissedTombstoneOrder: [UUID] = []
    private var dismissedTombstonesLoaded = false
    private static let dismissedTombstoneCapacity = 512
    static let dismissedTombstoneDefaultsKey = "cmux.notifications.dismissedTombstoneIds"

    private func loadDismissedTombstonesIfNeeded() {
        guard !dismissedTombstonesLoaded else { return }
        dismissedTombstonesLoaded = true
        let stored = UserDefaults.standard.stringArray(forKey: Self.dismissedTombstoneDefaultsKey) ?? []
        for id in stored.compactMap({ UUID(uuidString: $0) }) where dismissedTombstoneIDs.insert(id).inserted {
            dismissedTombstoneOrder.append(id)
        }
    }

    private func recordDismissTombstones(ids: [UUID]) {
        loadDismissedTombstonesIfNeeded()
        for id in ids where dismissedTombstoneIDs.insert(id).inserted {
            dismissedTombstoneOrder.append(id)
        }
        let overflow = dismissedTombstoneOrder.count - Self.dismissedTombstoneCapacity
        if overflow > 0 {
            for stale in dismissedTombstoneOrder.prefix(overflow) {
                dismissedTombstoneIDs.remove(stale)
            }
            dismissedTombstoneOrder.removeFirst(overflow)
        }
        UserDefaults.standard.set(
            dismissedTombstoneOrder.map(\.uuidString),
            forKey: Self.dismissedTombstoneDefaultsKey
        )
    }

    /// Drop the in-memory tombstone copy so the next use re-reads the persisted
    /// ring — the behavior-test analogue of a process restart.
    func reloadDismissedTombstonesForTesting() {
        dismissedTombstoneIDs.removeAll()
        dismissedTombstoneOrder.removeAll()
        dismissedTombstonesLoaded = false
    }

    /// Phone-banner dismissals for superseded notifications, deferred until the
    /// replacement banner push for the same tab/surface is actually queued.
    /// ``PhonePushClient/forward(_:badgeCount:)`` throttles per tab/surface, so
    /// dismissing the old banner unconditionally could strand the phone with no
    /// banner at all for a still-unread notification when the replacement push
    /// was dropped. When a replacement forward is expected, the store stashes
    /// the superseded ids here and emits the dismiss only after the push is
    /// queued, making clear+replace atomic from the phone's perspective; when
    /// no replacement will be forwarded at all, `recordNotification` emits the
    /// dismiss immediately instead of stashing. While deferred, the phone keeps
    /// the older (stale-text) banner — the pre-existing throttle behavior — and
    /// the reconcile sweep still classifies the ids correctly because they are
    /// tombstoned at supersede time.
    private var supersededPhoneDismissBuffer = SupersededPhoneDismissBuffer()

    /// Classify which of the phone's delivered banner ids have been handled on
    /// this Mac: still in the store and read, or recently removed (tombstoned).
    /// Ids this Mac has never seen are NOT reported handled — they may belong to
    /// a different paired Mac — so the phone leaves those banners alone. An id
    /// that is currently unread is never handled, even if an older tombstone
    /// exists (markUnread after a dismiss resurrects it).
    func reconcileHandledNotificationIDs(deliveredIDs: [UUID]) -> [String] {
        guard !deliveredIDs.isEmpty else { return [] }
        loadDismissedTombstonesIfNeeded()
        var readIDs = Set<UUID>()
        var knownIDs = Set<UUID>()
        for notification in notifications {
            knownIDs.insert(notification.id)
            if notification.isRead { readIDs.insert(notification.id) }
        }
        return deliveredIDs
            .filter { id in
                if knownIDs.contains(id) { return readIDs.contains(id) }
                return dismissedTombstoneIDs.contains(id)
            }
            .map(\.uuidString)
    }

    /// Forwards a dismiss/clear to the user's phone. Call only from the
    /// change-confirmed branch of a user-driven read/clear/remove path, so the
    /// Mac→iOS→Mac echo can't loop. Session restore / surface rebind paths must
    /// NOT call this: they reassign ids on churn and would clear a phone banner
    /// that should persist.
    ///
    /// Two lanes share this chokepoint: the instant peer event for a
    /// live-attached phone, and a silent APNs badge push (the cold lane) so a
    /// pocketed phone still drops the banner and badge. Both carry the
    /// authoritative unread count.
    ///
    /// The cold lane is sent UNCONDITIONALLY (never gated on live subscribers):
    /// the push route fans out to every iOS device token registered for the
    /// user, so one live-attached phone must not starve an offline second
    /// device of its dismiss. The push is idempotent on a device that already
    /// handled the live event — removing an already-removed banner is a no-op
    /// and the badge is an absolute SET — and bursts coalesce in
    /// ``PhonePushClient/forwardDismissed(ids:badgeCount:)``.
    private func emitNotificationsDismissed(ids: [String]) {
        guard !ids.isEmpty else { return }
        recordDismissTombstones(ids: ids.compactMap { UUID(uuidString: $0) })
        let unreadCount = indexes.unreadCount
        // Live lane: nonisolated static fan-out; short-circuits when no phone is
        // subscribed.
        MobileHostService.emitEvent(
            topic: Self.dismissedEventTopic,
            payload: ["ids": ids, "unread_count": unreadCount]
        )
        // Cold lane: mirror the dismiss through APNs for every registered
        // device, attached or not (no-op unless phone forwarding is on).
        PhonePushClient.shared.forwardDismissed(ids: ids, badgeCount: unreadCount)
    }

    /// A user-driven dismiss emit that also carries any stale superseded-banner
    /// ids the caller drained from ``supersededPhoneDismissBuffer``. Once the
    /// current notification for a tab/surface is read/cleared/removed, no
    /// replacement push will ever flush those stragglers (their forward was
    /// throttled), so they must ride along with the triggering emit or an
    /// offline phone keeps the stale banner until its next reconcile.
    private func emitNotificationsDismissed(ids: [String], drainedSuperseded: [String]) {
        guard !drainedSuperseded.isEmpty else {
            emitNotificationsDismissed(ids: ids)
            return
        }
        let extra = drainedSuperseded.filter { !ids.contains($0) }
        emitNotificationsDismissed(ids: ids + extra)
    }

    /// The last unread count pushed over ``badgeEventTopic``, so the chokepoint
    /// only emits on real transitions.
    private var lastEmittedPhoneBadgeCount: Int?

    /// Pushes the authoritative unread count to an attached phone whenever it
    /// changes. Runs from ``refreshUnreadPresentation()`` — the same chokepoint
    /// that refreshes the Mac Dock badge — so every mutation lane (markRead,
    /// markUnread, record, restore, clear) keeps the phone badge correct without
    /// per-call-site emits. Cheap when nothing is attached (subscriber
    /// short-circuit inside `emitEvent`).
    private func emitUnreadBadgeEventIfChanged() {
        let count = indexes.unreadCount
        guard count != lastEmittedPhoneBadgeCount else { return }
        lastEmittedPhoneBadgeCount = count
        MobileHostService.emitEvent(
            topic: Self.badgeEventTopic,
            payload: ["unread_count": count]
        )
    }

    private enum AuthorizationRequestOrigin: String {
        case notificationDelivery = "notification_delivery"
        case settingsButton = "settings_button"
        case settingsTest = "settings_test"
    }

    /// Correlation keys of agent notifications this store actually recorded,
    /// newest last. An idle reminder repeats its turn's completion only while
    /// that completion is unread; once recorded and then read or dismissed, the
    /// turn is acknowledged. Bounded: a reminder follows its completion by ~60 s.
    private var recordedAgentCorrelationKeys: [String] = []
    private static let recordedAgentCorrelationKeyLimit = 512

    @Published private(set) var notifications: [TerminalNotification] = [] {
        didSet {
            indexes = Self.buildIndexes(for: notifications)
            unattendedNudges.reconcile(notifications: notifications)
            refreshUnreadPresentation()
            if !suppressNotificationDiffPublishing { CmuxEventBus.shared.publishNotificationChanges(oldValue: oldValue, newValue: notifications) }
        }
    }
    @Published private(set) var notificationMenuSnapshot = NotificationMenuSnapshotBuilder.make(notifications: [])
    /// Coalesced, equality-guarded per-workspace unread projection for the
    /// sidebar. The workspace list observes THIS instead of the whole store so
    /// high-frequency notification churn that does not change a workspace's
    /// badge count or latest-message text never republishes to the sidebar.
    /// This is the boundary that keeps the workspace list off the store's hot
    /// publish path (issue #2586 class of sidebar re-render spins). Owned (not
    /// `@Published`) so its updates stay independent of the store's own
    /// `objectWillChange`.
    let sidebarUnread = SidebarUnreadModel()
    /// Observes every read or clear applied by target, so unread indicators
    /// keyed by other identities (the Cloud tree's remote terminals) follow the
    /// dismissal even when no local record exists for what they show.
    var readTargetObserver: (@MainActor (NotificationReadTarget) -> Void)?
    /// Exact feed-record reads reach the Cloud hub synchronously. Target reads
    /// continue through `readTargetObserver`; this hook avoids waiting for the
    /// published notification-array diff for an individual read.
    var readNotificationObserver: (@MainActor ([TerminalNotification]) -> Void)?
    // Workspace panels own their manual unread state on Workspace. Dock panels
    // have no Workspace owner, so their surface-scoped state lives here beside
    // the cross-container unread projection.
    private(set) var manualUnreadWorkspaceIds: Set<UUID> = []
    /// Surface-scoped manual unread belongs only to per-window Docks. Keep the
    /// owner index and the published sidebar projection in lockstep so BEL
    /// handling stays constant-time and refreshes once per logical mutation.
    private var manualUnreadSurfaceIdsByOwnerId: [UUID: Set<UUID>] = [:]
    private var manualUnreadSurfaceKeys: Set<SidebarSurfaceUnreadKey> = []
    private var manualUnreadSurfaceTargetsByRecency: [WindowDockUnreadTarget] = []
    private(set) var panelDerivedUnreadWorkspaceIds: Set<UUID> = []
    private(set) var restoredUnreadWorkspaceIds: Set<UUID> = []
    // (cm-128.23) Each store mark's two times in ⌘⇧U's queue: written when the mark is set, its place moved only by Send to Back,
    // deleted with the mark. A workspace pane's mark keeps its times in `Workspace` (`manualUnreadMarkedAt`, `manualUnreadQueuedAt`).
    private(set) var manualUnreadWorkspaceTimes: [UUID: UnreadMarkTimes] = [:]
    private(set) var restoredUnreadWorkspaceTimes: [UUID: UnreadMarkTimes] = [:]
    private(set) var windowDockUnreadTimes: [WindowDockUnreadTarget: UnreadMarkTimes] = [:]
    @Published private(set) var focusedReadIndicatorByTabId: [UUID: UUID] = [:] {
        didSet {
            // The sidebar/pane read-indicator presentation derives from this map
            // (see hasVisibleNotificationIndicator); keep the coalesced
            // SidebarUnreadModel in sync when it changes on its own.
            guard focusedReadIndicatorByTabId != oldValue else { return }
            refreshUnreadPresentation()
        }
    }
    @Published private(set) var authorizationState: NotificationAuthorizationState = .unknown {
        didSet {
            guard authorizationState != oldValue else { return }
            NotificationCenter.default.post(
                name: Self.authorizationStatusDidChangeNotification,
                object: nil
            )
        }
    }
    private var suppressNotificationDiffPublishing = false

    let userNotificationCenter: UserNotificationCenterService
    private var hasRequestedAutomaticAuthorization = false
    private var hasDeferredAuthorizationRequest = false
    private var hasUpgradedBadgeAuthorization = false
    private var hasPromptedForSettings = false
    private var userDefaultsObserver: NSObjectProtocol?
    private let settingsPromptWindowRetryDelay: TimeInterval = 0.5
    private let settingsPromptWindowRetryLimit = 20
    private var notificationSettingsWindowProvider: () -> NSWindow? = {
        NSApp.keyWindow ?? NSApp.mainWindow
    }
    private var notificationSettingsAlertFactory: () -> NSAlert = {
        NSAlert()
    }
    private var notificationSettingsScheduler: (_ delay: TimeInterval, _ block: @escaping () -> Void) -> Void = {
        delay,
        block in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            block()
        }
    }
    private var notificationSettingsURLOpener: (URL) -> Void = { url in
        NSWorkspace.shared.open(url)
    }
    private var notificationDeliveryHandler: (TerminalNotificationStore, TerminalNotification, TerminalNotificationPolicyEffects, Bool) -> Void = {
        store,
        notification,
        effects,
        requiresUnreadOriginal in
        store.scheduleUserNotification(notification, effects: effects, requiresUnreadOriginal: requiresUnreadOriginal)
    }
    private var nativeNotificationDeliveryHooks: NativeNotificationDeliveryHooks
    /// Owns admitted sound, feedback, and native-delivery preparation
    /// operations until they finish.
    private static let maxNotificationFeedbackTasks = 32
    private var notificationFeedbackTasks: [UUID: Task<Void, Never>] = [:]
    /// FIFO admission order for the bounded task owner. Dictionary key order
    /// is intentionally not used as an age signal.
    private var notificationFeedbackTaskOrder: [UUID] = []
    /// Maps request-scoped feedback owners to their currently admitted task so
    /// a resolved Feed request can cancel only its own pending sound work.
    private var notificationFeedbackTaskIDsByOwner: [String: UUID] = [:]
    private var suppressedNotificationFeedbackHandler: (TerminalNotificationStore, TerminalNotification, TerminalNotificationPolicyEffects) -> Void = {
        store,
        notification,
        effects in
        store.playSuppressedNotificationFeedback(for: notification, effects: effects)
    }
    struct NotificationHookFailureThrottleKey: Hashable {
        let hookId: String
        let sourcePath: String?
    }

    private static let notificationHookFailureThrottle: TimeInterval = 300
    var lastNotificationDateByCooldownKey: [String: Date] = [:]
    var lastNotificationHookFailureDateByKey: [NotificationHookFailureThrottleKey: Date] = [:]
    private var indexes = NotificationIndexes()
    /// A direct terminal answer retires one prompt without identifying its
    /// producer. Do not let a later uncorrelated hook retire a second prompt
    /// that was already waiting on the same surface.
    private var agentAttentionSupersessionSuppressed = Set<TabSurfaceKey>()
    private let inFlightPolicyRequests = TerminalNotificationPolicyInFlightStore()
    private init(userNotificationCenter: UserNotificationCenterService) {
        self.userNotificationCenter = userNotificationCenter
        nativeNotificationDeliveryHooks = NativeNotificationDeliveryHooks(
            userNotificationCenter: userNotificationCenter
        )
        notificationFeedHistory = NotificationFeedHistoryStore(
            fileURL: NotificationFeedHistoryStore.defaultFileURL()
        ) { revision in
            MobileHostService.emitEvent(
                topic: Self.feedChangedEventTopic,
                payload: ["revision": revision]
            )
        }
        indexes = Self.buildIndexes(for: notifications)
        userDefaultsObserver = NotificationCenter.default.addUserDefaultsObserver(object: nil) { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDockBadge()
                self?.unattendedNudges.settingsDidChange()
            }
        }
        refreshDockBadge()
        refreshAuthorizationStatus()
    }

    deinit {
        if let userDefaultsObserver {
            NotificationCenter.default.removeObserver(userDefaultsObserver)
        }
        notificationFeedbackTasks.values.forEach { $0.cancel() }
    }

    /// Starts one admitted feedback operation and retains its task until it
    /// completes or the store is torn down. An owner id replaces any previous
    /// operation for that request, allowing callers to cancel stale work.
    @discardableResult
    private func enqueueNotificationFeedback(
        ownerID: String? = nil,
        _ operation: @escaping @MainActor @Sendable () async -> Void
    ) -> Task<Void, Never> {
        if let ownerID {
            cancelNotificationFeedback(ownerID: ownerID)
        }
        // Sound preparation is serialized by NotificationSoundStager. Bound
        // the retained backlog so a burst cannot keep every title/body alive
        // for the lifetime of a slow conversion.
        while notificationFeedbackTaskOrder.first.map({ notificationFeedbackTasks[$0] == nil }) == true {
            notificationFeedbackTaskOrder.removeFirst()
        }
        while notificationFeedbackTasks.count >= Self.maxNotificationFeedbackTasks,
              let evictedID = notificationFeedbackTaskOrder.first {
            // Drop the oldest admitted operation deterministically when the
            // bounded owner is saturated; newer requests never cancel an
            // arbitrary dictionary entry.
            removeNotificationFeedbackTask(taskID: evictedID)?.cancel()
        }
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                self?.finishNotificationFeedback(taskID: taskID, ownerID: ownerID)
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
        notificationFeedbackTasks[taskID] = task
        notificationFeedbackTaskOrder.append(taskID)
        if let ownerID {
            notificationFeedbackTaskIDsByOwner[ownerID] = taskID
        }
        return task
    }

    /// Cancels the currently admitted feedback operation for one request.
    func cancelNotificationFeedback(ownerID: String) {
        guard let taskID = notificationFeedbackTaskIDsByOwner.removeValue(forKey: ownerID) else {
            return
        }
        removeNotificationFeedbackTask(taskID: taskID)?.cancel()
    }

    private func removeNotificationFeedbackTask(
        taskID: UUID
    ) -> Task<Void, Never>? {
        notificationFeedbackTaskOrder.removeAll { $0 == taskID }
        if let owner = notificationFeedbackTaskIDsByOwner.first(where: { $0.value == taskID })?.key {
            notificationFeedbackTaskIDsByOwner.removeValue(forKey: owner)
        }
        return notificationFeedbackTasks.removeValue(forKey: taskID)
    }

    private func finishNotificationFeedback(taskID: UUID, ownerID: String?) {
        _ = removeNotificationFeedbackTask(taskID: taskID)
        if let ownerID,
           notificationFeedbackTaskIDsByOwner[ownerID] == taskID {
            notificationFeedbackTaskIDsByOwner.removeValue(forKey: ownerID)
        }
    }

    private func nativeDeliveryTaskOwnerID(for identifier: String) -> String {
        "notification.delivery.\(identifier)"
    }

    private func nativeFallbackTaskOwnerID(for identifier: String) -> String {
        "notification.fallback.\(identifier)"
    }

    private func cancelNotificationEffectTasks(withIdentifiers identifiers: [String]) {
        for identifier in identifiers {
            cancelNotificationFeedback(
                ownerID: nativeDeliveryTaskOwnerID(for: identifier)
            )
            cancelNotificationFeedback(
                ownerID: nativeFallbackTaskOwnerID(for: identifier)
            )
        }
    }

    private func removeNotificationRequestsAndReleaseSoundReferences(
        withIdentifiers identifiers: [String]
    ) {
        guard !identifiers.isEmpty else { return }
        cancelNotificationEffectTasks(withIdentifiers: identifiers)
        // cmux-rbf: reads clear the original and its banner-only reminder.
        let requestIdentifiers = identifiers.flatMap { [$0, "\($0).reminder"] }
        Task { [userNotificationCenter] in
            let deliveredResult = await userNotificationCenter.removeDeliveredNotifications(
                withIdentifiers: requestIdentifiers
            )
            let pendingResult = await userNotificationCenter.removePendingNotificationRequests(
                withIdentifiers: requestIdentifiers
            )
            guard case .success = deliveredResult, case .success = pendingResult else {
                for identifier in requestIdentifiers {
                    await NotificationSoundSettings.deferPendingNotificationSound(
                        referenceID: identifier
                    )
                }
                return
            }
            for identifier in requestIdentifiers {
                await NotificationSoundSettings.releasePendingNotificationSound(
                    referenceID: identifier
                )
            }
        }
    }

    static func dockBadgeLabel(unreadCount: Int, isEnabled: Bool, runTag: String? = nil) -> String? {
        let unreadLabel: String? = {
            guard isEnabled, unreadCount > 0 else { return nil }
            if unreadCount > 99 {
                return "99+"
            }
            return String(unreadCount)
        }()

        if let tag = TaggedRunBadgeSettings.normalizedTag(runTag) {
            if let unreadLabel {
                return "\(tag):\(unreadLabel)"
            }
            return tag
        }

        return unreadLabel
    }

    var unreadCount: Int {
        indexes.unreadCount
    }

    var workspaceUnreadIndicatorIds: Set<UUID> {
        manualUnreadWorkspaceIds
            .union(panelDerivedUnreadWorkspaceIds)
            .union(restoredUnreadWorkspaceIds)
    }

    private var workspaceUnreadIndicatorCount: Int {
        workspaceUnreadIndicatorIds.count + manualUnreadSurfaceIdsByOwnerId.count
    }

    var windowDockUnreadTargets: [WindowDockUnreadTarget] {
        // (cm-128.11, Tom grill Q94) Oldest first, as the recency list is stored: the walk takes Dock marks
        // in the order they were set. It used to read newest first.
        manualUnreadSurfaceTargetsByRecency
    }

    /// Every mark in ⌘⇧U's queue with its place (cm-128.23), the one builder the walk (through the navigation seam) and Send to Back
    /// read: each workspace's pane marks and counting restored hints (`Workspace.unreadQueueMarks()`), each workspace's own mark and
    /// restored hint, and each window-Dock surface's mark.
    func unreadMarks() -> [UnreadQueueMark] {
        var marks: [UnreadQueueMark] = []
        for tabId in panelDerivedUnreadWorkspaceIds {
            marks.append(contentsOf: queueWorkspace(forTabId: tabId)?.unreadQueueMarks() ?? [])
        }
        for tabId in manualUnreadWorkspaceIds.union(restoredUnreadWorkspaceIds) {
            // The workspace's own mark and its restored hint are one stop: the earlier place, with that one's marked time.
            let times = [manualUnreadWorkspaceTimes[tabId], restoredUnreadWorkspaceTimes[tabId]].compactMap { $0 }
            guard let earliest = times.min(by: { $0.queuedAt < $1.queuedAt }) else { continue }
            marks.append(earliest.mark(on: .workspace(tabId: tabId, surfaceId: nil)))
        }
        for target in manualUnreadSurfaceTargetsByRecency {
            guard let times = windowDockUnreadTimes[target] else { continue }
            marks.append(times.mark(on: .windowDock(target)))
        }
        return marks
    }

    /// The workspace whose pane marks the queue reads (cm-128.23), found as `clearWorkspacePanelUnread` finds it.
    private func queueWorkspace(forTabId tabId: UUID) -> Workspace? {
        guard let appDelegate = AppDelegate.shared else { return nil }
        return appDelegate.workspaceFor(tabId: tabId) ?? appDelegate.tabManager?.tabs.first(where: { $0.id == tabId })
    }

    /// Reads a workspace's own mark and its restored workspace hint after ⌘⇧U opened them, and nothing else (cm-128.23): its panes'
    /// marks and notifications are stops of their own. `markRead(forTabId:)` stays the workspace-wide read for its other callers.
    func clearWorkspaceMarkAfterJump(forTabId tabId: UUID) {
        let didClearMark = mutateWorkspaceManualUnread(false, forTabId: tabId)
        let didClearHint = mutateWorkspaceRestoredUnread(false, forTabId: tabId)
        if didClearMark || didClearHint { refreshUnreadPresentation() }
    }

    private func refreshUnreadPresentation() {
        let nextMenuSnapshot = NotificationMenuSnapshotBuilder.make(
            notifications: notifications,
            workspaceUnreadIndicatorCount: workspaceUnreadIndicatorCount
        )
        if notificationMenuSnapshot != nextMenuSnapshot {
            notificationMenuSnapshot = nextMenuSnapshot
        }
        sidebarUnread.apply(
            totalUnreadCount: unreadCount,
            summaries: buildSidebarUnreadSummaries(),
            unreadSurfaceKeys: Set(indexes.unreadByTabSurface.map {
                SidebarSurfaceUnreadKey(workspaceId: $0.tabId, surfaceId: $0.surfaceId)
            }),
            focusedReadIndicatorByWorkspaceId: focusedReadIndicatorByTabId,
            manualUnreadWorkspaceIds: manualUnreadWorkspaceIds,
            manualUnreadSurfaceIdsByOwnerId: manualUnreadSurfaceIdsByOwnerId
        )
        refreshDockBadge()
        emitUnreadBadgeEventIfChanged()
    }

    /// Publishes one per-window Dock surface mutation without rebuilding the
    /// notification-derived summaries or surface index. When the owner mark
    /// changes, also refreshes that owner's workspace summary under its existing
    /// identity, even though a window-Dock owner is not a workspace row.
    private func refreshSurfaceManualUnreadPresentation(
        for key: SidebarSurfaceUnreadKey,
        ownerUnreadChanged: Bool
    ) {
        let remainsUnreadFromNotification = indexes.unreadByTabSurface.contains(
            TabSurfaceKey(tabId: key.workspaceId, surfaceId: key.surfaceId)
        )
        sidebarUnread.applySurfaceUnreadProjection(
            key,
            isUnread: manualUnreadSurfaceKeys.contains(key) || remainsUnreadFromNotification,
            totalUnreadCount: unreadCount
        )
        guard ownerUnreadChanged else { return }
        // cmux-rbf (#cm-128.4): preserve the existing owner identity: a window-Dock mark is not
        // reassigned to whichever workspace happens to be selected. Upstream's function stops at the totals.
        sidebarUnread.applyWorkspaceSummaryProjection(
            forWorkspaceId: key.workspaceId,
            summary: buildSidebarUnreadSummary(forTabId: key.workspaceId),
            totalUnreadCount: unreadCount
        )
        refreshUnreadIndicatorTotals()
    }

    /// Publishes a workspace panel-indicator transition without rebuilding the
    /// surface index or unrelated workspace summaries.
    private func refreshWorkspacePanelUnreadPresentation(forTabId tabId: UUID) {
        sidebarUnread.applyWorkspaceSummaryProjection(
            forWorkspaceId: tabId,
            summary: buildSidebarUnreadSummary(forTabId: tabId),
            totalUnreadCount: unreadCount
        )
        refreshUnreadIndicatorTotals()
    }

    /// Refreshes global indicator totals after an incremental owner transition.
    private func refreshUnreadIndicatorTotals() {
        let nextMenuSnapshot = NotificationMenuSnapshot(
            unreadCount: unreadCount,
            hasNotifications: !notifications.isEmpty || workspaceUnreadIndicatorCount > 0,
            recentNotifications: notificationMenuSnapshot.recentNotifications
        )
        if notificationMenuSnapshot != nextMenuSnapshot {
            notificationMenuSnapshot = nextMenuSnapshot
        }
        refreshDockBadge()
        emitUnreadBadgeEventIfChanged()
    }

    /// Builds the per-workspace unread summaries the sidebar renders. Mirrors
    /// `unreadCount(forTabId:)` and `latestNotification(forTabId:)` so the
    /// coalesced model is a drop-in source for the sidebar's per-row reads.
    /// Only workspaces with a non-default summary are included; absent entries
    /// resolve to `(0, nil)` via `SidebarUnreadModel.summary(forWorkspaceId:)`.
    private func buildSidebarUnreadSummaries() -> [UUID: SidebarWorkspaceUnreadSummary] {
        var ids = Set(indexes.unreadCountByTabId.keys)
        ids.formUnion(indexes.latestByTabId.keys)
        ids.formUnion(workspaceUnreadIndicatorIds)
        ids.formUnion(manualUnreadSurfaceIdsByOwnerId.keys)
        var result: [UUID: SidebarWorkspaceUnreadSummary] = [:]
        result.reserveCapacity(ids.count)
        for id in ids {
            guard let summary = buildSidebarUnreadSummary(forTabId: id) else { continue }
            result[id] = summary
        }
        return result
    }

    /// Builds one workspace summary, omitting the default empty value.
    private func buildSidebarUnreadSummary(
        forTabId tabId: UUID
    ) -> SidebarWorkspaceUnreadSummary? {
        let count = unreadNotificationCount(forTabId: tabId)
        let marked = hasUnreadMark(forTabId: tabId)
        let latestNotification = indexes.latestByTabId[tabId]
        let latestText: String? = latestNotification.flatMap { notification in
            let text = notification.body.isEmpty ? notification.title : notification.body
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard count > 0 || marked || latestNotification != nil else { return nil }
        return SidebarWorkspaceUnreadSummary(
            unreadCount: count,
            latestNotificationText: latestText,
            latestNotificationId: latestNotification?.id,
            latestNotificationCreatedAt: latestNotification?.createdAt,
            hasLatestNotification: latestNotification != nil,
            markedUnread: marked
        )
    }

    private func logAuthorization(_ message: String) {
#if DEBUG
        cmuxDebugLog("notification.auth \(message)")
#endif
        terminalNotificationLogger.info("Authorization \(message, privacy: .private)")
    }

    private static func authorizationStatusLabel(
        _ status: UserNotificationAuthorizationStatus
    ) -> String {
        switch status {
        case .notDetermined:
            return "notDetermined"
        case .denied:
            return "denied"
        case .authorized:
            return "authorized"
        case .provisional:
            return "provisional"
        case .ephemeral:
            return "ephemeral"
        case .unknown(let rawValue):
            return "unknown(\(rawValue))"
        }
    }

    func refreshAuthorizationStatus() {
        Task { @MainActor [weak self, userNotificationCenter] in
            let result = await userNotificationCenter.authorizationStatus()
            guard let self else { return }
            switch result {
            case .success(let status):
                authorizationState = Self.authorizationState(from: status)
                logAuthorization(
                    "refresh status=\(Self.authorizationStatusLabel(status)) mapped=\(authorizationState.statusLabel)"
                )
                // Installs authorized before `.badge` was requested have no Dock badge
                // setting, so macOS drops `badgeLabel`. Re-requesting while authorized
                // adds the setting without a prompt. Once per launch: the request
                // callback refreshes status again.
                if status == .authorized, !hasUpgradedBadgeAuthorization {
                    hasUpgradedBadgeAuthorization = true
                    _ = await userNotificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
                }
            case .failure(let error):
                authorizationState = .unknown
                logAuthorization("refresh failed error=\(String(describing: error))")
            }
        }
    }

    func requestAuthorizationFromSettings() {
        logAuthorization("settings request tapped state=\(authorizationState.statusLabel)")
        ensureAuthorization(origin: .settingsButton) { _, _ in }
    }

    func openNotificationSettings() {
        guard let url = Self.notificationSettingsURL(bundleIdentifier: Bundle.main.bundleIdentifier) else { return }
        logAuthorization("open settings url=\(url.absoluteString)")
        notificationSettingsURLOpener(url)
    }

    static func notificationSettingsURL(bundleIdentifier: String?) -> URL? {
        if let bundleIdentifier = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bundleIdentifier.isEmpty,
           let encodedBundleIdentifier = bundleIdentifier.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            return URL(
                string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(encodedBundleIdentifier)"
            )
        }
        return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
    }

    func sendSettingsTestNotification() {
        logAuthorization("settings test tapped state=\(authorizationState.statusLabel)")
        ensureAuthorization(origin: .settingsTest) { [weak self] authorized, _ in
            guard let self, authorized else { return }
            Task { @MainActor [weak self, userNotificationCenter] in
                let content = UNMutableNotificationContent()
                content.title = String(
                    localized: "settings.notifications.desktop.test.title",
                    defaultValue: "cmux test notification"
                )
                content.body = String(
                    localized: "settings.notifications.desktop.subtitle.allowed",
                    defaultValue: "Desktop notifications are enabled."
                )
                content.sound = await NotificationSoundSettings.nativeNotificationSound(
                    context: nil
                )
                content.categoryIdentifier = Self.categoryIdentifier
                let request = UNNotificationRequest(
                    identifier: "cmux.settings.test.\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                let result = await userNotificationCenter.add(request)
                guard let self else { return }
                switch result {
                case .failure(let error):
                    terminalNotificationLogger.error(
                        "Failed to schedule test notification error=\(String(describing: error), privacy: .private)"
                    )
                    logAuthorization("settings test schedule failed error=\(String(describing: error))")
                    enqueueNotificationFeedback {
                        _ = await NotificationSoundSettings.playSelectedSound()
                    }
                case .success:
                    logAuthorization("settings test schedule succeeded")
                    NotificationSoundSettings.runCustomCommand(
                        title: content.title,
                        subtitle: content.subtitle,
                        body: content.body
                    )
                }
            }
        }
    }

    func handleApplicationDidBecomeActive() {
        logAuthorization("app became active deferred=\(hasDeferredAuthorizationRequest)")
        if hasDeferredAuthorizationRequest {
            hasDeferredAuthorizationRequest = false
            ensureAuthorization(origin: .settingsButton) { _, _ in }
            return
        }
        refreshAuthorizationStatus()
    }

    @discardableResult
    private func setWorkspaceManualUnread(_ isUnread: Bool, forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) -> Bool {
        guard mutateWorkspaceManualUnread(isUnread, forTabId: tabId, at: times) else { return false } // (cm-128.23) times
        refreshUnreadPresentation()
        return true
    }

    /// Mutates workspace manual-unread state without publishing an intermediate projection.
    @discardableResult
    private func mutateWorkspaceManualUnread(_ isUnread: Bool, forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) -> Bool {
        if isUnread {
            // (cm-128.23) An insert writes the times; a mark already set keeps its own.
            guard manualUnreadWorkspaceIds.insert(tabId).inserted else { return false }
            manualUnreadWorkspaceTimes[tabId] = times
            return true
        }
        manualUnreadWorkspaceTimes.removeValue(forKey: tabId) // (cm-128.23)
        return manualUnreadWorkspaceIds.remove(tabId) != nil
    }

    private func clearWorkspaceManualUnread() {
        guard !manualUnreadWorkspaceIds.isEmpty else { return }
        manualUnreadWorkspaceIds = []
        manualUnreadWorkspaceTimes = [:] // (cm-128.23)
        refreshUnreadPresentation()
    }

    @discardableResult
    private func setSurfaceManualUnread(
        _ isUnread: Bool,
        forTabId tabId: UUID,
        surfaceId: UUID,
        at times: UnreadMarkTimes = .now() // (cm-128.23)
    ) -> Bool {
        let ownerWasUnread = manualUnreadSurfaceIdsByOwnerId[tabId]?.isEmpty == false
        guard mutateSurfaceManualUnread(
            isUnread,
            forTabId: tabId,
            surfaceId: surfaceId,
            at: times
        ) else {
            return false
        }
        let ownerIsUnread = manualUnreadSurfaceIdsByOwnerId[tabId]?.isEmpty == false
        refreshSurfaceManualUnreadPresentation(
            for: SidebarSurfaceUnreadKey(workspaceId: tabId, surfaceId: surfaceId),
            ownerUnreadChanged: ownerWasUnread != ownerIsUnread
        )
        return true
    }

    /// Mutates both Dock unread indexes without publishing intermediate projections.
    @discardableResult
    private func mutateSurfaceManualUnread(
        _ isUnread: Bool,
        forTabId tabId: UUID,
        surfaceId: UUID,
        at times: UnreadMarkTimes = .now() // (cm-128.23)
    ) -> Bool {
        mutateSurfaceManualUnread(
            isUnread,
            for: CollectionOfOne(
                SidebarSurfaceUnreadKey(
                    workspaceId: tabId,
                    surfaceId: surfaceId
                )
            ),
            at: times
        )
    }

    /// Mutates both Dock unread indexes as one batch and filters recency once.
    @discardableResult
    private func mutateSurfaceManualUnread<Keys: Sequence>(
        _ isUnread: Bool,
        for keys: Keys,
        at times: UnreadMarkTimes = .now() // (cm-128.23) the times an inserted mark takes
    ) -> Bool where Keys.Element == SidebarSurfaceUnreadKey {
        var didChange = false
        var removedTargets = Set<WindowDockUnreadTarget>()
        for key in keys {
            guard let surfaceId = key.surfaceId else { continue }
            var surfaceIds = manualUnreadSurfaceIdsByOwnerId[key.workspaceId] ?? []
            let keyDidChange = isUnread
                ? surfaceIds.insert(surfaceId).inserted
                : surfaceIds.remove(surfaceId) != nil
            guard keyDidChange else { continue }
            didChange = true
            if surfaceIds.isEmpty {
                manualUnreadSurfaceIdsByOwnerId.removeValue(forKey: key.workspaceId)
            } else {
                manualUnreadSurfaceIdsByOwnerId[key.workspaceId] = surfaceIds
            }
            let target = WindowDockUnreadTarget(
                windowId: key.workspaceId,
                surfaceId: surfaceId
            )
            if isUnread {
                manualUnreadSurfaceKeys.insert(key)
                manualUnreadSurfaceTargetsByRecency.append(target)
                windowDockUnreadTimes[target] = times // (cm-128.23)
            } else {
                manualUnreadSurfaceKeys.remove(key)
                removedTargets.insert(target)
                windowDockUnreadTimes.removeValue(forKey: target) // (cm-128.23)
            }
        }
        if !removedTargets.isEmpty {
            manualUnreadSurfaceTargetsByRecency.removeAll {
                removedTargets.contains($0)
            }
        }
        return didChange
    }

    private func clearSurfaceManualUnread(
        for keys: Set<SidebarSurfaceUnreadKey>
    ) {
        if mutateSurfaceManualUnread(false, for: keys) {
            refreshUnreadPresentation()
        }
    }

    private func clearSurfaceManualUnread() {
        guard !manualUnreadSurfaceIdsByOwnerId.isEmpty else { return }
        manualUnreadSurfaceIdsByOwnerId.removeAll()
        manualUnreadSurfaceKeys.removeAll()
        manualUnreadSurfaceTargetsByRecency.removeAll()
        windowDockUnreadTimes.removeAll() // (cm-128.23)
        refreshUnreadPresentation()
    }

    @discardableResult
    private func clearSurfaceManualUnread(forTabId tabId: UUID) -> Bool {
        guard let surfaceIds = manualUnreadSurfaceIdsByOwnerId.removeValue(
            forKey: tabId
        ) else {
            return false
        }
        for surfaceId in surfaceIds {
            manualUnreadSurfaceKeys.remove(SidebarSurfaceUnreadKey(
                workspaceId: tabId,
                surfaceId: surfaceId
            ))
        }
        manualUnreadSurfaceTargetsByRecency.removeAll { $0.windowId == tabId }
        windowDockUnreadTimes = windowDockUnreadTimes.filter { $0.key.windowId != tabId } // (cm-128.23)
        refreshUnreadPresentation()
        return true
    }

    @discardableResult
    private func setPanelDerivedWorkspaceUnread(_ isUnread: Bool, forTabId tabId: UUID) -> Bool {
        guard panelDerivedUnreadWorkspaceIds.contains(tabId) != isUnread else {
            return false
        }
        let ownerWasUnread = workspaceUnreadIndicatorIds.contains(tabId)
        if isUnread {
            panelDerivedUnreadWorkspaceIds.insert(tabId)
        } else {
            panelDerivedUnreadWorkspaceIds.remove(tabId)
        }
        let ownerIsUnread = workspaceUnreadIndicatorIds.contains(tabId)
        if ownerWasUnread != ownerIsUnread {
            refreshWorkspacePanelUnreadPresentation(forTabId: tabId)
        }
        return true
    }

    private func clearPanelDerivedWorkspaceUnread() {
        guard !panelDerivedUnreadWorkspaceIds.isEmpty else { return }
        panelDerivedUnreadWorkspaceIds = []
        refreshUnreadPresentation()
    }

    private func clearWorkspacePanelUnread(forTabId tabId: UUID) {
        guard let appDelegate = AppDelegate.shared else { return }
        let workspace = appDelegate.workspaceFor(tabId: tabId) ??
            appDelegate.tabManager?.tabs.first(where: { $0.id == tabId })
        workspace?.clearAllPanelUnreadIndicatorsForWorkspaceRead()
    }

    private func clearAllWorkspacePanelUnread(forTabIds tabIds: Set<UUID>) {
        for tabId in tabIds {
            clearWorkspacePanelUnread(forTabId: tabId)
        }
    }

    @discardableResult
    private func setWorkspaceRestoredUnread(_ isUnread: Bool, forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) -> Bool {
        guard mutateWorkspaceRestoredUnread(isUnread, forTabId: tabId, at: times) else { // (cm-128.23) times
            return false
        }
        refreshUnreadPresentation()
        return true
    }

    /// Mutates restored workspace unread state without publishing a projection.
    @discardableResult
    private func mutateWorkspaceRestoredUnread(_ isUnread: Bool, forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) -> Bool {
        if isUnread {
            // (cm-128.23) An insert writes the times; a hint already set keeps its own.
            guard restoredUnreadWorkspaceIds.insert(tabId).inserted else { return false }
            restoredUnreadWorkspaceTimes[tabId] = times
            return true
        }
        restoredUnreadWorkspaceTimes.removeValue(forKey: tabId) // (cm-128.23)
        return restoredUnreadWorkspaceIds.remove(tabId) != nil
    }

    private func clearWorkspaceRestoredUnread() {
        guard !restoredUnreadWorkspaceIds.isEmpty else { return }
        restoredUnreadWorkspaceIds = []
        restoredUnreadWorkspaceTimes = [:] // (cm-128.23)
        refreshUnreadPresentation()
    }

    func hasManualUnread(forTabId tabId: UUID) -> Bool { manualUnreadWorkspaceIds.contains(tabId) }

    func hasManualUnread(forTabId tabId: UUID, surfaceId: UUID) -> Bool {
        manualUnreadSurfaceIdsByOwnerId[tabId]?.contains(surfaceId) ?? false
    }

    func hasPanelDerivedUnread(forTabId tabId: UUID) -> Bool { panelDerivedUnreadWorkspaceIds.contains(tabId) }

    func hasRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool { restoredUnreadWorkspaceIds.contains(tabId) }

    func hasDismissibleState(forTabId tabId: UUID) -> Bool {
        (indexes.unreadCountByTabId[tabId] ?? 0) > 0 ||
            focusedReadIndicatorByTabId[tabId] != nil ||
            hasUnreadMark(forTabId: tabId) || // (cm-128.13) the four mark sets and a put-back notification, one list
            inFlightPolicyRequests.hasPendingRequest(forTabId: tabId)
    }

    func hasPendingNotification(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        if surfaceId == nil { return inFlightPolicyRequests.hasPendingRequest(forTabId: tabId) }
        return inFlightPolicyRequests.hasPendingRequest(forTabId: tabId, surfaceId: surfaceId)
    }

    @discardableResult
    func setPanelDerivedUnread(_ isUnread: Bool, forTabId tabId: UUID) -> Bool {
        setPanelDerivedWorkspaceUnread(isUnread, forTabId: tabId)
    }

    @discardableResult
    func restoreUnreadIndicator(forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) -> Bool { // (cm-128.23) times
        setWorkspaceRestoredUnread(true, forTabId: tabId, at: times)
    }

    @discardableResult
    func clearRestoredUnreadIndicator(forTabId tabId: UUID) -> Bool {
        setWorkspaceRestoredUnread(false, forTabId: tabId)
    }

    @discardableResult
    func clearManualUnread(forTabId tabId: UUID) -> Bool {
        setWorkspaceManualUnread(false, forTabId: tabId)
    }

    @discardableResult
    func clearManualUnread(forTabId tabId: UUID, surfaceId: UUID) -> Bool {
        setSurfaceManualUnread(false, forTabId: tabId, surfaceId: surfaceId)
    }

    /// Notification news only, for Mac numbers and the extension snapshot.
    func unreadNotificationCount(forTabId tabId: UUID) -> Int {
        indexes.unreadCountByTabId[tabId] ?? 0
    }

    /// All existing mark kinds, without changing their owner identities.
    func hasUnreadMark(forTabId tabId: UUID) -> Bool {
        manualUnreadWorkspaceIds.contains(tabId) ||
            manualUnreadSurfaceIdsByOwnerId[tabId]?.isEmpty == false ||
            panelDerivedUnreadWorkspaceIds.contains(tabId) ||
            restoredUnreadWorkspaceIds.contains(tabId) ||
            indexes.putBackTabIds.contains(tabId) // (cm-128.13)
    }

    // Legacy unread meaning for actions, autosave, and the iPhone.
    func unreadCount(forTabId tabId: UUID) -> Int {
        unreadNotificationCount(forTabId: tabId) + (hasUnreadMark(forTabId: tabId) ? 1 : 0)
    }

    func workspaceIsUnread(forTabId tabId: UUID) -> Bool {
        unreadCount(forTabId: tabId) > 0
    }

    func canMarkWorkspaceRead(forTabIds tabIds: [UUID]) -> Bool {
        tabIds.contains { workspaceIsUnread(forTabId: $0) }
    }

    func canMarkWorkspaceUnread(forTabIds tabIds: [UUID]) -> Bool {
        tabIds.contains { !workspaceIsUnread(forTabId: $0) }
    }

    func hasUnreadNotification(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        indexes.unreadByTabSurface.contains(TabSurfaceKey(tabId: tabId, surfaceId: surfaceId))
    }

    /// Whether this store recorded the agent notification correlated with
    /// `correlationKey`, and whether it is still stored and unread wherever its
    /// pane lives now. A completion muted or dropped before recording reports
    /// `recorded == false`, so its idle reminder stays eligible.
    func agentNotificationState(correlationKey: String) -> (recorded: Bool, unread: Bool) {
        (recordedAgentCorrelationKeys.contains(correlationKey),
         notifications.contains { $0.correlationKey == correlationKey && !$0.isRead })
    }

    private func noteRecordedAgentCorrelationKey(_ notification: TerminalNotification) {
        guard notification.isAgentEvent, let key = notification.correlationKey else { return }
        recordedAgentCorrelationKeys.removeAll { $0 == key }
        recordedAgentCorrelationKeys.append(key)
        let overflow = recordedAgentCorrelationKeys.count - Self.recordedAgentCorrelationKeyLimit
        if overflow > 0 { recordedAgentCorrelationKeys.removeFirst(overflow) }
    }

    /// News only (cm-128.13): a notification he put back is his mark, not news.
    func hasUnreadNewsNotification(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        indexes.unreadNewsByTabSurface.contains(TabSurfaceKey(tabId: tabId, surfaceId: surfaceId))
    }

    /// A flash is for news: a notification he put back is his mark and never asks for one (cm-128.13).
    func hasUnreadNotificationRequiringPaneFlash(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        notifications.contains { notification in
            notification.matches(tabId: tabId, surfaceId: surfaceId) &&
                !notification.isRead &&
                !notification.isPutBack && // (cm-128.13)
                notification.paneFlash
        }
    }

    /// Whether the pane he's on holds an unread notification he put back (cm-128.13): when it does, the walk gets that pane as its
    /// exclusion and passes it by. The match is `NotificationNavSnapshot.isOnPane(_:owningPanelId:)`, the one function the walk's
    /// exclusion (`UnreadQueue.stops`) asks too, so the check and the exclusion agree: the notification's surface or panel against the
    /// focused surface, one side at a time mapped through `owningPanelId`, so a remote tmux pane keyed by its inner surface still counts
    /// as the container he's on. A workspace-level notification counts as on every pane of its workspace. A target with no surface
    /// names no pane, so it derives no exclusion (the lead's call, 2026-11-16).
    func holdsUnreadPutBackNotification(on pane: UnreadQueueTarget, owningPanelId: (UUID, UUID) -> UUID) -> Bool {
        if case .workspace(_, nil) = pane { return false }
        return notifications.contains { notification in
            notification.isPutBack && !notification.isRead
                && notification.notificationNavigationSnapshot.isOnPane(pane, owningPanelId: owningPanelId) // (cm-128.13, step 4b R1)
        }
    }

    func hasVisibleNewsIndicator(forTabId tabId: UUID, surfaceId: UUID?) -> Bool { // (cm-128.13)
        hasUnreadNewsNotification(forTabId: tabId, surfaceId: surfaceId) ||
            (focusedReadIndicatorByTabId[tabId].map { $0 == surfaceId } ?? false)
    }

    func hasVisibleNotificationIndicator(forTabId tabId: UUID, surfaceId: UUID?) -> Bool {
        hasUnreadNotification(forTabId: tabId, surfaceId: surfaceId) ||
            (focusedReadIndicatorByTabId[tabId].map { $0 == surfaceId } ?? false)
    }

    func latestNotification(forTabId tabId: UUID) -> TerminalNotification? {
        indexes.latestByTabId[tabId]
    }

    /// Indexed lookup of one stored notification.
    func notification(id: UUID) -> TerminalNotification? {
        indexes.notificationByID[id]
    }

    func notifications(forTabId tabId: UUID, surfaceId: UUID?) -> [TerminalNotification] {
        notifications.filter { $0.matches(tabId: tabId, surfaceId: surfaceId) }
    }

    func clearLatestNotification(forTabId tabId: UUID) {
        guard let latestNotification = indexes.latestByTabId[tabId] else { return }
        remove(id: latestNotification.id)
    }

    func focusedReadIndicatorSurfaceId(forTabId tabId: UUID) -> UUID? {
        focusedReadIndicatorByTabId[tabId]
    }

    /// Reserves dismissible policy work before desktop-notification hook lookup suspends.
    func beginDesktopNotificationHookResolution(
        tabId: UUID,
        surfaceId: UUID?,
        title: String,
        body: String
    ) -> UUID {
        let policyContext = makeNotificationPolicyContext(
            tabId: tabId,
            surfaceId: surfaceId,
            title: title,
            subtitle: "",
            body: body,
            retargetsToLiveSurfaceOwner: true,
            correlationKey: nil,
            resolvedHooks: []
        )
        return inFlightPolicyRequests.register(
            policyContext.request,
            generation: TerminalMutationBus.shared.notificationGenerationSnapshot(),
            onDiscard: {}
        )
    }

    /// Abandons a desktop-hook reservation that cannot reach final delivery.
    func abortDesktopNotificationHookResolution(_ policyRequestId: UUID) {
        inFlightPolicyRequests.discard(policyRequestId)
    }

    /// Records a notification for the target, running the resolved notification hooks first when there are any; returns the id once the entry is recorded synchronously.
    @discardableResult
    func addNotification(
        tabId: UUID,
        surfaceId: UUID?,
        title: String,
        subtitle: String,
        body: String,
        replyShape: TerminalNotificationReplyShape = .none,
        retargetsToLiveSurfaceOwner: Bool = true,
        cooldownKey: String? = nil,
        cooldownInterval: TimeInterval? = nil,
        correlationKey: String? = nil,
        clickAction: TerminalNotificationClickAction? = nil, notificationGeneration: UInt64? = nil,
        resolvedHooks: [CmuxResolvedNotificationHook]? = nil,
        preRegisteredPolicyRequestId: UUID? = nil,
        notificationID: UUID? = nil,
        agent: TerminalNotificationPolicyAgentContext? = nil,
        soundContext: NotificationSoundOverrideContext? = nil,
        origin: TerminalNotificationOrigin = .local,
        unattendedNudgeTitle: String? = nil,
        unattendedNudgeKind: AgentUnattendedNudgeKind? = nil,
        unattendedNudgeAgentKey: String? = nil,
        effects: TerminalNotificationPolicyEffectsPatch? = nil
    ) -> UUID? {
#if DEBUG
        cmuxDebugLog(
            "notification.store.add workspace=\(tabId.uuidString.prefix(8)) surface=\(surfaceId?.uuidString.prefix(8) ?? "nil") titleLen=\(title.count) subtitleLen=\(subtitle.count) bodyLen=\(body.count) cooldown=\(cooldownKey == nil ? 0 : 1) origin=\(origin.kind)"
        )
#endif
        // SECURITY: a remote origin (ssh relay, cloud machine) is untrusted text. It gets
        // display, sound, badge, hooks, and phone forwarding — never a reply affordance
        // that types into a pane, a click action that opens a local path, agent context
        // that hooks treat as trusted identity, or a sound override. Clamped here so no
        // caller can regress it, and hooks are never resolved from a local cwd for it.
        // The effects override is allowed from a remote because every default is true,
        // so an override can only turn delivery off.
        let replyShape = origin.isRemote ? .none : replyShape
        let clickAction = origin.isRemote ? nil : clickAction
        let agent = origin.isRemote ? nil : agent
        let soundContext = origin.isRemote ? nil : soundContext
        let resolvedHooks = origin.isRemote ? (resolvedHooks ?? []) : resolvedHooks
        let admissionTabId = notificationMuteAdmissionTabID(
            claimedTabId: tabId,
            surfaceId: surfaceId,
            retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner
        )
        guard !isWorkspaceNotificationsMuted(forTabId: admissionTabId) else {
            if let preRegisteredPolicyRequestId {
                abortDesktopNotificationHookResolution(preRegisteredPolicyRequestId)
            }
            return nil
        }
        let reservedNotificationID = notificationID ?? UUID()
        let now = Date()
        let resolvedCooldownInterval: TimeInterval?
        if let cooldownInterval, cooldownInterval.isFinite, cooldownInterval > 0 {
            resolvedCooldownInterval = cooldownInterval
        } else {
            resolvedCooldownInterval = nil
        }
        if let cooldownKey,
           let resolvedCooldownInterval,
           let lastNotificationDate = lastNotificationDateByCooldownKey[cooldownKey],
           now.timeIntervalSince(lastNotificationDate) < resolvedCooldownInterval {
#if DEBUG
            cmuxDebugLog(
                "notification.store.add.skip workspace=\(tabId.uuidString.prefix(8)) surface=\(surfaceId?.uuidString.prefix(8) ?? "nil") reason=cooldown"
            )
#endif
            if let preRegisteredPolicyRequestId {
                abortDesktopNotificationHookResolution(preRegisteredPolicyRequestId)
            }
            return nil
        }
        let cooldownReservation = makeCooldownReservation(
            key: cooldownKey,
            interval: resolvedCooldownInterval
        )
        if let cooldownReservation {
            lastNotificationDateByCooldownKey[cooldownReservation.key] = now
        }
        let policyContext = makeNotificationPolicyContext(
            tabId: tabId,
            surfaceId: surfaceId,
            title: title,
            subtitle: subtitle,
            body: body,
            replyShape: replyShape,
            retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner,
            correlationKey: correlationKey ?? cooldownKey,
            resolvedHooks: resolvedHooks,
            agent: agent,
            soundContext: soundContext,
            origin: origin,
            unattendedNudgeTitle: unattendedNudgeTitle,
            unattendedNudgeKind: unattendedNudgeKind,
            unattendedNudgeAgentKey: unattendedNudgeAgentKey,
            effects: effects
        )
        let baseEffects = policyContext.request.baseEffects
        if policyContext.hooks.isEmpty, preRegisteredPolicyRequestId == nil {
            inFlightPolicyRequests.discardPending(
                forDeliveryIdentityOf: policyContext.request
            )
            let didRecord = applyNotification(
                request: policyContext.request,
                effects: baseEffects,
                now: now,
                cooldownReservation: cooldownReservation,
                scrollPosition: policyContext.scrollPosition,
                clickAction: clickAction,
                notificationID: reservedNotificationID
            )
            return didRecord ? reservedNotificationID : nil
        }
        guard let policyRequestId = prepareNotificationPolicyRequestId(
            preRegisteredPolicyRequestId: preRegisteredPolicyRequestId,
            request: policyContext.request,
            notificationGeneration: notificationGeneration,
            cooldownReservation: cooldownReservation
        ) else {
            return nil
        }
        guard !policyContext.hooks.isEmpty else {
            completePolicyRequest(
                policyRequestId,
                request: policyContext.request,
                effects: baseEffects,
                cooldownReservation: cooldownReservation,
                scrollPosition: policyContext.scrollPosition,
                clickAction: clickAction,
                notificationID: reservedNotificationID
            )
            // A pre-registered request may still be queued behind an earlier
            // policy evaluation. Do not expose its id until that evaluation
            // has synchronously recorded the notification.
            return indexes.notificationIDs.contains(reservedNotificationID)
                ? reservedNotificationID
                : nil
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let authorizedHooks = await NotificationPolicyHookAuthorizer.authorize(
                policyContext.hooks,
                globalConfigPath: policyContext.globalConfigPath
            )
            guard !Task.isCancelled else { return }
            guard !authorizedHooks.isEmpty else {
                self.completePolicyRequest(
                    policyRequestId,
                    request: policyContext.request,
                    effects: baseEffects,
                    cooldownReservation: cooldownReservation,
                    scrollPosition: policyContext.scrollPosition,
                    clickAction: clickAction,
                    notificationID: reservedNotificationID
                )
                return
            }
            let result = await TerminalNotificationPolicyEngine.evaluate(
                request: policyContext.request,
                hooks: authorizedHooks
            )
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let envelope):
                self.completePolicyRequest(
                    policyRequestId,
                    request: policyContext.request,
                    envelope: envelope,
                    cooldownReservation: cooldownReservation,
                    scrollPosition: policyContext.scrollPosition,
                    clickAction: clickAction,
                    notificationID: reservedNotificationID
                )
            case .failure(let failure):
                self.completePolicyRequest(
                    policyRequestId,
                    request: policyContext.request,
                    effects: baseEffects,
                    cooldownReservation: cooldownReservation,
                    scrollPosition: policyContext.scrollPosition,
                    clickAction: clickAction,
                    notificationID: reservedNotificationID
                )
                self.reportNotificationHookFailure(failure)
            }
        }
        inFlightPolicyRequests.attach(task: task, to: policyRequestId)
        // Policy hooks run asynchronously. Until their result is applied the
        // reserved identifier is not yet dismissible, so do not expose it as
        // a creation handle.
        return nil
    }

    private func completePolicyRequest(_ policyRequestId: UUID, request: TerminalNotificationPolicyRequest, envelope: TerminalNotificationPolicyEnvelope, cooldownReservation: NotificationCooldownReservation?, scrollPosition: TerminalNotificationScrollPosition?, clickAction: TerminalNotificationClickAction?, notificationID: UUID) {
        inFlightPolicyRequests.complete(policyRequestId) { [weak self] in
            self?.applyNotification(request: request, envelope: envelope, now: Date(), cooldownReservation: cooldownReservation, scrollPosition: scrollPosition, clickAction: clickAction, notificationID: notificationID, policyRequestId: nil)
        }
    }

    private func completePolicyRequest(_ policyRequestId: UUID, request: TerminalNotificationPolicyRequest, effects: TerminalNotificationPolicyEffects, cooldownReservation: NotificationCooldownReservation?, scrollPosition: TerminalNotificationScrollPosition?, clickAction: TerminalNotificationClickAction?, notificationID: UUID) {
        inFlightPolicyRequests.complete(policyRequestId) { [weak self] in
            self?.applyNotification(request: request, effects: effects, now: Date(), cooldownReservation: cooldownReservation, scrollPosition: scrollPosition, clickAction: clickAction, notificationID: notificationID, policyRequestId: nil)
        }
    }

    struct NotificationCooldownReservation: Sendable {
        let key: String
        let previousDate: Date?
    }
    private struct NotificationPolicyContext: Sendable {
        let request: TerminalNotificationPolicyRequest
        let scrollPosition: TerminalNotificationScrollPosition?
        let hooks: [CmuxResolvedNotificationHook]
        let globalConfigPath: String?
    }

    private func prepareNotificationPolicyRequestId(
        preRegisteredPolicyRequestId: UUID?,
        request: TerminalNotificationPolicyRequest,
        notificationGeneration: UInt64?,
        cooldownReservation: NotificationCooldownReservation?
    ) -> UUID? {
        let onDiscard: @MainActor @Sendable () -> Void = { [weak self] in
            self?.restoreCooldownReservation(cooldownReservation)
        }
        if let preRegisteredPolicyRequestId {
            guard inFlightPolicyRequests.updateOnDiscard(
                onDiscard,
                for: preRegisteredPolicyRequestId
            ) else {
                restoreCooldownReservation(cooldownReservation)
                return nil
            }
            return preRegisteredPolicyRequestId
        }
        return inFlightPolicyRequests.register(
            request,
            generation: notificationGeneration
                ?? TerminalMutationBus.shared.notificationGenerationSnapshot(),
            onDiscard: onDiscard
        )
    }

    private func makeCooldownReservation(
        key: String?,
        interval: TimeInterval?
    ) -> NotificationCooldownReservation? {
        guard let key, interval != nil else { return nil }
        return NotificationCooldownReservation(
            key: key,
            previousDate: lastNotificationDateByCooldownKey[key]
        )
    }
    private func commitCooldownReservation(
        _ reservation: NotificationCooldownReservation?,
        at date: Date
    ) {
        guard let reservation else { return }
        lastNotificationDateByCooldownKey[reservation.key] = date
    }
    private func restoreCooldownReservation(_ reservation: NotificationCooldownReservation?) {
        guard let reservation else { return }
        if let previousDate = reservation.previousDate {
            lastNotificationDateByCooldownKey[reservation.key] = previousDate
        } else {
            lastNotificationDateByCooldownKey.removeValue(forKey: reservation.key)
        }
    }

    /// Resolves focus, cwd, hooks and the policy request for one notification.
    private func makeNotificationPolicyContext(
        tabId: UUID,
        surfaceId: UUID?,
        title: String,
        subtitle: String,
        body: String,
        replyShape: TerminalNotificationReplyShape = .none,
        retargetsToLiveSurfaceOwner: Bool,
        correlationKey: String?,
        resolvedHooks: [CmuxResolvedNotificationHook]?,
        agent: TerminalNotificationPolicyAgentContext? = nil,
        soundContext: NotificationSoundOverrideContext? = nil,
        origin: TerminalNotificationOrigin = .local,
        unattendedNudgeTitle: String? = nil,
        unattendedNudgeKind: AgentUnattendedNudgeKind? = nil,
        unattendedNudgeAgentKey: String? = nil,
        effects: TerminalNotificationPolicyEffectsPatch? = nil
    ) -> NotificationPolicyContext {
        let appDelegate = AppDelegate.shared
        let focusState = notificationFocusState(tabId: tabId, surfaceId: surfaceId)
        let cmuxConfigStore = focusState.cmuxConfigStore
        let workspace = focusState.workspace
        let isFocusedPanel = focusState.isActiveTab && focusState.isFocusedSurface
        let isAppFocused = focusState.isAppFocused
        // A remote emitter's text has no local cwd: the pane's directory would name
        // the wrong project config, so the envelope carries none and hooks are only
        // ever the caller-resolved (global) set.
        let cwd: String? = origin.isRemote
            ? nil
            : workspace?.surfaceTabBarDirectory
                ?? workspace?.currentDirectory
                ?? FileManager.default.homeDirectoryForCurrentUser.path
        assert(!origin.isRemote || resolvedHooks != nil, "remote-origin notifications must carry pre-resolved hooks")
        let panelId = surfaceId.flatMap {
            workspace?.surfaceOwnershipTarget(for: $0)?.containerPanelID
        }
        let scrollPosition: TerminalNotificationScrollPosition?
        if surfaceId != nil {
            scrollPosition = appDelegate?.terminalNotificationScrollPosition(
                tabId: tabId,
                surfaceId: surfaceId,
                panelId: panelId
            )
        } else {
            scrollPosition = nil
        }

        return NotificationPolicyContext(
            request: TerminalNotificationPolicyRequest(
                tabId: tabId,
                surfaceId: surfaceId,
                panelId: panelId,
                retargetsToLiveSurfaceOwner: retargetsToLiveSurfaceOwner,
                correlationKey: correlationKey,
                title: title,
                subtitle: subtitle,
                body: body,
                replyShape: replyShape,
                cwd: cwd,
                isAppFocused: isAppFocused,
                isFocusedPanel: isFocusedPanel,
                agent: agent,
                soundContext: soundContext,
                origin: origin,
                unattendedNudgeTitle: unattendedNudgeTitle,
                unattendedNudgeKind: unattendedNudgeKind,
                unattendedNudgeAgentKey: unattendedNudgeAgentKey,
                effects: effects
            ),
            scrollPosition: scrollPosition,
            hooks: resolvedHooks ?? (origin.isRemote ? [] : cmuxConfigStore?.notificationHooks(
                startingFrom: workspace?.isRemoteWorkspace == true ? nil : cwd
            )) ?? [],
            globalConfigPath: cmuxConfigStore?.globalConfigPath
        )
    }
    struct NotificationFocusState {
        let isAppFocused: Bool
        let isActiveTab: Bool
        let isFocusedSurface: Bool
        let workspace: Workspace?
        let cmuxConfigStore: CmuxConfigStore?
    }

    /// Resolves focus and ownership once for both policy admission and the
    /// apply-time external-delivery gate, preventing those paths from drifting.
    @discardableResult
    private func applyNotification(
        request: TerminalNotificationPolicyRequest,
        envelope: TerminalNotificationPolicyEnvelope,
        now: Date,
        cooldownReservation: NotificationCooldownReservation?,
        scrollPosition: TerminalNotificationScrollPosition?,
        clickAction: TerminalNotificationClickAction?,
        notificationID: UUID,
        policyRequestId: UUID?
    ) -> Bool {
        let payload = envelope.notification
        return applyNotification(
            request: TerminalNotificationPolicyRequest(
                tabId: request.tabId,
                surfaceId: request.surfaceId,
                panelId: request.panelId,
                retargetsToLiveSurfaceOwner: request.retargetsToLiveSurfaceOwner,
                correlationKey: request.correlationKey,
                title: payload.title,
                subtitle: payload.subtitle,
                body: payload.body,
                replyShape: request.replyShape,
                cwd: request.cwd,
                isAppFocused: request.isAppFocused,
                isFocusedPanel: request.isFocusedPanel,
                agent: request.agent,
                soundContext: envelope.context.soundContext,
                origin: request.origin,
                unattendedNudgeTitle: request.unattendedNudgeTitle,
                unattendedNudgeKind: request.unattendedNudgeKind,
                unattendedNudgeAgentKey: request.unattendedNudgeAgentKey,
                effects: request.effects
            ),
            effects: envelope.effects,
            now: now,
            cooldownReservation: cooldownReservation,
            scrollPosition: scrollPosition,
            clickAction: clickAction,
            notificationID: notificationID,
            policyRequestId: policyRequestId
        )
    }

    @discardableResult
    func applyNotification(
        request: TerminalNotificationPolicyRequest,
        effects: TerminalNotificationPolicyEffects,
        now: Date,
        cooldownReservation: NotificationCooldownReservation?,
        scrollPosition: TerminalNotificationScrollPosition?,
        clickAction: TerminalNotificationClickAction?,
        notificationID: UUID,
        policyRequestId: UUID? = nil,
        isUnattendedNudge: Bool = false
    ) -> Bool {
        guard !isUnattendedNudge || isUnreadNudgeAdmitted(notificationID: notificationID) else { return false }
        guard inFlightPolicyRequests.claim(policyRequestId) else { return false }
        guard let request = notificationPolicyRequestAtLiveOwner(request) else {
            restoreCooldownReservation(cooldownReservation)
            return false
        }
        guard AgentJournalLifecycleCenter.notificationRequestIsCurrent(request) else {
            restoreCooldownReservation(cooldownReservation)
            return false
        }
        // Workspace mute is an admission gate, not merely an external-delivery
        // preference: it must prevent history, unread projections, commands,
        // sounds, pane flashes, reordering, and phone forwarding alike.
        guard !isWorkspaceNotificationsMuted(forTabId: request.tabId) else {
            restoreCooldownReservation(cooldownReservation)
            return false
        }
        let focusState = notificationFocusState(tabId: request.tabId, surfaceId: request.surfaceId)
        let shouldSuppressExternalDelivery = !isUnattendedNudge && Self.shouldSuppressExternalDelivery(
            focusState,
            suppressWhenAppFocused: Self.isSuppressWhenAppFocusedEnabled()
        )
        let isFocusedSurfaceArrival = focusState.isFocusedSurfaceArrival
        // Only the exact focused pane holds the workspace in place;
        // `suppressWhenAppFocused` withholds the banner without changing
        // sidebar ordering, matching Feed's delivery decision.
        let effects = effects.keepingFocusedWorkspaceInPlace(
            isFocusedPane: isFocusedSurfaceArrival
        )
        let notification = TerminalNotification(
            id: notificationID,
            tabId: request.tabId,
            surfaceId: request.surfaceId,
            panelId: request.panelId,
            retargetsToLiveSurfaceOwner: request.retargetsToLiveSurfaceOwner,
            correlationKey: request.correlationKey,
            title: request.title,
            subtitle: request.subtitle,
            body: request.body,
            createdAt: now,
            isRead: !effects.markUnread,
            isAgentEvent: request.agent != nil,
            paneFlash: effects.paneFlash,
            scrollPosition: scrollPosition,
            clickAction: clickAction,
            replyShape: request.replyShape,
            soundContext: request.soundContext,
            agentKind: request.agent?.kind,
            agentCategory: request.agent?.category,
            agentSessionId: request.agent?.sessionId,
            origin: request.origin
        )
        if effects.record {
            recordNotification(
                notification,
                isFocusedSurfaceArrival: isFocusedSurfaceArrival,
                shouldSuppressExternalDelivery: shouldSuppressExternalDelivery,
                effects: effects,
                now: now,
                cooldownReservation: cooldownReservation,
                unattendedNudgeTitle: request.unattendedNudgeTitle,
                unattendedNudgeKind: request.unattendedNudgeKind,
                unattendedNudgeAgentKey: request.unattendedNudgeAgentKey
            )
            return true
        }

#if DEBUG
        cmuxDebugLog(
            "notification.store.effectsOnly workspace=\(notification.tabId.uuidString.prefix(8)) surface=\(notification.surfaceId?.uuidString.prefix(8) ?? "nil") desktop=\(effects.desktop ? 1 : 0) sound=\(effects.sound ? 1 : 0) command=\(effects.command ? 1 : 0) suppressExternal=\(shouldSuppressExternalDelivery ? 1 : 0)"
        )
#endif
        applySidebarOrdering(for: notification, effects: effects)
        if hasAnyNotificationEffect(effects) {
            commitCooldownReservation(cooldownReservation, at: now)
        } else {
            restoreCooldownReservation(cooldownReservation)
        }
        deliverNotificationSideEffects(
            notification,
            isFocusedSurfaceArrival: isFocusedSurfaceArrival,
            shouldSuppressExternalDelivery: shouldSuppressExternalDelivery,
            effects: effects,
            isUnattendedNudge: isUnattendedNudge
        )
        return false
    }
    private func recordNotification(
        _ notification: TerminalNotification,
        isFocusedSurfaceArrival: Bool,
        shouldSuppressExternalDelivery: Bool,
        effects: TerminalNotificationPolicyEffects,
        now: Date,
        cooldownReservation: NotificationCooldownReservation?,
        unattendedNudgeTitle: String?,
        unattendedNudgeKind: AgentUnattendedNudgeKind? = nil,
        unattendedNudgeAgentKey: String? = nil
    ) {
        var notification = notification // (cm-128.11) it may take over its pane's place below
        var updated = notifications
        var idsToClear: [String] = []
        var supersededUnreadQueuedAt: [Date] = []
        updated.removeAll { existing in
            guard existing.tabId == notification.tabId, existing.surfaceId == notification.surfaceId else { return false }
            if let correlationKey = notification.correlationKey {
                // Correlated producers (Cursor approvals and other
                // identity-scoped events) replace only their own prior entry.
                // A refresh must not erase a newer unrelated question, error,
                // or approval that arrived on the same surface.
                guard existing.correlationKey == correlationKey else { return false }
            }
            idsToClear.append(existing.id.uuidString)
            if !existing.isRead { supersededUnreadQueuedAt.append(existing.queuedAt) }
            return true
        }
        // (cm-128.23) The workspace's mark and the surface's Dock mark give way to the notification below; it keeps their place, as it
        // keeps a replaced notification's. Only this record path hands a mark's place on.
        if manualUnreadWorkspaceIds.contains(notification.tabId), let times = manualUnreadWorkspaceTimes[notification.tabId] {
            supersededUnreadQueuedAt.append(times.queuedAt)
        }
        if let surfaceId = notification.surfaceId,
           let times = windowDockUnreadTimes[WindowDockUnreadTarget(windowId: notification.tabId, surfaceId: surfaceId)] {
            supersededUnreadQueuedAt.append(times.queuedAt)
        }
        // (cm-128.11, Tom grill Q75) A pane that notifies again keeps its place in ⌘⇧U's queue: the new
        // notification takes the earliest "unread since" among the unread ones it replaces, else its own.
        if let inherited = supersededUnreadQueuedAt.min(), inherited < notification.queuedAt {
            notification.queuedAt = inherited
        }

        if let existingIndicatorSurfaceId = focusedReadIndicatorByTabId[notification.tabId],
           existingIndicatorSurfaceId != notification.surfaceId {
            focusedReadIndicatorByTabId.removeValue(forKey: notification.tabId)
        }

        if isFocusedSurfaceArrival, effects.markUnread {
            setFocusedReadIndicator(forTabId: notification.tabId, surfaceId: notification.surfaceId)
        }

        applySidebarOrdering(for: notification, effects: effects)

        updated.insert(notification, at: 0)
        noteRecordedAgentCorrelationKey(notification)
        if notification.agentCategory == AgentNotifyCategory.needsPermission.rawValue,
           let surfaceId = notification.surfaceId {
            agentAttentionSupersessionSuppressed.remove(
                TabSurfaceKey(tabId: notification.tabId, surfaceId: surfaceId)
            )
        }
        mutateWorkspaceManualUnread(false, forTabId: notification.tabId)
        if let surfaceId = notification.surfaceId {
            mutateSurfaceManualUnread(
                false,
                forTabId: notification.tabId,
                surfaceId: surfaceId
            )
        }
        notifications = updated
        unattendedNudges.record(notification, title: unattendedNudgeTitle, kind: unattendedNudgeKind ?? .finished, agentKey: unattendedNudgeAgentKey, effects: effects)
        notificationFeedHistory.record(
            notification,
            supersededIDs: Set(idsToClear.compactMap { UUID(uuidString: $0) })
        )
        commitCooldownReservation(cooldownReservation, at: now)
#if DEBUG
        cmuxDebugLog(
            "notification.store.record workspace=\(notification.tabId.uuidString.prefix(8)) surface=\(notification.surfaceId?.uuidString.prefix(8) ?? "nil") removed=\(idsToClear.count) unread=\(!notification.isRead ? 1 : 0) paneFlash=\(notification.paneFlash ? 1 : 0) suppressExternal=\(shouldSuppressExternalDelivery ? 1 : 0) total=\(notifications.count)"
        )
#endif
        if !idsToClear.isEmpty {
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            // Decide replacement admission exactly once in the side-effect
            // chokepoint below. Until then, retain the superseded ids so the
            // actual queue result determines whether dismissal is immediate or
            // ordered after the replacement.
            recordDismissTombstones(
                ids: idsToClear.compactMap { UUID(uuidString: $0) }
            )
            supersededPhoneDismissBuffer.stash(
                ids: idsToClear,
                forKey: SupersededPhoneDismissBuffer.key(
                    tabId: notification.tabId,
                    surfaceId: notification.surfaceId
                )
            )
        }
        deliverNotificationSideEffects(
            notification,
            isFocusedSurfaceArrival: isFocusedSurfaceArrival,
            shouldSuppressExternalDelivery: shouldSuppressExternalDelivery,
            effects: effects
        )
    }

    // cmux-rbf: internal, not private, so a new type's one ping asks this same focus rule before its receipt is
    // claimed (`AgentJournalLifecycleCenter.holdsBackNewTypePing`). Reject this hunk only with that caller (#cm-124.5).
    // Upstream moved the rule to the static `shouldSuppressExternalDelivery(_:suppressWhenAppFocused:)`; this asks it.
    func shouldSuppressExternalDelivery(tabId: UUID, surfaceId: UUID?) -> Bool {
        Self.shouldSuppressExternalDelivery(
            notificationFocusState(tabId: tabId, surfaceId: surfaceId),
            suppressWhenAppFocused: Self.isSuppressWhenAppFocusedEnabled()
        )
    }

    /// A banner scheduled while its pane was in the background can reach
    /// `willPresent` after the user focused that pane. It then presents without
    /// sound, like a notification that arrives while the pane is focused.
    func keepsPresentedNotificationQuiet(userInfo: [AnyHashable: Any]) -> Bool {
        guard !NotificationSoundSettings.soundWhenFocused(),
              let tabId = (userInfo["tabId"] as? String).flatMap(UUID.init(uuidString:)) else {
            return false
        }
        let surfaceId = (userInfo["surfaceId"] as? String).flatMap(UUID.init(uuidString:))
        return notificationFocusState(tabId: tabId, surfaceId: surfaceId).isFocusedSurfaceArrival
    }

    func isUnreadNudgeAdmitted(notificationID: UUID) -> Bool {
        NotificationsCatalogSection().agentIdleReminder.value(in: .standard)
            && notifications.contains { $0.id == notificationID && !$0.isRead }
    }

    func unattendedNudgeState(notificationID: UUID, present: Bool) -> AgentUnattendedNudgeState {
        let original = notifications.first { $0.id == notificationID }
        let focused = original.map { shouldSuppressExternalDelivery(tabId: $0.tabId, surfaceId: $0.surfaceId) } ?? false
        return .init(enabled: NotificationsCatalogSection().agentIdleReminder.value(in: .standard),
            exists: original != nil, unread: original?.isRead == false,
            focusedInFrontmostApp: focused, present: present)
    }

    private func deliverNotificationSideEffects(
        _ notification: TerminalNotification,
        isFocusedSurfaceArrival: Bool,
        shouldSuppressExternalDelivery: Bool,
        effects: TerminalNotificationPolicyEffects,
        isUnattendedNudge: Bool = false
    ) {
#if DEBUG
        cmuxDebugLog(
            "notification.store.sideEffects workspace=\(notification.tabId.uuidString.prefix(8)) surface=\(notification.surfaceId?.uuidString.prefix(8) ?? "nil") desktop=\(effects.desktop ? 1 : 0) sound=\(effects.sound ? 1 : 0) command=\(effects.command ? 1 : 0) suppressExternal=\(shouldSuppressExternalDelivery ? 1 : 0)"
        )
#endif
        if effects.desktop || effects.sound || effects.command {
            if shouldSuppressExternalDelivery {
                // Only the pane the user is looking at goes quiet;
                // `suppressWhenAppFocused` withholds just the banner for
                // other panes, matching Feed's delivery decision.
                suppressedNotificationFeedbackHandler(
                    self,
                    notification,
                    isFocusedSurfaceArrival
                        ? effects.keepingFocusedPaneQuiet(
                            soundWhenFocused: NotificationSoundSettings.soundWhenFocused()
                        )
                        : effects
                )
            } else {
                notificationDeliveryHandler(self, notification, effects, isUnattendedNudge)
            }
        }

        guard !isUnattendedNudge else { return }
        let key = SupersededPhoneDismissBuffer.key(
            tabId: notification.tabId,
            surfaceId: notification.surfaceId
        )
        // `suppressWhenAppFocused` only withholds the desktop banner: the Mac
        // may be frontmost with nobody at it, so phone forwarding keeps the
        // exact focused-surface gate.
        let shouldAttemptPhone = !isFocusedSurfaceArrival
            && Self.shouldAttemptPhoneForward(
                effects: effects,
                phoneForwardingEnabled: phoneForwardingEnabledProvider(),
                categoryAllowsDelivery: true
            )
        if shouldAttemptPhone {
            notificationPhoneForwarder(notification, indexes.unreadCount)
        }
        let superseded = supersededPhoneDismissBuffer.flush(forKey: key)
        if !superseded.isEmpty {
            // The replacement enqueue above and this dismissal enter the same
            // serial delivery queue synchronously, so ordering already holds.
            emitNotificationsDismissed(ids: superseded)
        }
    }

    private func hasAnyNotificationEffect(_ effects: TerminalNotificationPolicyEffects) -> Bool {
        effects.record || effects.desktop || effects.sound || effects.command || effects.reorderWorkspace || effects.markUnread
    }

    func reportNotificationHookFailure(_ failure: TerminalNotificationPolicyFailure) {
        let key = NotificationHookFailureThrottleKey(
            hookId: failure.hookId,
            sourcePath: failure.sourcePath
        )
        let now = Date()
        if let lastDate = lastNotificationHookFailureDateByKey[key],
           now.timeIntervalSince(lastDate) < Self.notificationHookFailureThrottle {
            return
        }
        lastNotificationHookFailureDateByKey[key] = now
        terminalNotificationLogger.error(
            "Notification hook failed hookId=\(failure.hookId, privacy: .public) sourcePath=\(failure.sourcePath ?? "<unknown>", privacy: .private) message=\(failure.message, privacy: .private)"
        )

        ensureAuthorization(origin: .notificationDelivery) { [weak self] authorized, _ in
            guard let self, authorized else { return }
            let title = String(
                localized: "notificationHook.failure.title",
                defaultValue: "Notification Hook Failed"
            )
            let format = String(
                localized: "notificationHook.failure.body",
                defaultValue: "cmux used default notification behavior because '%@' failed."
            )
            Task { @MainActor [weak self, userNotificationCenter] in
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = String(format: format, failure.hookId)
                content.sound = await NotificationSoundSettings.nativeNotificationSound(
                    context: nil
                )
                content.categoryIdentifier = Self.categoryIdentifier
                let request = UNNotificationRequest(
                    identifier: "cmux.notification-hook.failure.\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                let result = await userNotificationCenter.add(request)
                guard let self else { return }
                if case .failure(let error) = result {
                    terminalNotificationLogger.error(
                        "Failed to schedule notification hook failure alert error=\(String(describing: error), privacy: .private)"
                    )
                    self.enqueueNotificationFeedback {
                        _ = await NotificationSoundSettings.playSelectedSound()
                    }
                }
            }
        }
    }

    func markRead(id: UUID) {
        _ = markNotificationFeedRead(ids: [id])
    }

    /// Marks chronological-feed records read and mirrors matching active Mac
    /// notifications through the existing banner, badge, and dismiss-sync path.
    @discardableResult
    func markNotificationFeedRead(ids: Set<UUID>) -> Int {
        let marked = notificationFeedHistory.markRead(ids: ids)
        guard !ids.isEmpty else { return marked }
        var updated = notifications
        var activeIDs: [String] = []
        var drainedSuperseded: [String] = []
        for index in updated.indices where ids.contains(updated[index].id) && !updated[index].isRead {
            updated[index].isRead = true
            updated[index].isPutBack = false // (cm-128.13) an explicit read ends his mark
            activeIDs.append(updated[index].id.uuidString)
            drainedSuperseded.append(contentsOf: supersededPhoneDismissBuffer.flush(
                forKey: SupersededPhoneDismissBuffer.key(
                    tabId: updated[index].tabId,
                    surfaceId: updated[index].surfaceId
                )
            ))
        }
        if !activeIDs.isEmpty {
            notifications = updated
            readNotificationObserver?(updated.filter { activeIDs.contains($0.id.uuidString) })
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: activeIDs)
            emitNotificationsDismissed(
                ids: activeIDs,
                drainedSuperseded: drainedSuperseded
            )
        }
        return marked
    }

    func markUnread(id: UUID) {
        _ = markNotificationFeedUnread(ids: [id])
    }

    /// Marks chronological-feed records unread and mirrors matching active Mac
    /// notifications without redelivering their system banners.
    @discardableResult
    func markNotificationFeedUnread(ids: Set<UUID>) -> Int {
        let marked = notificationFeedHistory.markUnread(ids: ids)
        guard !ids.isEmpty else { return marked }
        var updated = notifications
        let flipped = turnUnread(ids: ids, in: &updated) // (cm-128.13)
        clearMarksBehindUnread(tabIDs: flipped.tabIDs, surfaceKeys: flipped.surfaceKeys)
        if !flipped.tabIDs.isEmpty {
            notifications = updated
        }
        clearFocusedReadIndicators(forSurfaceKeys: flipped.surfaceKeys) // (cm-128.13) after `notifications` is assigned
        return marked
    }

    /// Flips the read notifications among `ids` unread in `updated`, as his own mark (cm-128.13): the one place that sets
    /// `isPutBack`, so every Mark as Unread through the unread path leaves it. `queuedAt` is left alone: the old place.
    /// The caller assigns `updated` to `notifications`, once.
    private func turnUnread(
        ids: Set<UUID>,
        in updated: inout [TerminalNotification]
    ) -> (tabIDs: Set<UUID>, surfaceKeys: Set<SidebarSurfaceUnreadKey>) {
        var tabIDs = Set<UUID>()
        var surfaceKeys = Set<SidebarSurfaceUnreadKey>()
        for index in updated.indices where ids.contains(updated[index].id) && updated[index].isRead {
            updated[index].isRead = false
            updated[index].isPutBack = true // (cm-128.13) every Mark as Unread through this path is his own mark
            tabIDs.insert(updated[index].tabId)
            surfaceKeys.insert(SidebarSurfaceUnreadKey(
                workspaceId: updated[index].tabId,
                surfaceId: updated[index].surfaceId
            ))
        }
        return (tabIDs, surfaceKeys)
    }

    /// The notification itself now provides the workspace unread indicator. Clear any existing manual or restored
    /// workspace unread state for the same tab so we don't double-count it. (`sendToBack` (cm-128.11) goes through here
    /// and then clears his marks too. Restored hints are a one-time signal from a previous session and should also
    /// defer to the concrete unread notification.)
    private func clearMarksBehindUnread(tabIDs: Set<UUID>, surfaceKeys: Set<SidebarSurfaceUnreadKey>) {
        for tabID in tabIDs {
            mutateWorkspaceManualUnread(false, forTabId: tabID)
            mutateWorkspaceRestoredUnread(false, forTabId: tabID)
        }
        mutateSurfaceManualUnread(false, for: surfaceKeys)
    }

    /// (cm-128.13) The notification now provides the unread state: the pane's focused-read indicator, left by a notification that was
    /// recorded while the pane was focused, gives way to it, so a click into the pane flashes nothing. Callers run this AFTER they assign
    /// `notifications`: the clear publishes on its own, and published while the notification was still read it would show the surface as
    /// not unread for a moment, when a window Dock's tab dot would go (step 11, the cold read's "Unproven").
    private func clearFocusedReadIndicators(forSurfaceKeys surfaceKeys: Set<SidebarSurfaceUnreadKey>) {
        for key in surfaceKeys {
            if let surfaceId = key.surfaceId { clearFocusedReadIndicator(forTabId: key.workspaceId, surfaceId: surfaceId) }
        }
    }

    /// Marks the workspace's notifications read and dismisses their banners.
    /// - Parameter keepingOwnUnreadMarks: `true` for Clear Agent State (cm-128.2, Tom 2026-10-31): the clear marks every stored
    ///   notification read but leaves his own unread marks (manual, pane-derived, restored at launch) and the notification
    ///   requests still in flight, which discarding would delete rather than mark read.
    func markRead(forTabId tabId: UUID, keepingOwnUnreadMarks: Bool = false) {
        defer { readTargetObserver?(.workspace(tabId)) }
        if !keepingOwnUnreadMarks { inFlightPolicyRequests.discard(forTabId: tabId, surfaceId: nil) }
        // (cm-128.13) His put-back notifications are his own unread marks: the clear leaves them unread, here and in the feed history.
        let keptPutBack: Set<UUID> = keepingOwnUnreadMarks
            ? Set(notifications.lazy.filter { $0.tabId == tabId && $0.isPutBack && !$0.isRead }.map(\.id))
            : []
        notificationFeedHistory.markRead(inWorkspace: tabId, skipping: keptPutBack)
        var updated = notifications
        var idsToClear: [String] = []
        for index in updated.indices {
            if updated[index].tabId == tabId && !updated[index].isRead && !keptPutBack.contains(updated[index].id) {
                updated[index].isRead = true
                updated[index].isPutBack = false // (cm-128.13)
                idsToClear.append(updated[index].id.uuidString)
            }
        }
        if !idsToClear.isEmpty {
            notifications = updated
        }
        clearFocusedReadIndicator(forTabId: tabId)
        if !keepingOwnUnreadMarks {
            clearManualUnread(forTabId: tabId)
            clearSurfaceManualUnread(forTabId: tabId)
            clearWorkspacePanelUnread(forTabId: tabId)
            setPanelDerivedWorkspaceUnread(false, forTabId: tabId)
            setWorkspaceRestoredUnread(false, forTabId: tabId)
        }
        if !idsToClear.isEmpty {
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            emitNotificationsDismissed(
                ids: idsToClear,
                drainedSuperseded: supersededPhoneDismissBuffer.flush(matchingTabId: tabId)
            )
        }
    }

    /// - Parameter keepingPutBack: (cm-128.13) `true` from the dismissal host and app activation: his put-back notifications
    ///   on the pane stay unread, as his dot does, here and in the feed history. Every explicit read passes `false`.
    func markRead(forTabId tabId: UUID, surfaceId: UUID?, keepingPutBack: Bool = false) {
        defer { readTargetObserver?(.surface(workspaceID: tabId, surfaceID: surfaceId)) }
        inFlightPolicyRequests.discard(forTabId: tabId, surfaceId: surfaceId)
        let keptPutBack: Set<UUID> = keepingPutBack
            ? Set(notifications.lazy.filter { $0.matches(tabId: tabId, surfaceId: surfaceId) && $0.isPutBack && !$0.isRead }.map(\.id))
            : []
        notificationFeedHistory.markRead(inWorkspace: tabId, surfaceId: surfaceId, skipping: keptPutBack)
        var updated = notifications
        var idsToClear: [String] = []
        var supersededDrained = supersededPhoneDismissBuffer.flush(
            forKey: SupersededPhoneDismissBuffer.key(tabId: tabId, surfaceId: surfaceId)
        )
        for index in updated.indices {
            if updated[index].matches(tabId: tabId, surfaceId: surfaceId),
               !updated[index].isRead, !keptPutBack.contains(updated[index].id) {
                updated[index].isRead = true
                updated[index].isPutBack = false // (cm-128.13)
                idsToClear.append(updated[index].id.uuidString)
                supersededDrained.append(contentsOf: supersededPhoneDismissBuffer.flush(
                    forKey: SupersededPhoneDismissBuffer.key(
                        tabId: updated[index].tabId,
                        surfaceId: updated[index].surfaceId
                    )
                ))
            }
        }
        if !idsToClear.isEmpty {
            notifications = updated
        }
        if let surfaceId {
            clearManualUnread(forTabId: tabId, surfaceId: surfaceId)
        } else {
            clearManualUnread(forTabId: tabId)
            clearSurfaceManualUnread(forTabId: tabId)
        }
        if surfaceId == nil {
            // Whole-tab mark-read dismisses every indicator kind, matching
            // markRead(forTabId:). A surface-scoped mark-read must not clear the
            // focused-read indicator: it marks notifications that were already
            // read while the surface was focused, so it outlives mark-read and
            // only an explicit clearFocusedReadIndicator dismisses it.
            clearFocusedReadIndicator(forTabId: tabId, surfaceId: surfaceId)
            clearWorkspacePanelUnread(forTabId: tabId)
            setPanelDerivedWorkspaceUnread(false, forTabId: tabId)
            setWorkspaceRestoredUnread(false, forTabId: tabId)
        }
        if !idsToClear.isEmpty {
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            emitNotificationsDismissed(ids: idsToClear, drainedSuperseded: supersededDrained)
        }
    }

    /// - Parameter times: (cm-128.23) the mark's two times; a restore passes the saved ones, else both are now.
    func markUnread(forTabId tabId: UUID, at times: UnreadMarkTimes = .now()) {
        setWorkspaceManualUnread(true, forTabId: tabId, at: times)
        setWorkspaceRestoredUnread(false, forTabId: tabId)
    }

    func markUnread(forTabId tabId: UUID, surfaceId: UUID) {
        markWindowDockSurfaceUnread(windowId: tabId, surfaceId: surfaceId)
    }

    /// - Parameter times: (cm-128.23) the mark's two times, when a move or a session kept them; a mark already set keeps its own.
    @discardableResult
    func markWindowDockSurfaceUnread(windowId: UUID, surfaceId: UUID, at times: UnreadMarkTimes = .now()) -> Bool {
        setSurfaceManualUnread(true, forTabId: windowId, surfaceId: surfaceId, at: times)
    }

    @discardableResult
    func clearWindowDockSurfaceUnread(windowId: UUID, surfaceId: UUID) -> Bool {
        setSurfaceManualUnread(false, forTabId: windowId, surfaceId: surfaceId)
    }

    /// Several targets at once (cm-128.13, F1): Send to Back from a menu, and ⌘⌃U with one target.
    /// Works out the stops it sends back: each target's pane, plus, for a target with a surface, the unread
    /// workspace-level notifications of its workspace (no surface), a stop of their own. The stops are put in
    /// the queue's own order (`UnreadQueue.stops`, the function the walk uses; the targets come in any order),
    /// and stop *i* of *n* takes `now − (n − 1 − i) × 1 ms`: they land at the back in the order they had, the
    /// last one exactly at `now`, so a later arrival goes behind all of them. A read target first turns its
    /// newest notification unread through the store's unread path, which keeps its old place, and sorts by that
    /// place. Each notification sent back loses its pending "left unread" reminder (F7, Tom 2026-11-09).
    /// - Returns: per target, in the order given, whether it had a notification. `false`: it had none, so nothing was sent; a Dock
    ///   target got its Dock mark here and a target with no surface got the workspace mark here, but for a workspace pane the caller
    ///   leaves its own mark (a workspace pane's mark lives in `Workspace`).
    /// (cm-128.23) His marks go back with them: the targets' marks are read before anything is dropped, so they order the stops with
    /// the notifications, and each mark still present takes its stop's stamp; a target holding only a mark is stamped too.
    @discardableResult
    func sendToBack(_ targets: [UnreadQueueTarget], now: Date = Date()) -> [Bool] {
        // (cm-128.23) Step 1: the targets' marks, before any is dropped.
        let owningPanelId: (UUID, UUID) -> UUID = { Self.appOwningPanelId($0, $1) }
        let takenMarks = unreadMarks(on: targets)
        var answers: [Bool] = []
        var matchers: [(TerminalNotification) -> Bool] = []
        var newestOfTargets: [TerminalNotification] = []
        for target in targets {
            let matches: (TerminalNotification) -> Bool
            switch target {
            case .windowDock(let dockTarget):
                matches = { $0.matches(tabId: dockTarget.windowId, surfaceId: dockTarget.surfaceId) }
            case .workspace(let tabId, let surfaceId):
                matches = { $0.matches(tabId: tabId, surfaceId: surfaceId) }
            }
            matchers.append(matches)
            if let newest = notifications.first(where: matches) {
                newestOfTargets.append(newest)
                answers.append(true)
                continue
            }
            answers.append(false)
            switch target {
            case .windowDock(let dockTarget):
                if manualUnreadSurfaceTargetsByRecency.contains(dockTarget) {
                    // Its place moves with its stop's stamp below (cm-128.23).
                    manualUnreadSurfaceTargetsByRecency.removeAll { $0 == dockTarget }
                    manualUnreadSurfaceTargetsByRecency.append(dockTarget)
                } else {
                    // (cm-128.23) A mark Send to Back sets reads as sent back, so it never goes first.
                    markWindowDockSurfaceUnread(windowId: dockTarget.windowId, surfaceId: dockTarget.surfaceId, at: .sentBack(at: now))
                }
            case .workspace(let tabId, let surfaceId):
                // `.4` pinned this guard: with no notification and no pane, the workspace itself is marked.
                if surfaceId == nil, !workspaceIsUnread(forTabId: tabId) {
                    setWorkspaceManualUnread(true, forTabId: tabId, at: .sentBack(at: now)) // (cm-128.23)
                }
            }
        }
        // A read target's newest notification turns unread through the unread path (its old place, as his mark for a
        // moment), and the stamps below take that mark off again, all on one copy: `notifications` is assigned once,
        // so nothing ever publishes a sent-back notification as put back (a Dock badge would flicker to 0).
        var working = notifications
        var flippedSurfaceKeys = Set<SidebarSurfaceUnreadKey>() // (cm-128.13) their focused-read clears run after `notifications` is assigned
        if !newestOfTargets.isEmpty {
            let newestIds = Set(newestOfTargets.map(\.id))
            notificationFeedHistory.markUnread(ids: newestIds)
            let flipped = turnUnread(ids: newestIds, in: &working)
            flippedSurfaceKeys = flipped.surfaceKeys
            clearMarksBehindUnread(tabIDs: flipped.tabIDs, surfaceKeys: flipped.surfaceKeys)
            // His marks on the pane go too, also beside an already unread newest notification.
            for newest in newestOfTargets {
                mutateWorkspaceManualUnread(false, forTabId: newest.tabId)
                if let surfaceId = newest.surfaceId {
                    mutateSurfaceManualUnread(false, forTabId: newest.tabId, surfaceId: surfaceId)
                }
            }
        }
        // The unread notifications each target sends back: its pane's, and on a workspace pane the workspace-level
        // ones too (cm-128.11, the lead's call: opening one reads the pane).
        var sent = Set<UUID>()
        for (target, matches) in zip(targets, matchers) {
            for notification in working where !notification.isRead {
                var goesBack = matches(notification)
                if !goesBack, case .workspace(let tabId, let surfaceId) = target, surfaceId != nil {
                    goesBack = notification.matches(tabId: tabId, surfaceId: nil)
                }
                if goesBack { sent.insert(notification.id) }
            }
        }
        // (cm-128.23) Return early only when nothing at all goes back: no notification and no mark.
        guard !sent.isEmpty || !takenMarks.isEmpty else {
            clearFocusedReadIndicators(forSurfaceKeys: flippedSurfaceKeys)
            return answers
        }
        // (cm-128.23) Step 3: the stops in the queue's own order, marks included, grouped through the real owning panel as the walk
        // groups them; a stop goes back when it holds a notification sent back or one of the targets' marks.
        let stops = UnreadQueue.stops(
            in: working.map(\.notificationNavigationSnapshot),
            marks: takenMarks,
            groupingPanelId: owningPanelId
        )
        .filter { stop in stop.memberIds.contains(where: sent.contains) || stop.mark != nil }
        var stamps: [UUID: Date] = [:]
        for (index, stop) in stops.enumerated() {
            let place = now.addingTimeInterval(-Double(stops.count - 1 - index) / 1000)
            // (cm-128.23) Only what was sent: a stop kept for a taken mark can hold a remote tmux sibling's notification nobody sent.
            for id in stop.memberIds where sent.contains(id) { stamps[id] = place }
            if let mark = stop.mark { setPlace(of: mark, to: place) } // (cm-128.23) step 4
        }
        guard !sent.isEmpty else {
            clearFocusedReadIndicators(forSurfaceKeys: flippedSurfaceKeys)
            return answers
        }
        // Notifications the walk never opens (a click action) have no stop and no place to keep: they take `now`.
        for id in sent where stamps[id] == nil { stamps[id] = now }
        for index in working.indices {
            if let place = stamps[working[index].id], !working[index].isRead {
                working[index].queuedAt = place
                working[index].isPutBack = false // (cm-128.13, MISS2) Send to Back is not his mark: a skipped pane is read like any other
            }
        }
        notifications = working
        clearFocusedReadIndicators(forSurfaceKeys: flippedSurfaceKeys) // (cm-128.13) after `notifications` is assigned
        unattendedNudges.cancel(notificationIDs: Set(stamps.keys))
        return answers
    }

    /// The real owning panel of a surface (cm-128.23), as the walk groups through it: a remote tmux pane's container.
    private static func appOwningPanelId(_ tabId: UUID, _ surfaceId: UUID) -> UUID {
        AppDelegate.shared?.owningPanelId(workspaceId: tabId, surfaceId: surfaceId) ?? surfaceId
    }

    /// The marks a Send to Back of `targets` moves (cm-128.23), and the marks that turn its menu item on (Tom, 2026-11-30, Q109
    /// narrowed): a pane target's own mark or restored hint, and the workspace-level mark or hint whose representative panel is that
    /// pane; a workspace target with no surface, its workspace's own mark or hint; a Dock target, its Dock mark.
    private func unreadMarks(on targets: [UnreadQueueTarget]) -> [UnreadQueueMark] {
        let owningPanelId: (UUID, UUID) -> UUID = { Self.appOwningPanelId($0, $1) }
        return unreadMarks().filter { mark in
            targets.contains { target in
                if mark.isOnPane(target, owningPanelId: owningPanelId) {
                    // A workspace target with no surface holds its workspace's own mark, not its panes'.
                    if case .workspace(_, nil) = target, case .workspace(_, _?) = mark.target { return false }
                    return true
                }
                // A pane holds the workspace-level mark it is the representative of.
                guard case .workspace(let tabId, nil) = mark.target,
                      case .workspace(let targetTabId, let surfaceId?) = target, targetTabId == tabId,
                      let representative = queueWorkspace(forTabId: tabId)?.representativePanelIdForWorkspaceManualUnread() else {
                    return false
                }
                return representative == surfaceId || representative == owningPanelId(tabId, surfaceId)
            }
        }
    }

    /// Moves one mark still present to Send to Back's stamp (cm-128.23): a pane's mark or restored hint in its workspace, a
    /// workspace's own mark or restored hint, a Dock surface's mark. A mark the send dropped (a notification now carries the pane) is
    /// gone and takes nothing.
    private func setPlace(of mark: UnreadQueueMark, to place: Date) {
        switch mark.target {
        case .workspace(let tabId, let panelId?):
            queueWorkspace(forTabId: tabId)?.setManualUnreadPlace(panelId: panelId, at: place)
        case .workspace(let tabId, nil):
            manualUnreadWorkspaceTimes[tabId]?.queuedAt = place
            restoredUnreadWorkspaceTimes[tabId]?.queuedAt = place
        case .windowDock(let dock):
            windowDockUnreadTimes[dock]?.queuedAt = place
        }
    }

    /// Mark as Unread that puts it back where it was (cm-128.13, Tom 2026-11-05 "two meanings"): every user entrance's one path.
    /// For a pane: its newest notification turns unread at its old place, as his own mark (`isPutBack`). For a workspace
    /// (no surface): the pane of its newest notification (Tom, grill Q112). For a Dock surface: its newest Dock notification.
    /// With no notification: a workspace gets its mark and a Dock surface its Dock mark, as today; a workspace pane's mark
    /// lives in `Workspace`, so the caller leaves it. The system paths (bells, restores, Dock transfers) keep their own mark calls.
    /// - Returns: per target, in the order given, whether the target held a notification: it was turned unread at its old place,
    ///   or was already unread and left as it was (`false`: it held none; the target got its mark here, or, for a pane, the caller
    ///   leaves it).
    @discardableResult
    func markUnreadAtFormerPlace(_ targets: [UnreadQueueTarget]) -> [Bool] {
        var answers: [Bool] = []
        var newestIds = Set<UUID>()
        var withoutNotification: [UnreadQueueTarget] = []
        for target in targets {
            let newest: TerminalNotification?
            switch target {
            case .windowDock(let dockTarget):
                newest = notifications.first(where: { $0.matches(tabId: dockTarget.windowId, surfaceId: dockTarget.surfaceId) })
            case .workspace(let tabId, let surfaceId):
                newest = surfaceId == nil
                    ? latestNotification(forTabId: tabId)
                    : notifications.first(where: { $0.matches(tabId: tabId, surfaceId: surfaceId) })
            }
            if let newest {
                newestIds.insert(newest.id)
                answers.append(true)
            } else {
                withoutNotification.append(target)
                answers.append(false)
            }
        }
        // One call, one publication of `notifications`, whatever the number of targets. A target whose newest notification is
        // already unread changes nothing, and so does his mark on it: only a notification turned unread provides the state that
        // replaces his marks, and the unread path clears them then.
        if !newestIds.isEmpty { markNotificationFeedUnread(ids: newestIds) }
        for target in withoutNotification {
            switch target {
            case .windowDock(let dockTarget):
                _ = markWindowDockSurfaceUnread(windowId: dockTarget.windowId, surfaceId: dockTarget.surfaceId)
            case .workspace(let tabId, let surfaceId):
                if surfaceId == nil { markUnread(forTabId: tabId) }
            }
        }
        return answers
    }

    /// What a row's Send to Back sends (cm-128.13, Tom grill Q106): every pane of each workspace that holds an
    /// unread notification, a workspace-level notification (no surface) as its own pane; for a workspace with no
    /// unread one, the pane of its newest notification. A target with no notification is never passed.
    func rowTargetsToSendBack(forWorkspaceIds workspaceIds: [UUID]) -> [UnreadQueueTarget] {
        var targets: [UnreadQueueTarget] = []
        var seen = Set<UnreadQueueTarget>()
        let marks = unreadMarks() // (cm-128.23)
        for tabId in workspaceIds {
            // (cm-128.23, Tom 2026-11-30, Q109 narrowed) Each pane holding an unread notification or his mark, and the workspace's own
            // mark or hint as its no-surface target unless its representative pane is already a target, which carries it.
            let rowMarks = marks.filter { if case .workspace(tabId, _) = $0.target { return true } else { return false } }
            let unread = notifications.filter { $0.tabId == tabId && !$0.isRead }
            let sources = unread.isEmpty && rowMarks.isEmpty ? (latestNotification(forTabId: tabId).map { [$0] } ?? []) : unread
            for notification in sources {
                let target = UnreadQueueTarget.workspace(tabId: tabId, surfaceId: notification.surfaceId ?? notification.panelId)
                if seen.insert(target).inserted { targets.append(target) }
            }
            for mark in rowMarks where mark.target != .workspace(tabId: tabId, surfaceId: nil) {
                if seen.insert(mark.target).inserted { targets.append(mark.target) }
            }
            if rowMarks.contains(where: { $0.target == .workspace(tabId: tabId, surfaceId: nil) }) {
                let representative = queueWorkspace(forTabId: tabId)?.representativePanelIdForWorkspaceManualUnread()
                if representative.map({ !seen.contains(.workspace(tabId: tabId, surfaceId: $0)) }) ?? true {
                    let target = UnreadQueueTarget.workspace(tabId: tabId, surfaceId: nil)
                    if seen.insert(target).inserted { targets.append(target) }
                }
            }
        }
        return targets
    }

    /// Whether a row's Send to Back is on (cm-128.13, Tom grill Q109): any of the workspaces holds a notification,
    /// unread or read, or (cm-128.23, Tom 2026-11-30) his mark: a pane's, the workspace's own, or a restored hint.
    func canSendToBack(forWorkspaceIds workspaceIds: [UUID]) -> Bool {
        if workspaceIds.contains(where: { latestNotification(forTabId: $0) != nil }) { return true }
        let rows = Set(workspaceIds)
        return unreadMarks().contains { mark in
            guard case .workspace(let tabId, _) = mark.target else { return false }
            return rows.contains(tabId)
        }
    }

    /// Whether Send to Back is on for explicit targets (cm-128.13, Tom grill Q109): any target holds a notification, unread
    /// or read, on its own pane (a Dock target: its Dock surface), or (cm-128.23, Tom 2026-11-30) a mark that Send to Back would
    /// move (`unreadMarks(on:)`). The tab menu's rule, per pane.
    func canSendToBack(_ targets: [UnreadQueueTarget]) -> Bool {
        if !unreadMarks(on: targets).isEmpty { return true }
        return targets.contains { target in
            switch target {
            case .windowDock(let dockTarget):
                return notifications.contains { $0.matches(tabId: dockTarget.windowId, surfaceId: dockTarget.surfaceId) }
            case .workspace(let tabId, let surfaceId):
                return notifications.contains { $0.matches(tabId: tabId, surfaceId: surfaceId) }
            }
        }
    }

    /// What both row menus' Send to Back does (cm-128.13): the rows' targets (`rowTargetsToSendBack`), sent in one call so
    /// their panes keep the order they had. Moves nothing on screen and opens nothing.
    /// - Returns: whether anything was sent.
    @discardableResult
    func sendRowsToBack(forWorkspaceIds workspaceIds: [UUID]) -> Bool {
        let targets = rowTargetsToSendBack(forWorkspaceIds: workspaceIds)
        guard !targets.isEmpty else { return false }
        sendToBack(targets)
        return true
    }

    /// Send to Back for one target (cm-128.11, Tom grill Q74, Q93, Q96): ⌘⌃U's call, the one-target form of the several-target
    /// `sendToBack(_:now:)` above (cm-128.13, F1), which is the one step. The pane's unread notifications and, for a workspace pane,
    /// the workspace's unread workspace-level ones (opening one reads the pane: the lead's call, step-2 review finding 1) go to the
    /// back in the queue order they had, the last stop exactly at `now`, so a later arrival goes behind them. A read target's newest
    /// notification first turns unread through the store's unread path, which keeps its old place. A Dock surface with no
    /// notification gets a Dock mark at the end of the recency list, and a surface already marked moves there, where it used to keep
    /// its place (the lead's reading of Q96). Nothing moves in `notifications`, so the Notifications list stays sorted by time.
    /// - Returns: whether the target had a notification. `false` means a workspace pane's caller leaves its own mark: that mark
    ///   lives in `Workspace`, outside the store, so only a Dock target's mark and a no-surface target's workspace mark are set here.
    @discardableResult
    func sendToBack(_ target: UnreadQueueTarget, now: Date = Date()) -> Bool {
        sendToBack([target], now: now).first ?? false
    }

    func setFocusedReadIndicator(forTabId tabId: UUID, surfaceId: UUID?) {
        guard let surfaceId else { return }
        guard focusedReadIndicatorByTabId[tabId] != surfaceId else { return }
        focusedReadIndicatorByTabId[tabId] = surfaceId
    }

    func clearFocusedReadIndicator(forTabId tabId: UUID, surfaceId: UUID? = nil) {
        guard let existingSurfaceId = focusedReadIndicatorByTabId[tabId] else { return }
        guard surfaceId == nil || existingSurfaceId == surfaceId else { return }
        focusedReadIndicatorByTabId.removeValue(forKey: tabId)
    }

    func clearFocusedReadIndicatorIfSurfaceChanged(forTabId tabId: UUID, surfaceId: UUID?) {
        guard let existingSurfaceId = focusedReadIndicatorByTabId[tabId] else { return }
        guard existingSurfaceId != surfaceId else { return }
        focusedReadIndicatorByTabId.removeValue(forKey: tabId)
    }

    func markAllRead() {
        defer { readTargetObserver?(.all) }
        notificationFeedHistory.markAllRead()
        var updated = notifications
        var idsToClear: [String] = []
        var tabIdsToClearPanelUnread = panelDerivedUnreadWorkspaceIds
        for index in updated.indices {
            if !updated[index].isRead {
                tabIdsToClearPanelUnread.insert(updated[index].tabId)
                updated[index].isRead = true
                updated[index].isPutBack = false // (cm-128.13)
                idsToClear.append(updated[index].id.uuidString)
            }
        }
        if !idsToClear.isEmpty {
            notifications = updated
        }
        clearWorkspaceManualUnread()
        clearSurfaceManualUnread()
        clearAllWorkspacePanelUnread(forTabIds: tabIdsToClearPanelUnread)
        clearPanelDerivedWorkspaceUnread()
        clearWorkspaceRestoredUnread()
        if !idsToClear.isEmpty {
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            emitNotificationsDismissed(
                ids: idsToClear,
                drainedSuperseded: supersededPhoneDismissBuffer.flushAll()
            )
        }
    }

    func remove(id: UUID) {
        var updated = notifications
        let removed = updated.first(where: { $0.id == id })
        let originalCount = updated.count
        updated.removeAll { $0.id == id }
        guard updated.count != originalCount else { return }
        notifications = updated
        notificationFeedHistory.markRead(ids: [id])
        if let removed {
            clearFocusedReadIndicator(forTabId: removed.tabId, surfaceId: removed.surfaceId)
        }
        removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: [id.uuidString])
        let supersededDrained = removed.map { removedNotification in
            supersededPhoneDismissBuffer.flush(
                forKey: SupersededPhoneDismissBuffer.key(
                    tabId: removedNotification.tabId,
                    surfaceId: removedNotification.surfaceId
                )
            )
        } ?? []
        emitNotificationsDismissed(ids: [id.uuidString], drainedSuperseded: supersededDrained)
    }

    func clearNotifications(forTabId tabId: UUID, correlationKey: String) {
        inFlightPolicyRequests.discard(forTabId: tabId, correlationKey: correlationKey)
        let ids = notifications.compactMap {
            $0.tabId == tabId && $0.correlationKey == correlationKey ? $0.id : nil
        }
        ids.forEach(remove)
        // `remove(id:)` already performs the combined UserNotifications clear
        // for each active record; do not issue a second pending-removal batch.
    }

    /// Clears the oldest unread agent prompt on a surface when a later hook
    /// proves that the prompt was answered. Correlation keys are preferred,
    /// but older hooks may omit them, so the agent/session/category identity is
    /// retained on the notification as the shared fallback.
    @discardableResult
    func clearAgentAttentionNotification(
        forTabId tabId: UUID,
        surfaceId: UUID,
        agentKind: String? = nil,
        sessionId: String? = nil,
        correlationKey: String? = nil,
        before: Date? = nil,
        suppressFutureSupersession: Bool = false
    ) -> Bool {
        let surfaceKey = TabSurfaceKey(tabId: tabId, surfaceId: surfaceId)
        // A direct answer has already retired the prompt the user saw. Keep
        // later uncorrelated hooks from consuming another unanswered prompt;
        // a newly delivered prompt clears this latch in applyNotification.
        if agentAttentionSupersessionSuppressed.contains(surfaceKey) {
            return false
        }
        let liveTabId = AppDelegate.shared?
            .agentNotificationDeliveryTarget(claimedTabId: tabId, surfaceId: surfaceId)?.tabId ?? tabId
        let candidateIDs: [UUID]
        if let agentKind, let sessionId {
            candidateIDs = indexes.unreadAgentAttentionIDsByIdentity[
                AgentAttentionIndexKey(surfaceId: surfaceId, agentKind: agentKind, sessionId: sessionId)
            ] ?? []
        } else {
            candidateIDs = indexes.unreadAgentAttentionIDsBySurface[surfaceId] ?? []
        }
        // The indexes retain newest-first order. Hook progress is ordered and
        // fenced by `before`, so the first eligible id from the reversed list
        // is the answered prompt even when a newer prompt for the same session
        // is already waiting on the surface.
        guard let id = candidateIDs.reversed().compactMap({ id -> UUID? in
            guard let notification = indexes.notificationByID[id],
                  !notification.isRead,
                  notification.agentCategory == AgentNotifyCategory.needsPermission.rawValue,
                  notification.matchesClear(tabId: tabId, liveTabId: liveTabId, surfaceId: surfaceId) else {
                return nil
            }
            if let before, notification.createdAt > before { return nil }
            if let agentKind, notification.agentKind != agentKind { return nil }
            if let sessionId, notification.agentSessionId != sessionId { return nil }
            if let correlationKey, notification.correlationKey != correlationKey { return nil }
            return id
        }).first else { return false }
        remove(id: id)
        if suppressFutureSupersession {
            agentAttentionSupersessionSuppressed.insert(surfaceKey)
        }
        return true
    }

    /// Clears one surface notification by its producer correlation key. This
    /// is intentionally narrower than a surface clear: a completion callback
    /// may arrive after a newer question, error, or approval was delivered to
    /// the same pane.
    func clearNotifications(
        forTabId tabId: UUID,
        surfaceId: UUID,
        correlationKey: String,
        throughNotificationGeneration: UInt64? = nil
    ) {
        inFlightPolicyRequests.discard(
            forSurfaceId: surfaceId,
            correlationKey: correlationKey,
            through: throughNotificationGeneration
        )
        let liveTabId = AppDelegate.shared?
            .agentNotificationDeliveryTarget(claimedTabId: tabId, surfaceId: surfaceId)?.tabId ?? tabId
        let ids: [UUID] = notifications.compactMap { notification -> UUID? in
            guard notification.correlationKey == correlationKey,
                  notification.matchesClear(
                      tabId: tabId,
                      liveTabId: liveTabId,
                      surfaceId: surfaceId
                  ) else {
                return nil
            }
            return notification.id
        }
        ids.forEach(remove)
    }

    func restoreSessionNotifications(_ restoredNotifications: [TerminalNotification], forTabId tabId: UUID) {
        TerminalMutationBus.shared.discardPendingNotifications(forTabId: tabId)

        let removedIds = notifications
            .filter { $0.tabId == tabId }
            .map { $0.id.uuidString }
        var usedNotificationIds = Set(notifications.filter { $0.tabId != tabId }.map(\.id))
        let restoredForTab = restoredNotifications
            .filter { $0.tabId == tabId }
            .sorted(by: Self.notificationSortPrecedes)
            .map { Self.notificationWithUniqueId($0, usedIds: &usedNotificationIds) }
        let keptNotifications = notifications.filter { $0.tabId != tabId }
        let nextNotifications = (restoredForTab + keptNotifications).sorted(by: Self.notificationSortPrecedes)

        let didChangeNotifications = nextNotifications != notifications
        if didChangeNotifications {
            notifications = nextNotifications
        }
        notificationFeedHistory.reconcileActiveNotifications(nextNotifications)
        let nextIDs = Set(nextNotifications.map(\.id))
        notificationFeedHistory.markRead(
            ids: Set(removedIds.compactMap { UUID(uuidString: $0) }).subtracting(nextIDs)
        )
        clearFocusedReadIndicator(forTabId: tabId)

        if didChangeNotifications, !removedIds.isEmpty {
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: removedIds)
        }
    }

    private static func notificationWithUniqueId(
        _ notification: TerminalNotification,
        usedIds: inout Set<UUID>
    ) -> TerminalNotification {
        if usedIds.insert(notification.id).inserted {
            return notification
        }

        var replacementId = UUID()
        while !usedIds.insert(replacementId).inserted {
            replacementId = UUID()
        }
        return TerminalNotification(
            id: replacementId,
            tabId: notification.tabId,
            surfaceId: notification.surfaceId,
            panelId: notification.panelId,
            retargetsToLiveSurfaceOwner: notification.retargetsToLiveSurfaceOwner,
            correlationKey: notification.correlationKey,
            title: notification.title,
            subtitle: notification.subtitle,
            body: notification.body,
            createdAt: notification.createdAt,
            queuedAt: notification.queuedAt, // (cm-128.11) the copy keeps its place in the queue
            isRead: notification.isRead,
            isPutBack: notification.isPutBack, // (cm-128.13) and his mark
            isAgentEvent: notification.isAgentEvent,
            paneFlash: notification.paneFlash,
            scrollPosition: notification.scrollPosition,
            clickAction: notification.clickAction,
            replyShape: notification.replyShape,
            soundContext: notification.soundContext,
            agentKind: notification.agentKind,
            agentCategory: notification.agentCategory,
            agentSessionId: notification.agentSessionId,
            origin: notification.origin
        )
    }

    private func replaceNotificationsForClear(_ next: [TerminalNotification]) { suppressNotificationDiffPublishing = true; notifications = next; suppressNotificationDiffPublishing = false }
    func clearAll(discardQueuedNotifications: Bool = true, throughNotificationGeneration: UInt64? = nil) {
        defer { readTargetObserver?(.all) }
        inFlightPolicyRequests.discardAll(through: throughNotificationGeneration)
        if discardQueuedNotifications { TerminalMutationBus.shared.discardPendingNotifications() }
        guard !notifications.isEmpty ||
            !focusedReadIndicatorByTabId.isEmpty ||
            !manualUnreadWorkspaceIds.isEmpty ||
            !manualUnreadSurfaceIdsByOwnerId.isEmpty ||
            !panelDerivedUnreadWorkspaceIds.isEmpty ||
            !restoredUnreadWorkspaceIds.isEmpty else { return }
        let tabIdsToClearPanelUnread = panelDerivedUnreadWorkspaceIds.union(notifications.map(\.tabId))
        let ids = notifications.map { $0.id.uuidString }
        notificationFeedHistory.markRead(
            ids: Set(ids.compactMap { UUID(uuidString: $0) })
        )
        replaceNotificationsForClear([])
        clearWorkspaceManualUnread()
        clearSurfaceManualUnread()
        clearAllWorkspacePanelUnread(forTabIds: tabIdsToClearPanelUnread)
        clearPanelDerivedWorkspaceUnread()
        clearWorkspaceRestoredUnread()
        focusedReadIndicatorByTabId.removeAll()
        CmuxEventBus.shared.publishNotificationCleared(ids: ids, workspaceId: nil, surfaceId: nil)
        removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: ids)
        emitNotificationsDismissed(ids: ids, drainedSuperseded: supersededPhoneDismissBuffer.flushAll())
    }

    func clearNotifications(
        forTabId tabId: UUID,
        surfaceId: UUID?,
        discardQueuedNotifications: Bool = true, throughNotificationGeneration: UInt64? = nil
    ) {
        defer { readTargetObserver?(.surface(workspaceID: tabId, surfaceID: surfaceId)) }
        let liveTabId = surfaceId.flatMap { AppDelegate.shared?.agentNotificationDeliveryTarget(claimedTabId: tabId, surfaceId: $0)?.tabId } ?? tabId
        let tabIds = Set([tabId, liveTabId])
        inFlightPolicyRequests.discard(forTabId: tabId, surfaceId: surfaceId, through: throughNotificationGeneration)
        if discardQueuedNotifications { TerminalMutationBus.shared.discardPendingNotificationsForClear(tabId: liveTabId, surfaceId: surfaceId) }
        let hadRestoredWorkspaceUnread = surfaceId == nil && restoredUnreadWorkspaceIds.contains(tabId)
        let hadSurfaceManualUnread: Bool
        if let surfaceId {
            hadSurfaceManualUnread = tabIds.contains {
                hasManualUnread(forTabId: $0, surfaceId: surfaceId)
            }
        } else {
            hadSurfaceManualUnread = tabIds.contains {
                manualUnreadSurfaceIdsByOwnerId[$0]?.isEmpty == false
            }
        }
        var updated: [TerminalNotification] = []
        updated.reserveCapacity(notifications.count)
        var idsToClear: [String] = [], indicatorTabIds: Set<UUID> = [tabId]
        var supersededDrained: [String] = []
        for notification in notifications {
            if notification.matchesClear(tabId: tabId, liveTabId: liveTabId, surfaceId: surfaceId) {
                idsToClear.append(notification.id.uuidString); indicatorTabIds.insert(notification.tabId)
                supersededDrained.append(contentsOf: supersededPhoneDismissBuffer.flush(
                    forKey: SupersededPhoneDismissBuffer.key(
                        tabId: notification.tabId,
                        surfaceId: notification.surfaceId
                    )
                ))
            } else {
                updated.append(notification)
            }
        }
        let hadFocusedReadIndicator = indicatorTabIds.contains { focusedReadIndicatorByTabId[$0].map { $0 == surfaceId } ?? false }
        guard !idsToClear.isEmpty || hadFocusedReadIndicator ||
            hadRestoredWorkspaceUnread || hadSurfaceManualUnread else { return }
        if !idsToClear.isEmpty {
            notificationFeedHistory.markRead(
                ids: Set(idsToClear.compactMap { UUID(uuidString: $0) })
            )
            replaceNotificationsForClear(updated)
        }
        if surfaceId == nil {
            setWorkspaceRestoredUnread(false, forTabId: tabId)
            tabIds.forEach { clearSurfaceManualUnread(forTabId: $0) }
        } else if let surfaceId {
            tabIds.forEach {
                setSurfaceManualUnread(false, forTabId: $0, surfaceId: surfaceId)
            }
        }
        indicatorTabIds.forEach { clearFocusedReadIndicator(forTabId: $0, surfaceId: surfaceId) }
        if !idsToClear.isEmpty {
            CmuxEventBus.shared.publishNotificationCleared(ids: idsToClear, workspaceId: tabIds.count == 1 ? tabId : nil, surfaceId: surfaceId)
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            emitNotificationsDismissed(ids: idsToClear, drainedSuperseded: supersededDrained)
        }
    }

    func rebindSurfaceNotifications(fromTabId sourceTabId: UUID, toTabId destinationTabId: UUID, surfaceId: UUID) {
        guard sourceTabId != destinationTabId else { return }
        inFlightPolicyRequests.rebindSurface(fromTabId: sourceTabId, toTabId: destinationTabId, surfaceId: surfaceId)
        notificationFeedHistory.rebindSurface(
            fromTabId: sourceTabId,
            toTabId: destinationTabId,
            surfaceId: surfaceId
        )
        var didMoveNotification = false
        let updated = notifications.map { notification -> TerminalNotification in
            guard notification.retargetsToLiveSurfaceOwner,
                  notification.matches(tabId: sourceTabId, surfaceId: surfaceId) else {
                return notification
            }
            didMoveNotification = true
            return TerminalNotification(
                id: notification.id,
                tabId: destinationTabId,
                surfaceId: notification.surfaceId,
                panelId: notification.panelId,
                retargetsToLiveSurfaceOwner: notification.retargetsToLiveSurfaceOwner,
                correlationKey: notification.correlationKey,
                title: notification.title,
                subtitle: notification.subtitle,
                body: notification.body,
                createdAt: notification.createdAt,
                queuedAt: notification.queuedAt, // (cm-128.11) a moved pane keeps its place in the queue
                isRead: notification.isRead,
                isPutBack: notification.isPutBack, // (cm-128.13) and his mark
                isAgentEvent: notification.isAgentEvent,
                paneFlash: notification.paneFlash,
                scrollPosition: notification.scrollPosition,
                clickAction: notification.clickAction,
                replyShape: notification.replyShape,
                soundContext: notification.soundContext,
                agentKind: notification.agentKind,
                agentCategory: notification.agentCategory,
                agentSessionId: notification.agentSessionId,
                origin: notification.origin
            )
        }
        if didMoveNotification {
            notifications = updated
        }
        // The focused-read indicator is per (workspace, surface): it leaves
        // with the surface even when no notification moved, so the source
        // never keeps an indicator for a surface it no longer hosts. The
        // destination's own indicator, if any, wins.
        if focusedReadIndicatorByTabId[sourceTabId] == surfaceId {
            focusedReadIndicatorByTabId.removeValue(forKey: sourceTabId)
            if focusedReadIndicatorByTabId[destinationTabId] == nil {
                focusedReadIndicatorByTabId[destinationTabId] = surfaceId
            }
        }
    }
    func clearNotifications(forTabId tabId: UUID, discardQueuedNotifications: Bool = true, throughNotificationGeneration: UInt64? = nil) {
        defer { readTargetObserver?(.workspace(tabId)) }
        inFlightPolicyRequests.discard(forTabId: tabId, surfaceId: nil, through: throughNotificationGeneration)
        if discardQueuedNotifications { TerminalMutationBus.shared.discardPendingNotificationsForClear(tabId: tabId, surfaceId: nil) }
        let hadFocusedReadIndicator = focusedReadIndicatorByTabId[tabId] != nil
        var updated: [TerminalNotification] = []
        updated.reserveCapacity(notifications.count)
        var idsToClear: [String] = []
        for notification in notifications {
            if notification.tabId == tabId {
                idsToClear.append(notification.id.uuidString)
            } else {
                updated.append(notification)
            }
        }
        clearManualUnread(forTabId: tabId)
        clearSurfaceManualUnread(forTabId: tabId)
        clearWorkspacePanelUnread(forTabId: tabId)
        setPanelDerivedWorkspaceUnread(false, forTabId: tabId)
        setWorkspaceRestoredUnread(false, forTabId: tabId)
        guard !idsToClear.isEmpty || hadFocusedReadIndicator else { return }
        if !idsToClear.isEmpty {
            notificationFeedHistory.markRead(
                ids: Set(idsToClear.compactMap { UUID(uuidString: $0) })
            )
            replaceNotificationsForClear(updated)
        }
        clearFocusedReadIndicator(forTabId: tabId)
        if !idsToClear.isEmpty {
            CmuxEventBus.shared.publishNotificationCleared(ids: idsToClear, workspaceId: tabId, surfaceId: nil)
            removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: idsToClear)
            emitNotificationsDismissed(
                ids: idsToClear,
                drainedSuperseded: supersededPhoneDismissBuffer.flush(matchingTabId: tabId)
            )
        }
    }

    /// (cm-132) An agent inside another reports its process and exits every turn,
    /// so what the tab's owner posted stays. While any stays, the unread marks do too: they can't be told apart by agent.
    /// Queued notifications aren't dropped, since the owner's can be among them.
    func clearNotificationsAfterAgentLeft(forTabId tabId: UUID, surfaceId: UUID? = nil,
                                          hasEnded: (_ source: String, _ sessionId: String, _ panelId: UUID) -> Bool = { _, _, _ in false }) {
        func isKept(source: String?, sessionId: String?, correlationKey: String?, tabId: UUID, panelId: UUID?) -> Bool {
            guard let source, let sessionId, let panelId else { return false }
            return AgentJournalLifecycleCenter.holdsTab(source: source, sessionID: sessionId,
                correlationKey: correlationKey, tabID: tabId, panelID: panelId) && !hasEnded(source, sessionId, panelId)
        }
        inFlightPolicyRequests.discard(forTabId: tabId, surfaceId: surfaceId, keeping: {
            isKept(source: $0.agent?.kind, sessionId: $0.agent?.sessionId, correlationKey: $0.correlationKey,
                   tabId: $0.tabId, panelId: $0.surfaceId)
        })
        let inScope = notifications.filter { notification in
            guard let surfaceId else { return notification.tabId == tabId }
            return notification.matchesClear(tabId: tabId, liveTabId: tabId, surfaceId: surfaceId)
        }
        let left = inScope.filter {
            !isKept(source: $0.agentKind, sessionId: $0.agentSessionId, correlationKey: $0.correlationKey,
                    tabId: $0.tabId, panelId: $0.surfaceId)
        }
        if left.count < inScope.count || hasPendingNotification(forTabId: tabId, surfaceId: surfaceId) {
            left.forEach { remove(id: $0.id) }
        } else if let surfaceId {
            clearNotifications(forTabId: tabId, surfaceId: surfaceId, discardQueuedNotifications: false)
        } else {
            clearNotifications(forTabId: tabId, discardQueuedNotifications: false)
        }
    }

    private func resolvedNotificationTitle(for notification: TerminalNotification) -> String {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "cmux"
        return notification.title.isEmpty ? appName : notification.title
    }

    private func isNotificationDeliveryAdmitted(
        notificationID: UUID,
        recordsNotification: Bool,
        requiresUnreadOriginal: Bool = false
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        if requiresUnreadOriginal { return isUnreadNudgeAdmitted(notificationID: notificationID) }
        return !recordsNotification
            || notifications.contains(where: { $0.id == notificationID })
    }

    private func scheduleUserNotification(
        _ notification: TerminalNotification,
        effects: TerminalNotificationPolicyEffects,
        requiresUnreadOriginal: Bool = false
    ) {
        let playbackAdmission: NativeNotificationDeliveryHooks.PlaybackAdmission?
        if requiresUnreadOriginal {
            playbackAdmission = { [weak self] in
                self?.isUnreadNudgeAdmitted(notificationID: notification.id) == true
            }
        } else {
            playbackAdmission = nil
        }
        guard effects.desktop else {
            playLocalNotificationFeedback(
                title: resolvedNotificationTitle(for: notification),
                subtitle: notification.subtitle,
                body: notification.body,
                effects: effects,
                soundContext: notification.soundContext,
                origin: notification.origin,
                ownerID: requiresUnreadOriginal ? nativeFallbackTaskOwnerID(for: notification.id.uuidString) : nil,
                playbackAdmission: playbackAdmission
            )
            return
        }

        let nativeDeliveryHooks = nativeNotificationDeliveryHooks
        let notificationTitle = resolvedNotificationTitle(for: notification)
        let notificationSubtitle = notification.subtitle
        let notificationBody = notification.body
        let notificationOrigin = notification.origin
        let notificationId = notification.id
        let notificationTabId = notification.tabId
        let notificationSurfaceId = notification.surfaceId
        let notificationSoundContext = notification.soundContext
        let retargetsToLiveSurfaceOwner = notification.retargetsToLiveSurfaceOwner
        let clickActionUserInfo = notification.clickAction?.userInfo ?? [:]
        let categoryIdentifier = notification.replyShape == .text
            ? Self.textReplyCategoryIdentifier
            : Self.categoryIdentifier
        let originalNotificationIdentifier = notificationId.uuidString
        let notificationIdentifier = requiresUnreadOriginal
            ? "\(originalNotificationIdentifier).reminder"
            : originalNotificationIdentifier
        // Cancellation belongs to the stored turn; native requests/sound leases
        // use separate ids so macOS's asynchronous removal cannot delete the nudge.
        let deliveryOwnerID = nativeDeliveryTaskOwnerID(for: originalNotificationIdentifier)
        let fallbackOwnerID = nativeFallbackTaskOwnerID(for: originalNotificationIdentifier)
        let handleAuthorization: NativeNotificationDeliveryHooks.AuthorizationCompletion = { [weak self] authorized, effectiveAuthorizationState in
            guard authorized else {
                self?.enqueueNotificationFeedback(ownerID: fallbackOwnerID) { [weak self] in
                    guard let self,
                          self.isNotificationDeliveryAdmitted(
                              notificationID: notificationId,
                              recordsNotification: effects.record,
                              requiresUnreadOriginal: requiresUnreadOriginal
                          ) else { return }
                    await nativeDeliveryHooks.playUnavailableFeedback(
                        effects: Self.fallbackEffects(
                            effects,
                            authorizationState: effectiveAuthorizationState
                        ),
                        soundContext: notificationSoundContext
                    )
                }
                return
            }
            self?.enqueueNotificationFeedback(ownerID: deliveryOwnerID) { [weak self] in
                guard let self,
                      self.isNotificationDeliveryAdmitted(
                          notificationID: notificationId,
                          recordsNotification: effects.record,
                          requiresUnreadOriginal: requiresUnreadOriginal
                      ) else {
                    await NotificationSoundSettings.releasePendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = notificationTitle
                content.subtitle = notificationSubtitle
                content.body = notificationBody
                if effects.sound {
                    content.sound = await NotificationSoundSettings.nativeNotificationSound(
                        context: notificationSoundContext,
                        // Effects-only desktop requests are not retained in
                        // the notification array, so they cannot be released by a
                        // later clear path. Give them the same finite
                        // reference and downgrade it to a short lease below.
                        pendingReferenceID: notificationIdentifier
                    )
                }
                guard self.isNotificationDeliveryAdmitted(
                    notificationID: notificationId,
                    recordsNotification: effects.record,
                    requiresUnreadOriginal: requiresUnreadOriginal
                ) else {
                    await NotificationSoundSettings.releasePendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                    return
                }
                if !effects.record {
                    await NotificationSoundSettings.deferPendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                }
                guard self.isNotificationDeliveryAdmitted(
                    notificationID: notificationId,
                    recordsNotification: effects.record,
                    requiresUnreadOriginal: requiresUnreadOriginal
                ) else {
                    await NotificationSoundSettings.releasePendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                    return
                }
                content.categoryIdentifier = categoryIdentifier
                content.userInfo = [
                    "tabId": notificationTabId.uuidString,
                    "notificationId": notificationId.uuidString,
                    Self.retargetsToLiveSurfaceOwnerUserInfoKey: retargetsToLiveSurfaceOwner,
                ]
                if let surfaceId = notificationSurfaceId {
                    content.userInfo["surfaceId"] = surfaceId.uuidString
                }
                if let soundContext = notificationSoundContext {
                    content.userInfo["soundAgentID"] = soundContext.agentID
                    content.userInfo["soundAlertType"] = soundContext.alertType.rawValue
                }
                for (key, value) in clickActionUserInfo {
                    content.userInfo[key] = value
                }
                let request = UNNotificationRequest(
                    identifier: notificationIdentifier,
                    content: content,
                    trigger: nil
                )
                let commandTitle = content.title
                let commandSubtitle = content.subtitle
                let commandBody = content.body

                if requiresUnreadOriginal {
                    // cmux-rbf: removal is fire-and-forget in macOS, so the
                    // reminder uses a derived id (Tom, 2026-11-02). Still post
                    // if removal fails; click metadata retains the original id.
                    _ = await nativeDeliveryHooks.userNotificationCenter.removeDeliveredNotifications(
                        withIdentifiers: [originalNotificationIdentifier]
                    )
                    guard self.isNotificationDeliveryAdmitted(
                        notificationID: notificationId,
                        recordsNotification: effects.record,
                        requiresUnreadOriginal: requiresUnreadOriginal
                    ) else {
                        await NotificationSoundSettings.releasePendingNotificationSound(referenceID: notificationIdentifier)
                        return
                    }
                }
                let scheduleError = await nativeDeliveryHooks.schedule(request)
                guard self.isNotificationDeliveryAdmitted(
                    notificationID: notificationId,
                    recordsNotification: effects.record,
                    requiresUnreadOriginal: requiresUnreadOriginal
                ) else {
                    if requiresUnreadOriginal {
                        self.removeNotificationRequestsAndReleaseSoundReferences(withIdentifiers: [originalNotificationIdentifier])
                    }
                    await NotificationSoundSettings.releasePendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                    return
                }
                if let scheduleError {
                    terminalNotificationLogger.error(
                        "Failed to schedule notification error=\(scheduleError.localizedDescription, privacy: .private)"
                    )
                    await NotificationSoundSettings.deferPendingNotificationSound(
                        referenceID: notificationIdentifier
                    )
                    guard self.isNotificationDeliveryAdmitted(
                        notificationID: notificationId,
                        recordsNotification: effects.record,
                        requiresUnreadOriginal: requiresUnreadOriginal
                    ) else { return }
                    await nativeDeliveryHooks.playUnavailableFeedback(
                        effects: effects,
                        soundContext: notificationSoundContext
                    )
                } else if effects.command {
                    guard self.isNotificationDeliveryAdmitted(
                        notificationID: notificationId,
                        recordsNotification: effects.record,
                        requiresUnreadOriginal: requiresUnreadOriginal
                    ) else { return }
                    nativeDeliveryHooks.runCommand(
                        title: commandTitle,
                        subtitle: commandSubtitle,
                        body: commandBody,
                        origin: notificationOrigin
                    )
                }
            }
        }
        if !nativeDeliveryHooks.authorizeForTesting(handleAuthorization) {
            ensureAuthorization(origin: .notificationDelivery, handleAuthorization)
        }
    }

    private func playSuppressedNotificationFeedback(
        for notification: TerminalNotification,
        effects: TerminalNotificationPolicyEffects
    ) {
        playLocalNotificationFeedback(
            title: resolvedNotificationTitle(for: notification),
            subtitle: notification.subtitle,
            body: notification.body,
            effects: effects,
            soundContext: notification.soundContext,
            origin: notification.origin
        )
    }

    private func playLocalNotificationFeedback(
        title: String,
        subtitle: String,
        body: String,
        effects: TerminalNotificationPolicyEffects,
        soundContext: NotificationSoundOverrideContext? = nil,
        origin: TerminalNotificationOrigin = .local,
        ownerID: String? = nil,
        playbackAdmission: NativeNotificationDeliveryHooks.PlaybackAdmission? = nil
    ) {
        let hooks = nativeNotificationDeliveryHooks
        if effects.command {
            hooks.runCommand(title: title, subtitle: subtitle, body: body, origin: origin)
        }
        guard effects.sound else { return }
        var soundEffects = effects
        soundEffects.command = false
        enqueueNotificationFeedback(ownerID: ownerID) {
            guard !Task.isCancelled, playbackAdmission?() ?? true else { return }
            await hooks.runLocalFeedback(
                title: title,
                subtitle: subtitle,
                body: body,
                effects: soundEffects,
                soundContext: soundContext,
                playbackAdmission: playbackAdmission,
                origin: origin
            )
        }
    }

    /// Runs request-scoped local feedback through the store's bounded task
    /// owner. The optional admission closure is evaluated both when the task
    /// starts and immediately before sound playback, so a caller can invalidate
    /// work while staging or conversion is suspended.
    func runLocalNotificationFeedback(
        ownerID: String? = nil,
        title: String,
        subtitle: String,
        body: String,
        effects: TerminalNotificationPolicyEffects,
        runCommand: Bool,
        soundContext: NotificationSoundOverrideContext? = nil,
        playbackAdmission: NativeNotificationDeliveryHooks.PlaybackAdmission? = nil,
        origin: TerminalNotificationOrigin = .local
    ) async {
        let hooks = nativeNotificationDeliveryHooks
        let task = enqueueNotificationFeedback(ownerID: ownerID) {
            guard !Task.isCancelled, playbackAdmission?() ?? true else { return }
            await hooks.runLocalFeedback(
                title: title,
                subtitle: subtitle,
                body: body,
                effects: effects,
                runCommand: runCommand,
                soundContext: soundContext,
                playbackAdmission: playbackAdmission,
                origin: origin
            )
        }
        await task.value
    }

    /// `completion` receives the decision plus the effective authorization
    /// state behind it. The state matters for the just-prompted-and-declined
    /// case: `authorizationState` is refreshed asynchronously there, so a
    /// caller reading the property would still see `.notDetermined` and play
    /// the fallback sound for the very notification whose prompt the user
    /// just denied.
    private func ensureAuthorization(
        origin: AuthorizationRequestOrigin,
        _ completion: @escaping @MainActor @Sendable (
            Bool,
            NotificationAuthorizationState
        ) -> Void
    ) {
        if origin == .notificationDelivery,
           let cachedDecision = Self.cachedDeliveryAuthorizationDecision(
               for: authorizationState,
               isAppActive: AppFocusState.isAppActive()
           ) {
            if !cachedDecision, authorizationState == .notDetermined {
                hasDeferredAuthorizationRequest = true
            }
            completion(cachedDecision, authorizationState)
            return
        }

        logAuthorization("ensure start origin=\(origin.rawValue)")
        Task { @MainActor [weak self, userNotificationCenter] in
            let result = await userNotificationCenter.authorizationStatus()
            guard let self else {
                completion(false, .unknown)
                return
            }
            guard case .success(let status) = result else {
                authorizationState = .unknown
                logAuthorization("ensure unavailable origin=\(origin.rawValue) result=\(String(describing: result))")
                completion(false, .unknown)
                return
            }

            authorizationState = Self.authorizationState(from: status)
            logAuthorization(
                "ensure status origin=\(origin.rawValue) status=\(Self.authorizationStatusLabel(status)) mapped=\(authorizationState.statusLabel) appActive=\(AppFocusState.isAppActive())"
            )
            switch status {
            case .authorized, .provisional, .ephemeral:
                completion(true, authorizationState)
            case .denied:
                if origin != .notificationDelivery {
                    logAuthorization("ensure denied origin=\(origin.rawValue) prompting_settings")
                    promptToEnableNotifications()
                }
                completion(false, .denied)
            case .notDetermined:
                if Self.shouldDeferAutomaticAuthorizationRequest(
                    origin: origin,
                    status: status,
                    isAppActive: AppFocusState.isAppActive()
                ) {
                    logAuthorization("ensure deferred origin=\(origin.rawValue)")
                    hasDeferredAuthorizationRequest = true
                    completion(false, .notDetermined)
                } else {
                    requestAuthorizationIfNeeded(origin: origin, completion)
                }
            case .unknown:
                logAuthorization("ensure unknown status origin=\(origin.rawValue)")
                completion(false, .unknown)
            }
        }
    }

    private func requestAuthorizationIfNeeded(
        origin: AuthorizationRequestOrigin,
        _ completion: @escaping @MainActor @Sendable (
            Bool,
            NotificationAuthorizationState
        ) -> Void
    ) {
        let isAutomaticRequest = origin == .notificationDelivery
        guard Self.shouldRequestAuthorization(
            isAutomaticRequest: isAutomaticRequest,
            hasRequestedAutomaticAuthorization: hasRequestedAutomaticAuthorization
        ) else {
            logAuthorization(
                "request blocked origin=\(origin.rawValue) automatic=\(isAutomaticRequest) hasRequestedAutomatic=\(hasRequestedAutomaticAuthorization)"
            )
            completion(false, authorizationState)
            return
        }
        if isAutomaticRequest {
            hasRequestedAutomaticAuthorization = true
        }
        hasDeferredAuthorizationRequest = false
        logAuthorization(
            "request starting origin=\(origin.rawValue) automatic=\(isAutomaticRequest) hasRequestedAutomatic=\(hasRequestedAutomaticAuthorization)"
        )
        Task { @MainActor [weak self, userNotificationCenter] in
            let result = await userNotificationCenter.requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            guard let self else {
                completion(false, .unknown)
                return
            }
            switch result {
            case .success(let granted):
                if granted {
                    authorizationState = .authorized
                } else {
                    refreshAuthorizationStatus()
                }
                logAuthorization(
                    "request callback origin=\(origin.rawValue) granted=\(granted) error=nil mapped=\(authorizationState.statusLabel)"
                )
                let effectiveState: NotificationAuthorizationState =
                    granted ? .authorized : .denied
                completion(granted, effectiveState)
            case .failure(let error):
                refreshAuthorizationStatus()
                logAuthorization(
                    "request callback origin=\(origin.rawValue) granted=false error=\(String(describing: error)) mapped=\(authorizationState.statusLabel)"
                )
                completion(false, .unknown)
            }
        }
    }

    private func promptToEnableNotifications() {
        guard !hasPromptedForSettings else { return }
        logAuthorization("prompt settings shown")
        hasPromptedForSettings = true
        presentNotificationSettingsPrompt(attempt: 0)
    }

    private func presentNotificationSettingsPrompt(attempt: Int) {
        guard let window = notificationSettingsWindowProvider() else {
            guard attempt < settingsPromptWindowRetryLimit else {
                // If no window is available after retries, allow a future denied callback
                // to prompt again when the app has a key/main window.
                hasPromptedForSettings = false
                return
            }
            notificationSettingsScheduler(settingsPromptWindowRetryDelay) { [weak self] in
                self?.presentNotificationSettingsPrompt(attempt: attempt + 1)
            }
            return
        }

        let alert = notificationSettingsAlertFactory()
        alert.messageText = String(localized: "dialog.enableNotifications.title", defaultValue: "Enable Notifications for cmux")
        alert.informativeText = String(localized: "dialog.enableNotifications.message", defaultValue: "Notifications are disabled for cmux. Enable them in System Settings to see alerts.")
        alert.addButton(withTitle: String(localized: "dialog.enableNotifications.openSettings", defaultValue: "Open Settings"))
        alert.addButton(withTitle: String(localized: "dialog.enableNotifications.notNow", defaultValue: "Not Now"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else {
                return
            }
            self?.openNotificationSettings()
        }
    }

    static func authorizationState(
        from status: UserNotificationAuthorizationStatus
    ) -> NotificationAuthorizationState {
        switch status {
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        case .provisional:
            return .provisional
        case .ephemeral:
            return .ephemeral
        case .unknown:
            return .unknown
        }
    }

    static func shouldDeferAutomaticAuthorizationRequest(
        status: UNAuthorizationStatus,
        isAppActive: Bool
    ) -> Bool {
        status == .notDetermined && !isAppActive
    }

    static func shouldRequestAuthorization(
        isAutomaticRequest: Bool,
        hasRequestedAutomaticAuthorization: Bool
    ) -> Bool {
        guard isAutomaticRequest else { return true }
        return !hasRequestedAutomaticAuthorization
    }

    private static func shouldDeferAutomaticAuthorizationRequest(
        origin: AuthorizationRequestOrigin,
        status: UserNotificationAuthorizationStatus,
        isAppActive: Bool
    ) -> Bool {
        guard origin == .notificationDelivery else { return false }
        return status == .notDetermined && !isAppActive
    }

    private static func buildIndexes(for notifications: [TerminalNotification]) -> NotificationIndexes {
        var indexes = NotificationIndexes()
        for notification in notifications {
            indexes.notificationByID[notification.id] = notification
            indexes.notificationIDs.insert(notification.id)
            if indexes.latestByTabId[notification.tabId] == nil {
                indexes.latestByTabId[notification.tabId] = notification
            }
            guard !notification.isRead else { continue }
            // (cm-128.13) A put-back notification is his mark: it is in `.4`'s mark side and out of every number.
            if notification.isPutBack {
                indexes.putBackTabIds.insert(notification.tabId)
            } else {
                indexes.unreadCount += 1
                indexes.unreadCountByTabId[notification.tabId, default: 0] += 1
            }
            indexes.unreadByTabSurface.insert(
                TabSurfaceKey(tabId: notification.tabId, surfaceId: notification.surfaceId)
            )
            if !notification.isPutBack {
                indexes.unreadNewsByTabSurface.insert(TabSurfaceKey(tabId: notification.tabId, surfaceId: notification.surfaceId)) // (cm-128.13)
            }
            if let panelId = notification.panelId, panelId != notification.surfaceId {
                indexes.unreadByTabSurface.insert(
                    TabSurfaceKey(tabId: notification.tabId, surfaceId: panelId)
                )
                if !notification.isPutBack {
                    indexes.unreadNewsByTabSurface.insert(TabSurfaceKey(tabId: notification.tabId, surfaceId: panelId)) // (cm-128.13)
                }
            }
            if indexes.latestUnreadByTabId[notification.tabId] == nil {
                indexes.latestUnreadByTabId[notification.tabId] = notification
            }
            guard notification.agentCategory == AgentNotifyCategory.needsPermission.rawValue,
                  let surfaceId = notification.surfaceId else { continue }
            indexes.unreadAgentAttentionIDsBySurface[surfaceId, default: []].append(notification.id)
            if let agentKind = notification.agentKind,
               let sessionId = notification.agentSessionId {
                indexes.unreadAgentAttentionIDsByIdentity[
                    AgentAttentionIndexKey(surfaceId: surfaceId, agentKind: agentKind, sessionId: sessionId),
                    default: []
                ].append(notification.id)
            }
        }
        return indexes
    }

    static func notificationSortPrecedes(_ lhs: TerminalNotification, _ rhs: TerminalNotification) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

#if DEBUG
    func configurePhoneForwardingForTesting(enabled: @escaping () -> Bool,
                                           forward: @escaping (TerminalNotification, Int) -> Void) {
        phoneForwardingEnabledProvider = enabled
        notificationPhoneForwarder = forward
    }

    func resetPhoneForwardingForTesting() {
        phoneForwardingEnabledProvider = { PhonePushClient.shared.configuration().forwardingEnabled }
        notificationPhoneForwarder = { notification, badge in
            PhonePushClient.shared.forward(notification, badgeCount: badge)
        }
    }

    func configureNotificationSettingsPromptHooksForTesting(
        windowProvider: @escaping () -> NSWindow?,
        alertFactory: @escaping () -> NSAlert,
        scheduler: @escaping (_ delay: TimeInterval, _ block: @escaping () -> Void) -> Void,
        urlOpener: @escaping (URL) -> Void
    ) {
        notificationSettingsWindowProvider = windowProvider
        notificationSettingsAlertFactory = alertFactory
        notificationSettingsScheduler = scheduler
        notificationSettingsURLOpener = urlOpener
        hasPromptedForSettings = false
    }

    func resetNotificationSettingsPromptHooksForTesting() {
        notificationSettingsWindowProvider = { NSApp.keyWindow ?? NSApp.mainWindow }
        notificationSettingsAlertFactory = { NSAlert() }
        notificationSettingsScheduler = { delay, block in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                block()
            }
        }
        notificationSettingsURLOpener = { url in NSWorkspace.shared.open(url) }
        hasPromptedForSettings = false
    }

    static func makeForTesting(userNotificationCenter: UserNotificationCenterService) -> TerminalNotificationStore {
        TerminalNotificationStore(userNotificationCenter: userNotificationCenter)
    }

    func configureNotificationDeliveryHandlerForTesting(
        _ handler: @escaping (TerminalNotificationStore, TerminalNotification) -> Void
    ) {
        notificationDeliveryHandler = { store, notification, _, _ in
            handler(store, notification)
        }
    }

    func configureNotificationDeliveryHandlerForTesting(
        _ handler: @escaping (TerminalNotificationStore, TerminalNotification, TerminalNotificationPolicyEffects) -> Void
    ) {
        notificationDeliveryHandler = { store, notification, effects, _ in handler(store, notification, effects) }
    }

    func resetNotificationDeliveryHandlerForTesting() {
        notificationDeliveryHandler = { store, notification, effects, requiresUnreadOriginal in
            store.scheduleUserNotification(notification, effects: effects, requiresUnreadOriginal: requiresUnreadOriginal)
        }
    }

    func configureNativeNotificationDeliveryHooksForTesting(
        _ update: (inout NativeNotificationDeliveryHooks) -> Void
    ) {
        update(&nativeNotificationDeliveryHooks)
    }

    func configureSuppressedNotificationFeedbackHandlerForTesting(
        _ handler: @escaping (TerminalNotificationStore, TerminalNotification) -> Void
    ) {
        suppressedNotificationFeedbackHandler = { store, notification, _ in
            handler(store, notification)
        }
    }

    func configureSuppressedNotificationFeedbackHandlerForTesting(
        _ handler: @escaping (TerminalNotificationStore, TerminalNotification, TerminalNotificationPolicyEffects) -> Void
    ) {
        suppressedNotificationFeedbackHandler = handler
    }

    func resetSuppressedNotificationFeedbackHandlerForTesting() {
        suppressedNotificationFeedbackHandler = { store, notification, effects in
            store.playSuppressedNotificationFeedback(for: notification, effects: effects)
        }
    }

    func replaceNotificationsForTesting(_ notifications: [TerminalNotification]) {
        TerminalMutationBus.shared.discardPendingNotifications()
        recordedAgentCorrelationKeys.removeAll()
        self.notifications = notifications
        notificationFeedHistory = NotificationFeedHistoryStore(fileURL: nil) { revision in
            MobileHostService.emitEvent(
                topic: Self.feedChangedEventTopic,
                payload: ["revision": revision]
            )
        }
        clearWorkspaceManualUnread()
        clearSurfaceManualUnread()
        clearPanelDerivedWorkspaceUnread()
        clearWorkspaceRestoredUnread()
        focusedReadIndicatorByTabId.removeAll()
        agentAttentionSupersessionSuppressed.removeAll()
    }

    func promptToEnableNotificationsForTesting() {
        promptToEnableNotifications()
    }

#endif

    private func refreshDockBadge() {
        let label = Self.dockBadgeLabel(
            unreadCount: unreadCount,
            isEnabled: NotificationBadgeSettings.isDockBadgeEnabled(),
            runTag: TaggedRunBadgeSettings.normalizedTag()
        )
        NSApp?.dockTile.badgeLabel = label
    }
}
