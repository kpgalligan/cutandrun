import AppKit
import MaceyCore

/// Wires services, the launcher panel, the action hotkeys, the Settings window, the main menu and the status item.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: LauncherModel?
    private var panelController: PanelController?
    private var hotKeySettings: HotKeySettings?
    private var settingsModel: SettingsModel?
    private var settingsWindow: SettingsWindowController?
    private var statusItem: NSStatusItem?
    private var pasteboardWatcher: PasteboardWatcher?
    private var imageTextReader: ImageTextReader?
    private var screenshotScanner: ScreenshotScanner?
    private var screenshotReader: ScreenshotReader?
    private var pasteSequencer: PasteSequencer?
    private var snippetExpander: SnippetExpander?
    private var scriptRuns: ScriptRunCenter?
    private var promptService: AIPromptServiceProvider?
    private let updater: (any AppUpdating)?

    /// `updater` is nil in builds that do not update themselves.
    public init(updater: (any AppUpdating)? = nil) {
        self.updater = updater
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppSupport.migrateFromMacey()
        let usage = UsageStore()
        let preferences = LauncherPreferencesStore()
        let files = SpotlightFileSearch()
        let directories = SystemDirectoryListing()
        let keys = KeychainAPIKeyStore()
        let ai = SlaudeAIService()
        let clipboard = SystemClipboard()
        let clipboardStore = ClipboardStore()
        clipboardStore.sweepOpenedImages()
        let frontApps = FrontAppTracker()
        let permission = SystemAccessibilityPermission()
        let windowSettings = WindowSettings()
        let pasteSettings = PasteSettings()
        let windowAccess = SystemWindowAccess()
        let windowManager = WindowManager(
            access: windowAccess,
            permission: permission,
            tiling: { windowSettings.tiling }
        )
        let savedLayoutStore = SavedLayoutStore()
        let windowArranger = WindowArranger(listing: windowAccess, access: windowAccess)
        let hotKeys = HotKeySettings(character: KeyboardLayout.character(for:))
        hotKeySettings = hotKeys
        let systemCommands = SystemCommandRunner(
            permission: permission,
            commandCharacter: KeyboardLayout.commandCharacter(for:),
            isBound: { [weak hotKeys] key in hotKeys?.action(holding: key) != nil },
            canPost: { CGPreflightPostEventAccess() },
            post: { $0.post(tap: .cghidEventTap) },
            runProcess: SystemCommandRunner.runProcess,
            report: Self.reportSystemFailure
        )
        let appController = AppController(
            apps: SystemRunningApps(),
            confirmForceQuit: Self.confirmForceQuit,
            report: Self.reportAppControlFailure
        )
        let performer = SystemActionPerformer(
            applyLayout: { layout in
                windowManager.perform(layout, on: frontApps.current)
            },
            openSettings: { [weak self] in
                self?.settingsWindow?.show()
            },
            configureHotKey: { [weak self] id in
                guard let action = self?.hotKeySettings?.action(id: id) else { return }
                self?.settingsWindow?.show(configuring: action)
            },
            // Later, so an alert comes after the panel is dismissed.
            controlApplication: { control, url in
                Task { @MainActor in await appController.perform(control, at: url) }
            },
            runSystemCommand: { command in
                Task { @MainActor in await systemCommands.perform(command) }
            },
            pasteSequence: { [weak self] command in
                switch command {
                case .next: self?.pasteSequencer?.press(panelWasOpen: true)
                case .restart: self?.pasteSequencer?.restart()
                }
            }
        )
        let paster = SystemPaster()
        let watcher = PasteboardWatcher(clipboard: clipboard, store: clipboardStore, frontApps: frontApps)
        frontApps.onWillChange = { [weak watcher] previous, next in
            watcher?.sourceWillChange(from: previous, to: next)
        }
        clipboardStore.onCapturePolicyChange = { [weak watcher] in
            watcher?.discardPendingChange()
        }
        let recognizer = VisionTextRecognizer()
        let readGate = ImageReadGate()
        let reader = ImageTextReader(store: clipboardStore, recognizer: recognizer, gate: readGate)
        clipboardStore.onUnreadImages = { [weak reader] in reader?.read(newCopy: $0) }
        reader.start()
        imageTextReader = reader
        let screenshotStore = ScreenshotStore()
        let scanner = ScreenshotScanner(store: screenshotStore)
        let screenshots = ScreenshotReader(store: screenshotStore, recognizer: recognizer, gate: readGate)
        scanner.onLook = { [weak screenshots] in screenshots?.looked($0) }
        screenshots.onStale = { [weak scanner] in scanner?.lookForStale() }
        screenshots.start()
        scanner.start()
        screenshotScanner = scanner
        screenshotReader = screenshots
        watcher.start()
        pasteboardWatcher = watcher
        let sequencer = PasteSequencer(
            store: clipboardStore,
            clipboard: clipboard,
            frontApps: frontApps,
            permission: permission,
            paster: paster,
            settings: pasteSettings,
            keysReleased: { await HeldModifiers().released(within: $0) },
            capture: { [weak watcher] in watcher?.poll() },
            pasteKeyIsBound: { [weak hotKeys] in hotKeys?.action(holding: PasteSequencer.pasteKey) != nil },
            report: Self.reportPasteSequenceFailure,
            openSettings: { [weak self] in self?.settingsWindow?.show() }
        )
        pasteSequencer = sequencer
        let snippetStore = SnippetStore()
        let inserter = SnippetInserter(clipboard: clipboard, typer: paster)
        let expander = SnippetExpander(
            store: snippetStore,
            inserter: inserter,
            monitor: SystemKeystrokeMonitor(),
            permission: permission
        )
        expander.refresh()
        snippetExpander = expander
        let promptStore = AIPromptStore()
        let emojiStore = EmojiStore()
        let emojiSource = EmojiCatalogSource()
        let selectionReader = SystemSelectionReader()
        let scripts = ScriptStore()
        let scriptRuns = ScriptRunCenter(runner: ScriptRunner())
        self.scriptRuns = scriptRuns
        let settingsModel = SettingsModel(
            hotKeys: hotKeys,
            clipboardStore: clipboardStore,
            snippetStore: snippetStore,
            expander: expander,
            permission: permission,
            keys: keys,
            systemShortcuts: SystemShortcutReader(),
            preferences: preferences,
            scripts: scripts,
            prompts: promptStore,
            loginItem: SystemLoginItem(),
            usage: usage,
            windowSettings: windowSettings,
            pasteSettings: pasteSettings,
            screenshots: ScreenshotSettingsModel(scanner: scanner, openFilesAndFolders: {
                NSWorkspace.shared.open(ScreenshotSettingsModel.filesAndFoldersURL)
            }),
            updater: updater,
            openKeyboardSettings: {
                NSWorkspace.shared.open(SettingsModel.keyboardSettingsURL)
            }
        )
        self.settingsModel = settingsModel
        settingsWindow = SettingsWindowController(model: settingsModel)
        let root = RootScreenModel(
            indexer: AppIndexer(),
            catalog: CommandCatalog.all,
            files: files,
            usage: usage,
            preferences: preferences
        )
        usage.onReset = { [weak root] in root?.rankingDidReset() }
        scripts.onChange = { [weak root, weak scripts, weak hotKeys, weak scriptRuns] results in
            root?.updateScriptResults(results)
            guard let scripts else { return }
            hotKeys?.updateScripts(scripts.entries.map(\.hotKeyAction))
            scriptRuns?.prune(keeping: Set(scripts.entries.map(\.id)))
        }
        promptStore.onChange = { [weak root, weak promptStore, weak hotKeys] results in
            root?.updatePromptResults(results)
            guard let promptStore else { return }
            hotKeys?.updatePrompts(promptStore.hotKeyActions)
        }
        // Only a deleted prompt gives up its hotkey; one that is merely missing keeps it reserved.
        promptStore.onRemove = { [weak hotKeys] id in
            hotKeys?.assign(nil, to: .prompt(id: id, title: ""))
        }
        root.updatePromptResults(promptStore.rootResults)
        preferences.onChange = { [weak root] in root?.preferencesDidChange() }
        root.onAppsChanged = { [weak hotKeys] in hotKeys?.updateApps($0) }
        weak var weakModel: LauncherModel?
        let model = LauncherModel(
            root: root,
            performer: performer,
            usage: usage,
            appControls: { appController.controls(for: $0) }
        ) { [weak self] screen, query in
            switch screen {
            case .scriptCommands:
                return ScriptListScreenModel(store: scripts, runs: scriptRuns)
            case .scriptInput:
                return ScriptInputScreenModel(
                    scriptID: query, store: scripts, runs: scriptRuns, dismiss: { weakModel?.onDismiss?() }
                )
            case .fileSearch:
                return FileSearchScreenModel(query: query, files: files)
            case .askAI:
                return AskAIScreenModel(query: query, service: ai, keys: keys, performer: performer)
            case .clipboardHistory:
                return ClipboardScreenModel(
                    query: query,
                    store: clipboardStore,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    open: { $0.forEach { performer.perform(.open($0)) } },
                    dismiss: { weakModel?.onDismiss?() },
                    askForAccess: { weakModel?.push(.pasteAccess, query: "") },
                    readImageText: { [weak reader] in reader?.read(selected: $0) }
                )
            case .snippets:
                return SnippetsScreenModel(
                    query: query,
                    store: snippetStore,
                    inserter: inserter,
                    expander: expander,
                    frontApps: frontApps,
                    permission: permission,
                    pasteSettings: pasteSettings
                )
            case .snippetEditor:
                return SnippetEditorModel.make(
                    query: query, clipboardStore: clipboardStore, store: snippetStore
                ) { savedID in
                    guard let model = weakModel else { return }
                    model.pop()
                    if let savedID, let list = model.top as? SnippetsScreenModel {
                        list.select(id: savedID)
                    }
                }
            case .clipEditor:
                return ClipEditorModel.make(
                    query: query,
                    store: clipboardStore,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    dismiss: { weakModel?.onDismiss?() },
                    askForAccess: { weakModel?.push(.pasteAccess, query: "") },
                    onClose: { weakModel?.pop() }
                )
            case .windowManagement:
                return WindowsScreenModel(
                    query: query,
                    manager: windowManager,
                    hotKeys: hotKeys,
                    frontApps: frontApps,
                    permission: permission
                )
            case .windowSwitcher:
                return WindowSwitcherScreenModel(
                    query: query,
                    windows: windowAccess,
                    frontApps: frontApps,
                    permission: permission
                )
            case .savedLayouts:
                return SavedLayoutsScreenModel(
                    query: query,
                    store: savedLayoutStore,
                    arranger: windowArranger,
                    permission: permission
                )
            case .directoryBrowser:
                return DirectoryBrowserScreenModel(path: query, listing: directories)
            case .pasteAccess:
                // The list, clip editor or AI prompt being pasted from is still on top here.
                return PasteAccessScreenModel.make(
                    source: weakModel?.top, permission: permission, settings: pasteSettings,
                    plainText: query == PasteAccessScreenModel.plainTextQuery
                ) {
                    weakModel?.pop()
                }
            case .pasteAs:
                if query == ClipboardScreenModel.selectionQuery {
                    // The list with the selected clips is still on top here.
                    return (weakModel?.top as? ClipboardScreenModel)?.makeSelectionPasteAs()
                }
                return PasteAsScreenModel.make(
                    query: query,
                    store: clipboardStore,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    dismiss: { weakModel?.onDismiss?() }
                )
            case .clipDeletion:
                return ClipDeletionScreenModel.make(store: clipboardStore, onClose: { weakModel?.pop() })
            case .aiPrompts:
                return AIPromptsScreenModel(query: query, store: promptStore)
            case .aiPromptEditor:
                return AIPromptEditorModel(promptID: UUID(uuidString: query), store: promptStore) { savedID in
                    guard let model = weakModel else { return }
                    model.pop()
                    if let savedID, let list = model.top as? AIPromptsScreenModel {
                        list.select(id: savedID)
                    }
                }
            case .emojiPicker:
                return EmojiScreenModel(
                    query: query,
                    catalog: emojiSource.catalog,
                    store: emojiStore,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings
                )
            case .screenshots:
                return ScreenshotsScreenModel(
                    query: query,
                    store: screenshotStore,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    open: { performer.perform(.open($0)) },
                    reveal: { performer.perform(.revealInFinder($0)) },
                    look: { [weak scanner] in scanner?.look() },
                    readSelected: { [weak screenshots] in screenshots?.read(selected: $0) },
                    openSettings: { self?.settingsWindow?.show(tab: .screenshots) },
                    dismiss: { weakModel?.onDismiss?() },
                    askForAccess: { weakModel?.push(.pasteAccess, query: "") }
                )
            case .aiPromptRun:
                return AIPromptRunModel.make(
                    query: query,
                    // The list with the text is still on top here.
                    given: weakModel?.handoffOnTop,
                    store: promptStore,
                    reader: selectionReader,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    service: ai,
                    keys: keys,
                    // NSApp.isActive is also true while only the panel shows.
                    appIsActive: { NSRunningApplication.current.isActive },
                    capture: { [weak watcher] in watcher?.poll() },
                    dismiss: { weakModel?.onDismiss?() },
                    askForAccess: { weakModel?.push(.pasteAccess, query: "") },
                    onClose: { weakModel?.pop() }
                )
            default:
                return nil
            }
        }
        weakModel = model
        model.onShow = { [weak expander] in
            expander?.handle(.boundary)
            scripts.refresh()
        }
        let panelController = PanelController(model: model)
        self.model = model
        self.panelController = panelController

        // The other app waits for the call to return, so the panel opens after it.
        let promptService = AIPromptServiceProvider(frontApps: frontApps) { [weak panelController] handoff in
            Task { @MainActor in panelController?.showPrompts(given: handoff) }
        }
        self.promptService = promptService
        NSApp.servicesProvider = promptService
        // Lists the item of a copy that was just installed or updated without a logout.
        NSUpdateDynamicServices()

        installMainMenu()
        installStatusItem()
        updater?.onPendingChange = { [weak self] in self?.updateStatusIcon() }

        hotKeys.onFire = { [weak self, weak panelController] action in
            if let url = action.appURL {
                guard self?.hotKeySettings?.action(id: action.id) != nil else { return }
                performer.perform(.open(url))
                return
            }
            if action.scriptURL != nil {
                guard self?.hotKeySettings?.action(id: action.id) != nil else { return }
                Task { @MainActor in
                    await scripts.refreshed()
                    panelController?.toggle(script: action.id)
                }
                return
            }
            if let id = action.promptID {
                guard self?.hotKeySettings?.action(id: action.id) != nil else { return }
                panelController?.run(prompt: id)
                return
            }
            switch action.target {
            case nil:
                panelController?.toggle()
            case .screen(let screen):
                panelController?.toggle(screen: screen)
            case .windowLayout(let layout):
                windowManager.perform(layout, on: frontApps.current)
            case .system(let command):
                performer.perform(.system(command))
            case .settings:
                self?.settingsWindow?.show()
            case .pasteSequence(.next):
                let panelWasOpen = panelController?.isVisible ?? false
                panelController?.hide()
                sequencer.press(panelWasOpen: panelWasOpen)
            case .pasteSequence(.restart):
                sequencer.restart()
            case .webSearch:
                break
            }
        }
        hotKeys.refresh()
        hotKeys.updatePrompts(promptStore.hotKeyActions)
        // Script hotkeys register once the folder has been read.
        scripts.refresh()
        for action in HotKeyAction.allCases where hotKeys.unavailable.contains(action) {
            NSLog("Cut and Run: could not register the \(action.title) hotkey")
        }

        Task { await root.refreshApps() }
        Task {
            let panes = await Task.detached {
                SettingsPaneCatalog.panes(in: SystemSettingsScanner.environment())
            }.value
            root.updateSettingsPanes(panes)
        }
        updater?.start()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let scriptRuns, scriptRuns.hasUnendedRuns else { return .terminateNow }
        // Finishes when every run has ended or after 2 seconds, whichever is first.
        let done = AsyncStream<Void>.makeStream()
        Task {
            await scriptRuns.stopAll()
            done.continuation.finish()
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            done.continuation.finish()
        }
        Task {
            for await _ in done.stream {}
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static func reportSystemFailure(_ command: SystemCommand, _ failure: SystemCommandRunner.Failure) -> Bool {
        let alert = NSAlert()
        let title = CommandCatalog.systemCommands.first { $0.target == .system(command) }?.title
        alert.messageText = "Couldn’t run \(title ?? "system command")"
        switch failure {
        case .permission:
            alert.informativeText = "Enable Cut and Run in System Settings under Privacy & Security → Accessibility, then try Lock Screen again."
            alert.addButton(withTitle: "Request Access")
            alert.addButton(withTitle: "Cancel")
        case .shortcutUnavailable:
            alert.informativeText = "Control-Command-Q is unavailable. Check your keyboard layout and Cut and Run hotkeys."
        case .postingUnavailable:
            alert.informativeText = "Cut and Run couldn’t send the Control-Command-Q shortcut."
        case .sleepFailed:
            alert.informativeText = "macOS couldn’t complete the sleep request."
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return failure == .permission && response == .alertFirstButtonReturn
    }

    /// Returns whether the user chose the failure's action.
    private static func reportPasteSequenceFailure(_ failure: PasteSequenceFailure) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Paste Sequentially"
        alert.informativeText = failure.message
        if let actionTitle = failure.actionTitle {
            alert.addButton(withTitle: actionTitle)
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.addButton(withTitle: "OK")
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return failure.actionTitle != nil && response == .alertFirstButtonReturn
    }

    private static func confirmForceQuit(appName: String) -> Bool {
        let alert = forceQuitAlert(appName: appName)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The second button is Force Quit. Return and Escape both cancel.
    static func forceQuitAlert(appName: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Force quit \(appName)?"
        alert.informativeText = "\(appName) closes at once, and changes that were not saved are lost."
        let cancel = alert.addButton(withTitle: "Cancel")
        let forceQuit = alert.addButton(withTitle: "Force Quit")
        forceQuit.hasDestructiveAction = true
        forceQuit.keyEquivalent = ""
        // A button has one key, and NSAlert gives one titled Cancel only Escape. An invisible one adds Escape.
        cancel.keyEquivalent = "\r"
        let escape = NSButton(frame: .zero)
        escape.isTransparent = true
        escape.refusesFirstResponder = true
        escape.setAccessibilityElement(false)
        escape.keyEquivalent = "\u{1B}"
        escape.target = cancel
        escape.action = #selector(NSButton.performClick(_:))
        alert.window.contentView?.addSubview(escape)
        return alert
    }

    private static func reportAppControlFailure(_ failure: AppControlFailure, appName: String) {
        let alert = NSAlert()
        alert.messageText = appName
        alert.informativeText = failure.text(app: appName)
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func showLauncher(_ sender: Any?) {
        panelController?.show()
    }

    @objc private func showSettings(_ sender: Any?) {
        settingsWindow?.show()
    }

    @objc private func stopScripts(_ sender: Any?) {
        Task { await scriptRuns?.stopAll() }
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        updater?.checkForUpdates()
    }

    private func settingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Settings\u{2026}", action: #selector(showSettings(_:)), keyEquivalent: ",")
        item.target = self
        return item
    }

    /// `validateMenuItem` keeps its title current.
    private func updateMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: Self.updateMenuTitle(pendingVersion: nil),
            action: #selector(checkForUpdates(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }

    nonisolated static func updateMenuTitle(pendingVersion: String?) -> String {
        guard let pendingVersion else { return "Check for Updates\u{2026}" }
        return "Update Available (\(pendingVersion))\u{2026}"
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Cut and Run")
        appMenu.addItem(settingsMenuItem())
        appMenu.addItem(updateMenuItem())
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit Cut and Run",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for item in editMenu.items {
            item.target = nil
        }
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        let close = windowMenu.addItem(
            withTitle: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        close.target = nil
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        let show = NSMenuItem(title: "Show Cut and Run", action: #selector(showLauncher(_:)), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        menu.addItem(settingsMenuItem())
        menu.addItem(updateMenuItem())
        let stop = NSMenuItem(title: "Stop Running Scripts", action: #selector(stopScripts(_:)), keyEquivalent: "")
        stop.target = self
        menu.addItem(stop)
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit Cut and Run",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.menu = menu
        statusItem = item
        updateStatusIcon()
    }

    /// The menu bar icon, with a dot while an update is waiting.
    private func updateStatusIcon() {
        let image = NSImage(named: "MenuBarIcon")
        image?.isTemplate = true
        image?.accessibilityDescription = "Cut and Run"
        statusItem?.button?.image = updater?.pendingVersion == nil ? image : image.map(Self.badged)
    }

    /// A template copy of `icon` with a small filled dot in its top right corner.
    private static func badged(_ icon: NSImage) -> NSImage {
        let image = NSImage(size: icon.size, flipped: false) { bounds in
            let diameter = bounds.width * 0.28
            let dot = NSRect(
                x: bounds.maxX - diameter, y: bounds.maxY - diameter, width: diameter, height: diameter
            )
            // The icon is cut away around the dot, which would otherwise merge with it.
            NSGraphicsContext.saveGraphicsState()
            let clip = NSBezierPath(rect: bounds)
            clip.append(NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)))
            clip.windingRule = .evenOdd
            clip.addClip()
            icon.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Cut and Run, update available"
        return image
    }
}

extension AppDelegate: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(stopScripts(_:)):
            return scriptRuns?.isRunning == true
        case #selector(checkForUpdates(_:)):
            menuItem.title = Self.updateMenuTitle(pendingVersion: updater?.pendingVersion)
            return updater?.canCheckForUpdates == true || updater?.pendingVersion != nil
        default:
            return true
        }
    }
}
