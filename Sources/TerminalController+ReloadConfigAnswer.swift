// cmux-rbf (#cm-119.2): the `reload_config` answer: what cmux didn't take from the global cmux.json, and where.
import AppKit
import CmuxAgentJournal
import CmuxWorkspaces
import Foundation

/// What a settings reload found in the global cmux.json. `CmuxSettingsFileStore.resolveSettings()` writes it.
enum CmuxConfigGlobalFileRead: Sendable {
    case missing
    /// `<path>:<line>: <words>`, or without the line: the message upstream's card gets.
    case cannotBeRead(message: String)
    /// `data` is what the reload read; `refused` the settings the reader refused, by name; `shortcuts` the
    /// shortcuts and conditions it refused.
    case read(path: String, data: Data, refused: [String], shortcuts: [CmuxConfigFileReport.Refusal])

    /// Call with what the primary file alone gave, before a fallback file fills its gaps.
    static func afterReading(
        path: String,
        data: Data,
        root: [String: Any],
        refused: [String],
        snapshot: ResolvedSettingsSnapshot
    ) -> CmuxConfigGlobalFileRead {
        .read(
            path: path,
            data: data,
            refused: refused,
            shortcuts: refusedShortcuts(root: root, snapshot: snapshot)
        )
    }

    /// The top-level object, as the settings reader parses it.
    static func object(_ data: Data) -> [String: Any]? {
        guard let sanitized = try? JSONCParser.preprocess(data: data) else { return nil }
        return (try? JSONSerialization.jsonObject(with: sanitized)) as? [String: Any]
    }

    private static func refusedShortcuts(
        root: [String: Any],
        snapshot: ResolvedSettingsSnapshot
    ) -> [CmuxConfigFileReport.Refusal] {
        guard let section = root["shortcuts"] as? [String: Any] else { return [] }
        var refused: [CmuxConfigFileReport.Refusal] = []
        // As `parseShortcutsSection` merges them: a name written directly under `shortcuts` wins.
        var places: [String: String] = [:]
        for name in (section["bindings"] as? [String: Any] ?? [:]).keys {
            places[name] = "shortcuts.bindings.\(name)"
        }
        for name in section.keys where !["bindings", "when", "showModifierHoldHints"].contains(name) {
            places[name] = "shortcuts.\(name)"
        }
        for (name, place) in places.sorted(by: { $0.key < $1.key }) {
            guard let action = KeyboardShortcutSettings.Action(rawValue: name) else {
                refused.append(.init(name: place, words: "no action has this name"))
                continue
            }
            if snapshot.managedShortcutActions.contains(action), snapshot.shortcuts[action] == nil {
                refused.append(.init(name: place, words: "cmux can't read this shortcut"))
            }
        }
        for name in (section["when"] as? [String: Any] ?? [:]).keys.sorted() {
            let place = "shortcuts.when.\(name)"
            guard let action = KeyboardShortcutSettings.Action(rawValue: name) else {
                refused.append(.init(name: place, words: "no action has this name"))
                continue
            }
            if snapshot.whenClauses[action] == nil {
                refused.append(.init(name: place, words: "cmux can't read this condition"))
            }
        }
        return refused
    }
}

/// What the actions reader drops and only logs. A `CmuxConfigStore` collects these when `reloadConfigNotes` isn't nil.
struct CmuxConfigReloadNote: Sendable {
    var setting: String
    var words: String
    var droppedTheList = false
}

/// Everything the main actor hands over for the answer.
struct CmuxConfigReloadFindings: Sendable {
    var file: CmuxConfigGlobalFileRead
    var readers: [CmuxConfigFileReport.Refusal] = []

    func answer() -> String {
        switch file {
        case .missing:
            return CmuxConfigFileReport.reloadedAnswer
        case .cannotBeRead(let message):
            return CmuxConfigFileReport.answer(cannotBeRead: message)
        case .read(let path, let data, _, let shortcuts):
            // The reader parsed these same bytes, so this can't fail; if it did, `OK` would be false.
            guard let source = try? JSONCParser.source(data: data).text,
                  let root = CmuxConfigGlobalFileRead.object(data) else {
                return CmuxConfigFileReport.answer(cannotBeRead: path)
            }
            return CmuxConfigFileReport.answer(
                path: path,
                problems: CmuxConfigFileReport.problems(source: source, root: root, shortcuts: shortcuts, readers: readers)
            )
        }
    }
}

extension TerminalController {
    /// Collects on the main actor; checks the file and finds the lines on the caller's thread.
    nonisolated func reloadConfigAnswer() -> String {
        v2MainSync { Self.reloadConfigFindings() }.answer()
    }

