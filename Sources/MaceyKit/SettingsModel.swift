import Foundation
import MaceyCore
import Observation

public enum SettingsTab: Hashable, Sendable {
    case general
    case shortcuts
    case launcher
    case quicklinks
    case snippets
    case screenshots
}

/// Who has Cmd Space.
public enum CommandSpaceStatus: Equatable, Sendable {
    /// Cut and Run opens with it.
    case active
    /// A macOS shortcut uses it.
    case heldBySystem
    case available
}

/// `hotKey` was recorded for `action` while `holder` has it.
public struct HotKeyConflict: Equatable, Sendable {
    public let action: HotKeyAction
    public let hotKey: HotKey
    public let holder: HotKeyAction
}

/// A smaller clipboard limit waiting for an answer, with the number of clips it would remove.
public enum PendingClipboardChange: Equatable, Sendable {
    case historySize(ClipboardLimit, removes: Int)
    case imageLimit(ClipboardImageLimit, removes: Int)
}

/// State behind the Settings window. Reads the Keychain, the Accessibility state, macOS's shortcuts and
/// the updater only from `reload()` and user actions.
@MainActor
@Observable
public final class SettingsModel {
    private static let allowAccessibility = "Allow Cut and Run in System Settings > Privacy & Security."
    static let unavailableNotice = "Not available. Another app may be using it."
    public static let keyboardSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    )!

    private let loginItem: (any LoginItemControlling)?
    let usage: UsageStore?
    let scripts: ScriptStore?
    private let prompts: AIPromptStore?
    let windowSettings: WindowSettings?
    let pasteSettings: PasteSettings?
    public let screenshots: ScreenshotSettingsModel?
    @ObservationIgnored private let updater: (any AppUpdating)?
    /// "0.1.7 (7)", or "Local build".
    public let appVersion: String
    public let preferences: LauncherPreferencesStore?
    public let hotKeys: HotKeySettings
    @ObservationIgnored private let clipboardStore: ClipboardStore
    @ObservationIgnored private let snippetStore: SnippetStore
    @ObservationIgnored private let expander: SnippetExpander
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let keys: any APIKeyStoring
    @ObservationIgnored private let systemShortcuts: any SystemShortcutReading
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let openKeyboardSettingsPane: @MainActor () -> Void

    public var tab: SettingsTab = .general {
        didSet {
            if tab != .shortcuts { cancelRecording() }
            if tab == .screenshots { screenshots?.reload() }
        }
    }
    /// The action whose recorder is capturing; every hotkey is suspended meanwhile.
    public private(set) var recording: HotKeyAction?
    private var pendingConflict: HotKeyConflict?
    public private(set) var accessibilityGranted = false
    public private(set) var hasAPIKey = false
    public private(set) var keyNotice: String?
    private var notices: [HotKeyAction: String] = [:]
    /// macOS's enabled shortcuts at the last `reload()`.
    private var systemBindings: Set<WindowHotKeyBinding> = []
    private var storedModelID: String

    public init(
        hotKeys: HotKeySettings,
        clipboardStore: ClipboardStore,
        snippetStore: SnippetStore,
        expander: SnippetExpander,
        permission: any AccessibilityPermission,
        keys: any APIKeyStoring,
        systemShortcuts: any SystemShortcutReading,
        defaults: UserDefaults = .standard,
        preferences: LauncherPreferencesStore? = nil,
        scripts: ScriptStore? = nil,
        prompts: AIPromptStore? = nil,
        loginItem: (any LoginItemControlling)? = nil,
        usage: UsageStore? = nil,
        windowSettings: WindowSettings? = nil,
        pasteSettings: PasteSettings? = nil,
        screenshots: ScreenshotSettingsModel? = nil,
        updater: (any AppUpdating)? = nil,
        appVersion: String = AppVersion.display(info: Bundle.main.infoDictionary ?? [:]),
        openKeyboardSettings: @escaping @MainActor () -> Void = {}
    ) {
        self.loginItem = loginItem
        self.usage = usage
        self.windowSettings = windowSettings
        self.pasteSettings = pasteSettings
        self.screenshots = screenshots
        self.updater = updater
        self.appVersion = appVersion
        self.preferences = preferences
        self.scripts = scripts
        self.prompts = prompts
        self.hotKeys = hotKeys
        self.clipboardStore = clipboardStore
        self.snippetStore = snippetStore
        self.expander = expander
        self.permission = permission
        self.keys = keys
        self.systemShortcuts = systemShortcuts
        self.defaults = defaults
        self.openKeyboardSettingsPane = openKeyboardSettings
        self.storedModelID = Self.modelID(in: defaults)
        hotKeys.onAppsChanged = { [weak self] in
            guard let self, let recording = self.recording, self.hotKeys.action(id: recording.id) == nil else { return }
            self.cancelRecording()
        }
    }

    // MARK: Login

    public private(set) var loginStatus: LoginItemStatus = .unknown
    public private(set) var changingLogin = false
    public private(set) var loginNotice: String?

    public func setLoginEnabled(_ enabled: Bool) async {
        guard let loginItem, !changingLogin else { return }
        loginStatus = loginItem.status
        guard enabled ? loginStatus.isOff : (loginStatus == .enabled || loginStatus == .requiresApproval)
        else { return }
        changingLogin = true
        loginNotice = nil
        defer { changingLogin = false }
        do {
            try await loginItem.setEnabled(enabled)
            loginStatus = loginItem.status
            let expected = enabled ? loginStatus == .enabled || loginStatus == .requiresApproval : loginStatus.isOff
            if !expected { loginNotice = "Check the current status in System Settings > General > Login Items." }
        } catch {
            loginStatus = loginItem.status
            loginNotice = "macOS did not change the login item. Try again, or add or remove Cut and Run in System Settings > General > Login Items."
        }
    }

    public func openLoginSettings() {
        guard !changingLogin else { return }
        loginItem?.openSettings()
    }

    // MARK: Updates

    public var hasUpdater: Bool { updater != nil }

    /// Whether the updater checks on its own, as of the last `reload()`.
    public private(set) var automaticUpdateChecks = false

    public func setAutomaticUpdateChecks(_ enabled: Bool) {
        guard let updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticUpdateChecks = enabled
    }

    public func checkForUpdates() {
        updater?.checkForUpdates()
    }

    // MARK: Configuration transfer

    private(set) var pendingBackup: ConfigurationBackup?
    public private(set) var backupNotice: String?
    private(set) var restoreGeneration = 0

    var pendingFallbacks: [CommandDescriptor] {
        pendingBackup?.preferences.effectiveFallbacks(in: CommandCatalog.all) ?? []
    }

    var pendingWebSearchFirst: Bool { pendingFallbacks.first?.target == .webSearch }

    func exportBackup(to url: URL) {
        do {
            guard let preferences else { throw ConfigurationBackup.Failure.store }
            let backup = try ConfigurationBackup.snapshot(store: preferences, keys: hotKeys)
            try backup.write(to: url, protecting: preferences.fileURL)
            backupNotice = "Exported launcher settings."
        } catch {
            backupNotice = (error as? ConfigurationBackup.Failure)?.rawValue ?? "Check the destination and try again."
        }
    }

    func previewBackup(from url: URL) {
        cancelBackupRestore()
        do {
            guard let preferences, preferences.loadError == nil else { throw ConfigurationBackup.Failure.store }
            pendingBackup = try ConfigurationBackup.read(from: url).validated(keys: hotKeys)
        } catch {
            backupNotice = (error as? ConfigurationBackup.Failure)?.rawValue ?? "Check the file and choose a valid JSON backup."
        }
    }

    func cancelBackupRestore() {
        pendingBackup = nil
        backupNotice = nil
    }

    func confirmBackupRestore() {
        guard let pendingBackup, let preferences else { return }
        self.pendingBackup = nil
        do {
            try pendingBackup.restore(store: preferences, keys: hotKeys)
            notices = [:]
            pendingConflict = nil
            restoreGeneration += 1
            backupNotice = "Restored launcher settings and shortcuts."
        } catch {
            backupNotice = (error as? ConfigurationBackup.Failure)?.rawValue ?? "Could not save launcher settings. Check disk space and permissions."
        }
    }

    public private(set) var rankingNotice: String?

    public func resetRanking() {
        do {
            guard let usage else { throw ConfigurationBackup.Failure.store }
            try usage.reset()
            rankingNotice = "Cleared learned choices and recent use."
        } catch {
            rankingNotice = "Could not reset ranking. Check disk space and permissions."
        }
    }

    // MARK: Hotkeys

    /// A replaceable conflict waiting for an answer; nil once the holder no longer has the hotkey.
    public var conflict: HotKeyConflict? {
        guard let pendingConflict,
              hotKeys.action(holding: pendingConflict.hotKey) == pendingConflict.holder
        else { return nil }
        return pendingConflict
    }

    public func beginRecording(_ action: HotKeyAction) {
        guard hotKeys.action(id: action.id) != nil else { return }
        notices[action] = nil
        pendingConflict = nil
        recording = action
        hotKeys.isSuspended = true
    }

    /// Shows `action` in the Shortcuts tab, recording.
    public func configure(_ action: HotKeyAction) {
        tab = .shortcuts
        beginRecording(action)
    }

    public func finishRecording(_ hotKey: HotKey) {
        guard let action = recording else { return }
        endRecording()
        assign(hotKey, to: action)
    }

    /// Ends the recording of `action`, or whatever is recording when nil.
    public func cancelRecording(_ action: HotKeyAction? = nil) {
        if let action, action != recording { return }
        endRecording()
    }

    public func clearHotKey(_ action: HotKeyAction) {
        endRecording()
        assign(nil, to: action)
    }

    public func restoreDefault(_ action: HotKeyAction) {
        endRecording()
        assign(hotKeys.defaultHotKey(for: action), to: action)
    }

    /// Takes the hotkey of `conflict` from its holder.
    public func replaceConflict() {
        guard let conflict else { return }
        endRecording()
        assign(conflict.hotKey, to: conflict.action, replacing: true)
    }

    public func hotKeyNotice(for action: HotKeyAction) -> String? {
        if let conflict, conflict.action == action {
            return Self.usedNotice(conflict.hotKey, by: conflict.holder)
        }
        if let notice = notices[action] { return notice }
        if hotKeys.unavailable.contains(action) { return Self.unavailableNotice }
        if let hotKey = hotKeys.hotKey(for: action) {
            guard systemBindings.contains(WindowHotKeyBinding(hotKey)) else { return nil }
            return "macOS is using \(hotKey.label). Turn that shortcut off in "
                + "System Settings > Keyboard > Keyboard Shortcuts."
        }
        if hotKeys.isDefault(action), let hotKey = hotKeys.defaultHotKey(for: action),
           let holder = hotKeys.action(holding: hotKey) {
            return Self.usedNotice(hotKey, by: holder)
        }
        return nil
    }

    // MARK: Cmd Space

    public var commandSpaceStatus: CommandSpaceStatus {
        if systemBindings.contains(WindowHotKeyBinding(.commandSpace)) { return .heldBySystem }
        return hotKeys.hotKey(for: .launcher) == .commandSpace ? .active : .available
    }

    /// Opens Cut and Run with Cmd Space. Does nothing while macOS holds it.
    public func useCommandSpace() {
        guard commandSpaceStatus != .heldBySystem else { return }
        endRecording()
        assign(.commandSpace, to: .launcher)
    }

    public func openKeyboardSettings() {
        openKeyboardSettingsPane()
    }

    // MARK: Features

    public var clipboardEnabled: Bool {
        get { clipboardStore.isEnabled }
        set { clipboardStore.isEnabled = newValue }
    }

    public var clipboardRetention: ClipboardRetention {
        get { clipboardStore.retention }
        set { clipboardStore.retention = newValue }
    }

    /// Says that the other limits still apply, so that an age is not read as a promise.
    public var clipboardRetentionNote: String {
        let limits = "\(clipboardLimit.rawValue.formatted()) unpinned copies, 25 MB of text and \(clipboardImageLimit.rawValue) GB of images."
        return clipboardRetention == .noAgeLimit
            ? "History still stops at " + limits
            : "A copy can go before it is this old: history also stops at " + limits
    }

    public var clipboardLimit: ClipboardLimit {
        clipboardStore.limit
    }

    public var clipboardImageLimit: ClipboardImageLimit {
        clipboardStore.imageLimit
    }

    /// Stays on, with `clipboardImageTextNotice` set, when turning it off could not remove what was read.
    public var clipboardImageText: Bool {
        get { clipboardStore.readsImageText }
        set {
            clipboardImageTextNotice = nil
            clipboardStore.readsImageText = newValue
            if clipboardStore.readsImageText != newValue {
                clipboardImageTextNotice = "The clipboard history could not be saved, so what was already read was not removed and this stays on. Try again."
            }
        }
    }

    public private(set) var clipboardImageTextNotice: String?

    /// Image clips whose text and QR codes were read, or could not be read, and all image clips.
    public var clipboardImageTextCounts: (read: Int, total: Int) {
        let images = clipboardStore.history.items.filter { $0.kind == .image }
        return (images.filter { $0.imageTextState != .notRead && $0.imageCodesState != .notRead }.count, images.count)
    }

    public private(set) var pendingClipboardChange: PendingClipboardChange?

    /// Applies `limit`, or asks first through `pendingClipboardChange` when it would remove clips.
    public func chooseClipboardLimit(_ limit: ClipboardLimit) {
        guard limit != clipboardLimit else { return }
        let removes = clipboardStore.overflow(for: limit)
        if removes == 0 {
            clipboardStore.setLimit(limit)
        } else {
            pendingClipboardChange = .historySize(limit, removes: removes)
        }
    }

    /// Applies `limit`, or asks first through `pendingClipboardChange` when it would remove images.
    public func chooseClipboardImageLimit(_ limit: ClipboardImageLimit) {
        guard limit != clipboardImageLimit else { return }
        let removes = clipboardStore.imageOverflow(for: limit)
        if removes == 0 {
            clipboardStore.setImageLimit(limit)
        } else {
            pendingClipboardChange = .imageLimit(limit, removes: removes)
        }
    }

    public func confirmClipboardChange() {
        switch pendingClipboardChange {
        case .historySize(let limit, _): clipboardStore.setLimit(limit)
        case .imageLimit(let limit, _): clipboardStore.setImageLimit(limit)
        case nil: return
        }
        pendingClipboardChange = nil
    }

    public func cancelClipboardChange() {
        pendingClipboardChange = nil
    }

    public var clipboardCounts: (total: Int, pinned: Int) {
        let items = clipboardStore.history.items
        return (items.count, items.filter(\.pinned).count)
    }

    /// Changes with every saved change to the clipboard history.
    public var clipboardRevision: Int {
        clipboardStore.revision
    }

    /// nil until first measured.
    public private(set) var clipboardUsage: ClipboardUsage?

    public func refreshClipboardUsage() async {
        let usage = await clipboardStore.measureUsage()
        // A cancelled measurement can finish after the one that replaced it.
        guard !Task.isCancelled else { return }
        clipboardUsage = usage
    }

    public var excludedBundleIDs: [String] {
        clipboardStore.excludedBundleIDs.sorted()
    }

    public func setExcluded(_ excluded: Bool, bundleID: String) {
        clipboardStore.setExcluded(excluded, bundleID: bundleID)
    }

    public var snippetExpansionEnabled: Bool {
        get { expander.isEnabled }
        set {
            expander.isEnabled = newValue
            if newValue { requestAccessibilityIfNeeded() }
        }
    }

    public var windowHotKeysEnabled: Bool {
        get { hotKeys.layoutDefaultsEnabled }
        set {
            hotKeys.layoutDefaultsEnabled = newValue
            if newValue { requestAccessibilityIfNeeded() }
        }
    }

    public var accessibilityNotice: String? {
        guard snippetExpansionEnabled || hasLayoutHotKey, !accessibilityGranted else { return nil }
        return "Snippet expansion and layout hotkeys need Accessibility. " + Self.allowAccessibility
    }

    /// Shown beside the layout hotkeys.
    public var layoutAccessibilityNotice: String? {
        guard hasLayoutHotKey, !accessibilityGranted else { return nil }
        return "Layout hotkeys need Accessibility. " + Self.allowAccessibility
    }

    /// Opens the Accessibility pane, asking for access first when it is missing.
    public func openAccessibilitySettings() {
        permission.requestAndOpenSettings()
    }

    public func requestAccessibility() {
        permission.request()
    }

    // MARK: Snippet transfer

    public var snippetRows: [SnippetImportRow] = []
    public private(set) var snippetNotice: String?

    public var snippetReview: SnippetImportReview {
        SnippetTransfer.review(snippetRows, against: snippetStore.library)
    }

    public func previewSnippets(from url: URL) {
        do {
            snippetRows = try snippetStore.previewImport(from: url)
            snippetNotice = snippetRows.isEmpty ? "This file contains no snippets." : nil
        } catch {
            snippetRows = []
            snippetNotice = "Could not read the file. Choose a JSON array with a name and text for each snippet."
        }
    }

    public func cancelSnippetImport() {
        snippetRows = []
        snippetNotice = nil
    }

    public func confirmSnippetImport() {
        do {
            let count = try snippetStore.importRows(snippetRows)
            snippetRows = []
            snippetNotice = "Imported \(count) snippets."
        } catch SnippetStore.TransferError.invalidSelection {
            snippetNotice = "Select at least one snippet and resolve the highlighted problems."
        } catch {
            snippetNotice = "Could not save the snippets. Check the library and try again."
        }
    }

    public func exportSnippets(to url: URL) {
        do {
            try snippetStore.exportSnippets(to: url)
            snippetNotice = "Exported \(snippetStore.library.snippets.count) snippets."
        } catch SnippetStore.TransferError.internalDestination {
            snippetNotice = "Choose a destination outside the saved snippet library."
        } catch {
            snippetNotice = "Could not export snippets. Check the library and destination."
        }
    }

    // MARK: AI prompts

    /// By name.
    public var promptRows: [AIPrompt] {
        prompts?.library.matches(query: "") ?? []
    }

    /// True when the saved prompts could not be read, so no choice can be saved.
    public var promptsReadOnly: Bool {
        prompts?.isReadOnly ?? false
    }

    public private(set) var promptNotice: String?

    /// `.notAsked` is a state, not a choice, and does nothing.
    public func setPromptTrust(_ trust: AIPromptTrust, for id: UUID) {
        guard trust != .notAsked, let prompts else { return }
        promptNotice = prompts.setTrust(trust, for: id) ? nil : AIPromptsScreenModel.trustFailedNotice
    }

    // MARK: Ask AI

    public var selectedModelID: String {
        get { storedModelID }
        set {
            storedModelID = AIModelCatalog.model(id: newValue).id
            defaults.set(storedModelID, forKey: AskAIScreenModel.modelDefaultsKey)
        }
    }

    public func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try keys.save(trimmed)
        } catch {
            keyNotice = AskAIScreenModel.saveFailedNotice
            return
        }
        hasAPIKey = true
        keyNotice = nil
    }

    public func removeAPIKey() {
        try? keys.delete()
        hasAPIKey = false
    }

    /// Rereads what can change outside the window: the key, the permission, macOS's shortcuts and the model.
    public func reload() {
        loginStatus = loginItem?.status ?? .unknown
        loginNotice = nil
        clipboardImageTextNotice = nil
        promptNotice = nil
        hasAPIKey = keys.load() != nil
        accessibilityGranted = permission.isGranted
        systemBindings = systemShortcuts.enabledShortcuts()
        storedModelID = Self.modelID(in: defaults)
        automaticUpdateChecks = updater?.automaticallyChecksForUpdates ?? false
        keyNotice = nil
        // This can list the screenshot folder, and macOS can ask about it: only where its words are on screen.
        if tab == .screenshots { screenshots?.reload() }
    }

    // MARK: - Private

    /// Whether any layout has a hotkey in effect, its own or a default.
    private var hasLayoutHotKey: Bool {
        HotKeyAction.allCases.contains { $0.layout != nil && hotKeys.hotKey(for: $0) != nil }
    }

    private func endRecording() {
        guard recording != nil else { return }
        recording = nil
        hotKeys.isSuspended = false
    }

    private func assign(_ hotKey: HotKey?, to action: HotKeyAction, replacing: Bool = false) {
        pendingConflict = nil
        switch hotKeys.assign(hotKey, to: action, replacing: replacing) {
        case .assigned:
            notices = [:]
            if hotKey != nil, action.layout != nil { requestAccessibilityIfNeeded() }
        case .conflict(.launcher):
            notices[action] = "Already used by \(HotKeyAction.launcher.title)."
        case .conflict(let holder):
            if let hotKey {
                pendingConflict = HotKeyConflict(action: action, hotKey: hotKey, holder: holder)
            }
        case .refused:
            notices[action] = Self.unavailableNotice
        }
    }

    private static func usedNotice(_ hotKey: HotKey, by holder: HotKeyAction) -> String {
        "\(hotKey.label) is used by \(holder.title)."
    }

    private func requestAccessibilityIfNeeded() {
        if !permission.isGranted {
            permission.request()
        }
    }

    private static func modelID(in defaults: UserDefaults) -> String {
        AIModelCatalog.model(
            id: defaults.string(forKey: AskAIScreenModel.modelDefaultsKey) ?? AIModelCatalog.defaultID
        ).id
    }
}
