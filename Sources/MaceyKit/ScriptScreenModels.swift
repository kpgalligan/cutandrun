import Foundation
import MaceyCore
import Observation

@MainActor
@Observable
final class ScriptListScreenModel: ScreenModel {
    let title = "Script Commands"
    let placeholder = "Search scripts by name"
    private let store: ScriptStore
    private let runs: ScriptRunCenter
    private var index = 0
    var query = "" {
        didSet { index = 0 }
    }

    init(store: ScriptStore, runs: ScriptRunCenter) {
        self.store = store
        self.runs = runs
    }

    var results: [SearchResult] {
        let rows = store.entries.map(row)
        guard !query.isEmpty else { return rows }
        return rows.compactMap { row -> (row: SearchResult, score: Int)? in
            guard let score = FuzzyMatcher.score(query: query, candidate: row.title) else { return nil }
            return (row, score)
        }.sorted { $0.score > $1.score }.map(\.row)
    }

    /// The script's result, with the state of its run in place of the subtitle.
    private func row(for entry: ScriptEntry) -> SearchResult {
        let result = entry.result
        guard let state = runs.states[entry.id] else { return result }
        return SearchResult(
            id: result.id, title: result.title, subtitle: state.summary, kind: result.kind, alias: result.alias,
            icon: result.icon, actions: result.actions
        )
    }

    var status: String? {
        if store.directory == nil { return "Choose a script folder in Settings → General." }
        if store.isLoading { return "Looking for scripts…" }
        if let notice = store.notice { return notice }
        if store.entries.isEmpty { return "No scripts in this folder." }
        return results.isEmpty ? "No matching scripts." : nil
    }

    var selection: Int { min(index, max(0, results.count - 1)) }

    var selectedResult: SearchResult? {
        let rows = results
        return rows.isEmpty ? nil : rows[min(index, rows.count - 1)]
    }

    func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        self.index = index
    }

    func moveSelection(by delta: Int) {
        index = min(max(0, selection + delta), max(0, results.count - 1))
    }
}

@MainActor
@Observable
final class ScriptInputScreenModel: ScreenModel {
    let title = "Script"
    let scriptID: String
    private let store: ScriptStore
    private let runs: ScriptRunCenter
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    private let openedEntry: ScriptEntry?
    private var active = true
    private var input = ""
    /// One per argument, "" for dropdowns.
    private(set) var texts: [String]
    /// One per argument, 0 for non-dropdowns.
    private(set) var choiceIndexes: [Int]
    /// nil for a script without metadata or without arguments.
    private(set) var focusedArgument: Int?
    /// Goes up each time the focused argument's field should take keyboard focus again.
    private(set) var focusRequest = 0
    private(set) var isConfirming = false
    /// The argument of a script without metadata. Metadata arguments may hold secrets and are never shown.
    private(set) var submittedInput: String?
    private var inputError: String?

    init(
        scriptID: String,
        store: ScriptStore,
        runs: ScriptRunCenter,
        dismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.scriptID = scriptID
        self.store = store
        self.runs = runs
        self.dismiss = dismiss
        let entry = store.entries.first { $0.id == scriptID }
        openedEntry = entry
        let count = entry?.metadata?.arguments.count ?? 0
        texts = Array(repeating: "", count: count)
        choiceIndexes = Array(repeating: 0, count: count)
        focusedArgument = count > 0 ? 0 : nil
    }

    var isRunning: Bool { runs.states[scriptID] == .running }

    var output: ScriptOutput? {
        guard case .finished(let output, _) = runs.states[scriptID] else { return nil }
        return output
    }

    /// What to show for `output`; nil until a run has ended.
    var resultText: String? {
        guard case .finished(_, let text) = runs.states[scriptID] else { return nil }
        return text
    }

    var errorMessage: String? {
        if let inputError { return inputError }
        guard case .failed(let message) = runs.states[scriptID] else { return nil }
        return message
    }

    var runTask: Task<Void, Never>? { runs.task(for: scriptID) }

    /// Whether the run in flight continues after the panel hides.
    var runsInBackground: Bool { runs.continuesInBackground(scriptID) }

    var metadata: ScriptMetadata? { openedEntry?.metadata }
    var arguments: [ScriptArgument] { metadata?.arguments ?? [] }
    var placeholder: String { metadata?.title ?? "Enter one argument or leave blank" }

