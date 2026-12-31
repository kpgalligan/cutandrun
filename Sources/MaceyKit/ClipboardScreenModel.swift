import Foundation
import MaceyCore
import Observation

/// `.screenCommand` and `.dismissingCommand` ids the clipboard screen handles.
public enum ClipboardCommand {
    public static let paste = "paste"
    public static let copy = "copy"
    public static let pastePlain = "paste-plain"
    public static let copyPlain = "copy-plain"
    public static let pasteAs = "paste-as"
    public static let pin = "pin"
    public static let unpin = "unpin"
    public static let open = "open"
    public static let edit = "edit"
    public static let rename = "rename"
    public static let createSnippet = "create-snippet"
    public static let delete = "delete"
    public static let clear = "clear"
    public static let turnOn = "turn-on"
    public static let turnOff = "turn-off"
    public static let allowPaste = "allow-paste"
    public static let filterPrefix = "filter:"
    /// Followed by the code's place in the clip's `imageCodes`.
    public static let copyCodePrefix = "copy-code:"
    public static let openCodePrefix = "open-code:"
}

/// State of the pushed Clipboard History screen: filter, query, selection and the paste target.
@MainActor
@Observable
public final class ClipboardScreenModel: ScreenModel {
    static let resultID = "macey.clipboard-history"
    static let tintHex = "#a8482a"
    /// How many files one Open opens at most.
    public static let openFileLimit = 10

    public let title = "Clipboard History"
    public let placeholder = "Type to filter clipboard"
    /// The app that was frontmost when the screen opened.
    public let target: FrontApp?

    @ObservationIgnored let store: ClipboardStore
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings
    @ObservationIgnored private let open: @MainActor ([URL]) -> Void
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let readImageText: @MainActor (String) -> Void
    @ObservationIgnored private let imagePower: @MainActor () -> ImageReadingPower
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored let now: @MainActor () -> Date

    private var storedQuery: String
    public private(set) var filter: ClipFilter = .all
    private var selectedID: UUID?
    /// The clip `selectedItem` last returned.
    @ObservationIgnored private var shownID: UUID?
    /// What the last Open of the clip `id` said. `confirms` when the next Open goes ahead.
    private var openAttempt: (id: UUID, notice: String, confirms: Bool)?
    /// The image or file clip Edit was refused for, and its draft then. The notice goes when its name or
    /// draft changes.
    private var refusedEdit: (item: ClipItem, draft: ClipEditDraft?)?
    /// Set by the preview that is on screen; gets -1 for Page Up and 1 for Page Down.
    @ObservationIgnored var onScrollPreview: (@MainActor (Int) -> Void)?

    /// What the kept lists were built from.
    private struct ListKey: Equatable {
        let revision: Int
        let query: String
        let filter: ClipFilter
        let day: Date
    }

    @ObservationIgnored private var kept: (key: ListKey, sections: [ClipSection], items: [ClipItem])?
    /// How often the lists were built.
    @ObservationIgnored private(set) var sectionBuilds = 0

    public init(
        query: String,
        store: ClipboardStore,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        open: @escaping @MainActor ([URL]) -> Void,
        dismiss: @escaping @MainActor () -> Void,
        readImageText: @escaping @MainActor (String) -> Void,
        imagePower: @escaping @MainActor () -> ImageReadingPower = { ImageTextReader.systemPower() },
        calendar: Calendar = .current,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = store
        self.clipboard = clipboard
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.open = open
        self.dismiss = dismiss
        self.readImageText = readImageText
        self.imagePower = imagePower
        self.calendar = calendar
        self.now = now
        self.target = frontApps.current
        self.storedQuery = query
        selectFirst()
        store.sweepOpenedImages()
    }

    public var query: String {
        get { storedQuery }
        set {
            storedQuery = newValue
            selectFirst()
        }
    }

    public var isEnabled: Bool {
        store.isEnabled
    }

