import Foundation
import MaceyCore
import Observation

/// The editor field that has the keyboard; the name is the search field.
public enum AIPromptEditorFocus: Sendable {
    case name
    case instruction
}

/// Creates or edits a prompt. Unsaved fields stay in `AIPromptStore.draft` across Esc and panel dismissal.
@MainActor
@Observable
public final class AIPromptEditorModel: ScreenModel {
    static let resultID = "macey.ai-prompt-editor"

    public let title: String
    public let placeholder = "Prompt name"

    @ObservationIgnored private let store: AIPromptStore
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let onClose: @MainActor (UUID?) -> Void
    /// The stored prompt being edited, nil for a new one.
    @ObservationIgnored private let promptID: UUID?

    private var name: String
    private var storedInstruction: String
    public private(set) var focus: AIPromptEditorFocus
    public private(set) var problem: String?

    /// `onClose` gets the id of the saved prompt, nil when nothing was saved.
    public init(
        promptID: UUID?,
        store: AIPromptStore,
        now: @escaping @MainActor () -> Date = { Date() },
        onClose: @escaping @MainActor (UUID?) -> Void
    ) {
        let existing = promptID.flatMap { store.library.prompt(id: $0) }
        self.store = store
        self.now = now
        self.onClose = onClose
        self.promptID = existing?.id
        title = existing == nil ? "New Prompt" : "Edit Prompt"
        if let draft = store.draft, draft.promptID == existing?.id {
            name = draft.name
            storedInstruction = draft.instruction
        } else {
            name = existing?.name ?? ""
            storedInstruction = existing?.instruction ?? ""
        }
        focus = existing == nil ? .name : .instruction
    }

    /// The prompt's name, typed in the search field.
    public var query: String {
        get { name }
        set {
            name = newValue
            fieldChanged()
        }
    }

    public var instruction: String {
        get { storedInstruction }
        set {
            storedInstruction = newValue
            fieldChanged()
        }
    }

    public var selectedResult: SearchResult? {
        var actions = [
            command(AIPromptCommand.save, "Save Prompt"),
            command(AIPromptCommand.discard, "Discard Changes"),
        ]
        if promptID != nil {
            actions.append(command(AIPromptCommand.delete, "Delete Prompt"))
        }
        return SearchResult(
            id: Self.resultID,
            title: title,
            subtitle: "",
            kind: .command,
            alias: nil,
            icon: .symbol(name: AIPrompt.symbol, tintHex: AIPromptStore.tintHex),
            actions: actions
        )
    }

    public var shortcuts: [ScreenShortcut] {
        [ScreenShortcut(
            key: "s", title: "Save", action: command(AIPromptCommand.save, "Save Prompt"), showsHint: !showsPrimaryHint
        )]
    }

    public var showsPrimaryHint: Bool {
        focus != .instruction
    }

    /// A field took the keyboard, by a click or from the model.
    func didTakeFocus(_ field: AIPromptEditorFocus) {
        if focus != field { focus = field }
    }

    public func moveSelection(by delta: Int) {}

    public func perform(command: String) {
        switch command {
        case AIPromptCommand.save:
            save()
        case AIPromptCommand.discard:
            store.draft = nil
            onClose(nil)
        case AIPromptCommand.delete:
            guard let promptID else { return }
            guard store.remove(id: promptID) else {
                problem = store.isReadOnly ? AIPromptsScreenModel.readOnlyNotice : AIPromptsScreenModel.deleteFailedNotice
                return
            }
            store.draft = nil
            onClose(nil)
        case ScreenCommand.tab:
            focus = focus == .name ? .instruction : .name
        default:
            break
        }
    }

    // MARK: - Private

    private func fieldChanged() {
        problem = nil
        store.draft = AIPromptDraft(promptID: promptID, name: name, instruction: storedInstruction)
    }

    private func save() {
        problem = AIPromptLibrary.problem(name: name, instruction: storedInstruction)
        guard problem == nil else { return }
        let id = promptID ?? UUID()
        let prompt = AIPrompt(
            id: id, name: name, instruction: storedInstruction, modifiedAt: now(),
            trusted: store.library.prompt(id: id)?.trusted
        )
        guard store.save(prompt) else {
            problem = store.isReadOnly
                ? AIPromptsScreenModel.readOnlyNotice
                : "Could not save the prompt. Your text is still here. Try again."
            return
        }
        store.draft = nil
        onClose(id)
    }

    private func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }
}
