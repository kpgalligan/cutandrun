import Foundation
import MaceyCore
import Observation

/// `.screenCommand` and `.dismissingCommand` ids the screenshots screen handles.
public enum ScreenshotCommand {
    public static let paste = "paste"
    public static let copy = "copy"
    public static let copyText = "copy-text"
    public static let open = "open"
    public static let reveal = "reveal"
    /// Followed by the code's place in the screenshot's `codes`.
    public static let copyCodePrefix = "copy-code:"
    public static let openCodePrefix = "open-code:"
    public static let lookAgain = "look-again"
    public static let openSettings = "open-settings"
    public static let allowPaste = "allow-paste"
}

/// What the screen shows in place of the list.
public struct ScreenshotCard: Equatable, Sendable {
    public var title: String
    public var detail: String
    public var hint: String
}

public enum ScreenshotPictureState: Equatable, Sendable {
    case loading
    case shown
    case unavailable
}

/// State of the pushed Search Screenshots screen: query, selection, the paste target and the one action that may
/// be running. It never lists a folder itself: it asks for a look, and the scanner decides.
@MainActor
@Observable
public final class ScreenshotsScreenModel: ScreenModel, PasteSource {
    private static let resultID = "macey.screenshots"
    private static let tintHex = CommandCatalog.screenshots.tintHex
    private static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()

    public let title = "Search Screenshots"
    public let placeholder = "Search screenshots by text, QR code or name"
    /// The app that was frontmost when the screen opened.
    public let target: FrontApp?

    @ObservationIgnored private let store: ScreenshotStore
    @ObservationIgnored private let access: any ScreenshotFolderAccess
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings
    @ObservationIgnored private let open: @MainActor (URL) -> Void
    @ObservationIgnored private let reveal: @MainActor (URL) -> Void
    @ObservationIgnored private let look: @MainActor () -> Void
    @ObservationIgnored private let readSelected: @MainActor (UUID) -> Void
    @ObservationIgnored private let openSettings: @MainActor () -> Void
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let askForAccess: @MainActor () -> Void
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let thumbnails: ScreenshotThumbnails

    private var storedQuery: String
    private var selectedID: UUID?
    /// The screenshot `selectedEntry` last returned.
    @ObservationIgnored private var shownID: UUID?

    /// What an action does with a screenshot that passed the check.
    private enum Action {
        case paste
        case copy
        case copyText(String)
        case openFile
        case openLink(URL)
        case reveal

        var needsImage: Bool {
            switch self {
            case .paste, .copy: return true
            case .copyText, .openFile, .openLink, .reveal: return false
            }
        }

        /// The past participle for "so nothing was …".
        var done: String {
            switch self {
            case .paste: return "pasted"
            case .copy, .copyText: return "copied"
            case .openFile, .openLink: return "opened"
            case .reveal: return "shown"
            }
        }
    }

    /// The action that runs, for the entry it began with.
    private struct Pending: Equatable {
        let number: Int
        let entryID: UUID
        let needsImage: Bool
    }

    private enum Problem {
        case missing, notDownloaded, unreadable, changed, tooLarge
    }

    private var pending: Pending?
    private var failure: (entryID: UUID, notice: String)?
    /// The image of a paste that needs Accessibility, for the prompt's Use Copy.
    @ObservationIgnored private var heldImage: ClipPayload?
    /// The actions that have not ended, also those whose result will be dropped.
    @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var actions = 0
    /// Set by the preview that is on screen; gets -1 for Page Up and 1 for Page Down.
    @ObservationIgnored var onScrollPreview: (@MainActor (Int) -> Void)?

    /// What the kept lists were built from.
    private struct ListKey: Equatable {
        let revision: Int
        let query: String
        let day: Date
    }

    @ObservationIgnored private var kept: (key: ListKey, sections: [ScreenshotSection], entries: [ScreenshotEntry])?

    public init(
        query: String,
        store: ScreenshotStore,
        access: any ScreenshotFolderAccess = SystemScreenshotFolder(),
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        open: @escaping @MainActor (URL) -> Void,
        reveal: @escaping @MainActor (URL) -> Void,
        look: @escaping @MainActor () -> Void,
        readSelected: @escaping @MainActor (UUID) -> Void,
        openSettings: @escaping @MainActor () -> Void,
        dismiss: @escaping @MainActor () -> Void,
        askForAccess: @escaping @MainActor () -> Void,
        calendar: Calendar = .current,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = store
        self.access = access
        self.clipboard = clipboard
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.open = open
        self.reveal = reveal
        self.look = look
        self.readSelected = readSelected
        self.openSettings = openSettings
        self.dismiss = dismiss
        self.askForAccess = askForAccess
        self.calendar = calendar
        self.now = now
        thumbnails = ScreenshotThumbnails { await access.thumbnail(at: $0, maxPixel: $1) }
        target = frontApps.current
        storedQuery = query
        selectFirst()
        if store.isEnabled { look() }
    }

