import Foundation
import MaceyCore
import Observation

/// Where the text a prompt runs on came from.
public enum AIPromptTextSource: Hashable, Sendable {
    case selection
    case clipboard
    /// Handed over by the menu item in another app.
    case given
}

/// What a read of the selection said about given text when the screen opened.
enum AIPromptGivenCheck: Hashable, Sendable {
    /// The selection is the given text (`AIPromptRequest.isSameText`).
    case matched
    /// The app does not share its selection, or Accessibility is off.
    case unreadable
    case unconfirmed
}

/// Why there is no text to run a prompt on.
public enum AIPromptInputProblem: Hashable, Sendable {
    case noApp
    case noPermission
    case noFocus
    case secureField
    case unsupported
    case empty
    case noAnswer
    case tooLong(count: Int, source: AIPromptTextSource)
    case clipboardEmpty
}

/// What the review shows. `request` is the value that is sent, not a copy built again.
public struct AIPromptPreview: Hashable, Sendable {
    public let prompt: AIPrompt
    public let source: AIPromptTextSource
    /// The selected, copied or given text, untrimmed.
    public let text: String
    public let editability: SelectionEditability
    public let model: AIModel
    public let request: AIRequest

    init(prompt: AIPrompt, source: AIPromptTextSource, input: SelectedText, model: AIModel) {
        self.prompt = prompt
        self.source = source
        self.text = input.text
        self.editability = input.editability
        self.model = model
        self.request = AIPromptRequest.make(prompt: prompt, text: input.text, model: model)
    }
}

public enum AIPromptRunPhase: Hashable, Sendable {
    case blocked(AIPromptInputProblem)
    case review
    case waiting
    case streaming
    case done
    case failed(String)
    case stopped
}

/// Runs one prompt: reads the selection, shows the request, sends it on Return, then pastes or copies the
/// answer. A trusted prompt sends the selection as soon as it is read. Text handed over by the menu item in
/// another app takes the place of the selection. The text and the answer live only here.
@MainActor
@Observable
public final class AIPromptRunModel: ScreenModel, PasteSource {
    /// How long commands do nothing after what Return does changed, a request was sent or Return was pressed
    /// while it ran, so that a press meant for the previous state does not send, paste or copy.
    public static let returnHold: TimeInterval = LauncherModel.returnHold
    static let resultID = "macey.ai-prompt-run"
    static let lengthLimitMessage = "The answer reached the length limit, so it is not complete."
    static let emptyAnswerMessage = "Claude sent an empty answer."
    static let trustedNote = "This prompt is now trusted. Change that in Settings > General > AI Prompts."
    static let trustFailedNote = "Your choice could not be saved, so this prompt asks again next time."
    static let inFrontNote = "Cut and Run was in front, so nothing was sent yet."

    public let title = "Run Prompt"
    /// The app that was frontmost when the screen opened, or when the menu item handed over the given text.
    public let target: FrontApp?

    @ObservationIgnored private let prompt: AIPrompt
    @ObservationIgnored private let store: AIPromptStore
    /// Whether the text goes out as soon as it is read: the prompt is trusted, and either the text was given or
    /// Cut and Run was not the active app, so the selection is in the app the user is looking at. Fixed for the run.
    @ObservationIgnored private let sendsAtOnce: Bool
    @ObservationIgnored private let reader: any SelectionReading
    @ObservationIgnored private let clipboard: any ClipboardAccess
    @ObservationIgnored private let frontApps: any FrontAppProviding
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let paster: any Pasting
    @ObservationIgnored private let pasteSettings: PasteSettings
    @ObservationIgnored private let service: any AIStreaming
    @ObservationIgnored private let keys: any APIKeyStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let capture: @MainActor () -> Void
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let askForAccess: @MainActor () -> Void
    @ObservationIgnored private let onClose: @MainActor () -> Void
    @ObservationIgnored private var streamGeneration = 0
    /// When the hold last started.
    @ObservationIgnored private var shownAt = Date.distantPast
    /// The copied text the Use Copied Text row shows and takes, nil when it shows none.
    private var copiedText: String?
    /// Whether the last request was sent without `.review` showing it.
    private var sentUnseen = false
    /// Set by the text that is on screen; gets -1 for Page Up and 1 for Page Down.
    @ObservationIgnored var onScrollPreview: (@MainActor (Int) -> Void)?