    public var accessNotice: String? {
        guard store.isEnabled else { return nil }
        switch clipboard.accessState {
        case .denied:
            return "macOS is blocking Cut and Run from reading the clipboard. Allow it in System Settings > Privacy & Security."
        case .asks:
            return "macOS may ask before Cut and Run reads a copy. Choose Allow in System Settings > Privacy & Security to stop the alerts."
        case .allowed:
            return pasteSettings.copyInstead && target != nil ? PasteSettings.copyNotice : nil
        }
    }

    /// Why Open did not open the selected clip, or what the next Open will do.
    public var openNotice: String? {
        guard store.isEnabled, let openAttempt, openAttempt.id == selectedItem?.id else { return nil }
        return openAttempt.notice
    }

    /// Says that the selected image or file clip cannot be edited.
    private var refusedEditNotice: String? {
        guard store.isEnabled, let refusedEdit, let item = selectedItem, item.id == refusedEdit.item.id,
              item.name == refusedEdit.item.name, store.editDrafts[item.id] == refusedEdit.draft else { return nil }
        return item.kind == .image
            ? "An image cannot be edited, only named. Press Cmd R to name it."
            : "Copied files cannot be edited, only named. Press Cmd R to name the clip."
    }

    /// Says that the selected clip has an edit that is not saved.
    private var draftNotice: String? {
        guard store.isEnabled, let item = selectedItem, store.editDrafts[item.id] != nil else { return nil }
        return "This clip has unsaved changes. Press Cmd \(item.isEditable ? "E" : "R") to continue."
    }

    /// Says that a search cannot find what is not read yet in some images, and when older images are read.
    /// It speaks of one kind of unread image, so that it is true of every image it counts, and fits one line.
    public var unreadNotice: String? {
        guard store.isEnabled, filter == .all || filter == .images,
              !storedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        func images(_ count: Int) -> String { count == 1 ? "1 image" : "\(count) images" }
        let counts = store.unreadImageCounts
        let missing: String
        if counts.unread > 0 {
            missing = images(counts.unread) + (counts.unread == 1
                ? " is not read yet, so search cannot find its text or QR codes."
                : " are not read yet, so search cannot find their text or QR codes.")
        } else if counts.textOnly > 0 {
            missing = "The text in \(images(counts.textOnly)) is not read yet, so search cannot find it."
        } else if counts.codesOnly > 0 {
            missing = "The QR codes in \(images(counts.codesOnly)) are not read yet, so search cannot find them."
        } else {
            return nil
        }
        switch imagePower() {
        case .power: return missing + " Older images are read while on power."
        case .battery: return missing + " Older images wait: this Mac is on battery."
        case .lowPowerMode: return missing + " Older images wait: Low Power Mode is on."
        }
    }

    public var notice: String? {
        if let notice = openNotice ?? refusedEditNotice { return notice }
        guard clipboard.accessState == .allowed else { return accessNotice }
        return draftNotice ?? unreadNotice ?? accessNotice
    }

    private static let codesUncheckedNote = "Cut and Run could not check this image for QR codes."

