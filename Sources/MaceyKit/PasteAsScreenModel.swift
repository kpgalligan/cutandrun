import Foundation
import MaceyCore
import Observation

/// `.screenCommand` ids the Paste As screen handles.
public enum PasteAsCommand {
    public static let paste = "paste"
    public static let copy = "copy"
}

/// The text Paste As changes, and what the screen needs to know about where it came from.
public struct PasteAsSource {
    public let text: String
    /// One line above the list.
    public let caption: String?
    public let monospaced: Bool
    /// Whether the text is code, whose indentation is never removed.
    public let isCode: Bool
    /// nil while `text` is still what the history holds, else why nothing can be pasted or copied.
    public let problem: @MainActor () -> String?
    /// Called after a paste, never after a copy.
    public let afterPaste: @MainActor () -> Void

    public init(
        text: String,
        caption: String?,
        monospaced: Bool,
        isCode: Bool,
        problem: @escaping @MainActor () -> String?,
        afterPaste: @escaping @MainActor () -> Void
    ) {
        self.text = text
        self.caption = caption
        self.monospaced = monospaced
        self.isCode = isCode
        self.problem = problem
        self.afterPaste = afterPaste
    }
}

/// State of the Paste As screen: the changes that fit one text, what each gives, and the paste or copy of the
/// selected one. The text and the results stay in memory until `teardown()`.
@MainActor
@Observable
public final class PasteAsScreenModel: ScreenModel, PasteSource {
    /// How long after the screen opens a double-click only selects, because its first click may have been the
    /// one on the Cmd K row that opened the screen.
    public static let clickHold: TimeInterval = LauncherModel.returnHold

    public let title = "Paste As"
    public let placeholder = "Type to filter the changes"
    /// The app that was frontmost when the screen opened.
    public let target: FrontApp?
    public let caption: String?

    /// One change, with the start of the text it gives.
    private struct Row: Sendable {
        let choice: PasteChoice
        let preview: PastePreview?
    }

    /// nil after `teardown()`.
    @ObservationIgnored private var source: PasteAsSource?
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let openedAt: Date
    @ObservationIgnored private let monospaced: Bool
    /// Works out the changes of a long text.
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    /// Set by the preview that is on screen; gets -1 for Page Up and 1 for Page Down.
    @ObservationIgnored var onScrollPreview: (@MainActor (Int) -> Void)?

    private var rows: [Row] = []
    private var storedQuery = ""
    /// Whether the changes are still being worked out. Never true for a short text.
    public private(set) var isWorking = false
    public private(set) var selection = 0

    public init(
        source: PasteAsSource,
        clipboard: any ClipboardAccess,
        target: FrontApp?,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        now: @escaping @MainActor () -> Date = { Date() },
        dismiss: @escaping @MainActor () -> Void
    ) {
        self.source = source
        self.clipboard = clipboard
        self.target = target
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.now = now
        self.dismiss = dismiss
        caption = source.caption
        monospaced = source.monospaced
        openedAt = now()

        let text = source.text
        let isCode = source.isCode
        if PasteTransforms.isShort(text) {
            rows = Self.rows(for: text, code: isCode)
        } else {
            isWorking = true
            work = Task.detached(priority: .userInitiated) { [weak self] in
                let rows = Self.rows(for: text, code: isCode)
                await self?.finish(rows)
            }
        }
    }

    /// `query` is a clip's UUID. nil when history is off, the clip is gone or `offers` is false.
    public static func make(
        query: String,
        store: ClipboardStore,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        now: @escaping @MainActor () -> Date = { Date() },
        dismiss: @escaping @MainActor () -> Void
    ) -> PasteAsScreenModel? {
        guard store.isEnabled, let id = UUID(uuidString: query),
              let item = store.history.items.first(where: { $0.id == id }), offers(item),
              let text = text(of: item) else { return nil }
        let caption: String?
        if item.kind == .image {
            caption = "This is the text read in the image."
        } else {
            caption = item.hasFormatting ? "This clip has formatting. Paste As gives plain text." : nil
        }
        let check = ClipCheck(store: store, id: id, text: text)
        return PasteAsScreenModel(
            source: PasteAsSource(
                text: text,
                caption: caption,
                monospaced: [.code, .link, .color].contains(item.kind),
                isCode: item.kind == .code,
                problem: { check.problem },
                afterPaste: { store.moveToTop(id: id, at: now()) }
            ),
            clipboard: clipboard,
            target: frontApps.current,
            permission: permission,
            paster: paster,
            pasteSettings: pasteSettings,
            now: now,
            dismiss: dismiss
        )
    }

    /// Whether the clip has text to change: a text, code, link or color clip, or an image whose text was read.
    public static func offers(_ item: ClipItem) -> Bool {
        text(of: item) != nil
    }

    fileprivate static func text(of item: ClipItem) -> String? {
        switch item.kind {
        case .text, .code, .link, .color:
            return item.text
        case .image:
            guard case .found(let text) = item.imageTextState else { return nil }
            return text
        case .file:
            return nil
        }
    }

    /// Filters the changes by title. A change selects the first row.
    public var query: String {
        get { storedQuery }
        set {
            storedQuery = newValue
            selection = 0
        }
    }

    public var results: [SearchResult] {
        shownRows.map(result)
    }

    /// nil when the selected row has nothing to paste, so that Return and Cmd Return do nothing.
    public var selectedResult: SearchResult? {
        guard selectedText != nil else { return nil }
        return selectedRow.map(result)
    }

    /// Copies when Return pastes and pastes when Return copies. nil without a target.
    public var alternateAction: ResultAction? {
        guard target != nil, selectedText != nil else { return nil }
        return verbActions.last.map { action in
            ResultAction(id: action.id, title: action.id == PasteAsCommand.copy ? "Copy" : "Paste", effect: action.effect)
        }
    }