    public private(set) var phase: AIPromptRunPhase = .review
    public private(set) var preview: AIPromptPreview?
    /// Set once in `make`, nil without given text. Counts only while `preview` holds the given text.
    private(set) var givenCheck: AIPromptGivenCheck?
    /// What was streamed so far, untrimmed.
    public private(set) var answer = ""
    /// The stored choice as this run knows it.
    public private(set) var trust: AIPromptTrust
    /// What became of the choice made in this run.
    public private(set) var trustNote: String?
    /// Why a trusted prompt shows the request first.
    public private(set) var reviewNote: String?
    /// Why the last paste was refused.
    public private(set) var pasteProblem: String?
    public private(set) var needsAPIKey = false
    public private(set) var keyNotice: String?
    /// Indexes `options`.
    public private(set) var selection = 0
    /// The running stream, nil when no stream runs.
    @ObservationIgnored public private(set) var streamTask: Task<Void, Never>?

    /// Reads the selection once, and sends it when the prompt is trusted and `appIsActive` is false. With
    /// `given` that text is sent instead, whatever `appIsActive` would say, and the selection is only compared
    /// with it. nil when `query` is not a stored prompt's uuid.
    public static func make(
        query: String,
        given: AIPromptHandoff?,
        store: AIPromptStore,
        reader: any SelectionReading,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        service: any AIStreaming,
        keys: any APIKeyStoring,
        appIsActive: @escaping @MainActor () -> Bool,
        defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() },
        capture: @escaping @MainActor () -> Void,
        dismiss: @escaping @MainActor () -> Void,
        askForAccess: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) -> AIPromptRunModel? {
        guard let id = UUID(uuidString: query), let prompt = store.library.prompt(id: id) else { return nil }
        return AIPromptRunModel(
            prompt: prompt, given: given, store: store, reader: reader, clipboard: clipboard, frontApps: frontApps,
            permission: permission, paster: paster, pasteSettings: pasteSettings, service: service, keys: keys,
            appIsActive: given == nil && appIsActive(), defaults: defaults, now: now, capture: capture, dismiss: dismiss,
            askForAccess: askForAccess, onClose: onClose
        )
    }

    private init(
        prompt: AIPrompt,
        given: AIPromptHandoff?,
        store: AIPromptStore,
        reader: any SelectionReading,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        pasteSettings: PasteSettings,
        service: any AIStreaming,
        keys: any APIKeyStoring,
        appIsActive: Bool,
        defaults: UserDefaults,
        now: @escaping @MainActor () -> Date,
        capture: @escaping @MainActor () -> Void,
        dismiss: @escaping @MainActor () -> Void,
        askForAccess: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.prompt = prompt
        self.store = store
        trust = prompt.trust
        sendsAtOnce = prompt.trust == .trusted && !appIsActive
        reviewNote = prompt.trust == .trusted && appIsActive ? Self.inFrontNote : nil
        self.reader = reader
        self.clipboard = clipboard
        self.frontApps = frontApps
        self.permission = permission
        self.paster = paster
        self.pasteSettings = pasteSettings
        self.service = service
        self.keys = keys
        self.defaults = defaults
        self.now = now
        self.capture = capture
        self.dismiss = dismiss
        self.askForAccess = askForAccess
        self.onClose = onClose
        if let given {
            target = given.target
            use(given)
        } else {
            target = frontApps.current
            readSelection()
        }
    }

    public var promptID: UUID { prompt.id }

    /// Always empty: the screen takes no text.
    public var query: String {
        get { "" }
        set {}
    }

    /// The search field takes no text here, so it names the prompt.
    public var placeholder: String { prompt.name }

    // MARK: Rows and actions

    /// The rows of `.blocked`, empty in every other phase.
    public var options: [SearchResult] {
        guard case .blocked(let problem) = phase else { return [] }
        let copied = Self.option(
            AIPromptCommand.useClipboard, title: "Use Copied Text", subtitle: copiedSubtitle(problem),
            symbol: "clipboard"
        )
        let cancel = Self.option(
            AIPromptCommand.cancel, title: "Cancel", subtitle: "Nothing is sent", symbol: "xmark"
        )
        guard Self.offersCopiedText(problem) else { return [cancel] }
        switch problem {
        case .noPermission:
            let settings = Self.option(
                AIPromptCommand.openAccessibility, title: "Open Accessibility Settings",
                subtitle: "Then run the prompt again", symbol: "gearshape"
            )
            return [settings, copied, cancel]
        default:
            return [copied, cancel]
        }
    }

    private static func offersCopiedText(_ problem: AIPromptInputProblem) -> Bool {
        switch problem {
        case .clipboardEmpty, .tooLong(_, .clipboard): return false
        default: return true
        }
    }

    private func copiedSubtitle(_ problem: AIPromptInputProblem) -> String {
        guard let copiedText else { return "Nothing is sent yet" }
        return "\(sendsCopiedText(problem) ? "Sends now" : "Review first"): “\(AIPromptRequest.excerpt(copiedText))” · "
            + Self.characters(copiedText.count)
    }

    /// Whether choosing the copied text sends it. Only for apps that never share their selection: with any
    /// other problem the user may have meant other text.
    private func sendsCopiedText(_ problem: AIPromptInputProblem) -> Bool {
        sendsAtOnce && copiedText != nil && (problem == .noFocus || problem == .unsupported)
    }

    /// nil too while the request runs: Return must neither stop it nor do anything else.
    public var selectedResult: SearchResult? {
        guard !needsAPIKey else { return nil }
        let actions: [ResultAction]
        switch phase {
        case .blocked:
            let options = options
            return options.indices.contains(selection) ? options[selection] : nil
        case .review:
            let others = AIModelCatalog.all.filter { $0.id != preview?.model.id }
            actions = (trust == .notAsked
                ? [Self.command(AIPromptCommand.sendTrust, "Send and Trust Prompt"), Self.sendReview]
                : [Self.command(AIPromptCommand.send, "Send to Claude")])
                + others.map { Self.command(AIPromptCommand.modelPrefix + $0.id, "Use \($0.name)") }
                + [Self.command(AIPromptCommand.cancel, "Cancel")]
        case .waiting, .streaming:
            return nil
        case .failed, .stopped:
            actions = [
                trust == .trusted
                    ? Self.command(AIPromptCommand.retry, "Try Again")
                    : Self.command(AIPromptCommand.review, "Review Again"),
                Self.command(AIPromptCommand.cancel, "Cancel"),
            ]
        case .done:
            actions = doneActions
        }
        return SearchResult(
            id: Self.resultID,
            title: prompt.name,
            subtitle: "",
            kind: .command,
            alias: nil,
            icon: .symbol(name: AIPrompt.symbol, tintHex: AIPromptStore.tintHex),
            actions: actions
        )
    }

    public var alternateAction: ResultAction? {
        guard !needsAPIKey else { return nil }
        switch phase {
        case .review: return trust == .notAsked ? Self.sendReview : nil
        case .done: return doneActions.dropFirst().first
        default: return nil
        }
    }

    private static let sendReview = command(AIPromptCommand.sendReview, "Send, Review Every Time")

    public var settingsSubtitle: String {
        "Loses this answer. Cancel to copy it first."
    }

    // MARK: Request

    /// What went out, for a request that was sent without `.review` showing it.
    public var sentLine: String? {
        guard sentUnseen, let preview else { return nil }
        switch phase {
        case .blocked, .review: return nil
        case .waiting, .streaming, .done, .failed, .stopped: break
        }
        let text: String
        switch preview.source {
        case .selection: text = "selected in \(target?.name ?? "the app")"
        case .clipboard: text = "of copied text"
        case .given: text = "from the menu"
        }
        return "Sent to Anthropic (\(preview.model.name)): \(Self.characters(preview.text.count)) \(text), "
            + "starting “\(AIPromptRequest.excerpt(preview.text))”."
    }

    // MARK: Answer

    /// `.done`: the exact text shown, pasted and copied; "" otherwise.
    public var output: String {
        guard phase == .done, let preview else { return "" }
        switch preview.source {
        case .selection, .given:
            return AIPromptRequest.replacement(answer: answer, for: preview.text)
        case .clipboard:
            return AIPromptRequest.answer(answer)
        }
    }

    /// `.done` only: what Return does, why it copies when it does, and where the answer goes.
    public var caption: String? {
        guard phase == .done, let preview else { return nil }
        let losesFormatting = preview.source == .selection || preview.source == .given && !isUnconfirmed
        var sentences = [pasteProblem, returnSentence(preview)].compactMap { $0 }
        if target != nil, losesFormatting { sentences.append("Formatting in the selection is lost.") }
        sentences.append(
            "The answer goes on the clipboard, not in clipboard history. If you close the panel first, it is lost."
        )
        return sentences.joined(separator: " ")
    }

    private func returnSentence(_ preview: AIPromptPreview) -> String {
        guard let app = target?.name else { return "Return copies the answer; there is no app to paste into." }
        if pasteProblem != nil { return "Return copies the answer." }
        if pasteSettings.copyInstead { return "Return copies the answer, as set in Settings." }
        if isUnconfirmed {
            return "\(Self.unconfirmed(in: app)), so Return copies the answer."
        }
        if preview.editability == .readOnly {
            return "The selected text may not be editable in \(app), so Return copies the answer."
        }
        if !permission.isGranted {
            return "Pasting into \(app) needs the Accessibility permission. Return shows how to allow it."
        }
        if replacesSelection {
            return "Return replaces the selection in \(app); Cmd Z there brings the original back."
        }
        if preview.source == .given {
            return "Cut and Run cannot read the selection in \(app), so it cannot check that your text is still "
                + "selected there. Return pastes the answer into \(app), over whatever is selected."
        }
        return "Return pastes the answer at the cursor in \(app)."
    }

    /// Whether the text on screen was the selection in `target`, as far as the app said.
    private var replacesSelection: Bool {
        preview?.source == .selection || preview?.source == .given && givenCheck == .matched
    }

    private var isUnconfirmed: Bool {
        preview?.source == .given && givenCheck == .unconfirmed
    }

    private static func unconfirmed(in app: String) -> String {
        "Cut and Run could not confirm that the text from the menu is still selected in \(app)"
    }

    // MARK: Commands

    public func moveSelection(by delta: Int) {
        selection = min(max(selection + delta, 0), max(options.count - 1, 0))
    }

    public func select(_ index: Int) {
        guard options.indices.contains(index) else { return }
        selection = index
    }

    public func perform(command: String) {
        switch command {
        case AIPromptCommand.cancel:
            onClose()
            return
        case AIPromptCommand.stop:
            stop()
            return
        default:
            break
        }
        guard !(0..<Self.returnHold).contains(now().timeIntervalSince(shownAt)) else { return }
        switch command {
        case AIPromptCommand.openAccessibility:
            guard phase == .blocked(.noPermission) else { return }
            permission.requestAndOpenSettings()
            dismiss()
        case AIPromptCommand.useClipboard:
            useCopiedText()
        case AIPromptCommand.send:
            guard phase == .review, trust != .notAsked else { return }
            send(unseen: false)
        case AIPromptCommand.sendTrust:
            guard phase == .review, trust == .notAsked else { return }
            send(unseen: false, choosing: .trusted)
        case AIPromptCommand.sendReview:
            guard phase == .review, trust == .notAsked else { return }
            send(unseen: false, choosing: .review)
        case AIPromptCommand.retry:
            guard isInterrupted, trust == .trusted else { return }
            send(unseen: sentUnseen)
        case AIPromptCommand.review:
            reviewAgain()
        case AIPromptCommand.paste:
            paste(checked: true)
        case AIPromptCommand.pasteAnyway:
            paste(checked: false)
        case AIPromptCommand.copy:
            guard phase == .done else { return }
            write()
            dismiss()
        default:
            guard command.hasPrefix(AIPromptCommand.modelPrefix) else { return }
            use(modelID: String(command.dropFirst(AIPromptCommand.modelPrefix.count)))
        }
    }

    /// Whether the request runs.
    var isBusy: Bool {
        phase == .waiting || phase == .streaming
    }

    /// Return or Cmd Return was pressed while there was nothing for it to do. Starts the hold again while the
    /// request runs, so that the next press cannot paste an answer that has just arrived.
    func returnPressedWhileBusy() {
        guard isBusy else { return }
        shownAt = now()
    }

    /// Saves the key and returns to the review; sends nothing. Returns whether the key was saved.
    public func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needsAPIKey, !trimmed.isEmpty else { return false }
        do {
            try keys.save(trimmed)
        } catch {
            keyNotice = AskAIScreenModel.saveFailedNotice
            return false
        }
        needsAPIKey = false
        keyNotice = nil
        answer = ""
        show(.review)
        return true
    }

    /// For the paste prompt, which opens only from a finished answer.
    public func copySelection() {
        guard phase == .done else { return }
        write()
    }

    /// Returns whether text is shown, so the key has something to scroll.
    @discardableResult
    func scrollPreview(pages: Int) -> Bool {
        guard preview != nil, !needsAPIKey else { return false }
        if case .blocked = phase { return false }
        onScrollPreview?(pages)
        return true
    }

    public func teardown() {
        cancelStream()
        preview = nil
        copiedText = nil
        answer = ""
    }

    // MARK: Messages

    /// `app` is nil only when there is no app to name.
    public static func message(for problem: AIPromptInputProblem, app: String?) -> String {
        let app = app ?? "The app"
        let copied = "Use Copied Text takes the text you copied last."
        switch problem {
        case .noApp:
            return "Cut and Run does not know which app you were in. \(copied)"
        case .noPermission:
            return "Reading the text selected in \(app) needs the Accessibility permission. Turn it on in "
                + "System Settings > Privacy & Security > Accessibility. \(copied)"
        case .noFocus, .unsupported:
            return "\(app) does not let Cut and Run read its selection. \(copied) If that is not it, copy the text "
                + "with Cmd C and run the prompt again."
        case .secureField:
            return "The selection is in a password field, which Cut and Run never reads. \(copied)"
        case .empty:
            return "No text is selected in \(app). Select some and run the prompt again. \(copied)"
        case .noAnswer:
            return "\(app) did not answer within 1 second, so its selection could not be read. \(copied)"
        case .tooLong(let count, let source):
            let (subject, advice): (String, String)
            switch source {
            case .selection: (subject, advice) = ("The selected text", "Select less and run the prompt again.")
            case .clipboard: (subject, advice) = ("The copied text", "Copy less and run the prompt again.")
            case .given: (subject, advice) = ("The text from the menu", "Select less and choose the menu item again.")
            }
            return "\(subject) is \(grouped(count)) characters. Cut and Run sends at most "
                + "\(grouped(AIPromptRequest.textLimit)) and never cuts text for you. "
                + advice
        case .clipboardEmpty:
            return "The clipboard holds no text that Cut and Run may read. Copy the text with Cmd C and run the "
                + "prompt again."
        }
    }

    static func grouped(_ count: Int) -> String {
        count.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func characters(_ count: Int) -> String {
        "\(grouped(count)) \(count == 1 ? "character" : "characters")"
    }

    // MARK: - Input

    private func readSelection() {
        guard let target else { return block(.noApp) }
        guard permission.isGranted else { return block(.noPermission) }
        switch reader.selection(in: target) {
        case .success(let selected):
            use(selected, source: .selection, sendingNow: sendsAtOnce)
        case .failure(let failure):
            block(Self.problem(failure))
        }
    }

    /// Runs on the text of the menu item. The selection is read once, only to compare the two.
    private func use(_ given: AIPromptHandoff) {
        let count = given.text.count
        guard count <= AIPromptRequest.textLimit else { return block(.tooLong(count: count, source: .given)) }
        var editability = SelectionEditability.unknown
        if let target {
            if permission.isGranted {
                let selection = reader.selection(in: target)
                let check = Self.check(given.text, against: selection)
                if check == .matched, case .success(let selected) = selection { editability = selected.editability }
                givenCheck = check
            } else {
                givenCheck = .unreadable
            }
        }
        use(SelectedText(text: given.text, editability: editability), source: .given, sendingNow: sendsAtOnce)
    }

    private static func check(
        _ given: String, against selection: Result<SelectedText, SelectionReadFailure>
    ) -> AIPromptGivenCheck {
        switch selection {
        case .success(let selected):
            return AIPromptRequest.isSameText(given: given, selection: selected.text) ? .matched : .unconfirmed
        case .failure(.noFocus), .failure(.unsupported):
            return .unreadable
        case .failure:
            return .unconfirmed
        }
    }

    /// Shows `problem`. For a trusted prompt the row that takes the copied text shows it first, except on a
    /// password field: what was copied beside one may be a password.
    private func block(_ problem: AIPromptInputProblem) {
        copiedText = nil
        if trust == .trusted, problem != .secureField, Self.offersCopiedText(problem),
           let text = currentClipboardText(), text.count <= AIPromptRequest.textLimit {
            copiedText = text
        }
        show(.blocked(problem))
    }

    private func currentClipboardText() -> String? {
        clipboard.currentText().flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
    }

    private static func problem(_ failure: SelectionReadFailure) -> AIPromptInputProblem {
        switch failure {
        case .noFocus: return .noFocus
        case .secureField: return .secureField
        case .unsupported: return .unsupported
        case .empty: return .empty
        case .noAnswer: return .noAnswer
        }
    }

    private func useCopiedText() {
        guard case .blocked(let problem) = phase, Self.offersCopiedText(problem) else { return }
        // The text the row showed, never a newer copy.
        guard let text = copiedText ?? currentClipboardText() else { return block(.clipboardEmpty) }
        use(
            SelectedText(text: text, editability: .unknown), source: .clipboard,
            sendingNow: sendsCopiedText(problem)
        )
    }

    /// Builds the request for `input`, then sends it or shows it for review.
    private func use(_ input: SelectedText, source: AIPromptTextSource, sendingNow: Bool) {
        let count = input.text.count
        guard count <= AIPromptRequest.textLimit else {
            return block(.tooLong(count: count, source: source))
        }
        let model = AIModelCatalog.model(
            id: defaults.string(forKey: AskAIScreenModel.modelDefaultsKey) ?? AIModelCatalog.defaultID
        )
        preview = AIPromptPreview(prompt: prompt, source: source, input: input, model: model)
        if sendingNow {
            send(unseen: true)
        } else {
            show(.review)
        }
    }

    /// Enters `phase` and holds every command but Cancel and Stop.
    private func show(_ phase: AIPromptRunPhase) {
        self.phase = phase
        selection = 0
        shownAt = now()
    }

    private func use(modelID: String) {
        guard phase == .review, !needsAPIKey, let preview,
              let model = AIModelCatalog.all.first(where: { $0.id == modelID }) else { return }
        defaults.set(model.id, forKey: AskAIScreenModel.modelDefaultsKey)
        self.preview = AIPromptPreview(
            prompt: preview.prompt,
            source: preview.source,
            input: SelectedText(text: preview.text, editability: preview.editability),
            model: model
        )
        show(.review)
    }

    private func reviewAgain() {
        guard isInterrupted, trust != .trusted else { return }
        answer = ""
        show(.review)
    }

    private var isInterrupted: Bool {
        switch phase {
        case .failed, .stopped: return true
        default: return false
        }
    }

    // MARK: - Stream

    /// Sends `preview.request`. Without a key it asks for one in `.review` instead, and sends and saves
    /// nothing. `choice` is saved only here, once the request does go out.
    private func send(unseen: Bool, choosing choice: AIPromptTrust? = nil) {
        guard !needsAPIKey, let preview else { return }
        guard let key = keys.load() else {
            if phase != .review { show(.review) }
            needsAPIKey = true
            return
        }
        if let choice { save(choice) }
        cancelStream()
        answer = ""
        pasteProblem = nil
        reviewNote = nil
        copiedText = nil
        sentUnseen = unseen
        show(.waiting)
        let stream = service.stream(preview.request, apiKey: key)
        let generation = streamGeneration
        streamTask = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self, !Task.isCancelled else { return }
                    self.apply(event)
                }
                guard let self, !Task.isCancelled else { return }
                self.fail(.cutShort)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(error as? AIError ?? .other(String(describing: error)))
            }
            guard let self, self.streamGeneration == generation else { return }
            self.streamTask = nil
        }
    }

    private func save(_ choice: AIPromptTrust) {
        guard store.setTrust(choice, for: prompt.id) else {
            trustNote = Self.trustFailedNote
            return
        }
        trust = choice
        trustNote = choice == .trusted ? Self.trustedNote : nil
    }

    private func apply(_ event: AIStreamEvent) {
        guard isBusy else { return }
        switch event {
        case .text(let text):
            phase = .streaming
            answer += text
        case .finished(.endTurn):
            if AIPromptRequest.answer(answer).isEmpty {
                fail(.other(Self.emptyAnswerMessage))
            } else {
                // No new hold: the one from the send, or from a Return pressed since, is enough.
                phase = .done
            }
        case .finished(.maxTokens):
            show(.failed(Self.lengthLimitMessage))
        case .finished(.refusal):
            show(.failed(AskAIScreenModel.refusalMessage))
        case .finished(.other):
            fail(.cutShort)
        }
    }

    /// Does nothing once the stream has ended.
    private func fail(_ error: AIError) {
        guard isBusy else { return }
        show(.failed(error.userMessage))
        if error == .invalidKey {
            needsAPIKey = true
            keyNotice = AskAIScreenModel.rejectedKeyNotice
        }
    }

    private func stop() {
        guard isBusy else { return }
        cancelStream()
        show(.stopped)
    }

    private func cancelStream() {
        streamTask?.cancel()
        streamTask = nil
        streamGeneration += 1
    }

    // MARK: - Paste and copy

    /// Whether Return copies. Every reason has its own sentence in `caption`.
    private var copiesFirst: Bool {
        target == nil || pasteProblem != nil || pasteSettings.copyInstead || isUnconfirmed
            || preview?.editability == .readOnly
    }

    private var doneActions: [ResultAction] {
        let copy = Self.command(AIPromptCommand.copy, "Copy Answer")
        guard let target else { return [copy] }
        let id = pasteProblem == nil ? AIPromptCommand.paste : AIPromptCommand.pasteAnyway
        let title: String
        if pasteProblem != nil {
            title = "Paste to \(target.name) Anyway"
        } else {
            title = replacesSelection
                ? "Replace Selection in \(target.name)" : "Paste to \(target.name)"
        }
        let paste = ResultAction(
            id: id,
            title: title,
            effect: .screenCommand(id)
        )
        return copiesFirst ? [copy, paste] : [paste, copy]
    }

    /// `checked` pastes only when the app is still in front with the same text selected, or, for given text,
    /// when the app shared no selection either time. Without Accessibility it opens the paste prompt.
    private func paste(checked: Bool) {
        guard phase == .done, checked == (pasteProblem == nil), let target else { return }
        guard permission.isGranted else { return askForAccess() }
        if checked, let problem = refusal(target) {
            pasteProblem = problem
            shownAt = now()
            return
        }
        write()
        paster.paste(into: target)
        dismiss()
    }

    private func refusal(_ target: FrontApp) -> String? {
        guard frontApps.current?.pid == target.pid else {
            return "\(target.name) is no longer in front, so nothing was pasted."
        }
        guard let preview else { return nil }
        switch preview.source {
        case .clipboard:
            return nil
        case .selection:
            guard case .success(let selected) = reader.selection(in: target), selected.text == preview.text else {
                return "The selection in \(target.name) changed, so nothing was pasted."
            }
            return nil
        case .given:
            switch Self.check(preview.text, against: reader.selection(in: target)) {
            case .matched: return nil
            case .unreadable where givenCheck == .unreadable: return nil
            default: return "\(Self.unconfirmed(in: target.name)), so nothing was pasted."
            }
        }
    }

    /// Records a copy that is still pending, then puts `output` on the clipboard as Cut and Run's own write.
    private func write() {
        capture()
        clipboard.write(.text(output))
    }

    private static func command(_ id: String, _ title: String) -> ResultAction {
        ResultAction(id: id, title: title, effect: .screenCommand(id))
    }

    private static func option(_ command: String, title: String, subtitle: String, symbol: String) -> SearchResult {
        SearchResult(
            id: "ai-prompt-run:\(command)",
            title: title,
            subtitle: subtitle,
            kind: .command,
            alias: nil,
            icon: .symbol(name: symbol, tintHex: AIPromptStore.tintHex),
            actions: [Self.command(command, title)]
        )
    }
}
