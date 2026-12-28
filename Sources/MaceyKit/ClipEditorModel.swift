import Foundation
import MaceyCore
import Observation

/// `.screenCommand` ids the clip editor handles.
public enum ClipEditCommand {
    public static let save = "save"
    public static let saveAndUse = "save-and-use"
    public static let discard = "discard"
}

/// The editor field that has the keyboard; the name is the search field.
public enum ClipEditorFocus: Sendable {
    case name
    case text
}

/// Edits one clip's name and, unless it is an image or files, its text. Unsaved fields stay in the
/// store's memory across Esc and panel dismissal.
@MainActor
@Observable
public final class ClipEditorModel: ScreenModel, PasteSource {
    static let resultID = "macey.clip-editor"
    static let editPrefix = "edit:"
    static let renamePrefix = "rename:"

    public let title: String
    public let placeholder = "Name (optional)"
    /// False for image and file clips, which can only be named.
    public let editsText: Bool

    @ObservationIgnored private let clipID: UUID
    /// The app that was frontmost when the editor opened.
    @ObservationIgnored public let target: FrontApp?
    @ObservationIgnored private let store: ClipboardStore
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let askForAccess: @MainActor () -> Void
    @ObservationIgnored private let onClose: @MainActor () -> Void

    private var name: String
    private var storedText: String
    public private(set) var focus: ClipEditorFocus
    private var problem: ClipEditProblem?
    /// The fields are an earlier draft that was not changed yet.
    private var restored: Bool

    /// `query` is `edit:<uuid>` or `rename:<uuid>`. nil when history is off or the clip is not in it.
    /// `askForAccess` shows the paste prompt over the editor.
    public static func make(
        query: String,
        store: ClipboardStore,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        now: @escaping @MainActor () -> Date = { Date() },
        dismiss: @escaping @MainActor () -> Void,
        askForAccess: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) -> ClipEditorModel? {
        let edits = query.hasPrefix(editPrefix)
        guard store.isEnabled, edits || query.hasPrefix(renamePrefix),
              let id = UUID(uuidString: String(query.dropFirst((edits ? editPrefix : renamePrefix).count))),
              let clip = store.history.items.first(where: { $0.id == id })
        else { return nil }
        return ClipEditorModel(
            clip: clip,
            focus: edits && clip.isEditable ? .text : .name,
            store: store,
            clipboard: clipboard,
            target: frontApps.current,
            permission: permission,
            paster: paster,
            pasteSettings: pasteSettings,
            now: now,
            dismiss: dismiss,
            askForAccess: askForAccess,
            onClose: onClose
        )
    }

    private init(
        clip: ClipItem,
        focus: ClipEditorFocus,
        store: ClipboardStore,
        clipboard: any ClipboardAccess,
        target: FrontApp?,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        now: @escaping @MainActor () -> Date,
        dismiss: @escaping @MainActor () -> Void,
        askForAccess: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        clipID = clip.id
        title = clip.isEditable ? "Edit Clip" : "Rename Clip"
        editsText = clip.isEditable
        self.focus = focus
        self.store = store
        self.clipboard = clipboard
        self.target = target
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.now = now
        self.dismiss = dismiss
        self.askForAccess = askForAccess
        self.onClose = onClose
        let draft = store.editDrafts[clip.id]
        name = draft?.name ?? clip.name ?? ""
        storedText = draft?.text ?? clip.text
        restored = draft != nil
    }

    /// The clip's name, typed in the search field.
    public var query: String {
        get { name }
        set {
            name = newValue
            fieldChanged()
        }
    }

    public var text: String {
        get { storedText }
        set {
            storedText = newValue
            fieldChanged()
        }
    }

    /// Why the last save failed, that the clip is gone, or that an earlier draft is back.
    public var notice: String? {
        if let problem { return Self.message(for: problem) }
        if clip == nil { return Self.message(for: .missing) }
        return restored
            ? "Your unsaved changes are back. Discard Changes in Cmd K returns to the saved clip."
            : nil
    }