    public var query: String {
        get { storedQuery }
        set {
            storedQuery = newValue
            selectFirst()
        }
    }

    // MARK: What is shown

    private var showsList: Bool {
        switch store.status {
        case .looking, .ready: return true
        case .off, .denied, .folderMissing, .unreadable, .moved, .waitsForSettings, .indexUnreadable: return false
        }
    }

    /// nil while the list shows.
    public var card: ScreenshotCard? {
        guard !showsList else { return nil }
        let words = store.status.words(folder: store.folder)
        return ScreenshotCard(title: words.title, detail: words.detail, hint: "Press Return to open Settings.")
    }

    public var sections: [ScreenshotSection] {
        lists.sections
    }

    /// The selected screenshot. When it is gone, the one returned last time, so that one listed above it does not
    /// take its place, or else the first one. nil while the card shows.
    public var selectedEntry: ScreenshotEntry? {
        guard showsList else { return nil }
        let entries = lists.entries
        func listed(_ id: UUID?) -> ScreenshotEntry? {
            id.flatMap { id in entries.first { $0.id == id } }
        }
        let entry = listed(selectedID) ?? listed(shownID) ?? entries.first
        shownID = entry?.id
        return entry
    }

    /// What the empty list says.
    public var emptyMessage: String {
        guard store.index.entries.isEmpty else { return "No screenshots match. Try a different word." }
        if store.status == .looking { return store.status.words(folder: store.folder).title }
        let folder = ScreenshotStateWords.name(of: store.folder)
        switch store.placeholders {
        case 0:
            return "No screenshots in \(folder) yet. New ones show up here."
        case 1:
            return "No screenshots to search in \(folder). 1 image there is only in the cloud and is left out."
        case let count:
            return "No screenshots to search in \(folder). \(Self.number(count)) images there are only in the cloud and "
                + "are left out."
        }
    }

    public var notice: String? {
        guard showsList else { return nil }
        let entry = selectedEntry
        // A screenshot that is gone leaves the list at once, and the reason must outlast its row.
        if let failure, failure.entryID == entry?.id || !store.index.entries.contains(where: { $0.id == failure.entryID }) {
            return failure.notice
        }
        if pending?.needsImage == true { return "Loading the screenshot…" }
        if store.saveFailed {
            return "The screenshot index could not be saved. What was read may be read again after a restart."
        }
        if let notice = searchNotice { return notice }
        guard entry != nil else { return nil }
        if target == nil { return "No app to paste into, so Return copies." }
        return pasteSettings.copyInstead ? PasteSettings.copyNotice : nil
    }

    /// What a search cannot find.
    private var searchNotice: String? {
        guard store.status == .ready,
              !storedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let counts = store.index.counts
        if counts.waiting > 0 {
            let missing = counts.waiting == 1
                ? "1 screenshot is not read yet, so search cannot find its text or QR codes."
                : "\(Self.number(counts.waiting)) screenshots are not read yet, so search cannot find their text or QR codes."
            switch store.readWait?.reason {
            case .battery: return missing + " Older ones wait: this Mac is on battery."
            case .lowPowerMode: return missing + " Older ones wait: Low Power Mode is on."
            case .launchDelay: return missing + " Reading starts a minute after launch."
            case nil: return missing
            }
        }
        if store.leftOut > 0 {
            return (store.leftOut == 1
                ? "1 older screenshot is left out"
                : "\(Self.number(store.leftOut)) older screenshots are left out")
                + ": only the newest \(Self.number(ScreenshotIndex.maxEntries)) are listed."
        }
        if counts.overLimit > 0 {
            return counts.overLimit == 1
                ? "1 older screenshot is found by name only: the 25 MB limit for its text is reached."
                : "\(Self.number(counts.overLimit)) older screenshots are found by name only: the 25 MB limit for their text is reached."
        }
        if store.placeholders > 0 {
            return store.placeholders == 1
                ? "1 image in this folder is only in the cloud and is not searched."
                : "\(Self.number(store.placeholders)) images in this folder are only in the cloud and are not searched."
        }
        return nil
    }

    /// The match in the text or a QR code, or else the name.
    public func rowTitle(for entry: ScreenshotEntry) -> String {
        entry.excerpt(matching: storedQuery) ?? entry.name
    }

