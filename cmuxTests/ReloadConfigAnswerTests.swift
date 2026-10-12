// cmux-rbf (#cm-119.2): what `reload_config` answers about the global cmux.json.
import AppKit
import CmuxSettings
import Foundation
import os
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite(.serialized)
@MainActor
struct ReloadConfigAnswerTests {
    @Test(arguments: reloadAnswerRows)
    fileprivate func aFileCmuxDidNotTakeWholeIsNotOK(row: ReloadAnswerRow) async throws {
        let file = try TemporarySettingsFile(contents: row.contents)
        defer { file.restore() }

        let answer = await reloadConfigReply()

        if row.isOK {
            #expect(answer == "OK Reloaded config")
        } else {
            #expect(answer.hasPrefix("ERROR: cmux.json "), "\(answer)")
        }
    }

    @Test(arguments: cardMessageRows)
    fileprivate func theCardsMessage(row: CardMessageRow) throws {
        let file = try TemporarySettingsFile(contents: row.contents)
        defer { file.restore() }

        let expected = row.afterPath.map { ["\(file.path)\($0)"] } ?? []
        #expect(file.store.configurationIssues == expected)
        #expect(file.store.activeSourcePath == file.path)
        #expect(file.store.invalidSettingPaths == [])
    }

    @Test(arguments: namedMistakeRows)
    fileprivate func everyMistakeIsNamed(row: FileRow) async throws {
        let file = try TemporarySettingsFile(contents: row.contents, others: row.others)
        defer { file.restore() }

        let answer = await reloadConfigReply()

        #expect(answer == file.answer(row.problems))
    }

    @Test(arguments: takenRows)
    fileprivate func whatCmuxTakesIsOK(row: FileRow) async throws {
        let file = try TemporarySettingsFile(contents: row.contents, others: row.others)
        defer { file.restore() }

        #expect(await reloadConfigReply() == "OK Reloaded config")
    }

