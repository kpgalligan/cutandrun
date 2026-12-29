import Foundation
import MaceyCore
import Observation

/// `.screenCommand` ids and action ids of the AI prompt screens.
public enum AIPromptCommand {
    public static let run = "run"
    public static let edit = "edit"
    public static let new = "new"
    public static let delete = "delete"
    public static let restoreBuiltIns = "restore-built-ins"
    public static let save = "save"
    public static let discard = "discard"
    public static let send = "send"
    public static let sendTrust = "send-trust"
    public static let sendReview = "send-review"
    public static let stop = "stop"
    public static let retry = "retry"
    public static let review = "review"
    public static let paste = "paste"
    public static let pasteAnyway = "paste-anyway"
    public static let copy = "copy"
    public static let useClipboard = "use-clipboard"
    public static let openAccessibility = "open-accessibility"
    public static let cancel = "cancel"
    public static let trust = "trust"
    public static let reviewAlways = "review-always"
    public static let setHotKey = "set-hotkey"
    /// Followed by a model id.
    public static let modelPrefix = "model:"
}

/// State of the pushed AI Prompts screen: the saved prompts that match the query.
@MainActor
@Observable
public final class AIPromptsScreenModel: ScreenModel {
    static let resultID = "macey.ai-prompts"
    static let readOnlyNotice = "Your saved prompts could not be read, so only the built-in ones are here and changes are off."
    static let deleteFailedNotice = "Could not delete the prompt. Try again."
    static let trustFailedNotice = "Could not save the change. Try again."
    static let restoreFailedNotice = "Could not restore the built-in prompts. Try again."
    static let noTextNotice = "The menu item came with no text, so prompts run on the text selected in the front app."

    public let title = "AI Prompts"
    public let placeholder = "Search prompts by name or instruction"

    @ObservationIgnored let store: AIPromptStore

    private var storedQuery: String
    private var storedSelection = 0
    private var problem: String?
    /// The text another app's menu item handed over. While it is set, prompts run on it and not on the selection.
    public private(set) var given: AIPromptHandoff?
    /// What `given` is and where the answer goes, nil without it. Built once, because the text has no length limit here.
    public private(set) var givenLine: String?

    public init(query: String, store: AIPromptStore) {
        self.storedQuery = query
        self.store = store
    }

    public var query: String {
        get { storedQuery }
        set {
            storedQuery = newValue
            storedSelection = 0
            problem = nil
        }
    }

    public var results: [SearchResult] {
        prompts.map { prompt in
            AIPromptStore.row(
                prompt,
                subtitle: prompt.instruction.split(whereSeparator: \.isNewline).first.map(String.init) ?? "",
                actions: [
                    AIPromptStore.runAction(prompt, onGivenText: given != nil),
                    editAction(prompt),
                    AIPromptStore.hotKeyAction(prompt),
                ] + trustActions(prompt) + [
                    newAction,
                    command(AIPromptCommand.delete, "Delete Prompt"),
                    restoreAction,
                ]
            )
        }
    }

    /// The last row when the selected one was past the end of a shorter list.
    public private(set) var selection: Int {
        get { min(storedSelection, max(prompts.count - 1, 0)) }
        set { storedSelection = newValue }
    }

    public var selectedResult: SearchResult? {
        let results = results
        if results.indices.contains(selection) {
            return results[selection]
        }
        return SearchResult(
            id: Self.resultID,
            title: title,
            subtitle: "",
            kind: .command,
            alias: nil,
            icon: .symbol(name: AIPrompt.symbol, tintHex: AIPromptStore.tintHex),
            actions: [newAction, restoreAction]
        )
    }

    public var shortcuts: [ScreenShortcut] {
        var shortcuts: [ScreenShortcut] = []
        if let prompt = selectedPrompt {
            shortcuts.append(ScreenShortcut(key: "e", title: "Edit", action: editAction(prompt)))
        }
        shortcuts.append(ScreenShortcut(key: "n", title: "New", action: newAction))
        return shortcuts
    }

    private static func line(for given: AIPromptHandoff) -> String {
        let destination = given.target.map { "The answer goes to \($0.name)." }
            ?? "There is no app to paste into, so the answer is copied."
        return "Text from the menu: \(AIPromptRunModel.characters(given.text.count)), starting "
            + "“\(AIPromptRequest.excerpt(given.text, limit: 40))”. \(destination)"
    }

    /// Why the last change failed, that no change can be saved, or that the menu item came with no text.
    public var notice: String? {
        store.isReadOnly && problem != Self.noTextNotice ? Self.readOnlyNotice : problem
    }

    /// Replaces `given`. nil clears it and says that the menu item came with no text.
    func take(_ handoff: AIPromptHandoff?) {
        given = handoff
        givenLine = handoff.map(Self.line)
        problem = handoff == nil ? Self.noTextNotice : nil
    }

    public func teardown() {
        given = nil
        givenLine = nil
    }

    public func moveSelection(by delta: Int) {
        problem = nil
        selection = min(max(selection + delta, 0), max(prompts.count - 1, 0))
    }

    public func select(_ index: Int) {
        guard prompts.indices.contains(index) else { return }
        problem = nil
        selection = index
    }

    public func select(id: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return }
        select(index)
    }

    public func perform(command: String) {
        switch command {
        case AIPromptCommand.delete:
            guard let prompt = selectedPrompt else { return }
            // The selection keeps its index, so the next prompt takes the place of the deleted one.
            problem = store.remove(id: prompt.id) ? nil : Self.deleteFailedNotice
        case AIPromptCommand.trust:
            setTrust(.trusted)
        case AIPromptCommand.reviewAlways:
            setTrust(.review)
        case AIPromptCommand.restoreBuiltIns:
            let selected = selectedPrompt?.id
            problem = store.restoreBuiltIns() ? nil : Self.restoreFailedNotice
            if problem == nil, let selected { select(id: selected) }
        default:
            break
        }
    }

    // MARK: - Private

    private var prompts: [AIPrompt] {
        store.library.matches(query: storedQuery)
    }

    private var selectedPrompt: AIPrompt? {
        let prompts = prompts
        return prompts.indices.contains(selection) ? prompts[selection] : nil
    }

    private func setTrust(_ trust: AIPromptTrust) {
        guard let prompt = selectedPrompt else { return }
        problem = store.setTrust(trust, for: prompt.id) ? nil : Self.trustFailedNotice
    }

    /// The choices the prompt does not have yet.
    private func trustActions(_ prompt: AIPrompt) -> [ResultAction] {
        AIPromptTrust.choices.filter { $0 != prompt.trust }.map { trust in
            trust == .trusted
                ? command(AIPromptCommand.trust, "Trust Prompt")
                : command(AIPromptCommand.reviewAlways, trust.title)
        }
    }

    private var newAction: ResultAction {
        ResultAction(id: AIPromptCommand.new, title: "New Prompt", effect: .pushScreen(.aiPromptEditor, query: ""))
    }

    private var restoreAction: ResultAction {
        command(AIPromptCommand.restoreBuiltIns, "Restore Built-in Prompts")
    }

    private func editAction(_ prompt: AIPrompt) -> ResultAction {
        ResultAction(
            id: AIPromptCommand.edit,
            title: "Edit Prompt",
            effect: .pushScreen(.aiPromptEditor, query: prompt.id.uuidString)
        )
    }

    private func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }
}