    public func previewText(for entry: ScreenshotEntry) -> String? {
        ClipboardScreenModel.imagePreviewText(text: entry.textState, codes: entry.codesState)
    }

    /// What the preview says about a screenshot that has no text and no QR code to show.
    public func previewNote(for entry: ScreenshotEntry) -> String? {
        entry.overLimit == true
            ? "Found by name only: the 25 MB limit for screenshot text is reached."
            : ClipboardScreenModel.imageNote(text: entry.textState, codes: entry.codesState)
    }

    /// Asks for the text and QR codes of the screenshot being shown when it was not read yet.
    public func requestRead(for entry: ScreenshotEntry) {
        guard !entry.isRead else { return }
        readSelected(entry.id)
    }

    public func url(for entry: ScreenshotEntry) -> URL? {
        store.url(for: entry)
    }

    /// What VoiceOver says for a row.
    public static func rowLabel(title: String, time: String) -> String {
        "\(title), \(time)"
    }

    /// What VoiceOver says for the preview.
    public static func pictureLabel(name: String, _ state: ScreenshotPictureState) -> String {
        switch state {
        case .loading: return "Loading the preview of \(name)"
        case .shown: return "Preview of \(name)"
        case .unavailable: return "No preview of \(name)"
        }
    }

    // MARK: Actions

    public var selectedResult: SearchResult? {
        guard showsList else {
            return screenResult(canLookAgain ? [openSettingsAction, lookAgainAction] : [openSettingsAction])
        }
        guard let entry = selectedEntry else { return screenResult([lookAgainAction, openSettingsAction]) }
        var actions = verbActions
        if Self.text(of: entry) != nil { actions.append(copyTextAction) }
        actions += codeActions(entry)
        actions += [openAction, revealAction, openSettingsAction]
        if target != nil, !permission.isGranted {
            actions.append(ResultAction(
                id: ScreenshotCommand.allowPaste, title: "Allow Paste to Apps",
                effect: .dismissingCommand(ScreenshotCommand.allowPaste)
            ))
        }
        return SearchResult(
            id: "screenshot:\(entry.id.uuidString)",
            title: rowTitle(for: entry),
            subtitle: "Screenshot",
            kind: .command,
            alias: nil,
            icon: .symbol(name: CommandCatalog.screenshots.symbol, tintHex: Self.tintHex),
            actions: actions
        )
    }

    /// Copies when Return pastes and pastes when Return copies. nil without a target.
    public var alternateAction: ResultAction? {
        guard target != nil, selectedEntry != nil else { return nil }
        return verbActions.last.map { action in
            ResultAction(
                id: action.id, title: action.id == ScreenshotCommand.copy ? "Copy" : "Paste", effect: action.effect
            )
        }
    }

    /// The footer has room for one hint between Return and Cmd K.
    public var showsAlternateHint: Bool {
        !shortcuts.contains(where: \.showsHint)
    }

    public var shortcuts: [ScreenShortcut] {
        guard let entry = selectedEntry else { return [] }
        var shortcuts: [ScreenShortcut] = []
        if Self.text(of: entry) != nil {
            shortcuts.append(ScreenShortcut(key: "t", title: "Copy Text", action: copyTextAction))
        }
        shortcuts.append(ScreenShortcut(key: "o", title: "Open", action: openAction, showsHint: false))
        shortcuts.append(ScreenShortcut(key: "f", title: "Reveal", action: revealAction, showsHint: false))
        return shortcuts
    }

    public func moveSelection(by delta: Int) {
        forgetAction()
        let entries = lists.entries
        guard let selected = selectedEntry else { return }
        let current = entries.firstIndex { $0.id == selected.id } ?? 0
        selectedID = entries[min(max(current + delta, 0), entries.count - 1)].id
    }