    @Test(arguments: unreadableRows)
    fileprivate func aFileCmuxCannotRead(row: UnreadableRow) async throws {
        let file = try TemporarySettingsFile(bytes: row.bytes, mode: row.mode)
        defer { file.restore() }

        let answer = await reloadConfigReply()

        #expect(answer == "ERROR: cmux.json can't be read: \(file.path)\(row.afterPath). "
            + "cmux.json was not applied; the terminal config was reloaded.")
    }

    @Test func aFallbackFileIsNotTheFileTheAnswerIsAbout() async throws {
        let file = try TemporarySettingsFile(
            contents: "{}",
            others: ["fallback.json": #"{"app": {"appearance": "darkk"}}"#],
            fallback: "fallback.json"
        )
        defer { file.restore() }

        #expect(await reloadConfigReply() == "OK Reloaded config")
    }

    @Test func theStoreKeepsTheLastGoodValueWhileTheFileCannotBeRead() throws {
        let file = try TemporarySettingsFile(contents: #"{"app": {"appearance": "dark"}}"#)
        defer { file.restore() }
        let appearance = { file.defaults.string(forKey: AppearanceSettings.appearanceModeKey) }
        let answer = { TerminalController.reloadConfigFindings().answer() }
        #expect(appearance() == "dark")
        #expect(file.store.activeSourcePath == file.path)
        #expect(answer() == "OK Reloaded config")

        try file.write("{\n  \"app\": {\n    \"appearance\" \"light\"\n  }\n}\n")
        file.store.reload()
        #expect(appearance() == "dark")
        #expect(file.store.activeSourcePath == file.path)
        #expect(answer() == "ERROR: cmux.json can't be read: \(file.path):3: No value for key in object. "
            + "cmux.json was not applied; the terminal config was reloaded.")

        try file.write(nil)
        file.store.reload()
        #expect(appearance() == nil)
        #expect(file.store.activeSourcePath == nil)
        #expect(file.store.configurationIssues == [])
        guard case .missing = file.store.lastGlobalFileRead else {
            Issue.record("the read of a missing file is \(file.store.lastGlobalFileRead)")
            return
        }
        #expect(answer() == "OK Reloaded config")

        try file.write(#"{"app": {"appearance": "light"}}"#)
        file.store.reload()
        #expect(appearance() == "light")
        #expect(file.store.activeSourcePath == file.path)
        #expect(answer() == "OK Reloaded config")
    }

    @Test func theActionsReadersOwnName() throws {
        let text = "{\n  \"packs\": [\"\"]\n}\n"
        let file = try TemporarySettingsFile(contents: text)
        defer { file.restore() }
        let store = CmuxConfigStore(globalConfigPath: file.path, localConfigPath: nil, startFileWatchers: false)
        store.reloadConfigNotes = []
        store.loadAll()

        let message = try #require(store.configurationIssues.first { $0.kind == .schemaError }?.message)
        #expect(message == "packs.Index 0: pack path must not be blank")

        let lines = CmuxConfigSettingLines(text)
        #expect(lines.nearestLine(lines.place(named: "packs.Index 0")) == 2)
        #expect(lines.holds("packs.Index 0"))
    }

    @Test(arguments: [firstMistake, everyReader])
    fileprivate func theCollectingStepLeavesTheTmuxBrokersAlone(row: FileRow) throws {
        let file = try TemporarySettingsFile(contents: row.contents, others: row.others)
        defer { file.restore() }
        let broker = RemoteTmuxTransportBroker(executable: "/usr/bin/true")
        RemoteTmuxBrokerSnapshot.shared.update(registry: RemoteTmuxBrokerRegistry(["cm119": broker]), rejections: [:])
        // The list can't be read as a whole, so nothing can put the old one back.
        defer { RemoteTmuxBrokerSnapshot.shared.update(registry: RemoteTmuxBrokerRegistry(), rejections: [:]) }

        _ = TerminalController.reloadConfigFindings()

        #expect(RemoteTmuxBrokerSnapshot.shared.select(requestedName: "cm119") == .resolved(broker))
    }

    @Test func theWindowsDoNotMatter() throws {
        let file = try TemporarySettingsFile(
            contents: everyReader.contents,
            others: [
                "window/cmux.json": "{}",
                "project/cmux.json": #"{"ui": {"newWorkspace": {"action": "newBrowser"}}}"#,
            ]
        )
        defer { file.restore() }
        let previousApp = AppDelegate.shared
        defer { AppDelegate.shared = previousApp }
        let app = AppDelegate()
        AppDelegate.shared = app
        #expect(app.mainWindowContexts.isEmpty)
        #expect(TerminalController.reloadConfigFindings().answer() == file.answer(everyReader.problems))

        let store = CmuxConfigStore(
            globalConfigPath: file.directory.appendingPathComponent("window/cmux.json").path,
            localConfigPath: file.directory.appendingPathComponent("project/cmux.json").path,
            startFileWatchers: false
        )
        store.loadAll()
        let manager = TabManager(
            initialWorkingDirectory: file.directory.path,
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: file.defaults),
            defaultWorkspaceWorkingDirectoryProvider: { file.directory.path }
        )
        let windowID = app.registerMainWindowContextForTesting(tabManager: manager, cmuxConfigStore: store)
        defer {
            manager.tabs.forEach { $0.teardownAllPanels() }
            app.unregisterMainWindowContextForTesting(windowId: windowID)
            app.forgetRecoverableMainWindowRoute(windowId: windowID)
        }

        #expect(TerminalController.reloadConfigFindings().answer() == file.answer(everyReader.problems))
    }

    /// Off the main thread, as the socket calls it, with the main actor free for the reload.
    private func reloadConfigReply() async -> String {
        let reply = OSAllocatedUnfairLock<String?>(initialState: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = TerminalController.shared.handleSocketLine("reload_config")
            reply.withLock { $0 = answer }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if let answer = reply.withLock({ $0 }) { return answer }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return "no reply within 30 seconds"
    }
}

/// A settings store on a temporary cmux.json, in place of the app's until `restore()`.
/// It reads and writes no file, defaults domain or password outside that folder and its own suite.
@MainActor
private struct TemporarySettingsFile {
    let path: String
    let store: CmuxSettingsFileStore
    let directory: URL
    let defaults: UserDefaults
    private let suite: String
    private let previousStore: CmuxSettingsFileStore

    /// `nil` contents means no file. `others` are more files in the same folder, by relative path.
    init(contents: String?, others: [String: String] = [:], fallback: String? = nil) throws {
        try self.init(bytes: contents.map { Data($0.utf8) }, others: others, fallback: fallback)
    }

    /// `fallback` is the one of `others` the store reads as its fallback file.
    init(bytes: Data?, others: [String: String] = [:], mode: Int? = nil, fallback: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-reload-answer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cmux.json")
        path = url.path
        if let bytes {
            try bytes.write(to: url)
        }
        if let mode {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        for (name, contents) in others {
            let other = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: other, atomically: true, encoding: .utf8)
        }
        suite = "cmux.reload-answer.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        store = CmuxSettingsFileStore(
            primaryPath: path,
            fallbackPath: fallback.map { directory.appendingPathComponent($0).path },
            additionalFallbackPaths: [],
            notificationCenter: NotificationCenter(),
            userDefaults: defaults,
            languageSettingsStore: LanguageSettingsStore(defaults: defaults, domainName: suite),
            passwordStore: SocketControlPasswordStore(
                environment: [:],
                fileURL: directory.appendingPathComponent("socket-password"),
                loadKeychainPassword: { nil },
                deleteKeychainPassword: { false }
            ),
            startWatching: false
        )
        // Making a store writes a template where there's no file.
        if bytes == nil {
            try FileManager.default.removeItem(at: url)
        }
        previousStore = KeyboardShortcutSettings.settingsFileStore
        KeyboardShortcutSettings.settingsFileStore = store
    }

    /// `nil` contents removes the file.
    func write(_ contents: String?) throws {
        if let contents {
            try contents.write(toFile: path, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    /// The whole answer for these problems, each written as what follows the file's path.
    /// `<file>` and `<dir>` stand for the file and its folder.
    func answer(_ problems: [String]) -> String {
        let count = problems.count == 1 ? "1 problem" : "\(problems.count) problems"
        let lines = problems.map { problem in
            path + problem
                .replacingOccurrences(of: "<file>", with: path)
                .replacingOccurrences(of: "<dir>", with: directory.path)
        }
        return (["ERROR: cmux.json has \(count) and was not fully applied. The terminal config was reloaded."] + lines)
            .joined(separator: "\n")
    }

    func restore() {
        KeyboardShortcutSettings.settingsFileStore = previousStore
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct ReloadAnswerRow: CustomTestStringConvertible, Sendable {
    let name: String
    let contents: String?
    var isOK = false
    var testDescription: String { name }
}

private struct CardMessageRow: CustomTestStringConvertible, Sendable {
    let name: String
    let contents: String
    /// What follows the file's path in the message; `nil` for no message.
    let afterPath: String?
    var testDescription: String { name }
}

private struct FileRow: CustomTestStringConvertible, Sendable {
    let name: String
    let contents: String?
    var others: [String: String] = [:]
    var problems: [String] = []
    var testDescription: String { name }
}

private struct UnreadableRow: CustomTestStringConvertible, Sendable {
    let name: String
    let bytes: Data
    var mode: Int?
    /// What follows the file's path in the answer.
    let afterPath: String
    var testDescription: String { name }
}

private let valid4 = """
{
  "sidebar": {},
  "computerUse": {
    "showInMenuBar": false
  }
}

"""

private let broken4 = """
{
  "sidebar": {},
  "computerUse": {
    "showInMenuBar" false
  }
}

"""

private let comment7 = """
/* one
   two
   three */

""" + broken4

private let sectionTwice = """
{
  "app": { "appearance": "dark" },
  "terminal": { "showScrollBar": true },
  "app": { "appearance": "light", "confirmQuit": "always" }
}

"""

private let reloadAnswerRows: [ReloadAnswerRow] = [
    ReloadAnswerRow(name: "a typo", contents: broken4),
    ReloadAnswerRow(name: "a misspelled setting", contents: #"{"terminal": {"scrolSpeed": 2}}"#),
    ReloadAnswerRow(name: "a wrong value", contents: #"{"app": {"appearance": "darkk"}}"#),
    ReloadAnswerRow(name: "a section that isn't an object", contents: #"{"app": 5}"#),
    ReloadAnswerRow(name: "a shortcut cmux can't read", contents: #"{"shortcuts": {"bindings": {"splitRight": "cmd+foo"}}}"#),
    ReloadAnswerRow(name: "a section written twice", contents: sectionTwice),
    ReloadAnswerRow(name: "a valid file", contents: valid4, isOK: true),
    ReloadAnswerRow(name: "no file", contents: nil, isOK: true),
]

private let cardMessageRows: [CardMessageRow] = [
    CardMessageRow(name: "a typo on line 4", contents: broken4, afterPath: ":4: No value for key in object"),
    CardMessageRow(name: "a typo on line 7", contents: comment7, afterPath: ":7: No value for key in object"),
    CardMessageRow(name: "a valid file", contents: valid4, afterPath: nil),
]

private let firstMistake = FileRow(
    name: "one at a time",
    contents: """
    {
      "packs": ["./team"],
      "actions": {
        "deploy": { "type": "comand", "command": "make deploy" }
      },
      "commands": [
        { "name": "logs" }
      ],
      "ui": { "newWorkspace": { "action": "deplyo" } }
    }
    """,
    problems: [
        ":4: actions.deploy.type: Unknown action type 'comand'",
    ]
)

private let everyReader = FileRow(
    name: "every reader",
    contents: """
    {
      "app": { "appearance": "darkk" },
      "packs": ["./team"],
      "shortcuts": {
        "bindings": { "splitRight": "cmd+foo", "splitDwon": "cmd+shift+d" }
      },
      "actions": {
        "deploy": { "type": "workspaceCommand", "commandName": "release" },
        "notes": { "title": "Notes" }
      },
      "ui": {
        "newWorkspace": { "action": "deplyo" },
        "surfaceTabBar": {
          "buttons": [
            "newTerminal",
            { "id": "d", "action": "deplyo" }
          ]
        }
      },
      "remoteTmux": {
        "brokers": { "work": { "executable": "/nope/ssh-broker" } }
      },
      "agentEvents": [
        { "agent": "claude", "notification": "idle_prompt", "means": "ignore" },
        { "agent": "claude", "notification": "idle_prompt", "means": "question" }
      ],
      "workspaceStatuses": [
        { "id": "auto", "name": "Auto", "extends": "todo" }
      ],
      "app": { "confirmQuit": "always" }
    }
    """,
    problems: [
        #":2: app.appearance: must be one of "system", "light", "dark""#,
        ":3: packs[0]: <dir>/team: Pack file does not exist.",
        ":5: shortcuts.bindings.splitDwon: no action has this name",
        ":5: shortcuts.bindings.splitRight: cmux can't read this shortcut",
        ":8: actions.deploy.commandName: 'release' does not match any loaded command",
        ":9: actions.notes: this action doesn't say what to run",
        ":12: ui.newWorkspace.action: 'deplyo' does not match any loaded action",
        ":16: ui.surfaceTabBar.buttons[1]: 'deplyo' does not match any loaded action",
        ":21: remoteTmux.brokers.work: no executable file at /nope/ssh-broker",
        ":25: agentEvents[1]: same agent and notification as agentEvents[0]; keep one",
        ":28: workspaceStatuses[0]: Entry 1 uses the id “auto”, which cmux keeps for itself, so it was skipped.",
        ":30: app: is in the file twice; cmux uses the one on line 2",
    ]
)

private let unknownIconLine = ":3: workspaceStatuses[0]: Entry 1, “parked”, names the icon “no.such.symbol”, which is neither one of cmux's shapes nor an SF Symbol on this Mac, so it is drawn as if it named none. Use dotted-ring, ring, quarter, half, three-quarters, full, check or pause, or an SF Symbol's name in lowercase, such as moon.zzz.fill."

private let namedMistakeRows: [FileRow] = [
    FileRow(
        name: "two mistakes",
        contents: """
        {
          "$schema": "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux.schema.json",
          "schemaVersion": 1,
          // how my windows look
          "app": {
            "appearance": "darkk",
            "confirmQuit": "always"
          },
          /* the terminal
             and its links */
          "terminal": {
            "scrolSpeed": 2
          }
        }
        """,
        problems: [
            #":6: app.appearance: must be one of "system", "light", "dark""#,
            ":12: terminal.scrolSpeed: unknown configuration key",
        ]
    ),
    everyReader,
    firstMistake,
    FileRow(
        name: "loose spellings",
        contents: """
        {
          "app": { "accentColor": "ff8800" },
          "workspaceColors": { "selectionColor": "ff8800" },
          "markdown": { "fontSize": 14.5 }
        }
        """,
        problems: [
            #":2: app.accentColor: must be one of "cmux", "system""#,
            #":3: workspaceColors.selectionColor: must match pattern "^#[0-9A-Fa-f]{6}$""#,
            ":4: markdown.fontSize: expected integer, got number",
        ]
    ),
    FileRow(
        name: "missing and wrong shape",
        contents: """
        {
          "app": 5,
          "terminal": [],
          "workspaceStatuses": { "id": "x" },
          "shortcuts": { "bindings": 5, "when": [] }
        }
        """,
        problems: [
            ":2: app: expected object, got integer",
            ":3: terminal: expected object, got array",
            ":4: workspaceStatuses: expected array, got object",
            ":5: shortcuts.bindings: expected object, got integer",
            ":5: shortcuts.when: expected object, got array",
        ]
    ),
    FileRow(
        name: "a section written twice",
        contents: sectionTwice,
        problems: [":4: app: is in the file twice; cmux uses the one on line 2"]
    ),
    FileRow(
        name: "second names",
        contents: """
        {
          "ui": {
            "newWorkspace": {
              "rightClick": [
                { "action": "cmux.newTerminal" },
                { "action": "deplyo" }
              ]
            }
          },
          "surfaceTabBarButtons": [
            "newTerminal",
            { "id": "d", "action": "deplyo" }
          ]
        }
        """,
        problems: [
            ":6: ui.newWorkspace.rightClick[1]: 'deplyo' does not match any loaded action",
            ":12: surfaceTabBarButtons[1]: 'deplyo' does not match any loaded action",
        ]
    ),
    FileRow(
        name: "shortcuts",
        contents: """
        {
          "shortcuts": {
            "bindings": {
              "newSurface": { "first": { "key": "t", "command": true, "shift": false, "option": false, "control": false } },
              "closeWorkspace": { "first": { "key": "" } },
              "splitRight": "cmd+foo",
              "splitDwon": "cmd+shift+d",
              "toggleSidebar": "cmd+b"
            },
            "when": { "toggleSidebar": 5 }
          }
        }
        """,
        problems: [
            ":6: shortcuts.bindings.splitRight: cmux can't read this shortcut",
            ":7: shortcuts.bindings.splitDwon: no action has this name",
            ":10: shortcuts.when.toggleSidebar: cmux can't read this condition",
        ]
    ),
    FileRow(
        name: "null",
        contents: """
        {
          "app": {
            "appearance": null
          },
          "terminal": null,
          "shortcuts": {
            "bindings": {
              "splitRight": null,
              "splitDown": ""
            },
            "toggleSidebar": "cmd+b"
          },
          "workspaceStatuses": null
        }
        """,
        problems: [
            ":3: app.appearance: expected string, got null",
            ":5: terminal: expected object, got null",
            ":13: workspaceStatuses: expected array, got null",
        ]
    ),
    FileRow(
        name: "a command by its second name",
        contents: """
        {
          "actions": {
            "deploy": {
              "type": "workspaceCommand",
              "name": "release"
            }
          }
        }
        """,
        problems: [":5: actions.deploy.name: 'release' does not match any loaded command"]
    ),
    FileRow(
        name: "a command by its third name",
        contents: """
        {
          "actions": {
            "deploy": { "type": "workspaceCommand", "command": "release" }
          }
        }
        """,
        problems: [":3: actions.deploy.command: 'release' does not match any loaded command"]
    ),
    FileRow(
        name: "a command the file doesn't write",
        contents: """
        {
          "packs": ["./team.json"],
          "actions": {
            "release": { "title": "Ship" }
          }
        }
        """,
        others: ["team.json": #"{"actions": {"release": {"type": "workspaceCommand", "commandName": "gone"}}}"#],
        problems: [":4: actions.release: 'gone' does not match any loaded command"]
    ),
    FileRow(
        name: "from a pack",
        contents: """
        {
          "packs": ["./team.json"],
          "ui": { "newWorkspace": { "action": "release" } }
        }
        """,
        others: ["team.json": """
        {
          "actions": {
            "release": { "type": "workspaceCommand", "commandName": "gone" }
          },
          "ui": {
            "surfaceTabBar": { "buttons": ["newTerminal", { "id": "x", "action": "nope" }] }
          }
        }
        """],
        problems: [
            ":3: ui.newWorkspace.action: 'gone' does not match any loaded command",
            ": ui.surfaceTabBar.buttons[1]: 'nope' does not match any loaded action (not written in cmux.json itself)",
        ]
    ),
    FileRow(
        name: "a changed built-in",
        contents: """
        {
          "actions": {
            "newTerminal": {
              "type": "workspaceCommand",
              "commandName": "dev"
            }
          }
        }
        """,
        problems: [":5: actions.newTerminal.commandName: 'dev' does not match any loaded command"]
    ),
    FileRow(
        name: "buttons without their command",
        contents: """
        {
          "commands": [{ "name": "logs", "command": "make logs" }],
          "ui": {
            "surfaceTabBar": {
              "buttons": [
                "newTerminal",
                { "id": "d", "type": "workspaceCommand", "commandName": "gone" },
                { "id": "l", "type": "workspaceCommand", "commandName": "logs" }
              ]
            }
          }
        }
        """,
        problems: [
            ":7: ui.surfaceTabBar.buttons[1]: 'gone' does not match any loaded command",
            ":8: ui.surfaceTabBar.buttons[2]: 'logs' must reference a workspace command",
        ]
    ),
    FileRow(
        name: "a pack changes a built-in",
        contents: """
        {
          "packs": ["./team.json"]
        }
        """,
        others: ["team.json": #"{"actions": {"newTerminal": {"type": "workspaceCommand", "commandName": "dev"}}}"#],
        problems: [
            ": ui.newWorkspace.contextMenu[3]: 'dev' does not match any loaded command (not written in cmux.json itself)",
            ": ui.surfaceTabBar.buttons[0]: 'dev' does not match any loaded command (not written in cmux.json itself)",
        ]
    ),
    FileRow(
        name: "spaces around names",
        contents: """
        {
          "actions": {
            " deploy ": { "type": "workspaceCommand", "commandName": "release" },
            " notes ": { "title": "Notes" }
          },
          "remoteTmux": {
            "brokers": { " work ": { "executable": "/nope/ssh-broker" } }
          }
        }
        """,
        problems: [
            ":3: actions[' deploy '].commandName: 'release' does not match any loaded command",
            ":4: actions[' notes ']: this action doesn't say what to run",
            #":7: remoteTmux.brokers[' work ']: must match pattern "^[A-Za-z0-9_.-]+$"; unknown configuration key"#,
        ]
    ),
    FileRow(
        name: "a dropped list",
        contents: """
        {
          "actions": {
            "newTerminal": { "type": "workspaceCommand", "commandName": "dev" }
          },
          "ui": {
            "surfaceTabBar": { "buttons": ["splitRight", { "id": "x", "action": "nope" }] }
          }
        }
        """,
        problems: [
            ":3: actions.newTerminal.commandName: 'dev' does not match any loaded command",
            ":6: ui.surfaceTabBar.buttons[1]: 'nope' does not match any loaded action",
        ]
    ),
    FileRow(
        name: "the first name is null",
        contents: """
        {
          "ui": { "surfaceTabBar": { "buttons": null } },
          "surfaceTabBarButtons": [
            "newTerminal",
            { "id": "x", "action": "nope" }
          ]
        }
        """,
        problems: [":5: surfaceTabBarButtons[1]: 'nope' does not match any loaded action"]
    ),
    FileRow(
        name: "in the menu by itself",
        contents: """
        {
          "actions": {
            "deploy": {
              "type": "workspaceCommand",
              "commandName": "release",
              "newWorkspaceMenu": true
            }
          }
        }
        """,
        problems: [":5: actions.deploy.commandName: 'release' does not match any loaded command"]
    ),
    FileRow(
        name: "in the menu by itself, from a pack",
        contents: """
        {
          "packs": ["./team.json"]
        }
        """,
        others: ["team.json": """
        {"actions": {"deploy": {"type": "workspaceCommand", "commandName": "gone", "newWorkspaceMenu": true}}}
        """],
        problems: [": actions.deploy: 'gone' does not match any loaded command (not written in cmux.json itself)"]
    ),
    FileRow(
        name: "a pack that is missing",
        contents: """
        {
          "packs": ["./team"]
        }
        """,
        problems: [":2: packs[0]: <dir>/team: Pack file does not exist."]
    ),
    FileRow(
        name: "a pack named by a pack is missing",
        contents: """
        {
          "packs": ["./a.json"]
        }
        """,
        others: ["a.json": #"{"packs": ["./gone.json"]}"#],
        problems: [":2: packs: <dir>/gone.json: Pack file does not exist."]
    ),
    FileRow(
        name: "a pack cycle",
        contents: """
        {
          "packs": ["./a.json"]
        }
        """,
        others: ["a.json": #"{"packs": ["./a.json"]}"#],
        problems: [":2: packs[0]: <dir>/a.json: Pack cycle ignored."]
    ),
    FileRow(
        name: "the file is its own pack",
        contents: """
        {
          "packs": ["./cmux.json"]
        }
        """,
        problems: [":2: packs: <file>: Pack cycle ignored."]
    ),
    FileRow(
        name: "no such new-workspace command",
        contents: """
        {
          "newWorkspaceCommand": "nope"
        }
        """,
        problems: [":2: newWorkspaceCommand: 'nope' does not match any loaded command"]
    ),
    FileRow(
        name: "a new-workspace command that opens no workspace",
        contents: """
        {
          "commands": [{ "name": "logs", "command": "make logs" }],
          "newWorkspaceCommand": "logs"
        }
        """,
        problems: [":3: newWorkspaceCommand: 'logs' must reference a workspace command"]
    ),
    FileRow(
        name: "a value only the settings reader refuses",
        contents: """
        {
          "browser": {
            "customSearchEngineURLTemplate": "ftp://example.com/{query}"
          }
        }
        """,
        problems: [":3: browser.customSearchEngineURLTemplate: cmux can't use this value"]
    ),
    FileRow(
        name: "a status icon that doesn't exist",
        contents: """
        {
          "workspaceStatuses": [
            { "id": "parked", "name": "Parked", "extends": "todo", "icon": "no.such.symbol" }
          ]
        }
        """,
        problems: [unknownIconLine]
    ),
]

private let takenRows: [FileRow] = [
    FileRow(
        name: "shortcuts as Settings saves them",
        contents: """
        {
          "shortcuts": {
            "bindings": {
              "openSettings": { "first": { "key": "" } },
              "reloadConfiguration": { "first": { "key": "" } },
              "newWindow": { "first": { "key": "" } },
              "closeWindow": { "first": { "key": "" } },
              "toggleFullScreen": { "first": { "key": "f", "command": true, "control": true } },
              "toggleSidebar": { "first": { "key": "b", "command": true }, "second": { "key": "s" } },
              "newTab": { "first": { "key": "n", "command": true } },
              "openFolder": { "first": { "key": "o", "command": true } },
              "commandPalette": { "first": { "key": "p", "command": true, "shift": true } },
              "showNotifications": { "first": { "key": "i", "command": true } },
              "jumpToUnread": { "first": { "key": "u", "command": true, "shift": true } },
              "triggerFlash": { "first": { "key": "h", "command": true, "shift": true } },
              "nextSurface": { "first": { "key": "b", "control": true }, "second": { "key": "n" } }
            }
          }
        }
        """
    ),
    FileRow(
        name: "shortcuts as text, a list, null, blank, and one outside bindings",
        contents: """
        {
          "shortcuts": {
            "bindings": {
              "openSettings": "cmd+,",
              "newTab": ["ctrl+b", "c"],
              "newWindow": null,
              "openFolder": ""
            },
            "toggleSidebar": "cmd+b"
          }
        }
        """
    ),
    FileRow(
        name: "null where it's allowed",
        contents: """
        {
          "automation": { "socketPassword": null },
          "shortcuts": { "bindings": { "splitRight": null } }
        }
        """
    ),
    FileRow(name: "an empty object", contents: "{}"),
    FileRow(name: "no file", contents: nil),
    FileRow(
        name: "comments and trailing commas",
        contents: """
        // mine
        {
          /* two
             lines */
          "app": { "appearance": "dark", }, // here
        }
        """
    ),
    FileRow(
        name: "two things for one setting",
        contents: """
        {
          "commands": [
            { "name": "deploy", "command": "make deploy" },
            { "name": "deploy", "command": "make deploy-prod" }
          ],
          "shortcuts": {
            "bindings": { "splitRight": "cmd+shift+k" },
            "splitRight": "cmd+shift+j"
          },
          "workspaceGroups": {
            "byCwd": {
              "/tmp/app": { "color": "#112233" },
              "/tmp/app/": { "color": "#445566" }
            }
          },
          "ui": {
            "newWorkspace": {
              "contextMenu": [{ "action": "newTerminal" }],
              "rightClick": [{ "action": "newBrowser" }]
            }
          }
        }
        """
    ),
    FileRow(
        name: "a status icon that is an SF Symbol",
        contents: #"{"workspaceStatuses": [{"id": "parked", "name": "Parked", "extends": "todo", "icon": "eye.fill"}]}"#
    ),
    FileRow(
        name: "a status color this app doesn't have",
        contents: #"{"workspaceStatuses": [{"id": "parked", "name": "Parked", "extends": "todo", "color": "No Such Color"}]}"#
    ),
]

private let unreadableRows: [UnreadableRow] = [
    UnreadableRow(name: "missing colon", bytes: Data(broken4.utf8), afterPath: ":4: No value for key in object"),
    UnreadableRow(name: "below a block comment", bytes: Data(comment7.utf8), afterPath: ":7: No value for key in object"),
    UnreadableRow(
        name: "missing comma",
        bytes: Data("{\n  \"app\": {\n    \"appearance\": \"dark\"\n    \"confirmQuit\": \"always\"\n  }\n}\n".utf8),
        afterPath: ":4: Badly formed object"
    ),
    UnreadableRow(
        name: "cut off",
        bytes: Data("{\n  \"sidebar\": { \"width\": 240 },\n  \"app\": ".utf8),
        afterPath: ":3: Unexpected end of file"
    ),
    UnreadableRow(name: "only spaces", bytes: Data("  \n\n".utf8), afterPath: ":3: JSON text did not have any content"),
    UnreadableRow(
        name: "a comment never closed",
        bytes: Data("{\n  \"a\": 1 /* never closed\n}\n".utf8),
        afterPath: ": unterminated block comment"
    ),
    UnreadableRow(
        name: "two commas",
        bytes: Data("{\n  \"a\": 1,,\n  \"b\": 2\n}\n".utf8),
        afterPath: ":2: No string key for value in object"
    ),
    UnreadableRow(name: "a list", bytes: Data("[1, 2]\n".utf8), afterPath: ":1: top-level value must be a JSON object"),
    UnreadableRow(
        name: "a text",
        bytes: Data("\"text\"\n".utf8),
        afterPath: ":1: JSON text did not start with array or object and option to allow fragments not set"
    ),
    UnreadableRow(
        name: "a number",
        bytes: Data("5\n".utf8),
        afterPath: ":1: JSON text did not start with array or object and option to allow fragments not set"
    ),
    UnreadableRow(name: "zero bytes", bytes: Data(), afterPath: ":1: cmux.json is empty"),
    UnreadableRow(
        name: "no permission",
        bytes: Data("{\"a\":1}\n".utf8),
        mode: 0,
        afterPath: ": The file could not be opened"
    ),
    UnreadableRow(
        name: "bad bytes",
        bytes: Data([0xFF, 0xFE, 0x00, 0xD8] + Array("{\"a\":1}".utf8)),
        afterPath: ":1: JSON text did not start with array or object and option to allow fragments not set"
    ),
    UnreadableRow(
        name: "a list below comments",
        bytes: Data("// my settings\n/* two\n   lines */\n\n[1, 2]\n".utf8),
        afterPath: ":5: top-level value must be a JSON object"
    ),
]
