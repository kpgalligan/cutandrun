import Foundation
import MaceyCore
import Observation

/// `.screenCommand` and `.dismissingCommand` ids the emoji screen handles.
public enum EmojiCommand {
    public static let paste = "paste"
    public static let copy = "copy"
    public static let pin = "pin"
    public static let unpin = "unpin"
    public static let clearRecent = "clear-recent"
    public static let allowPaste = "allow-paste"
    /// Followed by `EmojiSkinTone.rawValue` or "default".
    public static let tonePrefix = "tone:"
}

/// State of the pushed emoji and symbol picker: query, selected cell and the paste target.
@MainActor
@Observable
public final class EmojiScreenModel: ScreenModel, PasteSource {
    private static let defaultTone = "default"
    private static let readOnlyNotice = "Pins, recent emoji and the skin tone cannot be saved: "
        + "emoji.json is unreadable or from a newer Cut and Run."
    private static let failedNotice = "Could not save that change. "
        + "Check the Cut and Run folder in Application Support."

    public let title = "Emoji and Symbols"
    public let placeholder = "Search emoji and symbols by name"
    /// The app that was frontmost when the screen opened.
    public let target: FrontApp?

    @ObservationIgnored private let catalog: EmojiCatalog
    @ObservationIgnored private let store: EmojiStore
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings

    private var storedQuery: String
    private var storedIndex = 0
    /// Whether the last Pin, Unpin, Clear or tone command could not be saved.
    private var changeFailed = false
    /// Goes up whenever the selected cell must be brought into view. The row's id cannot say so: it often
    /// stays the same when the list changes.
    public private(set) var scrollRequest = 0

    private struct Lists {
        let sections: [EmojiSection]
        let rows: [EmojiGridRow]
        let count: Int
    }

    @ObservationIgnored private var kept: (query: String, preferences: EmojiPreferences, lists: Lists)?

    public init(
        query: String,
        catalog: EmojiCatalog,
        store: EmojiStore,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings
    ) {
        self.catalog = catalog
        self.store = store
        self.clipboard = clipboard
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.target = frontApps.current
        self.storedQuery = query
    }

    public var query: String {
        get { storedQuery }
        set {
            guard newValue != storedQuery else { return }
            storedQuery = newValue
            storedIndex = 0
            changeFailed = false
            scrollRequest += 1
        }
    }

    public var rows: [EmojiGridRow] {
        lists.rows
    }

    public var selectedRowID: Int? {
        guard let selectedIndex else { return nil }
        return rows.first { ($0.start..<$0.start + $0.entries.count).contains(selectedIndex) }?.id
    }

    /// A flat index over all sections; nil when nothing is listed.
    public var selectedIndex: Int? {
        let count = lists.count
        return count > 0 ? min(storedIndex, count - 1) : nil
    }

    public var selectedEntry: EmojiEntry? {
        selectedCell?.entry
    }

    public var tone: EmojiSkinTone? {
        store.preferences.skinTone
    }

    public var notice: String? {
        if store.isReadOnly { return Self.readOnlyNotice }
        if changeFailed { return Self.failedNotice }
        if target == nil { return "No app to paste into, so Return copies." }
        return pasteSettings.copyInstead ? PasteSettings.copyNotice : nil
    }

    func isPinned(_ entry: EmojiEntry) -> Bool {
        store.preferences.pinned.contains(entry.id)
    }

    public var selectedResult: SearchResult? {
        guard let entry = selectedEntry else { return nil }
        var actions = verbActions
        actions.append(pinAction(entry))
        if !store.preferences.recent.isEmpty {
            actions.append(command(EmojiCommand.clearRecent, "Clear Recently Used"))
        }
        actions += toneActions
        if target != nil, !permission.isGranted {
            actions.append(command(EmojiCommand.allowPaste, "Allow Paste to Apps"))
        }
        let shown = entry.string(tone: tone)
        return SearchResult(
            id: "emoji:" + entry.id,
            title: "\(shown) \(entry.name)",
            subtitle: entry.group,
            kind: .command,
            alias: nil,
            icon: .emoji(shown),
            actions: actions
        )
    }

    /// Copies when Return pastes and pastes when Return copies. nil without a target.
    public var alternateAction: ResultAction? {
        guard target != nil, selectedEntry != nil else { return nil }
        return verbActions.last.map { action in
            ResultAction(
                id: action.id, title: action.id == EmojiCommand.copy ? "Copy" : "Paste", effect: action.effect
            )
        }
    }

    public var shortcuts: [ScreenShortcut] {
        guard let entry = selectedEntry else { return [] }
        let pin = pinAction(entry)
        return [ScreenShortcut(key: "p", title: pin.title, action: pin, showsHint: false)]
    }

    public func moveSelection(by delta: Int) {
        guard let selectedIndex else { return }
        storedIndex = EmojiGrid.index(
            from: selectedIndex, movingRows: delta, sectionCounts: lists.sections.map(\.entries.count)
        )
        scrollRequest += 1
    }