    /// Why nothing can be pasted or copied any more.
    public var notice: String? {
        source?.problem()
    }

    /// What the empty list says.
    public var emptyMessage: String? {
        if isWorking { return "Working out the changes…" }
        if rows.isEmpty {
            return "Nothing to change here. Every change that fits this text would leave it exactly as it is."
        }
        return shownRows.isEmpty ? "No change matches “\(storedQuery)”." : nil
    }

    public var preview: PastePreview? {
        selectedRow?.preview
    }

    /// Why the selected change cannot be done, or that the preview does not show all of it.
    public var previewNote: String? {
        guard let row = selectedRow else { return nil }
        if case .problem(let message) = row.choice.outcome { return message + " Nothing is pasted or copied." }
        guard notice == nil, let total = row.preview?.total else { return nil }
        return "The preview stops after \(AIPromptRunModel.grouped(PasteTransforms.previewLimit)) of "
            + "\(AIPromptRunModel.grouped(total)) characters. All of it is pasted or copied."
    }

    public var previewIsMonospaced: Bool {
        guard let transform = selectedRow?.choice.transform else { return monospaced }
        return transform == .tidyJSON || transform == .cleanLink || monospaced
    }

    /// False for `clickHold` after the screen opened.
    public var activatesOnDoubleClick: Bool {
        !(0..<Self.clickHold).contains(now().timeIntervalSince(openedAt))
    }

    /// Returns whether a preview is shown, so the key has something to scroll.
    @discardableResult
    func scrollPreview(pages: Int) -> Bool {
        guard preview != nil else { return false }
        onScrollPreview?(pages)
        return true
    }

    public func moveSelection(by delta: Int) {
        selection = min(max(selection + delta, 0), max(shownRows.count - 1, 0))
    }

    public func select(_ index: Int) {
        guard shownRows.indices.contains(index) else { return }
        selection = index
    }

    public func perform(command: String) {
        switch command {
        case PasteAsCommand.paste:
            guard let target, permission.isGranted, let text = selectedText, let source else { return }
            clipboard.write(.text(text))
            paster.paste(into: target)
            source.afterPaste()
            dismiss()
        case PasteAsCommand.copy:
            guard let text = selectedText else { return }
            clipboard.write(.text(text))
            dismiss()
        default:
            break
        }
    }

    /// Only writes: the paste prompt that calls it closes the panel.
    public func copySelection() {
        guard let text = selectedText else { return }
        clipboard.write(.text(text))
    }

    public func teardown() {
        work?.cancel()
        work = nil
        source = nil
        rows = []
        isWorking = false
    }

    // MARK: - Private

    private nonisolated static func rows(for text: String, code: Bool) -> [Row] {
        PasteTransforms.choices(for: text, code: code).map { choice in
            guard case .text(let result) = choice.outcome else { return Row(choice: choice, preview: nil) }
            return Row(choice: choice, preview: PasteTransforms.preview(of: result))
        }
    }

    private func finish(_ rows: [Row]) {
        guard source != nil else { return }
        self.rows = rows
        work = nil
        isWorking = false
    }

    private var shownRows: [Row] {
        storedQuery.isEmpty
            ? rows
            : rows.filter { $0.choice.transform.title.localizedCaseInsensitiveContains(storedQuery) }
    }

    private var selectedRow: Row? {
        let shown = shownRows
        return shown.indices.contains(selection) ? shown[selection] : nil
    }

    /// Exactly what a paste or copy writes now; nil when it may write nothing.
    private var selectedText: String? {
        guard !isWorking, let source, source.problem() == nil,
              case .text(let text)? = selectedRow?.choice.outcome else { return nil }
        return text
    }

    private func result(_ row: Row) -> SearchResult {
        SearchResult(
            id: "paste-as:\(row.choice.transform.rawValue)",
            title: row.choice.transform.title,
            subtitle: row.choice.summary,
            kind: .command,
            alias: nil,
            icon: .symbol(name: "textformat", tintHex: ClipboardScreenModel.tintHex),
            actions: verbActions
        )
    }

    /// Paste and copy in the order the settings ask for; only copy without a target.
    private var verbActions: [ResultAction] {
        let copy = ResultAction(
            id: PasteAsCommand.copy, title: "Copy to Clipboard", effect: .screenCommand(PasteAsCommand.copy)
        )
        guard let target else { return [copy] }
        let paste = ResultAction(
            id: PasteAsCommand.paste,
            title: "Paste to \(target.name)",
            effect: permission.isGranted
                ? .screenCommand(PasteAsCommand.paste)
                : .pushScreen(.pasteAccess, query: "")
        )
        return pasteSettings.copyInstead ? [copy, paste] : [paste, copy]
    }
}

/// Whether a clip still has the text Paste As was opened with. Looks again only when the history changed.
@MainActor
private final class ClipCheck {
    private let store: ClipboardStore
    private let id: UUID
    private let text: String
    private var last: (revision: Int, problem: String?)

    init(store: ClipboardStore, id: UUID, text: String) {
        self.store = store
        self.id = id
        self.text = text
        last = (store.revision, nil)
    }

    /// Reading the revision keeps views observing.
    var problem: String? {
        let revision = store.revision
        if revision != last.revision { last = (revision, look()) }
        return last.problem
    }

    private func look() -> String? {
        guard let item = store.history.items.first(where: { $0.id == id }) else {
            return "This clip is no longer in the clipboard history, so nothing here can be pasted or copied. "
                + "Press Esc to go back."
        }
        guard PasteAsScreenModel.text(of: item) == text else {
            return "This clip changed while Paste As was open, so nothing here can be pasted or copied. "
                + "Press Esc and open Paste As again."
        }
        return nil
    }
}