    @MainActor
    static func reloadConfigFindings() -> CmuxConfigReloadFindings {
        let file = KeyboardShortcutSettings.settingsFileStore.lastGlobalFileRead
        var findings = CmuxConfigReloadFindings(file: file)
        guard case .read(let path, let data, let refused, _) = file,
              let root = CmuxConfigGlobalFileRead.object(data) else { return findings }

        findings.readers = refused.map { CmuxConfigFileReport.Refusal(name: $0, words: "cmux can't use this value") }

        // A store of the command's own, with no window and no project. Taking notes, it leaves the
        // app's tmux brokers alone.
        let store = CmuxConfigStore(globalConfigPath: path)
        store.reloadConfigNotes = []
        store.loadAll()

        // Before the store's own complaints: for an action that puts itself in the menu, the line on its
        // command key then stands for the store's second complaint about the action.
        findings.readers += actionsWithoutTheirCommand(root: root, store: store)
        findings.readers += store.configurationIssues.compactMap {
            reloadConfigRefusal($0, path: path, root: root, store: store)
        }
        findings.readers += (store.reloadConfigNotes ?? []).map {
            CmuxConfigFileReport.Refusal(name: $0.setting, words: $0.words, canBeInAPack: !$0.setting.hasPrefix("remoteTmux."))
        }
        findings.readers += AgentEventTableStore.evaluate(data: data, path: path, previous: .builtIn).issues.map {
            CmuxConfigFileReport.Refusal(name: $0.settingName, words: AgentEventTableStore.paletteDetail($0))
        }
        findings.readers += statusListRefusals(root["workspaceStatuses"])
        return findings
    }

    /// The one check of the command's own: cmux finds out only when somebody runs the action.
    @MainActor
    private static func actionsWithoutTheirCommand(
        root: [String: Any],
        store: CmuxConfigStore
    ) -> [CmuxConfigFileReport.Refusal] {
        guard let actions = root["actions"] as? [String: Any] else { return [] }
        return actions.keys.sorted().compactMap { key in
            let id = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let command = store.resolvedAction(id: id)?.workspaceCommandName else { return nil }
            let found = store.loadedCommands.first { $0.name == command }
            guard found?.workspace == nil else { return nil }
            // The reader's own order of the three keys (`CmuxConfigActionDefinition`).
            let written = ["commandName", "name", "command"].first { (actions[key] as? [String: Any])?[$0] is String }
            return CmuxConfigFileReport.Refusal(
                name: "actions.\(id)" + (written.map { ".\($0)" } ?? ""),
                words: "'\(command)' " + (found == nil ? "does not match any loaded command" : "must reference a workspace command")
            )
        }
    }

    @MainActor
    private static func reloadConfigRefusal(
        _ issue: CmuxConfigIssue,
        path: String,
        root: [String: Any],
        store: CmuxConfigStore
    ) -> CmuxConfigFileReport.Refusal? {
        switch issue.kind {
        case .agentEventsRow:
            // The app-wide table's, not this file's read. The collecting step asks for these itself.
            return nil
        case .newWorkspaceActionNotFound, .newWorkspaceCommandNotFound, .newWorkspaceCommandRequiresWorkspace:
            var name = issue.settingName
            let selfListed = "ui.newWorkspace.contextMenu.auto."
            if name.hasPrefix(selfListed) { name = "actions.\(name.dropFirst(selfListed.count))" }
            return CmuxConfigFileReport.Refusal(
                name: name,
                words: String(issue.logMessage.dropFirst(issue.settingName.count + 1)),
                canBeInAPack: true
            )
        case .schemaError:
            let message = issue.message ?? ""
            let filePath = issue.sourcePath ?? path
            let isTheFileItself = filePath == path
            // An error in the file opens with the setting's name.
            if isTheFileItself, let split = message.range(of: ": ") {
                return CmuxConfigFileReport.Refusal(
                    name: String(message[..<split.lowerBound]),
                    words: String(message[split.upperBound...])
                )
            }
            let packs = (root["packs"] as? [Any] ?? []).map { entry in
                (entry as? String ?? (entry as? [String: Any])?["path"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let index = isTheFileItself ? nil : packs.firstIndex { pack in
                pack.map { store.resolvedPackPath($0, relativeToConfig: path) == filePath } ?? false
            }
            return CmuxConfigFileReport.Refusal(
                name: index.map { "packs[\($0)]" } ?? "packs",
                words: "\(filePath): \(message)"
            )
        }
    }

    private static func statusListRefusals(_ value: Any?) -> [CmuxConfigFileReport.Refusal] {
        // The store's own symbol check: the parser's default knows no symbols and would refuse every one.
        let parser = WorkspaceStatusListParser(
            symbolExists: { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
        )
        return parser.parse(value).problems.map { problem in
            // The parser counts entries from 1.
            CmuxConfigFileReport.Refusal(
                name: problem.entry.map { "workspaceStatuses[\($0 - 1)]" } ?? "workspaceStatuses",
                words: WorkspaceStatusProblemWords.line(problem)
            )
        }
    }
}