    /// What the preview shows under an image: each QR code under a line that says what it is, then the text
    /// read in the image. nil when there is neither.
    public func imagePreviewText(for item: ClipItem) -> String? {
        var blocks: [String] = []
        if case .found(let codes) = item.imageCodesState {
            var lines: [String] = []
            for (index, code) in codes.enumerated() {
                // Several codes start on lines of their own that count them, so that the first shows there are more.
                let isOnly = codes.count == 1
                let name = isOnly ? "QR code" : "QR code \(index + 1) of \(codes.count)"
                lines.append(name + Self.codeKind(code) + (isOnly ? ":\n" : ": ") + code.displayText)
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        if case .found(let text) = item.imageTextState {
            blocks.append(blocks.isEmpty ? text : "Text in the image:\n" + text)
            if item.imageCodesState == .unreadable { blocks.append(Self.codesUncheckedNote) }
        }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
    }

    private static func codeKind(_ code: ImageCode) -> String {
        if let host = code.hostLabel { return ", link to \(host)" }
        guard code.looksLikeWebAddress else { return "" }
        return ", an address Cut and Run will not open (it has a user name, unusual characters or more than 2,048 characters)"
    }

    /// What the preview says about an image that has no text and no QR code to show.
    public func imageTextNote(for item: ClipItem) -> String? {
        guard store.readsImageText, let text = item.imageTextState, let codes = item.imageCodesState else { return nil }
        switch (text, codes) {
        case (.notRead, .notRead): return "Reading text and QR codes…"
        case (.notRead, _): return "Reading text…"
        case (_, .notRead): return "Reading QR codes…"
        case (.found, _), (_, .found): return nil
        case (.unreadable, _): return "Cut and Run could not read this image"
        case (.noText, .unreadable): return "No text found. " + Self.codesUncheckedNote
        case (.noText, .noCodes): return "No text or QR code found in this image"
        }
    }

    /// Asks for the text and QR codes of the image being shown when either was not read yet.
    public func requestImageText(for item: ClipItem) {
        guard store.isEnabled, store.readsImageText, item.imageTextState == .notRead || item.imageCodesState == .notRead,
              let file = item.imageFile else { return }
        readImageText(file)
    }

    public var sections: [ClipSection] {
        lists.sections
    }

    /// What the empty list says.
    public var emptyMessage: String {
        if store.history.items.isEmpty {
            return "Nothing copied yet. Copy something and it shows up here."
        }
        let noun: String
        switch filter {
        case .all: return "No clips match. Try a different word or type."
        case .text: noun = "text clips"
        case .emails: noun = "email addresses"
        case .links: noun = "links"
        case .images: noun = "images"
        case .colors: noun = "colors"
        case .files: noun = "files"
        }
        return storedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "No \(noun) in clipboard history. Press Return to show all types."
            : "No \(noun) match. Press Return to search all types, or try a different word."
    }

    /// The selected item. When it is gone, the item returned last time, so that a clip listed above it
    /// does not take its place, or else the first one.
    public var selectedItem: ClipItem? {
        let items = flatItems
        func listed(_ id: UUID?) -> ClipItem? {
            id.flatMap { id in items.first { $0.id == id } }
        }
        let item = listed(selectedID) ?? listed(shownID) ?? items.first
        shownID = item?.id
        return item
    }

    public var selectedResult: SearchResult? {
        guard store.isEnabled else {
            return screenResult([command(ClipboardCommand.turnOn, "Turn On Clipboard History")])
        }
        guard let item = selectedItem else {
            var actions = [
                command(ClipboardCommand.filterPrefix + ClipFilter.all.rawValue, "Show All Types"),
                clearAction,
                command(ClipboardCommand.turnOff, "Turn Off Clipboard History"),
            ]
            if let allow = allowPasteAction {
                actions.append(allow)
            }
            return screenResult(actions)
        }

        var actions: [ResultAction]
        if Self.isText(item), item.hasFormatting {
            actions = pasteSettings.plainText
                ? plainActions + verbActions(paste: "Paste with Formatting", copy: "Copy with Formatting")
                : verbActions(paste: "Paste", copy: "Copy to Clipboard") + plainActions
        } else {
            actions = verbActions(paste: "Paste", copy: "Copy to Clipboard")
        }
        if Self.hasImageText(item) {
            actions += imageTextActions
        }
        actions += codeActions(item)
        if let pasteAs = pasteAsAction(item) {
            actions.append(pasteAs)
        }
        actions.append(pinAction(item))
        if let open = openAction(item) {
            actions.append(open)
        }
        if item.isEditable {
            actions.append(editAction(item))
        }
        actions.append(renameAction(item))
        if item.snippetText != nil {
            actions.append(ResultAction(
                id: ClipboardCommand.createSnippet,
                title: "Create Snippet",
                effect: .pushScreen(.snippetEditor, query: "clip:\(item.id.uuidString)")
            ))
        }
        actions.append(deleteAction)
        actions.append(clearAction)
        actions.append(command(ClipboardCommand.turnOff, "Turn Off Clipboard History"))
        if let allow = allowPasteAction {
            actions.append(allow)
        }
        return SearchResult(
            id: "clip:\(item.id.uuidString)",
            title: item.rowTitle,
            subtitle: item.typeLabel,
            kind: .command,
            alias: nil,
            icon: .symbol(name: item.typeSymbol, tintHex: item.kind.tintHex),
            actions: actions
        )
    }

    /// Copies when Return pastes and pastes when Return copies. nil without a target.
    public var alternateAction: ResultAction? {
        guard store.isEnabled, target != nil, let item = selectedItem else { return nil }
        let plainText = Self.isText(item) && item.hasFormatting && pasteSettings.plainText
        return verbActions(paste: "Paste", copy: "Copy", plainText: plainText).last.map { action in
            let copies = action.id == ClipboardCommand.copy || action.id == ClipboardCommand.copyPlain
            return ResultAction(id: action.id, title: copies ? "Copy" : "Paste", effect: action.effect)
        }
    }

    /// The footer has room for one hint between Return and Cmd K.
    public var showsAlternateHint: Bool {
        !shortcuts.contains(where: \.showsHint)
    }

    /// Shift Return uses plain text and Cmd T copies the text of an image; the others are only labelled in
    /// the action list. Empty while history is off, when `selectedItem` can still be a clip.
    public var shortcuts: [ScreenShortcut] {
        guard store.isEnabled, let item = selectedItem else { return [] }
        var shortcuts: [ScreenShortcut] = []
        if Self.hasImageText(item), let copy = imageTextActions.first(where: { $0.id == ClipboardCommand.copyPlain }) {
            shortcuts.append(ScreenShortcut(key: "t", title: "Copy Text", action: copy, showsHint: true))
        }
        if Self.isText(item), let action = plainActions.first {
            let title = action.id == ClipboardCommand.pastePlain ? "Paste Plain Text" : "Copy Plain Text"
            let differsFromReturn = item.hasFormatting && !pasteSettings.plainText
            shortcuts.append(ScreenShortcut(
                key: ScreenShortcut.shiftReturn, title: title, action: action, showsHint: differsFromReturn
            ))
        }
        let pin = pinAction(item)
        shortcuts.append(ScreenShortcut(key: "p", title: pin.title, action: pin, showsHint: false))
        if let open = openAction(item) {
            shortcuts.append(ScreenShortcut(key: "o", title: "Open", action: open, showsHint: false))
        }
        shortcuts.append(ScreenShortcut(key: "e", title: "Edit", action: editAction(item), showsHint: false))
        shortcuts.append(ScreenShortcut(key: "r", title: "Rename", action: renameAction(item), showsHint: false))
        shortcuts.append(ScreenShortcut(key: "d", title: "Delete", action: deleteAction, showsHint: false))
        if let pasteAs = pasteAsAction(item) {
            shortcuts.append(ScreenShortcut(key: "j", title: "Paste As", action: pasteAs, showsHint: false))
        }
        return shortcuts
    }

    /// Returns whether a clip is shown, so the key has a preview to go to.
    @discardableResult
    func scrollPreview(pages: Int) -> Bool {
        guard store.isEnabled, selectedItem != nil else { return false }
        onScrollPreview?(pages)
        return true
    }

    public func moveSelection(by delta: Int) {
        openAttempt = nil
        refusedEdit = nil
        let items = flatItems
        guard !items.isEmpty else { return }
        let current = selectedItem.flatMap { item in items.firstIndex { $0.id == item.id } } ?? 0
        let next = min(max(current + delta, 0), items.count - 1)
        selectedID = items[next].id
    }

    public func select(id: UUID) {
        openAttempt = nil
        refusedEdit = nil
        guard flatItems.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    public func setFilter(_ filter: ClipFilter) {
        self.filter = filter
        selectFirst()
    }

    public func perform(command: String) {
        switch command {
        case ClipboardCommand.paste:
            pasteSelection(plainText: false)
        case ClipboardCommand.pastePlain:
            pasteSelection(plainText: true)
        case ClipboardCommand.copy:
            copySelection()
        case ClipboardCommand.copyPlain:
            copySelection(plainText: true)
        case ClipboardCommand.pin:
            guard let item = selectedItem else { return }
            store.setPinned(true, id: item.id)
        case ClipboardCommand.unpin:
            guard let item = selectedItem else { return }
            store.setPinned(false, id: item.id)
        case ClipboardCommand.open:
            openSelection()
        case ClipboardCommand.edit:
            refuseEdit()
        case ClipboardCommand.delete:
            delete()
        case ClipboardCommand.turnOn:
            store.isEnabled = true
        case ClipboardCommand.turnOff:
            store.isEnabled = false
        case ClipboardCommand.allowPaste:
            permission.requestAndOpenSettings()
        case ScreenCommand.tab:
            let all = ClipFilter.allCases
            let index = all.firstIndex(of: filter) ?? 0
            setFilter(all[(index + 1) % all.count])
        default:
            if command.hasPrefix(ClipboardCommand.filterPrefix),
               let filter = ClipFilter(rawValue: String(command.dropFirst(ClipboardCommand.filterPrefix.count))) {
                setFilter(filter)
            } else if let code = selectedCode(command, prefix: ClipboardCommand.copyCodePrefix) {
                clipboard.write(.text(code.text))
            } else if let url = selectedCode(command, prefix: ClipboardCommand.openCodePrefix)?.webURL {
                finishOpening([url])
            }
        }
    }

    // MARK: - Private

    private var flatItems: [ClipItem] {
        lists.items
    }

    /// Built once per change of the history, query, filter or day. Reading the key keeps views observing.
    private var lists: (sections: [ClipSection], items: [ClipItem]) {
        let now = now()
        let key = ListKey(
            revision: store.revision, query: storedQuery, filter: filter, day: calendar.startOfDay(for: now)
        )
        if let kept, kept.key == key { return (kept.sections, kept.items) }
        let sections = store.history.sections(query: storedQuery, filter: filter, now: now, calendar: calendar)
        let items = sections.flatMap(\.items)
        kept = (key, sections, items)
        sectionBuilds += 1
        return (sections, items)
    }

    private static func isText(_ item: ClipItem) -> Bool {
        item.kind != .image && item.kind != .file
    }

    private static func hasImageText(_ item: ClipItem) -> Bool {
        if case .found = item.imageTextState { return true }
        return false
    }

    /// Paste and copy the text read in an image, in Return's order.
    private var imageTextActions: [ResultAction] {
        verbActions(paste: "Paste Text", copy: "Copy Text", plainText: true)
    }

    /// Copy each QR code of an image, and open the ones that are plain web links. A code whose secret was not
    /// kept has neither.
    private func codeActions(_ item: ClipItem) -> [ResultAction] {
        guard case .found(let codes) = item.imageCodesState else { return [] }
        return codes.enumerated().flatMap { index, code -> [ResultAction] in
            guard code.withheld != true else { return [] }
            let several = codes.count > 1
            let copyID = ClipboardCommand.copyCodePrefix + String(index)
            var actions = [ResultAction(
                id: copyID, title: several ? "Copy QR Code \(index + 1) Text" : "Copy QR Code Text",
                effect: .dismissingCommand(copyID)
            )]
            if let host = code.hostLabel {
                actions.append(command(
                    ClipboardCommand.openCodePrefix + String(index),
                    "Open Link to \(host)" + (several ? " (QR Code \(index + 1))" : "")
                ))
            }
            return actions
        }
    }

    /// The code `command` names after `prefix`, when history is on and the selected clip still has it.
    private func selectedCode(_ command: String, prefix: String) -> ImageCode? {
        guard command.hasPrefix(prefix), let index = Int(command.dropFirst(prefix.count)), store.isEnabled,
              case .found(let codes)? = selectedItem?.imageCodesState, codes.indices.contains(index),
              codes[index].withheld != true else { return nil }
        return codes[index]
    }

    private var plainActions: [ResultAction] {
        verbActions(paste: "Paste as Plain Text", copy: "Copy as Plain Text", plainText: true)
    }

    /// Paste and copy in the order the settings ask for; only copy without a target.
    private func verbActions(paste pasteTitle: String, copy copyTitle: String, plainText: Bool = false) -> [ResultAction] {
        let copyID = plainText ? ClipboardCommand.copyPlain : ClipboardCommand.copy
        let copy = ResultAction(id: copyID, title: copyTitle, effect: .dismissingCommand(copyID))
        guard let target else { return [copy] }
        let pasteID = plainText ? ClipboardCommand.pastePlain : ClipboardCommand.paste
        let paste = ResultAction(
            id: pasteID,
            title: "\(pasteTitle) to \(target.name)",
            effect: permission.isGranted
                ? .dismissingCommand(pasteID)
                : .pushScreen(.pasteAccess, query: plainText ? PasteAccessScreenModel.plainTextQuery : "")
        )
        return pasteSettings.copyInstead ? [copy, paste] : [paste, copy]
    }

    private func pasteSelection(plainText: Bool) {
        guard let target, permission.isGranted,
              let item = selectedItem, let payload = store.payload(for: item, plainText: plainText) else { return }
        clipboard.write(payload)
        paster.paste(into: target)
        store.moveToTop(id: item.id, at: now())
    }

    /// nil when the clip has no text to change.
    private func pasteAsAction(_ item: ClipItem) -> ResultAction? {
        guard PasteAsScreenModel.offers(item) else { return nil }
        return ResultAction(
            id: ClipboardCommand.pasteAs,
            title: item.kind == .image ? "Paste Text As…" : "Paste As…",
            effect: .pushScreen(.pasteAs, query: item.id.uuidString)
        )
    }

    private func pinAction(_ item: ClipItem) -> ResultAction {
        item.pinned
            ? command(ClipboardCommand.unpin, "Unpin")
            : command(ClipboardCommand.pin, "Pin")
    }

    /// On image and file clips it only says that they cannot be edited.
    private func editAction(_ item: ClipItem) -> ResultAction {
        guard item.isEditable else { return command(ClipboardCommand.edit, "Edit Clip") }
        return ResultAction(
            id: ClipboardCommand.edit,
            title: "Edit Clip",
            effect: .pushScreen(.clipEditor, query: ClipEditorModel.editPrefix + item.id.uuidString)
        )
    }

    private func renameAction(_ item: ClipItem) -> ResultAction {
        ResultAction(
            id: ClipboardCommand.rename,
            title: "Rename Clip",
            effect: .pushScreen(.clipEditor, query: ClipEditorModel.renamePrefix + item.id.uuidString)
        )
    }

    private func refuseEdit() {
        guard store.isEnabled, let item = selectedItem, !item.isEditable else { return }
        openAttempt = nil
        refusedEdit = (item, store.editDrafts[item.id])
    }

    private var deleteAction: ResultAction {
        command(ClipboardCommand.delete, "Delete")
    }

    private var clearAction: ResultAction {
        ResultAction(
            id: ClipboardCommand.clear, title: "Clear History…", effect: .pushScreen(.clipDeletion, query: "")
        )
    }

    /// nil when there is nothing to open. The title comes from the clip alone: files are not checked
    /// until Open is pressed.
    private func openAction(_ item: ClipItem) -> ResultAction? {
        switch item.kind {
        case .link:
            return item.webURL.map { _ in command(ClipboardCommand.open, "Open in Browser") }
        case .image:
            return command(ClipboardCommand.open, "Open Image")
        case .file:
            let count = item.filePaths.count
            guard count > 0 else { return nil }
            if count == 1 { return command(ClipboardCommand.open, "Open File") }
            return command(
                ClipboardCommand.open,
                count > Self.openFileLimit
                    ? "Open First \(Self.openFileLimit) of \(count) Files"
                    : "Open \(count) Files"
            )
        case .text, .code, .color:
            return nil
        }
    }

    private func openSelection() {
        guard store.isEnabled, let item = selectedItem else { return }
        switch item.kind {
        case .link:
            guard let url = item.webURL else { return }
            finishOpening([url])
        case .image:
            guard store.imageURL(for: item) != nil else {
                openAttempt = (item.id, "This image is no longer on disk, so it cannot be opened.", false)
                return
            }
            guard let copy = store.temporaryImageCopy(for: item) else {
                openAttempt = (item.id, "Cut and Run could not make a temporary copy of this image to open.", false)
                return
            }
            finishOpening([copy])
        case .file:
            openFiles(item)
        case .text, .code, .color:
            return
        }
    }

    /// Opening activates another app, which hides the panel, so when not every file will open the first
    /// press only says so and the second one opens them.
    private func openFiles(_ item: ClipItem) {
        let paths = item.filePaths
        guard !paths.isEmpty else { return }
        let count = paths.count
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        let found = existing.count
        let limit = Self.openFileLimit
        guard found > 0 else {
            let notice = count == 1 ? "This file no longer exists." : "None of these \(count) files exist any more."
            openAttempt = (item.id, notice, false)
            return
        }
        let confirmed = openAttempt.map { $0.id == item.id && $0.confirms } ?? false
        guard confirmed || (found == count && count <= limit) else {
            let notice: String
            if found == count {
                notice = "This clip has \(count) files. Press Cmd O again to open the first \(limit)."
            } else if found == 1 {
                notice = "Only 1 of \(count) files still exists. Press Cmd O again to open it."
            } else if found <= limit {
                notice = "Only \(found) of \(count) files still exist. Press Cmd O again to open those \(found)."
            } else {
                notice = "Only \(found) of \(count) files still exist. Press Cmd O again to open the first \(limit)."
            }
            openAttempt = (item.id, notice, true)
            return
        }
        finishOpening(existing.prefix(limit).map { URL(fileURLWithPath: $0) })
    }

    private func finishOpening(_ urls: [URL]) {
        openAttempt = nil
        refusedEdit = nil
        open(urls)
        dismiss()
    }

    private var allowPasteAction: ResultAction? {
        guard target != nil, !permission.isGranted else { return nil }
        return command(ClipboardCommand.allowPaste, "Allow Paste to Apps")
    }

    private func selectFirst() {
        openAttempt = nil
        refusedEdit = nil
        shownID = nil
        selectedID = flatItems.first?.id
    }

    private func delete() {
        guard let item = selectedItem else { return }
        let items = flatItems
        var replacement: UUID?
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            if items.indices.contains(index + 1) {
                replacement = items[index + 1].id
            } else if index > 0 {
                replacement = items[index - 1].id
            }
        }
        store.remove(id: item.id)
        selectedID = replacement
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
            icon: .symbol(name: "clipboard", tintHex: Self.tintHex),
            actions: actions
        )
    }
}

extension ClipboardScreenModel: PasteSource {
    public func copySelection() {
        copySelection(plainText: false)
    }

    public func copySelection(plainText: Bool) {
        guard let item = selectedItem, let payload = store.payload(for: item, plainText: plainText) else { return }
        clipboard.write(payload)
    }
}