    public func select(id: UUID) {
        forgetAction()
        guard lists.entries.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// A click on the row of the screenshot `id`. Returns whether it is a double-click, which does what Return does.
    @discardableResult
    public func click(id: UUID, clickCount: Int) -> Bool {
        select(id: id)
        return clickCount >= 2
    }

    /// Returns whether a screenshot is shown, so the key has a preview to go to.
    @discardableResult
    func scrollPreview(pages: Int) -> Bool {
        guard selectedEntry != nil else { return false }
        onScrollPreview?(pages)
        return true
    }

    public func perform(command: String) {
        // The launcher closes the panel after these two whatever they do, so a running action does not stop them.
        switch command {
        case ScreenshotCommand.openSettings: return openSettings()
        case ScreenshotCommand.allowPaste: return permission.requestAndOpenSettings()
        default: break
        }
        guard pending == nil else { return }
        if command == ScreenshotCommand.lookAgain { return look() }
        guard let entry = selectedEntry, let url = store.url(for: entry),
              let action = action(command, on: entry) else { return }
        begin(action, entry, url)
    }

    public func teardown() {
        forgetAction()
        thumbnails.drop()
        onScrollPreview = nil
    }

    /// Writes the image that the paste which needed Accessibility loaded.
    public func copySelection() {
        guard let heldImage else { return }
        clipboard.write(heldImage)
    }

    /// Returns when no action is running.
    func settled() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    // MARK: - Private

    private static func number(_ count: Int) -> String {
        AIPromptRunModel.grouped(count)
    }

    /// Built once per change of the index, query or day. Reading the key keeps views observing.
    private var lists: (sections: [ScreenshotSection], entries: [ScreenshotEntry]) {
        let now = now()
        let key = ListKey(revision: store.revision, query: storedQuery, day: calendar.startOfDay(for: now))
        if let kept, kept.key == key { return (kept.sections, kept.entries) }
        let sections = store.index.sections(query: storedQuery, now: now, calendar: calendar)
        let entries = sections.flatMap(\.entries)
        kept = (key, sections, entries)
        return (sections, entries)
    }

    private func selectFirst() {
        forgetAction()
        shownID = nil
        selectedID = lists.entries.first?.id
    }

    /// The result of an action that still runs is dropped.
    private func forgetAction() {
        pending = nil
        failure = nil
        heldImage = nil
    }

    private static func text(of entry: ScreenshotEntry) -> String? {
        if case .found(let text) = entry.textState { return text }
        return nil
    }

    /// What `command` does with `entry`; nil when it does not offer that.
    private func action(_ command: String, on entry: ScreenshotEntry) -> Action? {
        switch command {
        case ScreenshotCommand.paste:
            return target == nil ? nil : .paste
        case ScreenshotCommand.copy:
            return .copy
        case ScreenshotCommand.copyText:
            return Self.text(of: entry).map(Action.copyText)
        case ScreenshotCommand.open:
            return .openFile
        case ScreenshotCommand.reveal:
            return .reveal
        default:
            if let code = Self.code(command, prefix: ScreenshotCommand.copyCodePrefix, in: entry) {
                return .copyText(code.text)
            }
            return Self.code(command, prefix: ScreenshotCommand.openCodePrefix, in: entry)?.webURL.map(Action.openLink)
        }
    }

    /// The code `command` names after `prefix`.
    private static func code(_ command: String, prefix: String, in entry: ScreenshotEntry) -> ImageCode? {
        guard command.hasPrefix(prefix), let index = Int(command.dropFirst(prefix.count)),
              case .found(let codes) = entry.codesState, codes.indices.contains(index),
              codes[index].withheld != true else { return nil }
        return codes[index]
    }

    private func begin(_ action: Action, _ entry: ScreenshotEntry, _ url: URL) {
        forgetAction()
        actions += 1
        let number = actions
        pending = Pending(number: number, entryID: entry.id, needsImage: action.needsImage)
        tasks[number] = Task {
            await run(action, entry, url, number)
            if pending?.number == number { pending = nil }
            tasks[number] = nil
        }
    }

    /// Checks the file, loads the image when the action needs it, checks again and only then acts. Whatever comes
    /// after the user moved on is dropped.
    private func run(_ action: Action, _ entry: ScreenshotEntry, _ url: URL, _ number: Int) async {
        let before = await problem(with: entry, at: url)
        guard isCurrent(number) else { return }
        if let before { return fail(before, action, entry) }
        var image: ClipPayload?
        if action.needsImage {
            let load = await access.png(at: url)
            guard isCurrent(number) else { return }
            switch load {
            case .image(let png, let width, let height): image = .image(png: png, width: width, height: height)
            case .missing: return fail(.missing, action, entry)
            case .notDownloaded: return fail(.notDownloaded, action, entry)
            case .tooLarge: return fail(.tooLarge, action, entry)
            case .unreadable: return fail(.unreadable, action, entry)
            }
            let after = await problem(with: entry, at: url)
            guard isCurrent(number) else { return }
            if let after { return fail(after, action, entry) }
        }
        pending = nil
        finish(action, url, image: image)
    }

    /// Whether the action `number` still runs for the selected screenshot.
    private func isCurrent(_ number: Int) -> Bool {
        guard let pending, pending.number == number else { return false }
        return pending.entryID == selectedEntry?.id
    }

    /// Off the main actor: the disk can be slow.
    private func problem(with entry: ScreenshotEntry, at url: URL) async -> Problem? {
        let access = self.access
        switch await Task.detached(priority: .userInitiated, operation: { access.check(url) }).value {
        case .file(let file): return entry.isFile(file) ? nil : .changed
        case .missing: return .missing
        case .notDownloaded: return .notDownloaded
        case .unreadable: return .unreadable
        }
    }

    private func fail(_ problem: Problem, _ action: Action, _ entry: ScreenshotEntry) {
        let nothing = "so nothing was \(action.done)."
        let notice: String
        switch problem {
        case .missing:
            notice = "The screenshot you chose is no longer in the folder, \(nothing)"
        case .notDownloaded:
            notice = "This screenshot is now only in the cloud, \(nothing) Download it in Finder first."
        case .unreadable:
            notice = "Cut and Run could not read this screenshot, \(nothing)"
        case .changed:
            notice = "This screenshot changed on disk, \(nothing) Try again in a moment."
        case .tooLarge:
            notice = "This screenshot is too large to paste or copy: over 50 MB or 48 megapixels. Cmd O opens it."
        }
        failure = (entry.id, notice)
        switch problem {
        case .missing, .changed: look()
        case .notDownloaded, .unreadable, .tooLarge: break
        }
    }

    private func finish(_ action: Action, _ url: URL, image: ClipPayload?) {
        switch action {
        case .paste:
            guard let target, let image else { return }
            guard permission.isGranted else {
                heldImage = image
                return askForAccess()
            }
            clipboard.write(image)
            paster.paste(into: target)
        case .copy:
            guard let image else { return }
            clipboard.write(image)
        case .copyText(let text):
            clipboard.write(.text(text))
        case .openFile:
            open(url)
        case .openLink(let link):
            open(link)
        case .reveal:
            reveal(url)
        }
        dismiss()
    }

    /// Whether a look from here could list the folder.
    private var canLookAgain: Bool {
        switch store.status {
        case .denied, .folderMissing, .unreadable:
            guard let folder = store.folder else { return false }
            return store.folderWasListed || !ScreenshotFolder.needsConsent(folder, home: Self.home)
        case .off, .looking, .ready, .moved, .waitsForSettings, .indexUnreadable:
            return false
        }
    }

    /// Paste and copy in the order the settings ask for; only copy without a target.
    private var verbActions: [ResultAction] {
        let copy = command(ScreenshotCommand.copy, "Copy to Clipboard")
        guard let target else { return [copy] }
        let paste = command(ScreenshotCommand.paste, "Paste to \(target.name)")
        return pasteSettings.copyInstead ? [copy, paste] : [paste, copy]
    }

    private var copyTextAction: ResultAction { command(ScreenshotCommand.copyText, "Copy Text") }
    private var openAction: ResultAction { command(ScreenshotCommand.open, "Open Screenshot") }
    private var revealAction: ResultAction { command(ScreenshotCommand.reveal, "Reveal in Finder") }
    private var lookAgainAction: ResultAction { command(ScreenshotCommand.lookAgain, "Look Again") }

    private var openSettingsAction: ResultAction {
        ResultAction(
            id: ScreenshotCommand.openSettings, title: "Open Screenshot Settings",
            effect: .dismissingCommand(ScreenshotCommand.openSettings)
        )
    }

    /// Copy each QR code, and open the ones that are plain web links. A code whose secret was not kept has neither.
    private func codeActions(_ entry: ScreenshotEntry) -> [ResultAction] {
        guard case .found(let codes) = entry.codesState else { return [] }
        return codes.enumerated().flatMap { index, code -> [ResultAction] in
            guard code.withheld != true else { return [] }
            let several = codes.count > 1
            var actions = [command(
                ScreenshotCommand.copyCodePrefix + String(index),
                several ? "Copy QR Code \(index + 1) Text" : "Copy QR Code Text"
            )]
            if let host = code.hostLabel {
                actions.append(command(
                    ScreenshotCommand.openCodePrefix + String(index),
                    "Open Link to \(host)" + (several ? " (QR Code \(index + 1))" : "")
                ))
            }
            return actions
        }
    }

    private func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }

    private func screenResult(_ actions: [ResultAction]) -> SearchResult {
        SearchResult(
            id: Self.resultID,
            title: title,
            subtitle: "",
            kind: .command,
            alias: nil,
            icon: .symbol(name: CommandCatalog.screenshots.symbol, tintHex: Self.tintHex),
            actions: actions
        )
    }
}
