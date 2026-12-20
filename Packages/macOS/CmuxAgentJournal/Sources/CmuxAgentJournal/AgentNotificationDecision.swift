/// One auditable result of semantic notification reconciliation.
public struct AgentNotificationDecision: Sendable, Equatable {
    /// Why a candidate is accepted, delayed, or dropped.
    public enum Disposition: String, Sendable {
        /// A meaningful attention boundary is ready for durable admission.
        case accepted
        /// Work remains; a later settled event may still be accepted.
        case delayed
        /// A newer lifecycle event already governs this session.
        case stale
        /// The event has no trustworthy session/surface binding.
        case unattributed
        /// A nested agent cannot notify as the parent.
        case subagent
        /// An observation or lifecycle update has no notification effects.
        case observation
        /// cmux-rbf (#cm-128.26): a replaced session really ended. Flows to the lifecycle reducer to clear its interruption,
        /// while `AgentAutoResumeCoordinator.observe` must skip it so it cannot clear the current owner's marker.
        case supersededEnd
    }
    /// Result of the reconciliation.
    public let disposition: Disposition
    /// Stable semantic identity; independent of workspace moves and presentation text.
    public let identity: String?

    /// Previously accepted requests invalidated by an explicit continuation or end.
    public let invalidatedCorrelationKeys: [String]

    /// A previously delayed completion released by a causal child/request resolution.
    public let notificationEvent: AgentJournalEvent?

    /// Whether the event contributed a lifecycle assertion rather than only a reminder.
    public let projectsLifecycle: Bool

    /// The completion an idle reminder follows on the same settled turn.
    public let remindedCompletion: RemindedCompletion?

    /// The turn completion an idle reminder repeats.
    ///
    /// The reconciler cannot see read state. cmux-rbf (#cm-128.4, #cm-142.1): the app delivers the reminder only
    /// while this completion was never recorded; a recorded one, read or unread, stays quiet. An unread one may get
    /// cmux's own reminder instead, which arms only with the idle-reminder setting on and fires only while the user is away.
    public struct RemindedCompletion: Sendable, Equatable {
        /// Receipt identity of the completion.
        public let identity: String
        /// Correlation key the delivered completion notification carries.
        public let correlationKey: String

        /// Whether the reminder repeats a completion the user already acknowledged.
        /// - Parameters:
        ///   - completionWasRecorded: The app's notification store recorded the completion.
        ///   - completionIsUnread: A stored notification with ``correlationKey`` is still unread.
        public func isAcknowledged(completionWasRecorded: Bool, completionIsUnread: Bool) -> Bool {
            completionWasRecorded && !completionIsUnread
        }
    }

    init(_ disposition: Disposition, identity: String? = nil, invalidatedCorrelationKeys: [String] = [], notificationEvent: AgentJournalEvent? = nil, projectsLifecycle: Bool = true, remindedCompletion: RemindedCompletion? = nil) {
        self.disposition = disposition
        self.identity = identity
        self.invalidatedCorrelationKeys = invalidatedCorrelationKeys
        self.notificationEvent = notificationEvent
        self.projectsLifecycle = projectsLifecycle
        self.remindedCompletion = remindedCompletion
    }
}
