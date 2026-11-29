import CmuxFoundation
import Darwin
import Foundation
import Observation

/// Owns agent runtime maps that affect whether structured sidebar statuses are visible.
@MainActor
@Observable
final class WorkspaceSidebarAgentRuntimeObservationModel {
    @ObservationIgnored
    private(set) var agentPIDs: [String: pid_t] = [:]
    @ObservationIgnored
    private(set) var agentPIDProcessIdentitiesByKey: [String: AgentPIDProcessIdentity] = [:]
    @ObservationIgnored
    private(set) var agentPIDPanelIdsByKey: [String: UUID] = [:]
    @ObservationIgnored
    private(set) var agentPIDKeysByPanelId: [UUID: Set<String>] = [:]
    @ObservationIgnored
    private(set) var agentLifecycleStatesByPanelId: [UUID: [String: AgentHibernationLifecycleState]] = [:]
    /// Agent keys per pane whose `.error` is a typed usage limit (cm-128.5): the triangle's tooltip reads it.
    @ObservationIgnored
    private(set) var agentUsageLimitKeysByPanelId: [UUID: Set<String>] = [:]
    /// The Claude cache clocks, one per pane whose newest Claude session is live (cm-128.21): derived from the transcript, held in
    /// memory beside the usage-limit flags, never saved.
    @ObservationIgnored
    private(set) var agentCacheClocksByPanelId: [UUID: AgentCacheClockEntry] = [:]
    /// The newest cache read asked for each pane, so a slower, older read writes nothing. The counter only goes up, so a number
    /// outlives the pane it was given to and never matches a later pane's. (cm-128.21)
    @ObservationIgnored
    private var agentCacheClockLatestRequestByPanelId: [UUID: Int] = [:]
    @ObservationIgnored
    private var agentCacheClockRequestCounter = 0
    @ObservationIgnored
    private(set) var changeGeneration: UInt64 = 0

    @ObservationIgnored
    private(set) var changeObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// A runtime mutation can land between the parent building its immutable
    /// row snapshot and installing the row's observation task. Keep one
    /// replay marker for that gap so the first subscriber re-reads current
    /// state instead of waiting for a later agent event.
    @ObservationIgnored
    private var hasUnobservedChange = false

    /// Emits whenever any runtime map changes.
    func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            changeObservers[id] = continuation
            if hasUnobservedChange {
                hasUnobservedChange = false
                continuation.yield(())
            }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.changeObservers[id] = nil
                }
            }
        }
    }

    func setAgentPIDs(_ newValue: [String: pid_t]) {
        guard agentPIDs != newValue else { return }
        agentPIDs = newValue
        notifyChanged()
    }

    func setAgentPIDProcessIdentitiesByKey(_ newValue: [String: AgentPIDProcessIdentity]) {
        guard agentPIDProcessIdentitiesByKey != newValue else { return }
        agentPIDProcessIdentitiesByKey = newValue
        notifyChanged()
    }

    func setAgentPIDPanelIdsByKey(_ newValue: [String: UUID]) {
        guard agentPIDPanelIdsByKey != newValue else { return }
        agentPIDPanelIdsByKey = newValue
        notifyChanged()
    }

    func setAgentPIDKeysByPanelId(_ newValue: [UUID: Set<String>]) {
        guard agentPIDKeysByPanelId != newValue else { return }
        agentPIDKeysByPanelId = newValue
        notifyChanged()
    }

    func setAgentUsageLimitKeysByPanelId(_ newValue: [UUID: Set<String>]) {
        guard agentUsageLimitKeysByPanelId != newValue else { return }
        agentUsageLimitKeysByPanelId = newValue
        notifyChanged()
    }

    func setAgentCacheClocksByPanelId(_ newValue: [UUID: AgentCacheClockEntry]) { // (cm-128.21)
        guard agentCacheClocksByPanelId != newValue else { return }
        agentCacheClocksByPanelId = newValue
        notifyChanged()
    }

    /// Asks for a cache read of `panelId` and returns its number; any earlier ask for the pane is stale from now on. (cm-128.21)
    func nextAgentCacheClockRequest(panelId: UUID) -> Int {
        agentCacheClockRequestCounter += 1
        agentCacheClockLatestRequestByPanelId[panelId] = agentCacheClockRequestCounter
        return agentCacheClockRequestCounter
    }

    func isLatestAgentCacheClockRequest(_ number: Int, panelId: UUID) -> Bool { // (cm-128.21)
        agentCacheClockLatestRequestByPanelId[panelId] == number
    }

    func forgetAgentCacheClockRequests(panelId: UUID) { // (cm-128.21)
        agentCacheClockLatestRequestByPanelId.removeValue(forKey: panelId)
    }

    func setAgentLifecycleStatesByPanelId(_ newValue: [UUID: [String: AgentHibernationLifecycleState]]) {
        guard agentLifecycleStatesByPanelId != newValue else { return }
        agentLifecycleStatesByPanelId = newValue
        notifyChanged()
    }

    private func notifyChanged() {
        changeGeneration &+= 1
        // Termination cleanup arrives through a separate MainActor task. If
        // that task is delayed by sidebar work, publication is the
        // authoritative reconciliation point so dead observers cannot make
        // every later event progressively more expensive.
        var terminatedObserverIDs: [UUID] = []
        var delivered = false
        for (id, continuation) in changeObservers {
            switch continuation.yield(()) {
            case .terminated:
                terminatedObserverIDs.append(id)
            case .enqueued, .dropped:
                delivered = true
            @unknown default:
                break
            }
        }
        for id in terminatedObserverIDs {
            changeObservers[id] = nil
        }
        if !delivered {
            hasUnobservedChange = true
        }
    }
}