    /// False, changing nothing, when nothing is listed.
    @discardableResult
    public func moveSideways(by delta: Int) -> Bool {
        guard let selectedIndex else { return false }
        storedIndex = EmojiGrid.index(from: selectedIndex, movingCells: delta, count: lists.count)
        scrollRequest += 1
        return true
    }

    public func select(index: Int) {
        guard (0..<lists.count).contains(index) else { return }
        storedIndex = index
    }

    public func perform(command: String) {
        switch command {
        case EmojiCommand.paste:
            pasteSelection()
        case EmojiCommand.copy:
            copySelection()
        case EmojiCommand.pin:
            guard let entry = selectedEntry else { return }
            change { store.setPinned(true, id: entry.id) }
        case EmojiCommand.unpin:
            guard let entry = selectedEntry else { return }
            change { store.setPinned(false, id: entry.id) }
        case EmojiCommand.clearRecent:
            change { store.clearRecent() }
        case EmojiCommand.allowPaste:
            permission.requestAndOpenSettings()
        default:
            guard command.hasPrefix(EmojiCommand.tonePrefix) else { return }
            let name = String(command.dropFirst(EmojiCommand.tonePrefix.count))
            let tone = EmojiSkinTone(rawValue: name)
            guard tone != nil || name == Self.defaultTone else { return }
            change { store.setSkinTone(tone) }
        }
    }

    public func copySelection() {
        guard let entry = selectedEntry else { return }
        clipboard.write(.text(entry.string(tone: tone)))
        store.recordUse(id: entry.id)
    }

    // MARK: - Private

    /// Built once per change of the query or the preferences. Reading both keeps views observing.
    private var lists: Lists {
        let query = storedQuery
        let preferences = store.preferences
        if let kept, kept.query == query, kept.preferences == preferences { return kept.lists }
        let sections = catalog.sections(query: query, preferences: preferences)
        let lists = Lists(
            sections: sections,
            rows: EmojiGrid.rows(sections),
            count: sections.reduce(0) { $0 + $1.entries.count }
        )
        kept = (query, preferences, lists)
        return lists
    }

    private var selectedCell: (section: String, entry: EmojiEntry)? {
        guard var index = selectedIndex else { return nil }
        for section in lists.sections {
            if index < section.entries.count { return (section.title, section.entries[index]) }
            index -= section.entries.count
        }
        return nil
    }

    /// Saves a change and keeps the selection on the same entry in the same section, or on its flat index
    /// when that cell is gone.
    private func change(_ save: () -> Bool) {
        let cell = selectedCell
        let index = selectedIndex
        changeFailed = !save()
        scrollRequest += 1
        guard let cell, let index else { return }
        storedIndex = self.index(of: cell.entry, in: cell.section) ?? min(index, max(lists.count - 1, 0))
    }

    private func index(of entry: EmojiEntry, in title: String) -> Int? {
        var start = 0
        for section in lists.sections {
            if section.title == title {
                return section.entries.firstIndex(of: entry).map { start + $0 }
            }
            start += section.entries.count
        }
        return nil
    }

    private func pasteSelection() {
        guard let target, permission.isGranted, let entry = selectedEntry else { return }
        clipboard.write(.text(entry.string(tone: tone)))
        paster.paste(into: target)
        // The paste is done either way, so a pick that cannot be saved says nothing.
        store.recordUse(id: entry.id)
    }

    /// Paste and copy in the order the settings ask for; only copy without a target.
    private var verbActions: [ResultAction] {
        let copy = ResultAction(
            id: EmojiCommand.copy, title: "Copy to Clipboard", effect: .dismissingCommand(EmojiCommand.copy)
        )
        guard let target else { return [copy] }
        let paste = ResultAction(
            id: EmojiCommand.paste,
            title: "Paste to \(target.name)",
            effect: permission.isGranted
                ? .dismissingCommand(EmojiCommand.paste)
                : .pushScreen(.pasteAccess, query: "")
        )
        return pasteSettings.copyInstead ? [copy, paste] : [paste, copy]
    }

    /// One for every tone but the current one.
    private var toneActions: [ResultAction] {
        let tones: [EmojiSkinTone?] = [nil] + EmojiSkinTone.allCases
        return tones.filter { $0 != tone }.map { tone in
            let sample = "👋" + (tone.map { String($0.scalar) } ?? "")
            return command(
                EmojiCommand.tonePrefix + (tone?.rawValue ?? Self.defaultTone),
                "Skin Tone: \(tone?.title ?? "Default") \(sample)"
            )
        }
    }

    private func pinAction(_ entry: EmojiEntry) -> ResultAction {
        isPinned(entry) ? command(EmojiCommand.unpin, "Unpin") : command(EmojiCommand.pin, "Pin")
    }

    private func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }
}