    public var selectedResult: SearchResult? {
        var actions = [saveAction]
        if editsText {
            actions.append(saveAndUseAction(
                title: pastes.map { "Save and Paste to \($0.name)" } ?? "Save and Copy to Clipboard"
            ))
        }
        actions.append(command(ClipEditCommand.discard, "Discard Changes"))
        return SearchResult(
            id: Self.resultID,
            title: title,
            subtitle: "",
            kind: .command,
            alias: nil,
            icon: .symbol(name: "clipboard", tintHex: ClipboardScreenModel.tintHex),
            actions: actions
        )
    }

    public var alternateAction: ResultAction? {
        guard editsText else { return nil }
        return saveAndUseAction(title: pastes == nil ? "Save and Copy" : "Save and Paste")
    }

    public var shortcuts: [ScreenShortcut] {
        [ScreenShortcut(key: "s", title: "Save", action: saveAction, showsHint: !showsPrimaryHint)]
    }

    public var showsPrimaryHint: Bool {
        focus == .name
    }

    /// The text took the keyboard, by a click or from the model.
    func textDidTakeFocus() {
        if editsText, focus != .text { focus = .text }
    }

    /// The name took the keyboard, by a click or from the model.
    func nameDidTakeFocus() {
        if focus != .name { focus = .name }
    }

    /// Whether the saved clip has formatting that a change of its text would remove.
    public var hasFormatting: Bool {
        clip?.hasFormatting ?? false
    }

    /// Whether Cmd Return pastes. When false it copies.
    var usesPaste: Bool {
        pastes != nil
    }

    public func moveSelection(by delta: Int) {}

    /// For the paste prompt, which opens only after the clip was saved.
    public func copySelection() {
        _ = write(plainText: pasteSettings.plainText)
    }

    public func perform(command: String) {
        switch command {
        case ClipEditCommand.save:
            if save() { onClose() }
        case ClipEditCommand.saveAndUse:
            saveAndUse()
        case ClipEditCommand.discard:
            store.setEditDraft(nil, id: clipID)
            onClose()
        case ScreenCommand.tab:
            guard editsText else { return }
            focus = focus == .name ? .text : .name
        default:
            break
        }
    }

    // MARK: - Private

    /// The stored clip, nil once it left the history.
    private var clip: ClipItem? {
        store.history.items.first { $0.id == clipID }
    }

    /// The app Save and Paste pastes into; nil when it copies instead, because Return copies or there is
    /// no app. Missing Accessibility never turns it into a copy.
    private var pastes: FrontApp? {
        pasteSettings.copyInstead ? nil : target
    }

    /// Writes the saved clip to the clipboard; false when it could not.
    private func write(plainText: Bool) -> Bool {
        guard let clip, let payload = store.payload(for: clip, plainText: plainText) else { return false }
        clipboard.write(payload)
        return true
    }

    private func fieldChanged() {
        problem = nil
        restored = false
        let unchanged = clip.map { name == $0.name ?? "" && storedText == $0.text } ?? false
        store.setEditDraft(unchanged ? nil : ClipEditDraft(name: name, text: storedText), id: clipID)
    }

    /// Returns whether the clip was saved. When it was not, the fields and the draft stay.
    private func save() -> Bool {
        problem = store.update(id: clipID, name: name, text: editsText ? storedText : nil)
        return problem == nil
    }

    private func saveAndUse() {
        guard editsText else { return }
        let app = pastes
        guard save() else { return }
        if app != nil, !permission.isGranted {
            askForAccess()
            return
        }
        guard write(plainText: pasteSettings.plainText) else { return }
        if let app {
            paster.paste(into: app)
            store.moveToTop(id: clipID, at: now())
        }
        dismiss()
    }

    private static func message(for problem: ClipEditProblem) -> String {
        switch problem {
        case .missing:
            return "This clip is no longer in the history, so it cannot be saved. Select your text and copy it to keep it."
        case .notEditable:
            return "This clip cannot be edited, only named."
        case .empty:
            return "A clip cannot be empty. Press Esc, then delete it with Cmd D."
        case .tooLong:
            return "A clip holds at most 100,000 characters."
        case .duplicate:
            return "Another clip already has exactly this text."
        case .notSaved:
            return "The clipboard history could not be saved, so the clip is unchanged. Your text is still here. Try again."
        }
    }

    private var saveAction: ResultAction {
        command(ClipEditCommand.save, "Save Clip")
    }

    private func saveAndUseAction(title: String) -> ResultAction {
        command(ClipEditCommand.saveAndUse, title)
    }

    private func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }
}
