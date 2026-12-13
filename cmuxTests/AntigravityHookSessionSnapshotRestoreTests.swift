import CmuxAgentJournal
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor
@Suite("Antigravity hook session restore")
struct AntigravityHookSessionSnapshotRestoreTests {
    @Test("Attaches an agy hook session to the persisted terminal snapshot")
    func attachesHookSessionToSessionSnapshot() throws {
        let fileManager = FileManager.default
        let homeDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("cmux-antigravity-hook-restore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: homeDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: homeDirectory) }

        let source = Workspace()
        defer { source.teardownAllPanels() }
        let panelID = try #require(source.focusedPanelId)
        let sessionID = "antigravity-conversation-5473"
        let stateDirectory = homeDirectory.appendingPathComponent(".cmuxterm", isDirectory: true)
        try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)

        let record: [String: Any] = [
            "sessionId": sessionID,
            "workspaceId": source.id.uuidString,
            "surfaceId": panelID.uuidString,
            "cwd": "/tmp/antigravity-5473",
            "launchCommand": [
                "launcher": "antigravity",
                "executablePath": "agy",
                "arguments": ["agy", "-c", "--dangerously-skip-permissions"],
                "workingDirectory": "/tmp/antigravity-5473",
                "source": "agent-hook",
            ],
            "isRestorable": true,
            "updatedAt": 1_780_000_000.0,
        ]
        let store = try JSONSerialization.data(
            withJSONObject: ["version": 1, "sessions": [sessionID: record]],
            options: .sortedKeys
        )
        try store.write(
            to: stateDirectory.appendingPathComponent("antigravity-hook-sessions.json"),
            options: .atomic
        )

        let index = RestorableAgentSessionIndex.load(
            homeDirectory: homeDirectory.path,
            fileManager: fileManager,
            registry: CmuxVaultAgentRegistry.load(
                homeDirectory: homeDirectory.path,
                fileManager: fileManager
            ),
            detectedSnapshots: [:],
            processArgumentsProvider: { _ in nil }
        )
        let snapshot = try #require(
            source.sessionSnapshot(
                includeScrollback: false,
                restorableAgentIndex: index,
                currentAgentProcessIdentity: { _ in nil },
                agentProcessPresence: { _ in .absent }
            ).panels.first(where: { $0.id == panelID })?.terminal?.agent
        )

