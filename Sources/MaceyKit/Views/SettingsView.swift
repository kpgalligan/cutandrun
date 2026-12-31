import AppKit
import MaceyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window for features, snippet transfer and shortcuts.
struct SettingsView: View {
    let model: SettingsModel
    @State private var appNotice: String?
    @State private var newKey = ""

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            general
                .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                .tabItem { Text("General") }
                .tag(SettingsTab.general)
            if let preferences = model.preferences {
                LauncherSettingsView(store: preferences, model: model)
                    .id(model.restoreGeneration)
                    .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                    .tabItem { Text("Launcher") }
                    .tag(SettingsTab.launcher)
                QuicklinksSettingsView(store: preferences)
                    .id(model.restoreGeneration)
                    .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                    .tabItem { Text("Quicklinks") }
                    .tag(SettingsTab.quicklinks)
            }
            SnippetSettingsView(model: model)
                .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                .tabItem { Text("Snippets") }
                .tag(SettingsTab.snippets)
            if let screenshots = model.screenshots {
                ScreenshotSettingsView(model: screenshots)
                    .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                    .tabItem { Text("Screenshots") }
                    .tag(SettingsTab.screenshots)
            }
            shortcuts
                .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
                .tabItem { Text("Shortcuts") }
                .tag(SettingsTab.shortcuts)
        }
        .tint(Theme.accent)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    // MARK: - General

    private var general: some View {
        @Bindable var model = model
        return Form {
            Section("Login") {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.loginStatus == .enabled },
                    set: { enabled in Task { await model.setLoginEnabled(enabled) } }
                ))
                .disabled(!model.loginStatus.isOff && model.loginStatus != .enabled)
                switch model.loginStatus {
                case .requiresApproval:
                    caption("Approve Cut and Run in Login Items to start automatically.")
                    HStack {
                        Button("Open Login Items") { model.openLoginSettings() }
                        Button("Unregister") { Task { await model.setLoginEnabled(false) } }
                    }
                case .unknown:
                    caption("Login status is unavailable. Check System Settings > Login Items.")
                case .enabled, .notRegistered, .notFound: EmptyView()
                }
                if let notice = model.loginNotice {
                    caption(notice)
                    if model.loginStatus != .requiresApproval {
                        Button("Open Login Items") { model.openLoginSettings() }
                    }
                }
            }
            .disabled(model.changingLogin)
            if model.preferences != nil {
                BackupSettingsView(model: model)
            }
            Section("Features") {
                Toggle("Clipboard History", isOn: $model.clipboardEnabled)
                Toggle("Snippet keyword expansion", isOn: $model.snippetExpansionEnabled)
                if let notice = model.accessibilityNotice {
                    accessibilityRow(notice)
                }
            }
            if let pasteSettings = model.pasteSettings {
                paste(pasteSettings)
            }
            if let windowSettings = model.windowSettings {
                windowManagement(windowSettings)
            }
            Section("Clipboard History") {
                Picker("Keep unpinned copies", selection: $model.clipboardRetention) {
                    ForEach(ClipboardRetention.allCases, id: \.self) { retention in
                        Text(retention.label).tag(retention)
                    }
                }
                caption(model.clipboardRetentionNote)
                clipboardLimits
                HStack {
                    Text("Excluded apps")
                    Spacer()
                    Button("Add App…") { addApp() }
                }
                caption("Cut and Run uses the observed foreground app for future copies. With exclusions, it also skips copies from unknown sources.")
                if let appNotice { caption(appNotice) }
                ForEach(model.excludedBundleIDs, id: \.self) { id in
                    HStack {
                        Text(id).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Remove") { model.setExcluded(false, bundleID: id) }
                    }
                }
                Toggle("Read text and QR codes in images", isOn: $model.clipboardImageText)
                if let notice = model.clipboardImageTextNotice { caption(notice) }
                caption("Cut and Run reads the text and QR codes in copied images on this Mac, so you can search for them and copy them. Nothing is sent anywhere. The password in a Wi-Fi code and the secret in a login code are never kept. New copies are read at once, older images only while this Mac is on power. Turning this off removes what was read.")
                if model.clipboardImageText {
                    let counts = model.clipboardImageTextCounts
                    LabeledContent("Images read") {
                        Text("\(counts.read) of \(counts.total)")
                    }
                }
            }
            if let scripts = model.scripts {
                Section("Script Commands") {
                    Text(scripts.directory?.path ?? "No folder selected")
                        .fixedSize(horizontal: false, vertical: true)
                    caption("Choose a folder only if you trust all its scripts and anyone who can edit them. Scripts run with your permissions.")
                    HStack {
                        Button("Choose Folder…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                scripts.setDirectory(url)
                            }
                        }
                        Button("Clear") { scripts.setDirectory(nil) }
                            .disabled(scripts.directory == nil)
                    }
                }
            }
            Section("Ask AI") {
                Picker("Model", selection: $model.selectedModelID) {
                    ForEach(AIModelCatalog.all, id: \.id) { item in
                        Text(item.name).tag(item.id)
                    }
                }
                apiKeyRow
                if let notice = model.keyNotice {
                    caption(notice)
                }
            }
            if !model.promptRows.isEmpty {
                aiPrompts
            }
            Section("Updates") {
                LabeledContent("Version") {
                    Text(model.appVersion)
                }
                if model.hasUpdater {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { model.automaticUpdateChecks },
                        set: { model.setAutomaticUpdateChecks($0) }
                    ))
                    Button("Check for Updates…") { model.checkForUpdates() }
                } else {
                    caption("This build does not update itself.")
                }
            }
        }
        .formStyle(.grouped)
        .task(id: model.clipboardRevision) {
            if model.clipboardUsage != nil {
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled else { return }
            }
            await model.refreshClipboardUsage()
        }
        // Only the buttons clear the pending change, so Remove still finds it if the alert closes first.
        .alert(
            clipboardAlertTitle,
            isPresented: Binding(get: { model.pendingClipboardChange != nil }, set: { _ in }),
            presenting: model.pendingClipboardChange
        ) { _ in
            Button("Remove", role: .destructive) { model.confirmClipboardChange() }
            Button("Cancel", role: .cancel) { model.cancelClipboardChange() }
        } message: { change in
            Text(clipboardAlertMessage(change))
        }
    }

    // MARK: Clipboard limits

    @ViewBuilder
    private var clipboardLimits: some View {
        let limit = model.clipboardLimit.rawValue.formatted()
        let counts = model.clipboardCounts
        Picker("History size", selection: Binding(
            get: { model.clipboardLimit },
            set: { model.chooseClipboardLimit($0) }
        )) {
            ForEach(ClipboardLimit.allCases, id: \.self) { limit in
                Text("\(limit.rawValue.formatted()) copies").tag(limit)
            }
        }
        Picker("Image limit", selection: Binding(
            get: { model.clipboardImageLimit },
            set: { model.chooseClipboardImageLimit($0) }
        )) {
            ForEach(ClipboardImageLimit.allCases, id: \.self) { limit in
                Text("\(limit.rawValue) GB").tag(limit)
            }
        }
        caption("History keeps up to \(limit) unpinned copies and 25 MB of unpinned text. A new copy past either removes the oldest unpinned copies. Shorter retention immediately removes older copies even when recording is off. Pins survive expiry.")
        caption("Unpinned images are kept up to \(model.clipboardImageLimit.rawValue) GB. A new image past that removes the oldest unpinned images. Pinned images are never removed and do not count.")
        LabeledContent("Stored") {
            Text("\(counts.total.formatted()) copies, \(counts.pinned.formatted()) pinned")
        }
        LabeledContent("Space used") {
            Text(spaceUsed)
        }
    }

    private var spaceUsed: String {
        guard let usage = model.clipboardUsage else { return "Measuring…" }
        func label(_ bytes: Int) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
        return "\(label(usage.totalBytes)), images \(label(usage.imageBytes))"
    }

    private var clipboardAlertTitle: String {
        switch model.pendingClipboardChange {
        case .historySize(_, let removes):
            return removes == 1
                ? "Remove the oldest unpinned copy?"
                : "Remove the \(removes.formatted()) oldest unpinned copies?"
        case .imageLimit(_, let removes):
            return removes == 1
                ? "Remove the oldest unpinned image?"
                : "Remove the \(removes.formatted()) oldest unpinned images?"
        case nil:
            return ""
        }
    }

    private func clipboardAlertMessage(_ change: PendingClipboardChange) -> String {
        switch change {
        case .historySize(let limit, let removes):
            return "A history size of \(limit.rawValue.formatted()) copies removes \(removes == 1 ? "it" : "them") now. "
                + "Pinned copies stay. This cannot be undone."
        case .imageLimit(let limit, let removes):
            return "An image limit of \(limit.rawValue) GB removes \(removes == 1 ? "it" : "them") now. "
                + "Pinned images stay. This cannot be undone."
        }
    }

    private func paste(_ paste: PasteSettings) -> some View {
        @Bindable var paste = paste
        return Section("Paste") {
            Toggle("Copy to Clipboard instead of pasting", isOn: $paste.copyInstead)
            caption(
                paste.copyInstead
                    ? "Return copies the selected clipboard item or snippet, whether or not Accessibility is allowed. "
                        + "Paste to the app stays in the Cmd K actions."
                    : "Return pastes the selected clipboard item or snippet into the app you were using."
            )
            Picker("Clipboard history text", selection: $paste.plainText) {
                Text("Keep formatting").tag(false)
                Text("Plain text").tag(true)
            }
            caption(
                paste.plainText
                    ? "Return pastes or copies clipboard text as plain text. "
                        + "Paste with Formatting stays in the Cmd K actions."
                    : "Return pastes or copies clipboard text with its formatting. Shift Return uses plain text."
            )
            Toggle("Add a line break after text pasted in sequence", isOn: $paste.sequenceLineBreak)
            Picker("Paste Sequentially starts again after", selection: $paste.sequenceTimeout) {
                Text("10 seconds").tag(PasteSequenceTimeout.tenSeconds)
                Text("1 minute").tag(PasteSequenceTimeout.oneMinute)
                Text("5 minutes").tag(PasteSequenceTimeout.fiveMinutes)
            }
            caption(
                "Paste Sequentially pastes your newest copy, then the one before it each time you press its hotkey. "
                    + "It pastes when you let go of the hotkey, whatever Return does. A new copy, this long without "
                    + "a press, or Restart Paste Sequence starts it again from the newest. With the line break on, "
                    + "text is pasted as plain text. "
                    + "Set the hotkey in Settings > Shortcuts."
            )
            LabeledContent("Accessibility") {
                Text(model.accessibilityGranted ? "Allowed" : "Not allowed")
            }
            if !model.accessibilityGranted {
                caption(PasteSettings.accessExplanation)
            }
            Button("Open Accessibility Settings") { model.openAccessibilitySettings() }
        }
    }

    private func windowManagement(_ settings: WindowSettings) -> some View {
        @Bindable var settings = settings
        return Section("Window Management") {
            Stepper(
                "Gap around tiled windows: \(settings.gap) pt",
                value: $settings.gap,
                in: 0...WindowTiling.maxGap,
                step: 2
            )
            Toggle("Cycle sizes when a half layout is repeated", isOn: $settings.cyclesSizes)
            caption("Repeating Left, Right, Top or Bottom Half steps through one half, two thirds and one third.")
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            appNotice = "This app has no bundle identifier."
            return
        }
        appNotice = nil
        model.setExcluded(true, bundleID: id)
    }

    // MARK: - Shortcuts

    private var shortcuts: some View {
        @Bindable var model = model
        return ScrollViewReader { proxy in
            List {
                Section("Cut and Run") {
                    hotKeyRow(.launcher)
                    commandSpaceRow
                }
                Section("Commands") {
                    ForEach(HotKeyAction.allCases.filter { $0.target != nil && $0.layout == nil }) { action in
                        hotKeyRow(action)
                    }
                }
                Section("Window Layouts") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Default layout hotkeys", isOn: $model.windowHotKeysEnabled)
                        caption("Ctrl Opt with arrows and letters, for layouts without a hotkey of their own.")
                    }
                    if let notice = model.layoutAccessibilityNotice {
                        accessibilityRow(notice)
                    }
                    ForEach(HotKeyAction.allCases.filter { $0.layout != nil }) { action in
                        hotKeyRow(action)
                    }
                }
                if !model.hotKeys.scriptActions.isEmpty || !model.hotKeys.absentScriptActions.isEmpty {
                    Section {
                        ForEach(model.hotKeys.scriptActions) { action in
                            hotKeyRow(action)
                        }
                        ForEach(model.hotKeys.absentScriptActions) { action in
                            AbsentScriptHotKeyRow(
                                title: action.title,
                                path: action.scriptURL?.path ?? "",
                                keyLabel: model.hotKeys.hotKey(for: action)?.label,
                                onRemove: { model.clearHotKey(action) }
                            )
                            .id(action.id)
                        }
                    } header: {
                        Text("Script Commands")
                    } footer: {
                        caption("A shortcut opens the script. Press Return there to run it.")
                    }
                }
                if !model.hotKeys.promptActions.isEmpty || !model.hotKeys.absentPromptActions.isEmpty {
                    Section {
                        ForEach(model.hotKeys.promptActions) { action in
                            hotKeyRow(action)
                        }
                        ForEach(model.hotKeys.absentPromptActions) { action in
                            AbsentScriptHotKeyRow(
                                title: action.title,
                                path: "",
                                note: "This prompt is not in your library",
                                keyLabel: model.hotKeys.hotKey(for: action)?.label,
                                onRemove: { model.clearHotKey(action) }
                            )
                            .id(action.id)
                        }
                    } header: {
                        Text("AI Prompts")
                    } footer: {
                        caption("A shortcut runs the prompt on the selected text. Press Return to paste the answer.")
                    }
                }
                Section("Applications") {
                    ForEach(model.hotKeys.appActions) { action in
                        hotKeyRow(action)
                    }
                }
            }
            .onChange(of: model.recording?.id, initial: true) { _, id in
                guard let id else { return }
                // The list builds only visible rows, and needs a turn to lay out before it can scroll.
                Task { @MainActor in
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func hotKeyRow(_ action: HotKeyAction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading) {
                    Text(action.title).lineLimit(1)
                    if let url = action.appURL ?? action.scriptURL {
                        Text(url.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 12)
                if model.hotKeys.defaultHotKey(for: action) != nil, !model.hotKeys.isDefault(action) {
                    Button("Restore Default") { model.restoreDefault(action) }
                }
                HotKeyRecorder(
                    label: model.hotKeys.hotKey(for: action)?.label,
                    isRecording: model.recording == action,
                    onBegin: { model.beginRecording(action) },
                    onRecord: { model.finishRecording($0) },
                    onCancel: { model.cancelRecording(action) },
                    onClear: { model.clearHotKey(action) }
                )
                .fixedSize()
                .accessibilityLabel("\(action.title) hotkey")
            }
            if let notice = model.hotKeyNotice(for: action) {
                HStack {
                    caption(notice)
                    if model.conflict?.action == action {
                        Spacer(minLength: 12)
                        Button("Replace") { model.replaceConflict() }
                    }
                }
            }
        }
        .id(action.id)
    }

    private var commandSpaceRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Open Cut and Run with Cmd Space")
            switch model.commandSpaceStatus {
            case .heldBySystem:
                caption(
                    "macOS is using Cmd Space, usually for Spotlight. In System Settings > Keyboard > "
                        + "Keyboard Shortcuts, choose Spotlight and turn off the shortcut that uses Cmd Space. "
                        + "Input Sources in the same list and Siri's keyboard shortcut can use it too. "
                        + "Then come back and choose Use Cmd Space."
                )
                HStack {
                    Button("Open Keyboard Settings") { model.openKeyboardSettings() }
                    Button("Use Cmd Space") { model.useCommandSpace() }
                        .disabled(true)
                }
            case .available:
                caption("Cmd Space is free.")
                Button("Use Cmd Space") { model.useCommandSpace() }
            case .active:
                caption("Cut and Run opens with Cmd Space.")
            }
        }
    }

    // MARK: - Ask AI

    private var aiPrompts: some View {
        Section("AI Prompts") {
            ForEach(model.promptRows) { prompt in
                Picker(prompt.name, selection: Binding(
                    get: { prompt.trust },
                    set: { model.setPromptTrust($0, for: prompt.id) }
                )) {
                    ForEach((prompt.trust == .notAsked ? [.notAsked] : []) + AIPromptTrust.choices, id: \.self) { trust in
                        Text(trust.title).tag(trust)
                    }
                }
            }
            .disabled(model.promptsReadOnly)
            if let notice = model.promptNotice {
                caption(notice)
            }
            caption("A new prompt asks on its first run. Trust sends the selected text to Anthropic as soon as you run the prompt, without showing it first. The answer is always shown before it replaces anything.")
            caption(
                "To run a prompt from another app, select text there, right-click it and choose "
                    + "\(AIPromptServiceProvider.menuTitle), which may be under Services. It is also in that app's menu "
                    + "under Services. If it is missing, turn it on in System Settings > Keyboard > Keyboard "
                    + "Shortcuts > Services, under Text. Some apps show no Services for their text."
            )
            Button("Open Keyboard Settings") { model.openKeyboardSettings() }
        }
    }

    @ViewBuilder
    private var apiKeyRow: some View {
        if model.hasAPIKey {
            LabeledContent("API Key") {
                HStack {
                    Text("Saved in Keychain")
                    Button("Remove") { model.removeAPIKey() }
                }
            }
        } else {
            HStack {
                SecureField("API Key", text: $newKey, prompt: Text("Paste an Anthropic API key"))
                    .onSubmit(saveKey)
                Button("Save", action: saveKey)
                    .disabled(newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func accessibilityRow(_ notice: String) -> some View {
        HStack {
            caption(notice)
            Spacer(minLength: 12)
            Button("Allow") { model.requestAccessibility() }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func saveKey() {
        model.saveAPIKey(newKey)
        if model.hasAPIKey {
            newKey = ""
        }
    }
}

/// A script that has a hotkey but is not in the chosen folder, or an AI prompt that is not in the library:
/// the hotkey can only be removed.
struct AbsentScriptHotKeyRow: View {
    let title: String
    /// Not shown when empty.
    let path: String
    var note = "Not in the script folder"
    let keyLabel: String?
    let onRemove: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength: 12)
                if let keyLabel {
                    Text(keyLabel).fixedSize()
                }
                Button("Remove") { onRemove() }
                    .fixedSize()
            }
            if !path.isEmpty {
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