    var query: String {
        get { input }
        set {
            guard metadata == nil else { return }
            input = newValue
        }
    }

    /// Whether keys go to the search field: a dropdown has no field of its own.
    var searchFieldHasFocus: Bool {
        guard let focusedArgument else { return true }
        return arguments[focusedArgument].kind == .dropdown
    }

    var entry: ScriptEntry? {
        guard let openedEntry, store.entries.contains(openedEntry) else { return nil }
        return openedEntry
    }

    var selectedResult: SearchResult? {
        guard active, !isRunning, let entry else { return nil }
        let row = entry.result
        let title = isConfirming ? "Confirm and Run" : "Run Script"
        return SearchResult(
            id: row.id, title: row.title, subtitle: row.subtitle, kind: row.kind, alias: nil, icon: row.icon,
            actions: [ResultAction(id: "run-script", title: title, effect: .screenCommand("run-script"))]
        )
    }

    /// Up and Down change the focused dropdown.
    func moveSelection(by delta: Int) {
        guard active, let index = focusedArgument, arguments[index].kind == .dropdown else { return }
        let choice = min(max(0, choiceIndexes[index] + delta), arguments[index].choices.count - 1)
        guard choice != choiceIndexes[index] else { return }
        choiceIndexes[index] = choice
        clearError()
        isConfirming = false
    }

    func setText(_ text: String, at index: Int) {
        guard active, arguments.indices.contains(index), arguments[index].kind != .dropdown else { return }
        texts[index] = text
        clearError()
        isConfirming = false
        focus(index)
    }

    private func clearError() {
        inputError = nil
        runs.clearFailure(scriptID)
    }

    func focus(_ index: Int) {
        guard active, arguments.indices.contains(index), index != focusedArgument else { return }
        focusedArgument = index
        isConfirming = false
    }

    /// Asks for the focused argument's field to take keyboard focus, even if it is already the focused argument.
    func requestArgumentFocus() {
        guard active, focusedArgument != nil else { return }
        focusRequest += 1
    }

    func perform(command: String) {
        switch command {
        case "run-script": submit()
        case ScreenCommand.tab: moveFocus(by: 1)
        case ScreenCommand.backTab: moveFocus(by: -1)
        default: break
        }
    }

    private func moveFocus(by delta: Int) {
        guard let focusedArgument else { return }
        focus((focusedArgument + delta + arguments.count) % arguments.count)
        requestArgumentFocus()
    }

    private func submit() {
        guard active, !isRunning, let entry, let directory = store.directory else { return }
        runs.stop(scriptID)
        inputError = nil
        submittedInput = nil
        guard let values = submittedValues() else {
            isConfirming = false
            return
        }
        guard !values.contains(where: { $0.utf8.contains(0) }) else {
            isConfirming = false
            inputError = "Remove the null character from the argument."
            return
        }
        if entry.metadata?.needsConfirmation == true, !isConfirming {
            isConfirming = true
            return
        }
        isConfirming = false
        if entry.metadata == nil { submittedInput = input }
        runs.start(entry, in: directory, arguments: values) { [weak self] in
            guard let self, self.active, self.metadata?.mode == .silent, self.output?.end == .exited(0) else { return }
            self.dismiss()
        }
    }

    /// The values to pass to the script, or nil after reporting the first required argument left blank.
    private func submittedValues() -> [String]? {
        guard metadata != nil else { return [input] }
        var values: [String] = []
        for (index, argument) in arguments.enumerated() {
            if argument.kind == .dropdown {
                values.append(argument.encoded(argument.choices[choiceIndexes[index]].value))
                continue
            }
            let text = texts[index]
            if !argument.isOptional, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inputError = "Enter \(argument.placeholder)."
                focus(index)
                requestArgumentFocus()
                return nil
            }
            values.append(argument.encoded(text))
        }
        return values
    }

    /// Stops this script's run, whichever screen started it, and forgets its outcome.
    func stopRun() {
        runs.stop(scriptID)
    }

    /// A run started from a script with metadata continues; anything else is stopped and forgotten.
    func teardown() {
        active = false
        if !runsInBackground { runs.stop(scriptID) }
        isConfirming = false
        // Keeps one element per argument because the view may be drawn once more.
        texts = texts.map { _ in "" }
    }
}
