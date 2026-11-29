import Foundation
import Testing
@testable import CmuxNotifications

/// cm-128.22 (Scenario 235, the saved fields): the one sent-back predicate is a notification's `queuedAt` later than its `createdAt`.
@Suite("NotificationNavSnapshot sent back")
struct NotificationNavSnapshotSentBackTests {
    private func snapshot(queuedAt: TimeInterval, createdAt: TimeInterval?) -> NotificationNavSnapshot {
        NotificationNavSnapshot(id: UUID(), tabId: UUID(), surfaceId: UUID(), isRead: false,
            queuedAt: Date(timeIntervalSince1970: queuedAt), createdAt: createdAt.map { Date(timeIntervalSince1970: $0) },
            clickAction: nil)
    }

    @Test("createdAt defaults to queuedAt, so a snapshot built without it was never sent back")
    func defaultsToQueuedAt() {
        let plain = snapshot(queuedAt: 100, createdAt: nil)
        #expect(plain.createdAt == plain.queuedAt)
        #expect(!plain.wasSentBack)
    }

    @Test("a place later than the creation reads as sent back; equal or earlier does not")
    func laterPlaceIsSentBack() {
        #expect(snapshot(queuedAt: 200, createdAt: 100).wasSentBack)
        #expect(!snapshot(queuedAt: 100, createdAt: 100).wasSentBack)
        #expect(!snapshot(queuedAt: 50, createdAt: 100).wasSentBack, "recording only ever lowers a place")
    }

    @Test("the snapshot keeps the creation time it was given")
    func keepsCreatedAt() {
        #expect(snapshot(queuedAt: 200, createdAt: 100).createdAt == Date(timeIntervalSince1970: 100))
    }
}