        #expect(snapshot.kind == .custom("antigravity"))
        #expect(snapshot.sessionId == sessionID)
        #expect(snapshot.registration?.id == "antigravity")
        // `-c` (continue) is a launch-only flag and must not replay; the
        // permission flag must survive so the restored session keeps the mode
        // the user launched with (https://github.com/manaflow-ai/cmux/issues/5473).
        let resumeCommand = try #require(snapshot.resumeCommand)
        #expect(resumeCommand.contains("CMUX_AGY_WRAPPER_SHIM"))
        let escapedConversation = "'--conversation' 'antigravity-conversation-5473'"
            .replacingOccurrences(of: "'", with: "'\\''")
        let escapedPermissionFlag = "'--dangerously-skip-permissions'"
            .replacingOccurrences(of: "'", with: "'\\''")
        #expect(resumeCommand.contains(escapedConversation))
        #expect(resumeCommand.contains(escapedPermissionFlag))
    }

    @Test("Excludes isSubagent Antigravity records from session restore even if isRestorable is true")
    func excludesSubagentHookSessionsFromRestoreIndexAndRecovery() throws {
        let fileManager = FileManager.default
        let homeDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("cmux-antigravity-subagent-restore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: homeDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: homeDirectory) }

        let source = Workspace()
        defer { source.teardownAllPanels() }
        let panelID = try #require(source.focusedPanelId)
        let parentSessionID = "antigravity-parent-128-25"
        let subagentSessionID = "antigravity-subagent-128-25"
        let stateDirectory = homeDirectory.appendingPathComponent(".cmuxterm", isDirectory: true)
        try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)

        let parentRecord: [String: Any] = [
            "sessionId": parentSessionID,
            "workspaceId": source.id.uuidString,
            "surfaceId": panelID.uuidString,
            "cwd": "/tmp/antigravity-parent",
            "launchCommand": [
                "launcher": "antigravity",
                "executablePath": "agy",
                "arguments": ["agy"],
                "workingDirectory": "/tmp/antigravity-parent",
                "source": "agent-hook",
            ],
            "isRestorable": true,
            "updatedAt": 1_780_000_000.0,
        ]
        let subagentRecord: [String: Any] = [
            "sessionId": subagentSessionID,
            "workspaceId": source.id.uuidString,
            "surfaceId": panelID.uuidString,
            "cwd": "/tmp/antigravity-parent",
            "launchCommand": [
                "launcher": "antigravity",
                "executablePath": "agy",
                "arguments": ["agy"],
                "workingDirectory": "/tmp/antigravity-parent",
                "source": "agent-hook",
            ],
            "isRestorable": true,
            "isSubagent": true,
            "updatedAt": 1_780_000_500.0,
        ]
        let store = try JSONSerialization.data(
            withJSONObject: ["version": 1, "sessions": [
                parentSessionID: parentRecord,
                subagentSessionID: subagentRecord,
            ]],
            options: .sortedKeys
        )
        try store.write(
            to: stateDirectory.appendingPathComponent("antigravity-hook-sessions.json"),
            options: .atomic
        )

        let index = RestorableAgentSessionIndex.load(
            homeDirectory: homeDirectory.path,
            fileManager: fileManager,
            registry: CmuxVaultAgentRegistry.load(
                homeDirectory: homeDirectory.path,
                fileManager: fileManager
            ),
            detectedSnapshots: [:],
            processArgumentsProvider: { _ in nil }
        )
        let snapshot = try #require(
            source.sessionSnapshot(
                includeScrollback: false,
                restorableAgentIndex: index,
                currentAgentProcessIdentity: { _ in nil },
                agentProcessPresence: { _ in .absent }
            ).panels.first(where: { $0.id == panelID })?.terminal?.agent
        )
        #expect(snapshot.sessionId == parentSessionID)

        let now = Date()
        let journalURL = homeDirectory.appendingPathComponent("recovery-journal.sqlite3")
        let journalStore = try AgentJournalStore(databaseURL: journalURL)
        for sessionID in ["claude-parent-128-25", "claude-subagent-128-25"] {
            _ = try journalStore.append(AgentJournalEventDraft(
                kind: .sessionStarted,
                occurredAtMs: Int64(now.addingTimeInterval(-60).timeIntervalSince1970 * 1000),
                source: "claude",
                agentKey: "claude_code",
                sessionId: sessionID,
                workspaceId: source.id.uuidString,
                surfaceId: panelID.uuidString
            ))
        }
        journalStore.close()

        let parentTranscript = homeDirectory.appendingPathComponent("claude-parent.jsonl")
        let subagentTranscript = homeDirectory.appendingPathComponent("claude-subagent.jsonl")
        try Data("{}\n".utf8).write(to: parentTranscript)
        try Data("{}\n".utf8).write(to: subagentTranscript)

        let recoveryStore = try JSONSerialization.data(
            withJSONObject: ["version": 1, "sessions": [
                "claude-parent-128-25": [
                    "sessionId": "claude-parent-128-25",
                    "workspaceId": source.id.uuidString,
                    "surfaceId": panelID.uuidString,
                    "cwd": "/tmp/claude-parent",
                    "transcriptPath": parentTranscript.path,
                    "pid": 999_998,
                    "pidStartSeconds": 1,
                    "launchCommand": [
                        "launcher": "claude",
                        "arguments": ["claude"],
                    ],
                    "isRestorable": true,
                    "updatedAt": now.timeIntervalSince1970,
                ],
                "claude-subagent-128-25": [
                    "sessionId": "claude-subagent-128-25",
                    "workspaceId": source.id.uuidString,
                    "surfaceId": panelID.uuidString,
                    "cwd": "/tmp/claude-parent",
                    "transcriptPath": subagentTranscript.path,
                    "pid": 999_999,
                    "pidStartSeconds": 1,
                    "launchCommand": [
                        "launcher": "claude",
                        "arguments": ["claude"],
                    ],
                    "isRestorable": true,
                    "isSubagent": true,
                    "updatedAt": now.timeIntervalSince1970,
                ],
            ]],
            options: .sortedKeys
        )
        try recoveryStore.write(
            to: stateDirectory.appendingPathComponent("claude-hook-sessions.json"),
            options: .atomic
        )
        let recovery = AgentSessionRecovery(
            journalURL: journalURL,
            homeDirectory: homeDirectory.path,
            environment: ["CMUX_AGENT_HOOK_STATE_DIR": stateDirectory.path]
        )
        let candidates = recovery.candidates(openSessionIds: [], now: now)
        #expect(Set(candidates.map(\.sessionId)) == ["claude-parent-128-25"])
    }
}
