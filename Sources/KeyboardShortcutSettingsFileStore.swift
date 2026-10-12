import CmuxBrowser
import Combine
import CmuxFoundation
import CmuxSettings
import Foundation
import os
nonisolated private let cmuxSettingsFileStoreLogger = Logger(subsystem: "com.cmuxterm.app", category: "SettingsStore")

final class CmuxSettingsFileStore {
    static let currentSchemaVersion = 1
    static let schemaURLString = "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux.schema.json"
    private static let legacySchemaURLString = "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux-settings.schema.json"
    private static let releaseBundleIdentifier = "com.cmuxterm.app"
    private static let backupsDefaultsKey = "cmux.settingsFile.backups.v1"
    private static let importedManagedDefaultsDefaultsKey = "cmux.settingsFile.importedManagedDefaults.v1"
    fileprivate static let socketPasswordBackupIdentifier = "automation.socketPassword"

    static var defaultPrimaryPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent(".config/cmux/cmux.json")
    }

    static var defaultFallbackPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (home as NSString).appendingPathComponent(".config/cmux/settings.json")
    }

    static var defaultApplicationSupportFallbackPath: String? {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent(releaseBundleIdentifier, isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
            .path
    }

    private let primaryPath: String
    private let fallbackPaths: [String]
    private let fileManager: FileManager
    private let notificationCenter: NotificationCenter
    private let userDefaults: UserDefaults
    private let languageSettingsStore: LanguageSettingsStore?
    private let passwordStore: SocketControlPasswordStore
    /// Whether an MDM configuration profile forces a `UserDefaults` key.
    /// The importer must never write a forced key: the write can not change
    /// the effective (forced) value, and re-asserting on every defaults
    /// change would loop forever against it.
    private let isUserDefaultsKeyForcedByProfile: (String) -> Bool
    private let onWatchedFileReload: @MainActor @Sendable (String) -> Void
    private let onConfigurationIssue: @MainActor @Sendable ([String]) -> Void
    private let stateLock = NSLock()

    private var watchers: [FileWatcher] = []
    private var watchTasks: [Task<Void, Never>] = []
    private var defaultsCancellable: AnyCancellable?
    private var socketPasswordObserver: NSObjectProtocol?

    private var shortcutsByAction: [KeyboardShortcutSettings.Action: StoredShortcut] = [:]
    private var managedShortcutActions: Set<KeyboardShortcutSettings.Action> = []
    private var whenClausesByAction: [KeyboardShortcutSettings.Action: ShortcutWhenClause] = [:]
    private var activeManagedUserDefaults: [String: ManagedSettingsValue] = [:]
    private var importedManagedDefaults: [String: ManagedSettingsValue] = [:]
    private var activeLegacyDerivedManagedUserDefaultKeys: Set<String> = []
    private var activeManagedCustomSettings = ManagedCustomSettings()
    private var lastGoodResolvedSettings: ResolvedSettingsSnapshot?
    private var parsingIssues: [String] = []
    private(set) var configurationIssues: [String] = []
    private var isApplyingManagedSettings = false
    private var deferredManagedDefaultSideEffects = ManagedDefaultBatchSideEffects()
    private(set) var activeSourcePath: String?
    /// Invalid setting paths reported during the latest reload.
    private(set) var invalidSettingPaths: [String] = []
    // cmux-rbf (#cm-119.2): what the last reload found in the primary file, for `reload_config`. Reject a revert of this hunk on upstream sync.
    private(set) var lastGlobalFileRead: CmuxConfigGlobalFileRead = .missing

    init(
        primaryPath: String = CmuxSettingsFileStore.defaultPrimaryPath,
        fallbackPath: String? = CmuxSettingsFileStore.defaultFallbackPath,
        additionalFallbackPaths: [String] = [CmuxSettingsFileStore.defaultApplicationSupportFallbackPath].compactMap { $0 },
        fileManager: FileManager = .default,
        notificationCenter: NotificationCenter = .default,
        userDefaults: UserDefaults = .standard,
        languageSettingsStore: LanguageSettingsStore? = nil,
        passwordStore: SocketControlPasswordStore = SocketControlPasswordStore(),
        startWatching: Bool = true,
        isUserDefaultsKeyForcedByProfile: @escaping (String) -> Bool = { key in
            let policy = ManagedDevicePolicy()
            if key == SocketControlSettings.appStorageKey && policy.isForced(.socketControlMode) { return true }
            if key == BrowserURLAllowlistPolicy.userDefaultsKey {
                return policy.isBrowserURLAllowlistLocked(
                    userDefaultsKey: BrowserURLAllowlistPolicy.userDefaultsKey
                )
            }
            return policy.isKeyForcedInAppDomain(key)
        },
        onWatchedFileReload: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onConfigurationIssue: @escaping @MainActor @Sendable ([String]) -> Void = { _ in }
    ) {
        self.isUserDefaultsKeyForcedByProfile = isUserDefaultsKeyForcedByProfile
        self.primaryPath = primaryPath
        self.fallbackPaths = ([fallbackPath].compactMap { $0 } + additionalFallbackPaths)
            .filter { $0 != primaryPath }
        self.fileManager = fileManager
        self.notificationCenter = notificationCenter
        self.userDefaults = userDefaults
        // Language override ownership is supplied by the composition root. A custom
        // UserDefaults suite must provide a LanguageSettingsStore with its domain name;
        // there is no safe way to infer a suite name from a UserDefaults instance.
        self.languageSettingsStore = languageSettingsStore
        self.passwordStore = passwordStore
        self.onWatchedFileReload = onWatchedFileReload
        self.onConfigurationIssue = onConfigurationIssue
        importedManagedDefaults = Self.loadImportedManagedDefaults(defaults: userDefaults)
        bootstrapPrimaryTemplateIfNeeded()
        reload(applyLiveDefaultSideEffects: false)
        guard startWatching else { return }
        watchers = ([primaryPath] + fallbackPaths).map { FileWatcher(path: $0) }
        watchTasks = watchers.map { watcher in
            let events = watcher.events
            return Task { @MainActor [weak self] in
                for await _ in events {
                    guard let self else { break }
                    self.reload()
                    self.onWatchedFileReload("settings.file_watcher")
                }
            }
        }

        defaultsCancellable = notificationCenter.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reapplyManagedSettingsIfNeeded() }
        socketPasswordObserver = notificationCenter.addObserver(forName: SocketControlPasswordStore.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reapplyManagedSettingsIfNeeded()
        }
    }

    deinit {
        watchTasks.forEach { $0.cancel() }
        // Dropping the watchers runs each deinit, cancelling its DispatchSources.
        watchers.removeAll()
        defaultsCancellable?.cancel()
        if let socketPasswordObserver {
            notificationCenter.removeObserver(socketPasswordObserver)
        }
    }

    /// Returns whether the reload posted `didChangeNotification`, so callers
    /// that must guarantee a notification can post one without double-firing.
    /// When provided, `notificationSourceURL` identifies the reload's post.
    @discardableResult
    func reload(notificationSourceURL: URL? = nil) -> Bool {
        reload(
            applyLiveDefaultSideEffects: true,
            notificationSourceURL: notificationSourceURL
        )
    }

    func applyDeferredManagedDefaultSideEffects() {
        applyManagedDefaultBatchSideEffects(drainDeferredManagedDefaultSideEffects())
    }

    @discardableResult
    private func reload(
        applyLiveDefaultSideEffects: Bool,
        notificationSourceURL: URL? = nil
    ) -> Bool {
        invalidSettingPaths.removeAll(keepingCapacity: true)
        let previousState = synchronized {
            (
                shortcuts: shortcutsByAction,
                managedShortcutActions: managedShortcutActions,
                whenClauses: whenClausesByAction,
                importedManagedDefaults: importedManagedDefaults,
                sourcePath: activeSourcePath
            )
        }
        let resolved = resolveSettings()
        reportConfigurationIssue()
        applyManagedSettings(
            snapshot: resolved,
            importedManagedDefaults: previousState.importedManagedDefaults,
            changedManagedDefaultKeys: newOrChangedManagedDefaultKeys(
                previous: previousState.importedManagedDefaults,
                next: resolved.managedUserDefaults
            ),
            applyLiveDefaultSideEffects: applyLiveDefaultSideEffects
        )
        synchronized {
            shortcutsByAction = resolved.shortcuts
            managedShortcutActions = resolved.managedShortcutActions
            whenClausesByAction = resolved.whenClauses
            activeManagedUserDefaults = resolved.managedUserDefaults
            importedManagedDefaults = resolved.managedUserDefaults
            activeLegacyDerivedManagedUserDefaultKeys = resolved.legacyDerivedManagedUserDefaultKeys
            activeManagedCustomSettings = resolved.managedCustomSettings
            activeSourcePath = resolved.path
        }
        saveImportedManagedDefaults(resolved.managedUserDefaults)

        if previousState.shortcuts != resolved.shortcuts
            || previousState.managedShortcutActions != resolved.managedShortcutActions
            || previousState.whenClauses != resolved.whenClauses
            || previousState.sourcePath != resolved.path {
            KeyboardShortcutSettings.notifySettingsFileDidChange(
                center: notificationCenter,
                sourceURL: notificationSourceURL
            )
            return true
        }
        return false
    }

    private func reportConfigurationIssue() {
        let messages = configurationIssues
        Task { @MainActor [weak self] in
            self?.onConfigurationIssue(messages)
        }
    }

    func override(for action: KeyboardShortcutSettings.Action) -> StoredShortcut? {
        synchronized { shortcutsByAction[action] }
    }

    /// The `when`-clause override for an action parsed from `shortcuts.when` in
    /// cmux.json, or `nil` when the action has no configured override (so the
    /// caller falls back to the action's built-in ``shortcutContext``).
    func whenClause(for action: KeyboardShortcutSettings.Action) -> ShortcutWhenClause? {
        synchronized { whenClausesByAction[action] }
    }

    func isManagedByFile(_ action: KeyboardShortcutSettings.Action) -> Bool {
        synchronized { managedShortcutActions.contains(action) }
    }

    func settingsFileURLForEditing() -> URL {
        bootstrapPrimaryTemplateIfNeeded()
        return URL(fileURLWithPath: primaryPath)
    }

    func settingsFileDisplayPath() -> String {
        (primaryPath as NSString).abbreviatingWithTildeInPath
    }

    private func bootstrapPrimaryTemplateIfNeeded() {
        guard !fileManager.fileExists(atPath: primaryPath) else { return }

        let fileURL = URL(fileURLWithPath: primaryPath)
        let directoryURL = fileURL.deletingLastPathComponent()

        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755]
            )
            let template = legacySettingsDataForBootstrap() ?? Data(Self.defaultTemplate().utf8)
            let contents = Self.materializeBootstrapSocketPolicy(
                in: template,
                imported: importedManagedDefaults[SocketControlSettings.appStorageKey],
                defaults: userDefaults
            )
            try contents.write(to: fileURL, options: [.atomic])
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            cmuxSettingsFileStoreLogger.warning("failed to bootstrap \(self.primaryPath, privacy: .private(mask: .hash)): \(String(describing: error), privacy: .private(mask: .hash))")
        }
    }

    private func legacySettingsDataForBootstrap() -> Data? {
        for fallbackPath in fallbackPaths {
            guard let data = fileManager.contents(atPath: fallbackPath), !data.isEmpty else {
                continue
            }
            guard case .parsed = loadSettings(at: fallbackPath) else {
                continue
            }
            guard let source = String(data: data, encoding: .utf8) else {
                return data
            }
            let updated = source.replacingOccurrences(of: Self.legacySchemaURLString, with: Self.schemaURLString)
            return Data(updated.utf8)
        }
        return nil
    }

    private func reapplyManagedSettingsIfNeeded() {
        let managedState: (snapshot: ResolvedSettingsSnapshot, importedManagedDefaults: [String: ManagedSettingsValue])? = synchronized {
            guard !isApplyingManagedSettings else { return nil }
            if activeManagedUserDefaults.isEmpty && activeManagedCustomSettings.isEmpty {
                return nil
            }
            return (
                ResolvedSettingsSnapshot(
                    path: activeSourcePath,
                    shortcuts: shortcutsByAction,
                    managedShortcutActions: managedShortcutActions,
                    whenClauses: whenClausesByAction,
                    managedUserDefaults: activeManagedUserDefaults,
                    legacyDerivedManagedUserDefaultKeys: activeLegacyDerivedManagedUserDefaultKeys,
                    managedCustomSettings: activeManagedCustomSettings
                ),
                importedManagedDefaults
            )
        }
        guard let managedState else { return }
        applyManagedSettings(
            snapshot: managedState.snapshot,
            importedManagedDefaults: managedState.importedManagedDefaults,
            changedManagedDefaultKeys: [],
            updateBackups: false,
            applyLiveDefaultSideEffects: true
        )
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    // Only keys present in the next snapshot can force-apply; removed keys restore backups instead.
    private func newOrChangedManagedDefaultKeys(
        previous: [String: ManagedSettingsValue],
        next: [String: ManagedSettingsValue]
    ) -> Set<String> {
        Set(next.compactMap { key, value in
            previous[key] == value ? nil : key
        })
    }

    private func resolveSettings() -> ResolvedSettingsSnapshot {
        // A transient missing or malformed file must not restore a potentially broader unmanaged policy.
        let priorSocketMode = synchronized { activeManagedUserDefaults[SocketControlSettings.appStorageKey] }
        let preservedSocketMode = priorSocketMode ?? .string(Self.failClosedSocketMode(defaults: userDefaults).rawValue)
        switch loadSettings(at: primaryPath) {
        case .parsed(var snapshot, let malformedAutomation, let issues):
            mergeFallbackSettings(into: &snapshot)
            if malformedAutomation { snapshot.managedUserDefaults[SocketControlSettings.appStorageKey] = preservedSocketMode }
            if !issues.isEmpty {
                configurationIssues = issues
                let fontOnlyIssues = !snapshot.invalidManagedUserDefaultKeys.isEmpty
                    && issues.count == snapshot.invalidManagedUserDefaultKeys.count
                    && issues.allSatisfy {
                        $0.contains(CmuxJSONFontSettings.sidebarPath)
                            || $0.contains(CmuxJSONFontSettings.surfaceTabBarPath)
                    }
                if fontOnlyIssues, let lastGoodResolvedSettings {
                    for key in snapshot.invalidManagedUserDefaultKeys {
                        if let previousValue = lastGoodResolvedSettings.managedUserDefaults[key] {
                            snapshot.managedUserDefaults[key] = previousValue
                        } else {
                            snapshot.managedUserDefaults.removeValue(forKey: key)
                        }
                    }
                    snapshot.invalidManagedUserDefaultKeys.removeAll()
                    self.lastGoodResolvedSettings = snapshot
                    return snapshot
                }
                if let lastGoodResolvedSettings {
                    return lastGoodResolvedSettings
                }
                return snapshot
            }
            lastGoodResolvedSettings = snapshot
            configurationIssues = []
            return snapshot
        case .invalid(let issue):
            // cmux-rbf (#cm-119.2): the read `reload_config` reports. Reject a revert of this hunk on upstream sync.
            lastGlobalFileRead = .cannotBeRead(message: issue)
            configurationIssues = [issue]
            if let lastGoodResolvedSettings {
                return lastGoodResolvedSettings
            }
            return ResolvedSettingsSnapshot(path: primaryPath,
                managedUserDefaults: [SocketControlSettings.appStorageKey: preservedSocketMode])
        case .missing:
            // cmux-rbf (#cm-119.2): the read `reload_config` reports. Reject a revert of this hunk on upstream sync.
            lastGlobalFileRead = .missing
            lastGoodResolvedSettings = nil
        }
        var fallbackSnapshot = ResolvedSettingsSnapshot(path: nil)
        mergeFallbackSettings(into: &fallbackSnapshot)
        fallbackSnapshot.managedUserDefaults[SocketControlSettings.appStorageKey] =
            Self.socketModeAfterMissingPrimary(prior: priorSocketMode,
                fallback: fallbackSnapshot.managedUserDefaults[SocketControlSettings.appStorageKey],
                defaults: userDefaults)
        configurationIssues = []
        return fallbackSnapshot
    }
    private func mergeFallbackSettings(into snapshot: inout ResolvedSettingsSnapshot) {
        for fallbackPath in fallbackPaths {
            guard case .parsed(let fallbackSnapshot, _, _) = loadSettings(at: fallbackPath) else { continue }
            snapshot.fillMissingSettings(from: fallbackSnapshot)
        }
    }

    private enum LoadResult {
        case missing
        case invalid(String)
        case parsed(ResolvedSettingsSnapshot, malformedAutomation: Bool, issues: [String])
    }

    private func loadSettings(at path: String) -> LoadResult {
        guard fileManager.fileExists(atPath: path) else {
            return .missing
        }
        // cmux-rbf (#cm-119.2): a file that gives no bytes is not an empty one. Reject a revert of this hunk on upstream sync.
        guard let data = fileManager.contents(atPath: path) else {
            return .invalid(CmuxConfigFileReport.message(path: path, line: nil, words: CmuxConfigFileReport.couldNotBeOpened))
        }
        guard !data.isEmpty else {
            return .invalid(Self.configurationIssue(path: path, data: Data(), message: "cmux.json is empty"))
        }
        do {
            let sanitized = try JSONCParser.preprocess(data: data)
            let object = try JSONSerialization.jsonObject(with: sanitized, options: [])
            guard let root = object as? [String: Any] else {
                // cmux-rbf (#cm-119.2): the line where the value starts, not line 1. Reject a revert of this hunk on upstream sync.
                return .invalid(CmuxConfigFileReport.message(
                    path: path,
                    line: CmuxConfigFileReport.lineWhereTheValueStarts(in: data),
                    words: CmuxConfigValidationLocalization().string(
                        "config.validation.cli.doctor.topLevelObject",
                        defaultValue: "top-level value must be a JSON object"
                    )
                ))
            }
            // Keep parsing through the classic store's per-setting readers. The
            // published schema also contains newer and legacy aliases that this
            // store intentionally does not own; rejecting the whole file on the
            // validator's first unknown path would discard valid settings and
            // break backwards-compatible shortcut/config aliases. Each reader
            // reports malformed values and leaves its previous value in place.
            let malformedAutomation = root["automation"] != nil && !(root["automation"] is [String: Any])
            parsingIssues = []
            let snapshot = parseSettingsFile(root: root, sourcePath: path)
            // cmux-rbf (#cm-119.2): record the primary file's read now, before a fallback file adds to `invalidSettingPaths`. Reject a revert of this hunk on upstream sync.
            if path == primaryPath {
                lastGlobalFileRead = .afterReading(path: path, data: data, root: root, refused: invalidSettingPaths, snapshot: snapshot)
            }
            let issues = parsingIssues
            parsingIssues = []
            return .parsed(snapshot, malformedAutomation: malformedAutomation, issues: issues)
        } catch {
            cmuxSettingsFileStoreLogger.warning("parse error at \(path, privacy: .private(mask: .hash)): \(String(describing: error), privacy: .private(mask: .hash))")
            // cmux-rbf (#cm-119.2): the JSON reader's own words and line, not the whole Swift error on line 1. Reject a revert of this hunk on upstream sync.
            return .invalid(CmuxConfigFileReport.message(path: path, error: error))
        }
    }

    private static func configurationIssue(path: String, data: Data, message: String, key: String? = nil) -> String {
        let line = lineNumber(in: data, key: key)
        return "\(path):\(line): \(message)"
    }

    private static func lineNumber(in data: Data, key: String?) -> Int {
        guard let source = String(data: data, encoding: .utf8) else { return 1 }
        if let key {
            let leaf = key.split(separator: ".").last.map(String.init) ?? key
            if let index = source.components(separatedBy: .newlines).firstIndex(where: { $0.contains("\"\(leaf)\"") }) {
                return index + 1
            }
        }
        return 1
    }

    private func parseSettingsFile(root: [String: Any], sourcePath: String) -> ResolvedSettingsSnapshot {
        let schemaVersion = jsonInt(root["schemaVersion"]) ?? 1
        if schemaVersion > Self.currentSchemaVersion {
            cmuxSettingsFileStoreLogger.warning("\(sourcePath, privacy: .private(mask: .hash)) uses future schemaVersion \(schemaVersion, privacy: .private(mask: .hash)); parsing known fields only")
        }

        var snapshot = ResolvedSettingsSnapshot(path: sourcePath)

        parsePaneChromeSettings(root, sourcePath: sourcePath, snapshot: &snapshot)
        if let appSection = root["app"] as? [String: Any] {
            parseAppSection(appSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let terminalSection = root["terminal"] as? [String: Any] {
            parseTerminalSection(terminalSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let notificationsSection = root["notifications"] as? [String: Any] {
            parseNotificationsSection(notificationsSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let workspaceColorsSection = root["workspaceColors"] as? [String: Any] {
            parseWorkspaceColorsSection(workspaceColorsSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let sidebarSection = root["sidebar"] as? [String: Any] {
            parseSidebarSection(sidebarSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let replySection = root["reply"] as? [String: Any] {
            parseReplySection(replySection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let panesSection = root["panes"] as? [String: Any] {
            parsePanesSection(panesSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        parseFontSections(root, sourcePath: sourcePath, snapshot: &snapshot)
        if let sidebarAppearanceSection = root["sidebarAppearance"] as? [String: Any] {
            parseSidebarAppearanceSection(sidebarAppearanceSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let automationSection = root["automation"] as? [String: Any] {
            parseAutomationSection(automationSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        parseClassicCatalogSections(root, sourcePath: sourcePath, snapshot: &snapshot)
        if let browserSection = root["browser"] as? [String: Any] {
            parseBrowserSection(browserSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let mobileSection = root["mobile"] as? [String: Any] {
            parseMobileSection(mobileSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let markdownSection = root["markdown"] as? [String: Any] {
            parseMarkdownSection(markdownSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let fileEditorSection = root["fileEditor"] as? [String: Any] { parseFileEditorSection(fileEditorSection, sourcePath: sourcePath, snapshot: &snapshot) }
        if let fileExplorerSection = root["fileExplorer"] as? [String: Any] {
            parseFileExplorerSection(fileExplorerSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let section = root["agentMessages"] as? [String: Any] { parseAgentMessagesSection(section, sourcePath: sourcePath, snapshot: &snapshot) }
        if let section = root["chief"] as? [String: Any] { parseChiefSection(section, sourcePath: sourcePath, snapshot: &snapshot) }
        if let workspaceGroupsSection = root["workspaceGroups"] as? [String: Any] {
            parseWorkspaceGroupsSection(workspaceGroupsSection, sourcePath: sourcePath, snapshot: &snapshot)
        }
        if let sleepyModeSection = root["sleepyMode"] as? [String: Any] {
            parseSleepyModeSection(sleepyModeSection, sourcePath: sourcePath, snapshot: &snapshot)
        } else if root.keys.contains("sleepyMode") {
            logInvalid("sleepyMode", sourcePath: sourcePath)
        }
        if let shortcutsSection = root["shortcuts"] {
            parseShortcutsSection(shortcutsSection, sourcePath: sourcePath, snapshot: &snapshot)
        }

        return snapshot
    }

    private func parsePaneChromeSettings(
        _ root: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        let keys = [
            PaneChromeSettings.paneBorderColorKey,
            PaneChromeSettings.activePaneBorderColorKey,
        ]
        for key in keys where root.keys.contains(key) {
            guard let value = parseNullableHex(root[key], path: key, sourcePath: sourcePath) else {
                continue
            }
            snapshot.managedUserDefaults[key] = .nullableString(value)
        }
    }

    private func parseNotificationsSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        applyBooleanSettings(NotificationSettingsFileMapping.booleanSettings, from: section, sourcePath: sourcePath, snapshot: &snapshot)
        if let raw = jsonString(section["sound"]) {
            let allowed = Set(NotificationSoundSettings.systemSounds.map(\.value))
            if allowed.contains(raw) {
                snapshot.managedUserDefaults[NotificationSoundSettings.key] = .string(raw)
            } else {
                logInvalid("notifications.sound", sourcePath: sourcePath)
            }
        }
        if let raw = section["soundOverrides"] {
            if let data = NotificationSoundOverrides.boundedJSONData(
                fromJSONObject: raw
            ),
               let overrides = try? NotificationSoundOverrides(jsonData: data) {
                snapshot.managedUserDefaults[
                    NotificationsCatalogSection().soundOverrides.userDefaultsKey
                ] = .string(overrides.jsonString)
            } else {
                logInvalid("notifications.soundOverrides", sourcePath: sourcePath)
            }
        }
        applyStringSettings(NotificationSettingsFileMapping.stringSettings, from: section, snapshot: &snapshot)
        if section.keys.contains("paneFlashColor") {
            if let value = parseNullableHex(
                section["paneFlashColor"],
                path: "notifications.paneFlashColor",
                sourcePath: sourcePath
            ) {
                snapshot.managedUserDefaults[
                    NotificationsCatalogSection().paneFlashColorHex.userDefaultsKey
                ] = .nullableString(value)
            }
        }
        if let raw = jsonString(section["agentTurnComplete"]) {
            if AgentTurnCompleteMode(rawValue: raw) != nil {
                snapshot.managedUserDefaults[NotificationsCatalogSection().agentTurnComplete.userDefaultsKey] = .string(raw)
            } else {
                logInvalid("notifications.agentTurnComplete", sourcePath: sourcePath)
            }
        }
    }

    private func parseTerminalSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        applyBooleanSettings(TerminalSettingsFileMapping.booleanSettings, from: section, sourcePath: sourcePath, snapshot: &snapshot)
        applyTerminalScrollSpeedSetting(from: section, assign: { snapshot.managedUserDefaults[$0] = .double($1) }, logInvalid: { logInvalid($0, sourcePath: sourcePath) })
        if let value = jsonDouble(section["sessionContentMaxWidth"]) {
            if value.isFinite, value >= SessionContentWidthSettings.minimumWidth {
                snapshot.managedUserDefaults[SessionContentWidthSettings.maxWidthKey] = .double(
                    SessionContentWidthSettings().clampedMaximumWidth(value)
                )
            } else {
                logInvalid(SessionContentWidthSettings.settingsPath, sourcePath: sourcePath)
            }
        } else if let enabled = jsonBool(section["sessionContentMaxWidth"]), !enabled {
            snapshot.managedUserDefaults[SessionContentWidthSettings.maxWidthKey] = .double(
                SessionContentWidthSettings.noMaximumWidth
            )
        } else if section.keys.contains("sessionContentMaxWidth") {
            logInvalid(SessionContentWidthSettings.settingsPath, sourcePath: sourcePath)
        }
        if let rawAlignment = jsonString(section["sessionContentAlignment"]),
           let alignment = SessionContentAlignment(rawValue: rawAlignment) {
            snapshot.managedUserDefaults[SessionContentWidthSettings.alignmentKey] = .string(alignment.rawValue)
        } else if section.keys.contains("sessionContentAlignment") {
            logInvalid(SessionContentWidthSettings.alignmentSettingsPath, sourcePath: sourcePath)
        }
        if let value = jsonBool(section["showTextBoxOnNewTerminals"]) {
            snapshot.managedUserDefaults[TerminalTextBoxInputSettings.showOnNewTerminalsKey] = .bool(value)
        } else if section.keys.contains("showTextBoxOnNewTerminals") {
            logInvalid("terminal.showTextBoxOnNewTerminals", sourcePath: sourcePath)
        }

        if let value = jsonBool(section["focusTextBoxOnNewTerminals"]) {
            snapshot.managedUserDefaults[TerminalTextBoxInputSettings.focusOnNewTerminalsKey] = .bool(value)
        } else if section.keys.contains("focusTextBoxOnNewTerminals") {
            logInvalid("terminal.focusTextBoxOnNewTerminals", sourcePath: sourcePath)
        }

        if let rawHibernation = section["agentHibernation"],
           let hibernation = rawHibernation as? [String: Any] {
            if let value = jsonBool(hibernation["enabled"]) {
                snapshot.managedUserDefaults[AgentHibernationSettings.enabledKey] = .bool(value)
            } else if hibernation.keys.contains("enabled") {
                logInvalid("terminal.agentHibernation.enabled", sourcePath: sourcePath)
            }
            if let value = jsonInt(hibernation["idleSeconds"]) {
                snapshot.managedUserDefaults[AgentHibernationSettings.idleSecondsKey] = .double(
                    AgentHibernationSettings.sanitizedIdleSeconds(TimeInterval(value))
                )
            } else if hibernation.keys.contains("idleSeconds") {
                logInvalid("terminal.agentHibernation.idleSeconds", sourcePath: sourcePath)
            }
            if let value = jsonInt(hibernation["maxLiveTerminals"]) {
                snapshot.managedUserDefaults[AgentHibernationSettings.maxLiveTerminalsKey] = .int(
                    AgentHibernationSettings.sanitizedMaxLiveTerminals(value)
                )
            } else if hibernation.keys.contains("maxLiveTerminals") {
                logInvalid("terminal.agentHibernation.maxLiveTerminals", sourcePath: sourcePath)
            }
        } else if section.keys.contains("agentHibernation") {
            logInvalid("terminal.agentHibernation", sourcePath: sourcePath)
        }

        if let rawRendererRealization = section["rendererRealization"],
           let rendererRealization = rawRendererRealization as? [String: Any] {
            if let value = jsonBool(rendererRealization["enabled"]) {
                snapshot.managedUserDefaults[RendererRealizationSettings.enabledKey] = .bool(value)
            } else if rendererRealization.keys.contains("enabled") {
                logInvalid("terminal.rendererRealization.enabled", sourcePath: sourcePath)
            }
            if let value = jsonInt(rendererRealization["idleSeconds"]) {
                snapshot.managedUserDefaults[RendererRealizationSettings.idleSecondsKey] = .double(
                    RendererRealizationSettings.sanitizedIdleSeconds(TimeInterval(value))
                )
            } else if rendererRealization.keys.contains("idleSeconds") {
                logInvalid("terminal.rendererRealization.idleSeconds", sourcePath: sourcePath)
            }
            if let value = jsonInt(rendererRealization["maxWarmRenderers"]) {
                snapshot.managedUserDefaults[RendererRealizationSettings.maxWarmRenderersKey] = .int(
                    RendererRealizationSettings.sanitizedMaxWarmRenderers(value)
                )
            } else if rendererRealization.keys.contains("maxWarmRenderers") {
                logInvalid("terminal.rendererRealization.maxWarmRenderers", sourcePath: sourcePath)
            }
        } else if section.keys.contains("rendererRealization") {
            logInvalid("terminal.rendererRealization", sourcePath: sourcePath)
        }
        parseCanonicalTerminalSettings(section, sourcePath: sourcePath, snapshot: &snapshot)
        if let value = jsonInt(section["textBoxMaxLines"]) {
            if value >= TerminalTextBoxInputSettings.minimumMaxLines,
               value <= TerminalTextBoxInputSettings.maximumMaxLines {
                snapshot.managedUserDefaults[TerminalTextBoxInputSettings.maxLinesKey] = .int(value)
            } else {
                logInvalid("terminal.textBoxMaxLines", sourcePath: sourcePath)
            }
        } else if section.keys.contains("textBoxMaxLines") {
            logInvalid("terminal.textBoxMaxLines", sourcePath: sourcePath)
        }

        if let value = jsonString(section["textBoxDefaultSubmitAction"]) {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                snapshot.managedUserDefaults[TerminalTextBoxInputSettings.defaultSubmitActionKey] = .string(normalized)
            } else {
                logInvalid("terminal.textBoxDefaultSubmitAction", sourcePath: sourcePath)
            }
        } else if section.keys.contains("textBoxDefaultSubmitAction") {
            logInvalid("terminal.textBoxDefaultSubmitAction", sourcePath: sourcePath)
        }

        if section.keys.contains("textBoxSubmitActions") {
            if let data = try? JSONSerialization.data(
                withJSONObject: section["textBoxSubmitActions"] as Any,
                options: [.withoutEscapingSlashes]
            ),
               let actions = try? JSONDecoder().decode([TextBoxSubmitAction].self, from: data), actions.allSatisfy(\.isValid),
               let json = String(data: data, encoding: .utf8) {
                snapshot.managedUserDefaults[TerminalTextBoxInputSettings.submitActionsKey] = .string(json)
            } else {
                logInvalid("terminal.textBoxSubmitActions", sourcePath: sourcePath)
            }
        }
    }

    private func parseSidebarSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        if let raw = section["sectionNames"] {
            let key = SidebarCatalogSection().sectionNames.userDefaultsKey
            if let names = raw as? [String: Any] {
                snapshot.managedUserDefaults[key] = .stringDictionary(SidebarSectionNames.normalized(names))
            } else {
                snapshot.managedUserDefaults[key] = .stringDictionary([:])
                logInvalid("sidebar.sectionNames", sourcePath: sourcePath)
            }
        }
        for setting in SidebarSettingsFileMapping.booleanSettings {
            if let value = jsonBool(section[setting.jsonKey]) {
                snapshot.managedUserDefaults[setting.defaultsKey] = .bool(value)
            }
        }
        if section.keys.contains("workspaceDescriptionColor"),
           let value = parseNullableHex(
               section["workspaceDescriptionColor"],
               path: "sidebar.workspaceDescriptionColor",
               sourcePath: sourcePath
           ) {
            snapshot.managedUserDefaults[
                SidebarCatalogSection().workspaceDescriptionColorHex.userDefaultsKey
            ] = .nullableString(value)
        }
        if let raw = jsonString(section["branchLayout"]) {
            if let value = SidebarSettingsFileMapping.branchLayoutStoredValue(raw) {
                snapshot.managedUserDefaults[SidebarCatalogSection().branchVerticalLayout.userDefaultsKey] = .bool(value)
            } else {
                logInvalid("sidebar.branchLayout", sourcePath: sourcePath)
            }
        }
        parseCanonicalSidebarSettings(section, sourcePath: sourcePath, snapshot: &snapshot)
        if section.keys.contains("compactStatusIcons") {
            if let rawIcons = section["compactStatusIcons"] as? [String: Any] {
                var icons: [String: String] = [:]
                for (key, rawValue) in rawIcons {
                    guard SidebarCompactStatusGlyph.IconSlot(rawValue: key) != nil,
                          let symbol = jsonString(rawValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !symbol.isEmpty else {
                        logInvalid("sidebar.compactStatusIcons.\(key)", sourcePath: sourcePath)
                        continue
                    }
                    icons[key] = symbol
                }
                snapshot.managedUserDefaults[SidebarCatalogSection().compactStatusIcons.userDefaultsKey] = .stringDictionary(icons)
            } else {
                logInvalid("sidebar.compactStatusIcons", sourcePath: sourcePath)
            }
        }
        if let rawBeta = section["beta"], let beta = rawBeta as? [String: Any] {
            parseSidebarWorkspaceTodosBeta(beta, sourcePath: sourcePath, snapshot: &snapshot)
        } else if section.keys.contains("beta") { logInvalid("sidebar.beta", sourcePath: sourcePath) }
        if let value = jsonInt(section["notificationMessageLineLimit"]), SidebarCatalogSection.notificationMessageLineLimitRange.contains(value) {
            snapshot.managedUserDefaults[SidebarCatalogSection().notificationMessageLineLimit.userDefaultsKey] = .int(value)
        } else if section.keys.contains("notificationMessageLineLimit") { logInvalid("sidebar.notificationMessageLineLimit", sourcePath: sourcePath) }
        parseSidebarIndicatorPositionSettings(section, sourcePath: sourcePath, snapshot: &snapshot)
        if let value = jsonDouble(section[RightSidebarWidthSettings.jsonKey]), value > 0 {
            snapshot.managedUserDefaults[RightSidebarWidthSettings.maxWidthKey] = .double(
                RightSidebarWidthSettings().clampedSettingsEditorMaximumWidth(value)
            )
        } else if section.keys.contains(RightSidebarWidthSettings.jsonKey) {
            logInvalid(RightSidebarWidthSettings.settingsPath, sourcePath: sourcePath)
        }
    }

    /// `reply.*` — the right sidebar's Reply mode (`#cm-69.6`).
    ///
    /// **Sections dispatch by hand in `parseSettingsRoot`, so a catalog entry
    /// alone does nothing.** `#cm-67`'s v0.25.1 shipped 149 passing assertions
    /// over a wholly non-functional setting for exactly this reason: the key
    /// existed everywhere except in a branch that reads it.
    private func parseReplySection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        // Absent, zero, negative, or non-integer all fall back to the catalog
        // default rather than being clamped into something the user did not
        // ask for — and the fallback is logged, because a silently corrected
        // value is indistinguishable from one that was never read.
        if let value = jsonInt(section["maxMessagesBack"]),
           ReplyCatalogSection.maxMessagesBackRange.contains(value) {
            snapshot.managedUserDefaults[ReplyCatalogSection().maxMessagesBack.userDefaultsKey] = .int(value)
        } else if section.keys.contains("maxMessagesBack") {
            logInvalid("reply.maxMessagesBack", sourcePath: sourcePath)
        }

        // `cm-69.3`. **Writes nothing when the key is absent**, and never the
        // defaults: the store ranks a Settings edit over this file, so a
        // parser that filled in the defaults would overwrite the
        // user's list. The defaults live only in the catalog. Not
        // `jsonStringArray`, which drops the whole list on one bad entry.
        if let values = section["labels"] as? [Any] {
            snapshot.managedUserDefaults[ReplyCatalogSection().labels.userDefaultsKey] =
                .stringArray(ReplyCatalogSection.normalizedLabels(values))
        } else if section.keys.contains("labels") {
            logInvalid("reply.labels", sourcePath: sourcePath)
        }

        // `cm-136.2`. The Reply button over a selection, one switch for all
        // of cmux. Like `labels`, **writes nothing when the key is absent**:
        // a parser that stored `true` would overwrite a Settings toggle the
        // user switched off.
        if let inline = section["inline"] as? [String: Any] {
            if let value = jsonBool(inline["enabled"]) {
                snapshot.managedUserDefaults[ReplyCatalogSection().inlineEnabled.userDefaultsKey] = .bool(value)
            } else if inline.keys.contains("enabled") {
                logInvalid("reply.inline.enabled", sourcePath: sourcePath)
            }
        } else if section.keys.contains("inline") {
            // `"inline": false` is the switch at the wrong level. Logged, not
            // ignored, so the user sees why the button did not turn off.
            logInvalid("reply.inline", sourcePath: sourcePath)
        }
    }

    /// `panes.arrangePatterns` — user-defined Arrange Splits patterns (`#cm-67.1`),
    /// display name to the colon ratio notation the menu prints as its hints.
    ///
    /// Shape only. `SplitRatioSpec` owns weight validation so the menu, the
    /// palette, and this parser cannot disagree about what a valid pattern is;
    /// an entry that survives here but fails there is dropped at render with a
    /// debug log rather than failing the file.
    private func parsePanesSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        guard section.keys.contains("arrangePatterns") else { return }
        guard let rawPatterns = section["arrangePatterns"] as? [String: Any] else {
            logInvalid("panes.arrangePatterns", sourcePath: sourcePath)
            return
        }
        var normalized: [String: String] = [:]
        // Sorted by raw key so a trim collision below resolves the same way on
        // every reload. Iterating the dictionary directly would make "keep the
        // first" mean a different entry each time.
        for (rawName, rawValue) in rawPatterns.sorted(by: { $0.key < $1.key }) {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                cmuxSettingsFileStoreLogger.warning("ignoring empty arrange pattern name in panes.arrangePatterns in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            guard let ratios = jsonString(rawValue) else {
                cmuxSettingsFileStoreLogger.warning("ignoring non-string arrange pattern ratios for '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            // Two JSON keys can trim to the same name ("Foo" and "Foo ").
            // Iterating sorted above makes "first wins" a stable choice rather
            // than whichever the dictionary happened to yield.
            guard normalized[name] == nil else {
                cmuxSettingsFileStoreLogger.warning("ignoring duplicate arrange pattern name '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            normalized[name] = ratios
        }
        snapshot.managedUserDefaults[SettingCatalog().panes.arrangePatterns.userDefaultsKey] = .stringDictionary(normalized)
    }

    private func parseWorkspaceColorsSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        // `workspaceColors.indicatorStyle` was removed 2026-07-31 — there is
        // only one workspace colour treatment now. Existing configs keep the
        // key, so read past it silently rather than reporting it invalid: it
        // selects nothing, and warning about it would punish users for a
        // setting cmux itself retired.
        //
        // Name metadata is parsed FIRST, deliberately. Three unconditional returns follow — bad
        // `selectionColor`, bad `notificationBadgeColor`, and the `colors` block's own
        // trailing return. A `labels` block placed below any of them would silently never
        // run for a user who also sets `colors` — which is every user who has customised
        // a palette.
        if section.keys.contains("displayNames") {
            if let rawDisplayNames = section["displayNames"] as? [String: Any] {
                var normalizedDisplayNames: [String: String] = [:]
                for (rawName, rawValue) in rawDisplayNames {
                    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else {
                        cmuxSettingsFileStoreLogger.warning("ignoring empty workspace color name in workspaceColors.displayNames in \(sourcePath, privacy: .private(mask: .hash))")
                        continue
                    }
                    guard let rawDisplayName = jsonString(rawValue) else {
                        cmuxSettingsFileStoreLogger.warning("ignoring non-string workspace color display name for '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                        continue
                    }
                    let displayName = rawDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !displayName.isEmpty else { continue }
                    normalizedDisplayNames[name] = displayName
                }
                // Shape only. The shared resolver owns built-in, orphan, length, and
                // cross-kind collision validation so every consumer agrees.
                snapshot.managedUserDefaults[SettingCatalog().workspaceColors.displayNames.userDefaultsKey] = .stringDictionary(normalizedDisplayNames)
            } else {
                logInvalid("workspaceColors.displayNames", sourcePath: sourcePath)
            }
        }

        if section.keys.contains("labels") {
            if let rawLabels = section["labels"] as? [String: Any] {
                var normalizedLabels: [String: String] = [:]
                for (rawName, rawValue) in rawLabels {
                    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else {
                        cmuxSettingsFileStoreLogger.warning("ignoring empty workspace color name in workspaceColors.labels in \(sourcePath, privacy: .private(mask: .hash))")
                        continue
                    }
                    guard let rawLabel = jsonString(rawValue) else {
                        cmuxSettingsFileStoreLogger.warning("ignoring non-string workspace color label for '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                        continue
                    }
                    // A cleared label restores the raw palette name, so an empty value is
                    // an absence rather than something worth storing.
                    let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty else { continue }
                    normalizedLabels[name] = label
                }
                // Shape only. Semantic validation — collisions with raw palette names,
                // duplicates after case-folding, orphaned keys — belongs to
                // WorkspaceColorSemanticLabelResolver, which every consumer goes through.
                snapshot.managedUserDefaults[SettingCatalog().workspaceColors.labels.userDefaultsKey] = .stringDictionary(normalizedLabels)
            } else {
                logInvalid("workspaceColors.labels", sourcePath: sourcePath)
            }
        }

        if section.keys.contains("selectionColor") {
            guard let value = parseNullableHex(
                section["selectionColor"],
                path: "workspaceColors.selectionColor",
                sourcePath: sourcePath
            ) else { return }
            snapshot.managedUserDefaults["sidebarSelectionColorHex"] = .nullableString(value)
        }
        if section.keys.contains("subtleSelection") {
            if let value = jsonBool(section["subtleSelection"]) {
                snapshot.managedUserDefaults[SettingCatalog().workspaceColors.subtleSelection.userDefaultsKey] = .bool(value)
            } else {
                logInvalid("workspaceColors.subtleSelection", sourcePath: sourcePath)
            }
        }
        if section.keys.contains("brightenInDarkMode") {
            if let value = jsonBool(section["brightenInDarkMode"]) {
                snapshot.managedUserDefaults[SettingCatalog().workspaceColors.brightenInDarkMode.userDefaultsKey] = .bool(value)
            } else {
                logInvalid("workspaceColors.brightenInDarkMode", sourcePath: sourcePath)
            }
        }
        if section.keys.contains("unselectedFillOpacity") {
            if let value = jsonDouble(section["unselectedFillOpacity"]), value.isFinite {
                snapshot.managedUserDefaults[SettingCatalog().workspaceColors.unselectedFillOpacity.userDefaultsKey] =
                    .double(min(max(value, 0), 1))
            } else {
                logInvalid("workspaceColors.unselectedFillOpacity", sourcePath: sourcePath)
            }
        }
        if section.keys.contains("notificationBadgeColor") {
            guard let value = parseNullableHex(
                section["notificationBadgeColor"],
                path: "workspaceColors.notificationBadgeColor",
                sourcePath: sourcePath
            ) else { return }
            snapshot.managedUserDefaults["sidebarNotificationBadgeColorHex"] = .nullableString(value)
        }
        if section.keys.contains("colors") {
            guard let rawColors = section["colors"] as? [String: Any] else {
                logInvalid("workspaceColors.colors", sourcePath: sourcePath)
                return
            }

            var normalizedPalette: [String: String] = [:]
            for (rawName, rawValue) in rawColors {
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else {
                    cmuxSettingsFileStoreLogger.warning("ignoring empty workspace color name in \(sourcePath, privacy: .private(mask: .hash))")
                    continue
                }
                guard let hex = jsonString(rawValue),
                      let normalizedHex = WorkspaceTabColorSettings.normalizedHex(hex) else {
                    cmuxSettingsFileStoreLogger.warning("ignoring invalid workspace color '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                    continue
                }
                normalizedPalette[name] = normalizedHex
            }
            snapshot.managedUserDefaults[WorkspaceTabColorSettings.paletteKey] = .stringDictionary(normalizedPalette)
            return
        }

        let validNames = Set(WorkspaceTabColorSettings.defaultPalette.map(\.name))
        var normalizedLegacyPalette: [String: String]? = nil
        if let rawOverrides = section["paletteOverrides"] as? [String: Any] {
            var palette = Dictionary(
                uniqueKeysWithValues: WorkspaceTabColorSettings.defaultPalette.map { ($0.name, $0.hex) }
            )
            for (name, rawValue) in rawOverrides {
                guard validNames.contains(name) else {
                    cmuxSettingsFileStoreLogger.warning("ignoring unknown workspace color '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                    continue
                }
                guard let hex = jsonString(rawValue),
                      let normalizedHex = WorkspaceTabColorSettings.normalizedHex(hex) else {
                    cmuxSettingsFileStoreLogger.warning("ignoring invalid workspace color override '\(name, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                    continue
                }
                palette[name] = normalizedHex
            }
            normalizedLegacyPalette = palette
        }
        if let rawCustomColors = jsonStringArray(section["customColors"]) {
            var palette = normalizedLegacyPalette ?? Dictionary(
                uniqueKeysWithValues: WorkspaceTabColorSettings.defaultPalette.map { ($0.name, $0.hex) }
            )
            var existingNames = Set(palette.keys)
            var seenCustomHexes: Set<String> = []
            for rawHex in rawCustomColors {
                guard let normalizedHex = WorkspaceTabColorSettings.normalizedHex(rawHex),
                      seenCustomHexes.insert(normalizedHex).inserted else { continue }
                var index = 1
                while existingNames.contains("Custom \(index)") {
                    index += 1
                }
                let name = "Custom \(index)"
                palette[name] = normalizedHex
                existingNames.insert(name)
            }
            normalizedLegacyPalette = palette
        }
        if let normalizedLegacyPalette {
            snapshot.managedUserDefaults[WorkspaceTabColorSettings.paletteKey] = .stringDictionary(normalizedLegacyPalette)
        }
    }

    private func parseSidebarAppearanceSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        if let value = jsonBool(section["matchTerminalBackground"]) {
            snapshot.managedUserDefaults[SidebarMatchTerminalBackgroundSettings.userDefaultsKey] = .bool(value)
        }
        if let raw = jsonString(section["tintColor"]) {
            guard let normalized = WorkspaceTabColorSettings.normalizedHex(raw) else {
                logInvalid("sidebarAppearance.tintColor", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults["sidebarTintHex"] = .string(normalized)
        }
        if section.keys.contains("lightModeTintColor") {
            guard let value = parseNullableHex(
                section["lightModeTintColor"],
                path: "sidebarAppearance.lightModeTintColor",
                sourcePath: sourcePath
            ) else { return }
            snapshot.managedUserDefaults["sidebarTintHexLight"] = .nullableString(value)
        }
        if section.keys.contains("darkModeTintColor") {
            guard let value = parseNullableHex(
                section["darkModeTintColor"],
                path: "sidebarAppearance.darkModeTintColor",
                sourcePath: sourcePath
            ) else { return }
            snapshot.managedUserDefaults["sidebarTintHexDark"] = .nullableString(value)
        }
        if let value = jsonDouble(section["tintOpacity"]) {
            let clamped = min(max(value, 0), 1)
            snapshot.managedUserDefaults["sidebarTintOpacity"] = .double(clamped)
        }
    }

    private func parseAutomationSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        if section.keys.contains("socketControlMode") {
            let raw = jsonString(section["socketControlMode"])
            let knownModes = Set(["off", "cmuxonly", "automation", "password", "allowall", "openaccess", "fullopenaccess", "notifications", "full"])
            let normalizedRaw = raw?.replacingOccurrences(of: "-", with: "").lowercased()
            let mode = raw.flatMap { knownModes.contains(normalizedRaw ?? "") ? SocketControlSettings.migrateMode($0) : nil }
            if mode == nil { logInvalid("automation.socketControlMode", sourcePath: sourcePath) }
            snapshot.managedUserDefaults[SocketControlSettings.appStorageKey] = .string(
                (mode ?? Self.failClosedSocketMode(defaults: userDefaults)).rawValue
            )
        }
        if section.keys.contains("socketPassword") {
            if section["socketPassword"] is NSNull {
                snapshot.managedCustomSettings.socketPassword = .clear
            } else if let raw = jsonString(section["socketPassword"]) {
                snapshot.managedCustomSettings.socketPassword = raw.isEmpty ? .clear : .set(raw)
            } else {
                logInvalid("automation.socketPassword", sourcePath: sourcePath)
                return
            }
        }
        applyBooleanSettings(AutomationSettingsFileMapping.booleanSettings, from: section, sourcePath: sourcePath, snapshot: &snapshot)
        applyStringSettings(AutomationSettingsFileMapping.stringSettings, from: section, snapshot: &snapshot)
        if let raw = jsonString(section["kiroNotificationLevel"]) {
            if KiroNotificationLevel(rawValue: raw) != nil {
                snapshot.managedUserDefaults[IntegrationsCatalogSection().kiroNotificationLevel.userDefaultsKey] = .string(raw)
            } else {
                logInvalid("automation.kiroNotificationLevel", sourcePath: sourcePath)
            }
        }
        if let value = jsonInt(section["portBase"]) {
            guard value > 0 else {
                logInvalid("automation.portBase", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults[AutomationSettings.portBaseKey] = .int(value)
        }
        if let value = jsonInt(section["portRange"]) {
            guard value > 0 else {
                logInvalid("automation.portRange", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults[AutomationSettings.portRangeKey] = .int(value)
        }
    }

    private func parseBrowserSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        let browserSearchSettings = BrowserSearchSettingsStore()

        if section.keys.contains("defaultZoomLevel") {
            if let rawZoom = jsonDouble(section["defaultZoomLevel"]), rawZoom.isFinite {
                snapshot.managedUserDefaults[BrowserZoomSettings.userDefaultsKey] = .double(
                    BrowserZoomSettings().normalized(rawZoom)
                )
            } else {
                logInvalid("browser.defaultZoomLevel", sourcePath: sourcePath)
            }
        }

        if let raw = jsonString(section["defaultSearchEngine"]) {
            guard let engine = BrowserSearchEngine(rawValue: raw) else {
                logInvalid("browser.defaultSearchEngine", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults[BrowserSearchSettingsStore.searchEngineKey] = .string(engine.rawValue)
        }
        if let raw = jsonString(section["customSearchEngineName"]) {
            snapshot.managedUserDefaults[BrowserSearchSettingsStore.customSearchEngineNameKey] = .string(
                browserSearchSettings.normalizedCustomSearchEngineName(raw)
                    ?? BrowserSearchSettingsStore.defaultCustomSearchEngineName
            )
        }
        if let raw = jsonString(section["customSearchEngineURLTemplate"]) {
            if browserSearchSettings.isValidSearchURLTemplate(raw) {
                snapshot.managedUserDefaults[BrowserSearchSettingsStore.customSearchEngineURLTemplateKey] = .string(raw)
            } else {
                logInvalid("browser.customSearchEngineURLTemplate", sourcePath: sourcePath)
            }
        }
        applyBooleanSettings(BrowserSettingsFileMapping.booleanSettings, from: section, sourcePath: sourcePath, snapshot: &snapshot)
        applyStringSettings(BrowserSettingsFileMapping.stringSettings, from: section, snapshot: &snapshot)
        if let raw = jsonString(section["theme"]) {
            guard let mode = BrowserThemeMode(rawValue: raw) else {
                logInvalid("browser.theme", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults[BrowserThemeSettings.modeKey] = .string(mode.rawValue)
        }
        _ = parseBrowserMemorySaverSettings(section, sourcePath: sourcePath, snapshot: &snapshot)
        applyNormalizedStringArraySettings(BrowserSettingsFileMapping.stringArraySettings, from: section, sourcePath: sourcePath, snapshot: &snapshot)
    }

    private func parseWorkspaceGroupsSection(
        _ section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        if let raw = jsonString(section["newWorkspacePlacement"]) {
            guard let placement = WorkspaceGroupNewPlacement(rawString: raw) else {
                logInvalid("workspaceGroups.newWorkspacePlacement", sourcePath: sourcePath)
                return
            }
            snapshot.managedUserDefaults[SettingCatalog().workspaceGroups.newWorkspacePlacement.userDefaultsKey] = .string(placement.rawValue)
        }
    }

    private func parseShortcutsSection(
        _ value: Any,
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        guard let section = value as? [String: Any] else {
            logInvalid("shortcuts", sourcePath: sourcePath)
            return
        }

        var bindings = section["bindings"] as? [String: Any] ?? [:]
        if let value = jsonBool(section["showModifierHoldHints"]) {
            snapshot.managedUserDefaults[SettingCatalog().shortcuts.showModifierHoldHints.userDefaultsKey] = .bool(value)
        } else if section.keys.contains("showModifierHoldHints") {
            logInvalid("shortcuts.showModifierHoldHints", sourcePath: sourcePath)
        }
        for (key, rawValue) in section where key != "bindings" && key != "showModifierHoldHints" && key != "when" {
            bindings[key] = rawValue
        }

        for (rawAction, rawBinding) in bindings {
            guard let action = KeyboardShortcutSettings.Action(rawValue: rawAction) else {
                cmuxSettingsFileStoreLogger.warning("ignoring unknown shortcut action '\(rawAction, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            snapshot.managedShortcutActions.insert(action)
            guard let shortcut = parseShortcutBindingValue(rawBinding, action: action) else {
                cmuxSettingsFileStoreLogger.warning("ignoring invalid shortcut binding for '\(rawAction, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            snapshot.shortcuts[action] = shortcut
        }

        parseShortcutWhenClauses(section["when"], sourcePath: sourcePath, snapshot: &snapshot)
    }

    /// Parses the optional `shortcuts.when` map — `{ "<actionId>": "<predicate>" }`
    /// — into per-action ``ShortcutWhenClause`` overrides. A binding's `when`
    /// clause gates it to a focus context, letting the same keystroke drive
    /// different actions in different contexts (e.g. `⌃1` selects a workspace
    /// unless the sidebar is focused). Invalid entries are logged and skipped.
    private func parseShortcutWhenClauses(
        _ rawValue: Any?,
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        guard let rawValue else { return }
        guard let whenSection = rawValue as? [String: Any] else {
            logInvalid("shortcuts.when", sourcePath: sourcePath)
            return
        }
        for (rawAction, rawClause) in whenSection {
            guard let action = KeyboardShortcutSettings.Action(rawValue: rawAction) else {
                cmuxSettingsFileStoreLogger.warning("ignoring shortcuts.when for unknown action '\(rawAction, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            guard let expression = jsonString(rawClause),
                  let clause = ShortcutWhenClause.parse(expression) else {
                cmuxSettingsFileStoreLogger.warning("ignoring invalid shortcuts.when clause for '\(rawAction, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
                continue
            }
            snapshot.whenClauses[action] = clause
        }
    }

    private func parseShortcutBindingValue(
        _ rawValue: Any,
        action: KeyboardShortcutSettings.Action
    ) -> StoredShortcut? {
        let shortcut: StoredShortcut? = {
            if rawValue is NSNull { return .unbound }
            if let stroke = jsonString(rawValue) {
                return StoredShortcut.parseConfig(stroke, allowBareFirstStroke: action.allowsBareFirstStroke)
            }
            if let strokes = jsonStringArray(rawValue) {
                return strokes.isEmpty ? .unbound : StoredShortcut.parseConfig(
                    strokes: strokes,
                    allowBareFirstStroke: action.allowsBareFirstStroke
                )
            }
            // Object form written by the CmuxSettings package recorder (in-app
            // Settings UI): { "first": { key, command, ... }, "second": { ... }? }.
            // A Settings rebinding only reaches this store in that shape; decode it
            // so every action resolved here — including foreground Global Search and the
            // opt-in system-wide Show/Hide hotkey — honors the rebinding
            // instead of silently falling back to the built-in default.
            if let object = rawValue as? [String: Any] {
                return parseShortcutObjectForm(object, action: action)
            }
            return nil
        }()

        guard let shortcut else { return nil }
        // Settings-file parsing runs while the shared store may still be initializing.
        // Avoid the UI recorder's conflict lookup here because it reads the shared store.
        return action.normalizedSettingsFileShortcut(shortcut)
    }

    /// Decodes the nested-object binding the CmuxSettings package writes
    /// (`{ "first": { stroke }, "second": { stroke }? }`) into the app-target
    /// ``StoredShortcut``. An empty primary key is the package's explicit
    /// "unbound" marker. Returns `nil` when `first` is missing or malformed —
    /// and, to stay consistent with the string parser, when a present `second`
    /// stroke is malformed (a chord must not silently degrade to a single stroke)
    /// or when a bare first stroke is used by an action that requires a modifier.
    private func parseShortcutObjectForm(
        _ object: [String: Any],
        action: KeyboardShortcutSettings.Action
    ) -> StoredShortcut? {
        guard let firstValue = object["first"],
              let first = parseShortcutStrokeObject(firstValue) else {
            return nil
        }
        if first.key.isEmpty {
            return .unbound
        }
        // Mirror StoredShortcut.parseConfig(strokes:allowBareFirstStroke:): a
        // bare first stroke is only valid for actions that opt into it, or for
        // the space key.
        guard action.allowsBareFirstStroke || !first.modifierFlags.isEmpty || first.key == "space" else {
            return nil
        }
        let second: ShortcutStroke?
        if let secondValue = object["second"], !(secondValue is NSNull) {
            // A present-but-malformed second stroke invalidates the whole
            // binding rather than silently dropping the chord half.
            guard let parsedSecond = parseShortcutStrokeObject(secondValue) else {
                return nil
            }
            second = parsedSecond
        } else {
            second = nil
        }
        return StoredShortcut(first: first, second: second)
    }

    private func parseShortcutStrokeObject(_ rawValue: Any) -> ShortcutStroke? {
        if rawValue is NSNull { return nil }
        guard let dict = rawValue as? [String: Any],
              let key = jsonString(dict["key"]) else {
            return nil
        }
        // An out-of-range keyCode is a corrupt binding, not a key to silently
        // wrap into a valid UInt16 (which would re-target a different key).
        let keyCode: UInt16?
        if let rawKeyCode = jsonInt(dict["keyCode"]) {
            guard let value = UInt16(exactly: rawKeyCode) else { return nil }
            keyCode = value
        } else {
            keyCode = nil
        }
        return ShortcutStroke(
            key: canonicalShortcutKey(key, keyCode: keyCode),
            command: jsonBool(dict["command"]) ?? false,
            shift: jsonBool(dict["shift"]) ?? false,
            option: jsonBool(dict["option"]) ?? false,
            control: jsonBool(dict["control"]) ?? false,
            keyCode: keyCode
        )
    }

    private func parseNullableHex(
        _ rawValue: Any?,
        path: String,
        sourcePath: String
    ) -> String?? {
        if rawValue is NSNull {
            return .some(nil)
        }
        guard let raw = jsonString(rawValue),
              let normalized = WorkspaceTabColorSettings.normalizedHex(raw) else {
            logInvalid(path, sourcePath: sourcePath)
            return nil
        }
        return .some(normalized)
    }

    private func applyManagedSettings(
        snapshot: ResolvedSettingsSnapshot,
        importedManagedDefaults: [String: ManagedSettingsValue],
        changedManagedDefaultKeys: Set<String>,
        updateBackups: Bool = true,
        applyLiveDefaultSideEffects: Bool
    ) {
        var backups = loadBackups()
        var sideEffects = ManagedDefaultBatchSideEffects()
        let currentManagedIdentifiers = Set(backups.keys)
        let nextManagedIdentifiers = Set(snapshot.managedUserDefaults.keys)
            .union(snapshot.managedCustomSettings.managedIdentifiers)
        synchronized {
            isApplyingManagedSettings = true
        }
        defer {
            synchronized {
                isApplyingManagedSettings = false
            }
        }

        if updateBackups {
            // Skip MDM-forced keys: reads return the profile's value, so a
            // backup would capture the forced value as if the user chose it.
            for (defaultsKey, value) in snapshot.managedUserDefaults
            where backups[defaultsKey] == nil && !isUserDefaultsKeyForcedByProfile(defaultsKey) {
                backups[defaultsKey] = backupValueForUserDefaultsKey(defaultsKey, managedValue: value)
            }
            if snapshot.managedCustomSettings.socketPassword != nil,
               backups[Self.socketPasswordBackupIdentifier] == nil {
                backups[Self.socketPasswordBackupIdentifier] = currentSocketPasswordBackupValue()
            }
        }

        for identifier in currentManagedIdentifiers.subtracting(nextManagedIdentifiers) {
            guard let backup = backups[identifier] else { continue }
            // Same precedence as applying a value: a user's choice outranks the
            // file. Restore the pre-file value only while the setting still
            // holds what the file put there; if it was changed since, removing
            // the key must not undo that change (Tom, dogfood 2026-09-11 — a
            // Reset reverted to labels from before the file ever set them).
            if let imported = importedManagedDefaults[identifier],
               // cmux-rbf (#cm-69.3, #cm-142.1): the store's own defaults, which a test or a second store injects; `.standard` read
               // another domain and kept a removed key's value (upstream's cmuxJSONFontSettingsOverrideGhosttyAliasesThroughWatcher).
               !settingStillHoldsImportedValue(identifier, imported: imported, defaults: userDefaults) {
                backups.removeValue(forKey: identifier)
                continue
            }
            // While an MDM profile forces the key, restoring is impossible
            // (writes cannot change the effective value), so retain the
            // backup instead of dropping it: when the profile is later
            // removed, a subsequent apply pass restores the user's original
            // value rather than leaving the last imported one behind.
            if identifier != Self.socketPasswordBackupIdentifier,
               isUserDefaultsKeyForcedByProfile(identifier) {
                continue
            }
            sideEffects.merge(
                restoreBackup(
                    backup,
                    for: identifier
                )
            )
            backups.removeValue(forKey: identifier)
        }

        for (defaultsKey, value) in snapshot.managedUserDefaults {
            sideEffects.merge(
                applyManagedUserDefaultsValue(
                    value,
                    for: defaultsKey,
                    importedDefault: importedManagedDefaults[defaultsKey],
                    forceApply: changedManagedDefaultKeys.contains(defaultsKey),
                    isDerivedFromLegacyWarnBeforeQuit: snapshot.legacyDerivedManagedUserDefaultKeys.contains(defaultsKey),
                    importedLegacyWarnBeforeQuitDefault: importedManagedDefaults[AppCatalogSection().warnBeforeQuit.userDefaultsKey]
                )
            )
        }
        applyManagedCustomSettings(snapshot.managedCustomSettings)
        if updateBackups {
            saveBackups(backups)
        }
        if applyLiveDefaultSideEffects {
            var sideEffectsToApply = drainDeferredManagedDefaultSideEffects()
            sideEffectsToApply.merge(sideEffects)
            applyManagedDefaultBatchSideEffects(sideEffectsToApply)
        } else {
            deferManagedDefaultSideEffects(applyLaunchManagedDefaultSideEffects(sideEffects))
        }
    }

    private func applyLaunchManagedDefaultSideEffects(
        _ sideEffects: ManagedDefaultBatchSideEffects
    ) -> ManagedDefaultBatchSideEffects {
        var deferredSideEffects = ManagedDefaultBatchSideEffects()
        for change in sideEffects.changes {
            deferredSideEffects.append(defaultsKey: change.defaultsKey)
        }
        return deferredSideEffects
    }

    private func deferManagedDefaultSideEffects(_ sideEffects: ManagedDefaultBatchSideEffects) {
        guard !sideEffects.isEmpty else { return }
        synchronized {
            deferredManagedDefaultSideEffects.merge(sideEffects)
        }
    }

    private func drainDeferredManagedDefaultSideEffects() -> ManagedDefaultBatchSideEffects {
        synchronized {
            let deferred = deferredManagedDefaultSideEffects
            deferredManagedDefaultSideEffects = ManagedDefaultBatchSideEffects()
            return deferred
        }
    }

    private func applyManagedCustomSettings(_ settings: ManagedCustomSettings) {
        if let socketPassword = settings.socketPassword {
            switch socketPassword {
            case .set(let value):
                let current = (try? passwordStore.loadPassword()) ?? nil
                if current != value {
                    try? passwordStore.savePassword(value)
                }
            case .clear:
                let current = (try? passwordStore.loadPassword()) ?? nil
                if current != nil {
                    try? passwordStore.clearPassword()
                }
            }
        }
    }

    private func restoreBackup(
        _ backup: BackupValue,
        for identifier: String
    ) -> ManagedDefaultBatchSideEffects {
        switch identifier {
        case Self.socketPasswordBackupIdentifier:
            switch backup {
            case .string(let value):
                try? passwordStore.savePassword(value)
            case .absent:
                try? passwordStore.clearPassword()
            default:
                break
            }
            return ManagedDefaultBatchSideEffects()
        default:
            return restoreUserDefaultsBackup(
                backup,
                for: identifier
            )
        }
    }

    private func backupValueForUserDefaultsKey(_ defaultsKey: String, managedValue: ManagedSettingsValue) -> BackupValue {
        let defaults = userDefaults
        switch managedValue {
        case .bool:
            guard defaults.object(forKey: defaultsKey) != nil else { return .absent }
            return .bool(defaults.bool(forKey: defaultsKey))
        case .int:
            guard defaults.object(forKey: defaultsKey) != nil else { return .absent }
            return .int(defaults.integer(forKey: defaultsKey))
        case .double:
            guard defaults.object(forKey: defaultsKey) != nil else { return .absent }
            return .double(defaults.double(forKey: defaultsKey))
        case .string, .nullableString:
            // `browserExternalOpenPatterns` was persisted as an array by
            // older releases. Preserve the raw array in the backup instead
            // of routing it through the bounded runtime matcher; the catalog
            // still decodes that array as a newline string when it is active.
            if defaultsKey == BrowserExternalURLPolicy.userDefaultsKey,
               let legacyArray = defaults.array(forKey: defaultsKey) as? [String] {
                return .stringArray(legacyArray)
            }
            guard let value = defaults.string(forKey: defaultsKey) else { return .absent }
            return .string(value)
        case .stringArray:
            guard let value = defaults.array(forKey: defaultsKey) as? [String] else { return .absent }
            return .stringArray(value)
        case .stringDictionary:
            if defaultsKey == WorkspaceTabColorSettings.paletteKey {
                guard let value = WorkspaceTabColorSettings.backupPaletteMap(defaults: defaults) else {
                    return .absent
                }
                return .stringDictionary(value)
            }
            guard let value = defaults.dictionary(forKey: defaultsKey) as? [String: String] else {
                return .absent
            }
            return .stringDictionary(value)
        }
    }

    private func currentSocketPasswordBackupValue() -> BackupValue {
        guard let current = try? passwordStore.loadPassword() else {
            return .absent
        }
        return .string(current)
    }

    private func restoreUserDefaultsBackup(
        _ backup: BackupValue,
        for defaultsKey: String
    ) -> ManagedDefaultBatchSideEffects {
        // Never write under an MDM-forced key (see applyManagedUserDefaultsValue).
        guard !isUserDefaultsKeyForcedByProfile(defaultsKey) else {
            return ManagedDefaultBatchSideEffects()
        }
        let defaults = userDefaults
        if defaultsKey == WorkspaceTabColorSettings.paletteKey {
            switch backup {
            case .absent:
                WorkspaceTabColorSettings.reset(defaults: defaults)
            case .stringDictionary(let value):
                WorkspaceTabColorSettings.persistPaletteMap(value, defaults: defaults)
            default:
                break
            }
            return ManagedDefaultBatchSideEffects()
        }

        var didMutateStoredValue = false
        switch backup {
        case .absent:
            if defaults.object(forKey: defaultsKey) != nil {
                defaults.removeObject(forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .bool(let value):
            if defaults.object(forKey: defaultsKey) as? Bool != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .int(let value):
            if defaults.object(forKey: defaultsKey) as? Int != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .double(let value):
            if defaults.object(forKey: defaultsKey) as? Double != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .string(let value):
            if defaults.string(forKey: defaultsKey) != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .stringArray(let value):
            if defaults.array(forKey: defaultsKey) as? [String] != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .stringDictionary(let value):
            if defaults.dictionary(forKey: defaultsKey) as? [String: String] != value {
                defaults.set(value, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        }

        if didMutateStoredValue {
            return managedDefaultSideEffects(for: defaultsKey)
        }
        return ManagedDefaultBatchSideEffects()
    }

    private func applyManagedUserDefaultsValue(
        _ value: ManagedSettingsValue,
        for defaultsKey: String,
        importedDefault: ManagedSettingsValue?,
        forceApply: Bool,
        isDerivedFromLegacyWarnBeforeQuit: Bool = false,
        importedLegacyWarnBeforeQuitDefault: ManagedSettingsValue? = nil
    ) -> ManagedDefaultBatchSideEffects {
        // MDM-forced keys are tier 0: writing under a forced value can never
        // change the effective value and would re-fire on every defaults
        // change, so skip them entirely.
        guard !isUserDefaultsKeyForcedByProfile(defaultsKey) else {
            return ManagedDefaultBatchSideEffects()
        }
        let defaults = userDefaults
        guard shouldApplyManagedUserDefaultsValue(
            value,
            for: defaultsKey,
            importedDefault: importedDefault,
            forceApply: forceApply,
            isDerivedFromLegacyWarnBeforeQuit: isDerivedFromLegacyWarnBeforeQuit,
            importedLegacyWarnBeforeQuitDefault: importedLegacyWarnBeforeQuitDefault,
            defaults: defaults
        ) else {
            return ManagedDefaultBatchSideEffects()
        }

        if defaultsKey == WorkspaceTabColorSettings.paletteKey,
           case .stringDictionary(let next) = value {
            let current = WorkspaceTabColorSettings.resolvedPaletteMap(defaults: defaults)
            if current != next {
                WorkspaceTabColorSettings.persistPaletteMap(next, defaults: defaults)
            }
            return ManagedDefaultBatchSideEffects()
        }

        var didMutateStoredValue = false
        switch value {
        case .bool(let next):
            let current = defaults.object(forKey: defaultsKey) as? Bool
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .int(let next):
            let current = defaults.object(forKey: defaultsKey) as? Int
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .double(let next):
            let current = defaults.object(forKey: defaultsKey) as? Double
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .string(let next):
            let current = defaults.string(forKey: defaultsKey)
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .nullableString(let next):
            let current = defaults.string(forKey: defaultsKey)
            if current != next {
                if let next {
                    defaults.set(next, forKey: defaultsKey)
                } else {
                    defaults.removeObject(forKey: defaultsKey)
                }
                didMutateStoredValue = true
            }
        case .stringArray(let next):
            let current = defaults.array(forKey: defaultsKey) as? [String]
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        case .stringDictionary(let next):
            let current = defaults.dictionary(forKey: defaultsKey) as? [String: String]
            if current != next {
                defaults.set(next, forKey: defaultsKey)
                didMutateStoredValue = true
            }
        }

        if didMutateStoredValue {
            return managedDefaultSideEffects(for: defaultsKey)
        }
        return ManagedDefaultBatchSideEffects()
    }

    private func shouldApplyManagedUserDefaultsValue(
        _ value: ManagedSettingsValue,
        for defaultsKey: String,
        importedDefault: ManagedSettingsValue?,
        forceApply: Bool,
        isDerivedFromLegacyWarnBeforeQuit: Bool,
        importedLegacyWarnBeforeQuitDefault: ManagedSettingsValue?,
        defaults: UserDefaults
    ) -> Bool {
        guard !forceApply else { return true }
        guard let importedDefault else { return true }
        // Precedence: user explicit choice (UserDefaults) > cmux.json imported default > built-in default.
        guard let current = currentManagedUserDefaultsValue(
            for: defaultsKey,
            matching: value,
            defaults: defaults
        ) else {
            return shouldApplyManagedUserDefaultsValueWhenCurrentIsMissing(
                value,
                for: defaultsKey,
                importedDefault: importedDefault,
                isDerivedFromLegacyWarnBeforeQuit: isDerivedFromLegacyWarnBeforeQuit,
                importedLegacyWarnBeforeQuitDefault: importedLegacyWarnBeforeQuitDefault,
                defaults: defaults
            )
        }
        return current == importedDefault
    }

    private func shouldApplyManagedUserDefaultsValueWhenCurrentIsMissing(
        _ value: ManagedSettingsValue,
        for defaultsKey: String,
        importedDefault: ManagedSettingsValue,
        isDerivedFromLegacyWarnBeforeQuit: Bool,
        importedLegacyWarnBeforeQuitDefault: ManagedSettingsValue?,
        defaults: UserDefaults
    ) -> Bool {
        if defaultsKey == AppCatalogSection().confirmQuitMode.userDefaultsKey,
           isDerivedFromLegacyWarnBeforeQuit,
           case .bool(let importedLegacyValue)? = importedLegacyWarnBeforeQuitDefault,
           let currentLegacyValue = defaults.object(forKey: AppCatalogSection().warnBeforeQuit.userDefaultsKey) as? Bool,
           currentLegacyValue != importedLegacyValue {
            return false
        }
        switch (value, importedDefault) {
        case (.nullableString, .nullableString(nil)):
            return true
        case (.nullableString, _):
            return false
        default:
            return true
        }
    }

    /// Whether a setting still holds what `cmux.json` last put there.
    ///
    /// A file `null` stores nothing, so an absent value *is* the file's
    /// `.nullableString(nil)` — the same equivalence the apply path makes in
    /// ``shouldApplyManagedUserDefaultsValueWhenCurrentIsMissing``. For every
    /// other kind, absent means the setting was reset since, which counts as
    /// a change. Missing that equivalence dropped the pre-file value of any
    /// colour the file had set to `null` (cold code review, 2026-09-11).
    private func settingStillHoldsImportedValue(
        _ defaultsKey: String,
        imported: ManagedSettingsValue,
        defaults: UserDefaults
    ) -> Bool {
        guard let current = currentManagedUserDefaultsValue(
            for: defaultsKey,
            matching: imported,
            defaults: defaults
        ) else {
            if case .nullableString(nil) = imported { return true }
            return false
        }
        return current == imported
    }

    private func currentManagedUserDefaultsValue(
        for defaultsKey: String,
        matching value: ManagedSettingsValue,
        defaults: UserDefaults
    ) -> ManagedSettingsValue? {
        switch value {
        case .bool:
            guard let current = defaults.object(forKey: defaultsKey) as? Bool else { return nil }
            return .bool(current)
        case .int:
            guard let current = defaults.object(forKey: defaultsKey) as? Int else { return nil }
            return .int(current)
        case .double:
            guard let current = defaults.object(forKey: defaultsKey) as? Double else { return nil }
            return .double(current)
        case .string:
            guard let current = defaults.string(forKey: defaultsKey) else { return nil }
            return .string(current)
        case .nullableString:
            guard let current = defaults.object(forKey: defaultsKey) as? String else { return nil }
            return .nullableString(current)
        case .stringArray:
            guard let current = defaults.array(forKey: defaultsKey) as? [String] else { return nil }
            return .stringArray(current)
        case .stringDictionary:
            if defaultsKey == WorkspaceTabColorSettings.paletteKey {
                return .stringDictionary(WorkspaceTabColorSettings.resolvedPaletteMap(defaults: defaults))
            }
            guard let current = defaults.dictionary(forKey: defaultsKey) as? [String: String] else {
                return nil
            }
            return .stringDictionary(current)
        }
    }

    private func managedDefaultSideEffects(for defaultsKey: String) -> ManagedDefaultBatchSideEffects {
        guard defaultsKey != AppearanceSettings.appearanceModeKey else {
            // The app lifecycle-owned UserDefaults observer applies live
            // appearance changes after launch. The settings file store only
            // imports the default so it cannot reenter Ghostty while this
            // singleton initializes.
            return ManagedDefaultBatchSideEffects()
        }
        var sideEffects = ManagedDefaultBatchSideEffects()
        sideEffects.append(defaultsKey: defaultsKey)
        return sideEffects
    }

    private func applyManagedDefaultBatchSideEffects(_ sideEffects: ManagedDefaultBatchSideEffects) {
        guard !sideEffects.isEmpty else { return }
        let notificationCenter = notificationCenter
        let userDefaults = userDefaults
        let languageSettingsStore = languageSettingsStore
        let changes = sideEffects.changes
        let apply = {
            var agentSessionAutoResumeDidChange = false
            var agentHibernationDidChange = false
            var rendererRealizationDidChange = false
            var paneChromeDidChange = false
            var adaptiveDefaultThemeDidChange = false
            for change in changes {
                if change.defaultsKey == TerminalScrollBarSettings.showScrollBarKey {
                    TerminalScrollBarSettings.notifyDidChange(notificationCenter: notificationCenter)
                }

                if change.defaultsKey == PaneChromeSettings.paneBorderColorKey ||
                    change.defaultsKey == PaneChromeSettings.activePaneBorderColorKey {
                    paneChromeDidChange = true
                }

                if change.defaultsKey == TerminalCopyOnSelectSettings.copyOnSelectKey {
                    TerminalCopyOnSelectSettings.notifyDidChange(notificationCenter: notificationCenter)
                }

                if change.defaultsKey ==
                    TerminalAdaptiveDefaultThemeSettings.userDefaultsKey {
                    adaptiveDefaultThemeDidChange = true
                }

                if change.defaultsKey == AgentSessionAutoResumeSettings.autoResumeAgentSessionsKey {
                    agentSessionAutoResumeDidChange = true
                }
                if change.defaultsKey == AgentHibernationSettings.enabledKey ||
                    change.defaultsKey == AgentHibernationSettings.idleSecondsKey ||
                    change.defaultsKey == AgentHibernationSettings.maxLiveTerminalsKey ||
                    change.defaultsKey == AgentHibernationSettings.confirmationSecondsKey {
                    agentHibernationDidChange = true
                }
                if change.defaultsKey == RendererRealizationSettings.enabledKey ||
                    change.defaultsKey == RendererRealizationSettings.idleSecondsKey ||
                    change.defaultsKey == RendererRealizationSettings.maxWarmRenderersKey {
                    rendererRealizationDidChange = true
                }

                if change.defaultsKey == AppCatalogSection().language.userDefaultsKey {
                    let rawValue = userDefaults.string(forKey: change.defaultsKey) ?? ""
                    languageSettingsStore?.applyLanguageOverride(AppLanguage(rawValue: rawValue) ?? .system)
                } else if change.defaultsKey == AppIconSettings.modeKey {
                    AppIconSettings.applyIcon(AppIconSettings.resolvedMode(defaults: userDefaults))
                } else if change.defaultsKey == GlobalFontMagnification.percentKey {
                    notificationCenter.post(name: GlobalFontMagnification.didChangeNotification, object: nil)
                }
            }

            if agentSessionAutoResumeDidChange {
                AgentSessionAutoResumeSettings.notifyDidChange(notificationCenter: notificationCenter)
            }
            if agentHibernationDidChange {
                AgentHibernationSettings.notifyDidChange(notificationCenter: notificationCenter)
            }
            if rendererRealizationDidChange {
                RendererRealizationSettings.notifyDidChange(notificationCenter: notificationCenter)
            }
            if paneChromeDidChange {
                PaneChromeSettings.notifyDidChange(notificationCenter: notificationCenter)
            }
            if adaptiveDefaultThemeDidChange {
                TerminalAdaptiveDefaultThemeSettings.notifyDidChange(
                    notificationCenter: notificationCenter
                )
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async { apply() }
        }
    }

    private static func loadImportedManagedDefaults(defaults: UserDefaults) -> [String: ManagedSettingsValue] {
        var imported: [String: ManagedSettingsValue]
        if let data = defaults.data(forKey: importedManagedDefaultsDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: ManagedSettingsValue].self, from: data) {
            imported = decoded
        } else {
            imported = [:]
        }

        if imported[SidebarMatchTerminalBackgroundSettings.userDefaultsKey] == nil,
           let legacyValue = defaults.object(
               forKey: SidebarMatchTerminalBackgroundSettings.legacyAppliedSettingsFileDefaultKey
           ) as? Bool {
            imported[SidebarMatchTerminalBackgroundSettings.userDefaultsKey] = .bool(legacyValue)
        }
        if imported[AppCatalogSection().confirmQuitMode.userDefaultsKey] == nil,
           case .bool(let importedLegacyValue)? = imported[AppCatalogSection().warnBeforeQuit.userDefaultsKey] {
            imported[AppCatalogSection().confirmQuitMode.userDefaultsKey] = .string(
                (importedLegacyValue ? ConfirmQuitMode.always : .never).rawValue
            )
        }
        return imported
    }

    private func saveImportedManagedDefaults(_ imported: [String: ManagedSettingsValue]) {
        let defaults = userDefaults
        // Only write on a real change. UserDefaults posts didChangeNotification even when the
        // value is unchanged and even when the key being removed is absent, and observers of that
        // notification registered with `queue: .main` run synchronously on the posting thread. One
        // of them re-registers the system-wide hotkeys, which reads the whole shortcut table back
        // through this very store -- while this store may still be inside its own initializer.
        // Reload runs on every settings load and on every file-watcher edit, so an unconditional
        // write also wakes every UserDefaults observer and walks the action table twice for
        // nothing. `restoreUserDefaultsBackup` already follows this rule.
        let legacyKey = SidebarMatchTerminalBackgroundSettings.legacyAppliedSettingsFileDefaultKey
        if defaults.object(forKey: legacyKey) != nil {
            defaults.removeObject(forKey: legacyKey)
        }
        guard !imported.isEmpty else {
            if defaults.object(forKey: Self.importedManagedDefaultsDefaultsKey) != nil {
                defaults.removeObject(forKey: Self.importedManagedDefaultsDefaultsKey)
            }
            return
        }
        guard let data = canonicalEncodingIfSemanticallyChanged(
            imported,
            storedData: defaults.data(forKey: Self.importedManagedDefaultsDefaultsKey)
        ) else { return }
        defaults.set(data, forKey: Self.importedManagedDefaultsDefaultsKey)
    }

    private func loadBackups() -> [String: BackupValue] {
        let defaults = userDefaults
        guard let data = defaults.data(forKey: Self.backupsDefaultsKey),
              let backups = try? JSONDecoder().decode([String: BackupValue].self, from: data) else {
            return [:]
        }
        return backups
    }

    private func saveBackups(_ backups: [String: BackupValue]) {
        let defaults = userDefaults
        // Same rule as saveImportedManagedDefaults: an unchanged write still posts.
        if backups.isEmpty {
            if defaults.object(forKey: Self.backupsDefaultsKey) != nil {
                defaults.removeObject(forKey: Self.backupsDefaultsKey)
            }
            return
        }
        guard let data = canonicalEncodingIfSemanticallyChanged(
            backups,
            storedData: defaults.data(forKey: Self.backupsDefaultsKey)
        ) else { return }
        defaults.set(data, forKey: Self.backupsDefaultsKey)
    }

    private func canonicalEncodingIfSemanticallyChanged<Value: Codable & Equatable>(
        _ value: Value,
        storedData: Data?
    ) -> Data? {
        // Older releases encoded dictionaries in process-dependent key order. Decode before
        // comparing so upgrading does not rewrite equivalent legacy bytes and post a notification.
        if let storedData,
           let storedValue = try? JSONDecoder().decode(Value.self, from: storedData),
           storedValue == value {
            return nil
        }

        // Changed and repaired values use a deterministic representation for future persistence.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }

    func applyBooleanSettings(
        _ settings: [SettingsFileBooleanMapping],
        from section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        for setting in settings {
            if let value = jsonBool(section[setting.jsonKey]) {
                snapshot.managedUserDefaults[setting.defaultsKey] = .bool(value)
            } else if let invalidPath = setting.invalidPath, section.keys.contains(setting.jsonKey) {
                logInvalid(invalidPath, sourcePath: sourcePath)
            }
        }
    }

    func applyStringSettings(
        _ settings: [SettingsFileStringMapping],
        from section: [String: Any],
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        for setting in settings {
            if let raw = jsonString(section[setting.jsonKey]) {
                snapshot.managedUserDefaults[setting.defaultsKey] = .string(raw)
            }
        }
    }

    private func applyNormalizedStringArraySettings(
        _ settings: [SettingsFileStringArrayMapping],
        from section: [String: Any],
        sourcePath: String,
        snapshot: inout ResolvedSettingsSnapshot
    ) {
        for setting in settings {
            if let values = jsonStringArray(section[setting.jsonKey]) {
                let normalized = values
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                snapshot.managedUserDefaults[setting.defaultsKey] = .string(normalized.joined(separator: "\n"))
            } else if section.keys.contains(setting.jsonKey) {
                logInvalid(setting.invalidPath, sourcePath: sourcePath)
            }
        }
    }

    func logInvalid(_ path: String, sourcePath: String) {
        invalidSettingPaths.append(path)
        cmuxSettingsFileStoreLogger.warning("ignoring invalid setting '\(path, privacy: .private(mask: .hash))' in \(sourcePath, privacy: .private(mask: .hash))")
        let data = fileManager.contents(atPath: sourcePath) ?? Data()
        parsingIssues.append(Self.configurationIssue(
            path: sourcePath,
            data: data,
            message: "invalid value for \(path)",
            key: path
        ))
    }

    func jsonString(_ rawValue: Any?) -> String? {
        rawValue as? String
    }

    func jsonBool(_ rawValue: Any?) -> Bool? {
        guard let number = rawValue as? NSNumber else { return nil }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    func jsonInt(_ rawValue: Any?) -> Int? {
        guard let number = rawValue as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.rounded() == doubleValue else { return nil }
        return number.intValue
    }

    func jsonDouble(_ rawValue: Any?) -> Double? {
        guard let number = rawValue as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    private func jsonStringArray(_ rawValue: Any?) -> [String]? {
        guard let values = rawValue as? [Any] else { return nil }
        var strings: [String] = []
        strings.reserveCapacity(values.count)
        for value in values {
            guard let string = value as? String else { return nil }
            strings.append(string)
        }
        return strings
    }

}

typealias KeyboardShortcutSettingsFileStore = CmuxSettingsFileStore

struct ResolvedSettingsSnapshot {
    var path: String?
    var shortcuts: [KeyboardShortcutSettings.Action: StoredShortcut] = [:]
    var managedShortcutActions: Set<KeyboardShortcutSettings.Action> = []
    /// Per-action `when`-clause overrides parsed from `shortcuts.when` — gate a
    /// binding to a focus context (see ``ShortcutWhenClause``).
    var whenClauses: [KeyboardShortcutSettings.Action: ShortcutWhenClause] = [:]
    var managedUserDefaults: [String: ManagedSettingsValue] = [:]
    /// Managed defaults whose source fields were invalid. They retain their
    /// last-good values while valid sibling settings from the same edit apply.
    var invalidManagedUserDefaultKeys: Set<String> = []
    var legacyDerivedManagedUserDefaultKeys: Set<String> = []
    var managedCustomSettings = ManagedCustomSettings()

    mutating func fillMissingSettings(from fallback: ResolvedSettingsSnapshot) {
        if path == nil && (!fallback.managedShortcutActions.isEmpty ||
            !fallback.managedUserDefaults.isEmpty ||
            !fallback.managedCustomSettings.isEmpty) {
            path = fallback.path
        }
        let missingShortcutActions = fallback.managedShortcutActions
            .subtracting(managedShortcutActions)
        for action in missingShortcutActions {
            managedShortcutActions.insert(action)
            if let shortcut = fallback.shortcuts[action] {
                shortcuts[action] = shortcut
            }
        }
        for (action, clause) in fallback.whenClauses where whenClauses[action] == nil {
            whenClauses[action] = clause
        }
        for (key, value) in fallback.managedUserDefaults where managedUserDefaults[key] == nil {
            managedUserDefaults[key] = value
            if fallback.legacyDerivedManagedUserDefaultKeys.contains(key) {
                legacyDerivedManagedUserDefaultKeys.insert(key)
            }
        }
        managedCustomSettings.fillMissingSettings(from: fallback.managedCustomSettings)
    }
}

private struct ManagedDefaultSideEffect {
    let defaultsKey: String
}

private struct ManagedDefaultBatchSideEffects {
    var changes: [ManagedDefaultSideEffect] = []

    var isEmpty: Bool {
        changes.isEmpty
    }

    mutating func merge(_ other: ManagedDefaultBatchSideEffects) {
        for change in other.changes {
            append(defaultsKey: change.defaultsKey)
        }
    }

    mutating func append(defaultsKey: String) {
        changes.removeAll { $0.defaultsKey == defaultsKey }
        changes.append(ManagedDefaultSideEffect(defaultsKey: defaultsKey))
    }
}

enum ManagedStringOverride: Equatable {
    case set(String)
    case clear
}

struct ManagedCustomSettings: Equatable {
    var socketPassword: ManagedStringOverride?

    var isEmpty: Bool {
        socketPassword == nil
    }

    var managedIdentifiers: Set<String> {
        var identifiers: Set<String> = []
        if socketPassword != nil {
            identifiers.insert(CmuxSettingsFileStore.socketPasswordBackupIdentifier)
        }
        return identifiers
    }

    mutating func fillMissingSettings(from fallback: ManagedCustomSettings) {
        if socketPassword == nil {
            socketPassword = fallback.socketPassword
        }
    }
}

enum ManagedSettingsValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case nullableString(String?)
    case stringArray([String])
    case stringDictionary([String: String])
}

private enum BackupValue: Codable, Equatable {
    case absent
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case stringArray([String])
    case stringDictionary([String: String])

    private enum Kind: String, Codable {
        case absent
        case bool
        case int
        case double
        case string
        case stringArray
        case stringDictionary
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case boolValue
        case intValue
        case doubleValue
        case stringValue
        case stringArrayValue
        case stringDictionaryValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .absent:
            self = .absent
        case .bool:
            self = .bool(try container.decode(Bool.self, forKey: .boolValue))
        case .int:
            self = .int(try container.decode(Int.self, forKey: .intValue))
        case .double:
            self = .double(try container.decode(Double.self, forKey: .doubleValue))
        case .string:
            self = .string(try container.decode(String.self, forKey: .stringValue))
        case .stringArray:
            self = .stringArray(try container.decode([String].self, forKey: .stringArrayValue))
        case .stringDictionary:
            self = .stringDictionary(try container.decode([String: String].self, forKey: .stringDictionaryValue))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .absent:
            try container.encode(Kind.absent, forKey: .kind)
        case .bool(let value):
            try container.encode(Kind.bool, forKey: .kind)
            try container.encode(value, forKey: .boolValue)
        case .int(let value):
            try container.encode(Kind.int, forKey: .kind)
            try container.encode(value, forKey: .intValue)
        case .double(let value):
            try container.encode(Kind.double, forKey: .kind)
            try container.encode(value, forKey: .doubleValue)
        case .string(let value):
            try container.encode(Kind.string, forKey: .kind)
            try container.encode(value, forKey: .stringValue)
        case .stringArray(let value):
            try container.encode(Kind.stringArray, forKey: .kind)
            try container.encode(value, forKey: .stringArrayValue)
        case .stringDictionary(let value):
            try container.encode(Kind.stringDictionary, forKey: .kind)
            try container.encode(value, forKey: .stringDictionaryValue)
        }
    }
}
