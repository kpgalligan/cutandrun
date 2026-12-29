import AppKit
import ApplicationServices
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
final class FakeSelectionReader: SelectionReading {
    var result: Result<SelectedText, SelectionReadFailure>
    private(set) var reads: [FrontApp] = []

    init(_ result: Result<SelectedText, SelectionReadFailure>) {
        self.result = result
    }

    func select(_ text: String, _ editability: SelectionEditability = .editable) {
        result = .success(SelectedText(text: text, editability: editability))
    }

    func selection(in app: FrontApp) -> Result<SelectedText, SelectionReadFailure> {
        reads.append(app)
        return result
    }
}

@MainActor
struct AIPromptRunTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    /// Whether Cut and Run is the active app.
    final class Active {
        var isActive = false
        private(set) var reads = 0

        func read() -> Bool {
            reads += 1
            return isActive
        }
    }

    /// What the menu item handed over, nil for a run on the selection.
    final class Given {
        var handoff: AIPromptHandoff?
    }

    /// The order of what a paste or copy does.
    final class Log {
        var events: [String] = []
    }

    private static let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    private static let notes = FrontApp(name: "Notes", bundleID: "com.apple.Notes", pid: 43)
    private static let always = "The answer goes on the clipboard, not in clipboard history. "
        + "If you close the panel first, it is lost."
    private static let plain = "Formatting in the selection is lost."

    private let safari = Self.safari
    private let prompt = AIPromptLibrary.builtIns[0]
    private let clock = Clock()
    private let active = Active()
    private let given = Given()
    private let log = Log()
    private let reader = FakeSelectionReader(.success(SelectedText(text: "helo wrld", editability: .editable)))
    private let clipboard = FakeClipboard()
    private let frontApps = FakeFrontApps(Self.safari)
    private let permission = FakePermission(granted: true)
    private let paster = FakePaster()
    private let ai = StubAI()
    private let keys = StubKeys(key: "k")
    private let defaults = UserDefaults(suiteName: "AIPromptRunTests-\(UUID().uuidString)")!
    private let pasteSettings: PasteSettings
    private let store: AIPromptStore
    private let storeFolder: URL
    private let model: LauncherModel

    /// The prompt is reviewed every time unless a test calls `trust`.
    init() throws {
        pasteSettings = PasteSettings(defaults: defaults)
        let fixture = try Fixture(apps: [])
        let usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]), catalog: CommandCatalog.all, files: StubFiles(), usage: usage
        )
        storeFolder = fixture.base.appendingPathComponent("Prompts")
        let store = AIPromptStore(fileURL: storeFolder.appendingPathComponent("prompts.json"))
        store.setTrust(.review, for: prompt.id)
        self.store = store
        let (active, given) = (self.active, self.given)
        let (clock, log, reader, clipboard, frontApps) = (self.clock, self.log, self.reader, self.clipboard, self.frontApps)
        let (permission, paster, ai, keys) = (self.permission, self.paster, self.ai, self.keys)
        let (defaults, pasteSettings) = (self.defaults, self.pasteSettings)
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: StubPerformer(), usage: usage) { screen, query in
            switch screen {
            case .aiPromptRun:
                return AIPromptRunModel.make(
                    query: query, given: given.handoff, store: store, reader: reader, clipboard: clipboard, frontApps: frontApps,
                    permission: permission, paster: paster, pasteSettings: pasteSettings, service: ai, keys: keys,
                    appIsActive: { active.read() }, defaults: defaults, now: { clock.now },
                    capture: { log.events.append("capture \(clipboard.writes.count)") },
                    dismiss: { launcher?.onDismiss?() },
                    askForAccess: { launcher?.push(.pasteAccess, query: "") },
                    onClose: { launcher?.pop() }
                )
            case .aiPrompts:
                return AIPromptsScreenModel(query: query, store: store)
            case .pasteAccess:
                return PasteAccessScreenModel.make(
                    source: launcher?.top, permission: permission, settings: pasteSettings
                ) { launcher?.pop() }
            default:
                return nil
            }
        }
        launcher = model
        model.onDismiss = { log.events.append("dismiss \(clipboard.writes.count) \(paster.pasted.count)") }
    }

    // MARK: Helpers

    private var dismissals: Int { log.events.count { $0.hasPrefix("dismiss") } }

    private func trust(_ trust: AIPromptTrust) {
        store.setTrust(trust, for: prompt.id)
    }

    private var storedTrust: AIPromptTrust? {
        store.library.prompt(id: prompt.id)?.trust
    }

    /// Makes every later save fail.
    private func breakStore() throws {
        try FileManager.default.removeItem(at: storeFolder)
        try Data().write(to: storeFolder)
    }

    private var copiedSubtitle: String? {
        (model.top as? AIPromptRunModel)?.options.first { $0.title == "Use Copied Text" }?.subtitle
    }

    private func open() throws -> AIPromptRunModel {
        model.push(.aiPromptRun, query: prompt.id.uuidString)
        return try #require(model.top as? AIPromptRunModel)
    }

    private func pass(_ seconds: TimeInterval = AIPromptRunModel.returnHold) {
        clock.now += seconds
    }

    private func ids(_ run: AIPromptRunModel) -> [String] {
        run.selectedResult?.actions.map(\.id) ?? []
    }

    private func titles(_ run: AIPromptRunModel) -> [String] {
        run.selectedResult?.actions.map(\.title) ?? []
    }

    /// Opens the screen, sends the request and waits for the stream to end. The hold of the send is still on.
    private func finish(
        _ events: [AIStreamEvent] = [.text("Hello "), .text("world"), .finished(.endTurn)], error: AIError? = nil,
        copied: Bool = false
    ) async throws -> AIPromptRunModel {
        ai.enqueue(events, error: error)
        let run = try open()
        pass()
        if copied {
            run.perform(command: AIPromptCommand.useClipboard)
            pass()
        }
        #expect(run.phase == .review)
        model.performPrimary()
        await run.streamTask?.value
        return run
    }

    /// `finish` on copied text, after the selection could not be read.
    private func finishCopied() async throws -> AIPromptRunModel {
        reader.result = .failure(.empty)
        clipboard.next = .text("copied")
        return try await finish(copied: true)
    }

    // MARK: Review and send

    @Test func theRequestSentIsThePreview() async throws {
        let run = try open()
        #expect(reader.reads == [safari])
        #expect(run.phase == .review && run.query.isEmpty)
        let preview = try #require(run.preview)
        #expect(preview.source == .selection && preview.text == "helo wrld" && preview.editability == .editable)
        #expect(preview.request == AIPromptRequest.make(
            prompt: prompt, text: "helo wrld", model: AIModelCatalog.model(id: AIModelCatalog.defaultID)
        ))
        #expect(titles(run).first == "Send to Claude" && titles(run).last == "Cancel")
        #expect(ai.requests.isEmpty)

        pass()
        model.performPrimary()
        await run.streamTask?.value
        #expect(ai.requests == [preview.request] && ai.keys == ["k"])
        #expect(run.phase == .done && run.answer == "Answer")
        #expect(clipboard.reads == 0 && clipboard.writes.isEmpty)
    }

    @Test func makeNeedsAStoredPrompt() {
        model.push(.aiPromptRun, query: UUID().uuidString)
        model.push(.aiPromptRun, query: "no uuid")
        #expect(model.stack.count == 1 && reader.reads.isEmpty)
    }

    @Test func typedTextIsIgnored() throws {
        let run = try open()
        model.inputText = "typed"
        #expect(run.query.isEmpty && run.phase == .review)
    }

    @Test func aRepeatedReturnSendsNothing() throws {
        let run = try open()
        pass()
        let coordinator = SearchTextField.Coordinator(model: model)
        func event(_ repeated: Bool) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
            ))
        }
        #expect(coordinator.handleNewline(event: try event(true)))
        #expect(run.phase == .review && ai.requests.isEmpty)
        #expect(coordinator.handleNewline(event: try event(false)))
        #expect(run.phase == .waiting && ai.requests.count == 1)
    }

    @Test func withoutAKeyNothingIsSent() async throws {
        keys.key = nil
        let run = try open()
        pass()
        model.performPrimary()
        #expect(run.needsAPIKey && run.selectedResult == nil && run.phase == .review)
        #expect(ai.requests.isEmpty)

        #expect(!run.saveAPIKey(" "))
        #expect(run.saveAPIKey(" new "))
        #expect(keys.key == "new" && !run.needsAPIKey && run.phase == .review)
        #expect(ai.requests.isEmpty)
        // The hold starts again.
        model.performPrimary()
        #expect(ai.requests.isEmpty)
        pass()
        model.performPrimary()
        await run.streamTask?.value
        #expect(ai.keys == ["new"])
    }

    @Test func anotherModelBuildsANewPreview() async throws {
        defaults.set("claude-haiku-5-5", forKey: AskAIScreenModel.modelDefaultsKey)
        let run = try open()
        #expect(run.preview?.model.id == "claude-haiku-5-5")
        #expect(!ids(run).contains("model:claude-haiku-5-5"))
        pass()
        run.perform(command: "model:claude-sonnet-5-6")
        #expect(run.preview?.request.model == "claude-sonnet-5-6" && run.phase == .review)
        #expect(defaults.string(forKey: AskAIScreenModel.modelDefaultsKey) == "claude-sonnet-5-6")
        pass()
        run.perform(command: "model:unknown")
        #expect(run.preview?.model.id == "claude-sonnet-5-6")
        model.performPrimary()
        await run.streamTask?.value
        #expect(ai.requests.map(\.model) == ["claude-sonnet-5-6"])
    }

    // MARK: Hold

    /// Return does nothing until `returnHold` has passed since the review appeared, then sends `count` in all.
    private func expectHeldSend(_ run: AIPromptRunModel, before count: Int = 0) {
        #expect(run.phase == .review)
        model.performPrimary()
        pass(AIPromptRunModel.returnHold - 0.01)
        model.performPrimary()
        #expect(run.phase == .review && ai.requests.count == count)
        pass(0.02)
        model.performPrimary()
        #expect(run.phase == .waiting && ai.requests.count == count + 1)
    }

    @Test func sendIsHeldAfterOpening() throws {
        expectHeldSend(try open())
    }

    @Test func sendIsHeldAfterUsingCopiedText() throws {
        reader.result = .failure(.noFocus)
        clipboard.next = .text("copied")
        let run = try open()
        pass()
        model.performPrimary()
        #expect(run.preview?.source == .clipboard && run.preview?.editability == .unknown)
        expectHeldSend(run)
        #expect(ai.requests.first == run.preview?.request)
    }

    @Test func sendIsHeldAfterAModelChange() throws {
        let run = try open()
        pass()
        run.perform(command: "model:claude-haiku-5-5")
        expectHeldSend(run)
    }

    @Test func sendIsHeldAfterReviewAgain() async throws {
        let run = try await finish([.text("Hal")], error: .overloaded)
        let preview = run.preview
        model.performPrimary()
        #expect(run.phase == .failed(AIError.overloaded.userMessage))
        pass()
        #expect(ids(run) == ["review", "cancel"])
        model.performPrimary()
        #expect(run.preview == preview && run.answer.isEmpty)
        expectHeldSend(run, before: 1)
    }

    @Test func sendIsHeldAfterSavingAKey() async throws {
        let run = try await finish([], error: .invalidKey)
        #expect(run.needsAPIKey && run.keyNotice == AskAIScreenModel.rejectedKeyNotice)
        #expect(run.phase == .failed(AIError.invalidKey.userMessage))
        pass()
        #expect(run.saveAPIKey("better"))
        #expect(run.keyNotice == nil)
        expectHeldSend(run, before: 1)
    }

    @Test func useCopiedTextIsHeld() throws {
        reader.result = .failure(.empty)
        clipboard.next = .text("copied")
        let run = try open()
        model.performPrimary()
        pass(0.5)
        model.performPrimary()
        #expect(run.phase == .blocked(.empty) && clipboard.reads == 0 && ai.requests.isEmpty)
        pass(0.5)
        model.performPrimary()
        #expect(run.phase == .review && clipboard.reads == 1)
    }

    @Test func openAccessibilityIsHeld() throws {
        permission.isGranted = false
        let run = try open()
        model.performPrimary()
        pass(0.5)
        model.performPrimary()
        #expect(permission.settingsOpens == 0 && dismissals == 0 && clipboard.reads == 0)
        #expect(run.phase == .blocked(.noPermission))
        pass(0.5)
        model.performPrimary()
        #expect(permission.requests == 1 && permission.settingsOpens == 1 && dismissals == 1)
    }

    @Test func pasteAndCopyAreHeldAfterTheSend() async throws {
        let run = try await finish()
        #expect(run.phase == .done)
        model.performPrimary()
        model.performAlternate()
        pass(0.5)
        model.performPrimary()
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
        pass(0.5)
        model.performPrimary()
        #expect(paster.pasted == [safari])
    }

    @Test func cancelIsNeverHeld() throws {
        let run = try open()
        run.perform(command: AIPromptCommand.cancel)
        #expect(model.stack.count == 1)
    }

    // MARK: Blocked

    @Test func eachProblemHasItsRows() throws {
        let copied = ["use-clipboard", "cancel"]
        let failures: [(SelectionReadFailure, AIPromptInputProblem)] = [
            (.noFocus, .noFocus), (.secureField, .secureField), (.unsupported, .unsupported), (.empty, .empty),
            (.noAnswer, .noAnswer),
        ]
        for (failure, problem) in failures {
            reader.result = .failure(failure)
            let run = try open()
            #expect(run.phase == .blocked(problem) && run.preview == nil)
            #expect(run.options.compactMap(\.actions.first?.id) == copied && run.selection == 0)
            #expect(run.selectedResult == run.options.first && run.alternateAction == nil)
            model.pop()
        }

        reader.select(String(repeating: "a", count: AIPromptRequest.textLimit + 1))
        var run = try open()
        #expect(run.phase == .blocked(.tooLong(count: 12_001, source: .selection)))
        #expect(run.options.compactMap(\.actions.first?.id) == copied)
        model.pop()
        reader.select(String(repeating: "a", count: AIPromptRequest.textLimit))
        #expect(try open().phase == .review)
        model.pop()

        let reads = reader.reads.count
        permission.isGranted = false
        run = try open()
        #expect(run.phase == .blocked(.noPermission))
        #expect(run.options.compactMap(\.actions.first?.id) == ["open-accessibility"] + copied)
        model.pop()

        frontApps.current = nil
        run = try open()
        #expect(run.phase == .blocked(.noApp))
        #expect(run.options.compactMap(\.actions.first?.id) == copied)
        #expect(reader.reads.count == reads)
        #expect(ai.requests.isEmpty)
    }

    @Test func copiedTextProblemsLeaveOnlyCancel() throws {
        reader.result = .failure(.empty)
        let blocked: [(ClipPayload?, AIPromptInputProblem)] = [
            (nil, .clipboardEmpty), (.text(" \n"), .clipboardEmpty), (.files(["/a"]), .clipboardEmpty),
            (.text(String(repeating: "b", count: 12_001)), .tooLong(count: 12_001, source: .clipboard)),
        ]
        for (payload, problem) in blocked {
            clipboard.next = payload
            let run = try open()
            pass()
            model.performPrimary()
            #expect(run.phase == .blocked(problem))
            #expect(run.options.compactMap(\.actions.first?.id) == ["cancel"] && run.selection == 0)
            pass()
            run.perform(command: AIPromptCommand.send)
            run.perform(command: AIPromptCommand.useClipboard)
            #expect(run.phase == .blocked(problem))
            model.performPrimary()
            #expect(model.stack.count == 1)
        }
        #expect(ai.requests.isEmpty)
    }

    @Test func messages() {
        func message(_ problem: AIPromptInputProblem) -> String {
            AIPromptRunModel.message(for: problem, app: "Safari")
        }
        let copied = "Use Copied Text takes the text you copied last."
        #expect(message(.noApp) == "Cut and Run does not know which app you were in. \(copied)")
        #expect(
            message(.noPermission) == "Reading the text selected in Safari needs the Accessibility permission. Turn it "
                + "on in System Settings > Privacy & Security > Accessibility. \(copied)"
        )
        #expect(
            message(.noFocus) == "Safari does not let Cut and Run read its selection. \(copied) If that is not it, "
                + "copy the text with Cmd C and run the prompt again."
        )
        #expect(message(.unsupported) == message(.noFocus))
        #expect(
            message(.secureField) == "The selection is in a password field, which Cut and Run never reads. \(copied)"
        )
        #expect(
            message(.empty) == "No text is selected in Safari. Select some and run the prompt again. \(copied)"
        )
        #expect(
            message(.noAnswer)
                == "Safari did not answer within 1 second, so its selection could not be read. \(copied)"
        )
        #expect(
            message(.tooLong(count: 34_567, source: .selection)) == "The selected text is 34,567 characters. Cut and Run "
                + "sends at most 12,000 and never cuts text for you. Select less and run the prompt again."
        )
        #expect(
            message(.tooLong(count: 12_001, source: .clipboard)) == "The copied text is 12,001 characters. Cut and Run "
                + "sends at most 12,000 and never cuts text for you. Copy less and run the prompt again."
        )
        #expect(
            message(.tooLong(count: 12_001, source: .given)) == "The text from the menu is 12,001 characters. Cut and "
                + "Run sends at most 12,000 and never cuts text for you. Select less and choose the menu item again."
        )
        #expect(
            message(.clipboardEmpty) == "The clipboard holds no text that Cut and Run may read. Copy the text with "
                + "Cmd C and run the prompt again."
        )
    }

    // MARK: Stream

    @Test func onlyACompleteAnswerCanBeUsed() async throws {
        let ends: [([AIStreamEvent], AIError?, String)] = [
            ([.text("Half"), .finished(.maxTokens)], nil, AIPromptRunModel.lengthLimitMessage),
            ([.text("Half"), .finished(.refusal)], nil, AskAIScreenModel.refusalMessage),
            ([.text("Half"), .finished(.other("pause"))], nil, AIError.cutShort.userMessage),
            ([.text("Half")], nil, AIError.cutShort.userMessage),
            ([.text(" \n"), .finished(.endTurn)], nil, AIPromptRunModel.emptyAnswerMessage),
            ([.finished(.endTurn)], nil, AIPromptRunModel.emptyAnswerMessage),
            ([.text("Half")], .network, AIError.network.userMessage),
            ([], .rateLimited, AIError.rateLimited.userMessage),
        ]
        for (events, error, message) in ends {
            let run = try await finish(events, error: error)
            #expect(run.phase == .failed(message))
            #expect(ids(run) == ["review", "cancel"] && run.alternateAction == nil)
            #expect(run.output.isEmpty && run.caption == nil)
            pass()
            for command in [AIPromptCommand.paste, AIPromptCommand.pasteAnyway, AIPromptCommand.copy] {
                run.perform(command: command)
            }
            run.copySelection()
            model.performAlternate()
            #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
            model.pop()
        }
    }

    @Test func stopKeepsPartialTextThatCannotBeUsed() async throws {
        ai.enqueue([.text("Part")], hold: true)
        let run = try open()
        pass()
        model.performPrimary()
        await waitUntil { run.phase == .streaming }
        #expect(run.selectedResult == nil && run.alternateAction == nil && run.output.isEmpty)
        #expect(!model.footerShowsActions)
        model.actionsVisible = true
        #expect(!model.actionsVisible)
        // Stop is not held.
        run.perform(command: AIPromptCommand.stop)
        #expect(run.phase == .stopped && run.answer == "Part" && run.streamTask == nil)
        #expect(ids(run) == ["review", "cancel"])
        await waitUntil { ai.heldTerminated }
        pass()
        run.perform(command: AIPromptCommand.copy)
        #expect(clipboard.writes.isEmpty)
    }

    @Test func hidingThePanelDropsEverything() async throws {
        ai.enqueue([.text("Part")], hold: true)
        let run = try open()
        pass()
        model.performPrimary()
        await waitUntil { run.phase == .streaming }
        model.panelDidHide()
        #expect(model.stack.count == 1)
        #expect(run.preview == nil && run.answer.isEmpty && run.streamTask == nil)
        await waitUntil { ai.heldTerminated }
        #expect(clipboard.writes.isEmpty)
    }

    // MARK: Answer

    @Test func replacesTheSelection() async throws {
        reader.select("  helo wrld\n")
        let run = try await finish([.text("\nHello world "), .finished(.endTurn)])
        #expect(run.output == "  Hello world\n")
        #expect(titles(run) == ["Replace Selection in Safari", "Copy Answer"])
        #expect(run.alternateAction?.id == AIPromptCommand.copy)
        #expect(
            run.caption == "Return replaces the selection in Safari; Cmd Z there brings the original back. "
                + "\(Self.plain) \(Self.always)"
        )
        pass()
        let output = run.output
        model.performPrimary()
        #expect(clipboard.writes == [.text(output)] && paster.pasted == [safari])
        #expect(log.events == ["capture 0", "dismiss 1 1"])
        #expect(reader.reads.count == 2)
    }

    @Test func copiesFromSecondPlace() async throws {
        let run = try await finish()
        pass()
        model.performAlternate()
        #expect(clipboard.writes == [.text("Hello world")] && paster.pasted.isEmpty)
        #expect(log.events == ["capture 0", "dismiss 1 0"])
        #expect(run.output == "Hello world")
    }

    @Test func copyInsteadPutsCopyFirst() async throws {
        pasteSettings.copyInstead = true
        let run = try await finish()
        #expect(titles(run) == ["Copy Answer", "Replace Selection in Safari"])
        #expect(
            run.caption == "Return copies the answer, as set in Settings. "
                + "\(Self.plain) \(Self.always)"
        )
        pass()
        model.performAlternate()
        #expect(paster.pasted == [safari] && pasteSettings.copyInstead)
    }

    @Test func aReadOnlySelectionCopiesFirstAndStillPastesInOneStep() async throws {
        reader.select("helo wrld", .readOnly)
        let run = try await finish()
        #expect(titles(run) == ["Copy Answer", "Replace Selection in Safari"])
        #expect(
            run.caption == "The selected text may not be editable in Safari, so Return copies the answer. "
                + "\(Self.plain) \(Self.always)"
        )
        pass()
        model.performAlternate()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("Hello world")] && dismissals == 1)
        #expect(run.pasteProblem == nil)
    }

    @Test func anUnknownEditabilityIsTreatedAsEditable() async throws {
        reader.select("helo wrld", .unknown)
        let run = try await finish()
        #expect(titles(run) == ["Replace Selection in Safari", "Copy Answer"])
        #expect(run.caption?.hasPrefix("Return replaces the selection in Safari;") == true)
    }

    @Test func copiedTextIsPastedAtTheCursor() async throws {
        clipboard.next = .text("\n copied ")
        reader.result = .failure(.unsupported)
        let run = try await finish([.text(" Better\n"), .finished(.endTurn)], copied: true)
        #expect(run.output == "Better")
        #expect(titles(run) == ["Paste to Safari", "Copy Answer"])
        #expect(
            run.caption == "Return pastes the answer at the cursor in Safari. \(Self.always)"
        )
        pass()
        model.performPrimary()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("Better")])
        // The selection is checked only when it is what gets replaced.
        #expect(reader.reads.count == 1)
    }

    @Test func copiedTextWithCopyInstead() async throws {
        pasteSettings.copyInstead = true
        let run = try await finishCopied()
        #expect(titles(run) == ["Copy Answer", "Paste to Safari"])
        #expect(
            run.caption == "Return copies the answer, as set in Settings. \(Self.always)"
        )
    }

    @Test func withoutATargetThereIsOnlyCopy() async throws {
        frontApps.current = nil
        let run = try await finishCopied()
        #expect(titles(run) == ["Copy Answer"] && run.alternateAction == nil)
        #expect(
            run.caption == "Return copies the answer; there is no app to paste into. \(Self.always)"
        )
        pass()
        run.perform(command: AIPromptCommand.paste)
        #expect(paster.pasted.isEmpty && clipboard.writes.isEmpty)
        model.performPrimary()
        #expect(clipboard.writes == [.text("Hello world")] && dismissals == 1)
    }

    // MARK: Refused paste

    @Test func aChangedSelectionRefusesThePaste() async throws {
        let run = try await finish()
        pass()
        reader.select("something else")
        model.performPrimary()
        let problem = "The selection in Safari changed, so nothing was pasted."
        #expect(run.pasteProblem == problem)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && log.events.isEmpty)
        #expect(titles(run) == ["Copy Answer", "Paste to Safari Anyway"])
        #expect(
            run.caption == "\(problem) Return copies the answer. "
                + "\(Self.plain) \(Self.always)"
        )

        // Both actions are held after the refusal.
        model.performAlternate()
        model.performPrimary()
        pass(0.5)
        model.performAlternate()
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        run.perform(command: AIPromptCommand.paste)
        pass(0.5)
        run.perform(command: AIPromptCommand.paste)
        #expect(paster.pasted.isEmpty)
        let reads = reader.reads.count
        model.performAlternate()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("Hello world")] && dismissals == 1)
        #expect(reader.reads.count == reads)
    }

    @Test func aSelectionThatCannotBeReadAgainRefusesThePaste() async throws {
        let run = try await finish()
        pass()
        reader.result = .failure(.noAnswer)
        model.performPrimary()
        #expect(run.pasteProblem == "The selection in Safari changed, so nothing was pasted." && paster.pasted.isEmpty)
    }

    @Test(arguments: [false, true])
    func anotherAppInFrontRefusesThePaste(copied: Bool) async throws {
        let run = try await (copied ? finishCopied() : finish())
        pass()
        frontApps.current = Self.notes
        let reads = reader.reads.count
        model.performPrimary()
        #expect(run.pasteProblem == "Safari is no longer in front, so nothing was pasted.")
        #expect(paster.pasted.isEmpty && clipboard.writes.isEmpty && reader.reads.count == reads)
        pass()
        model.performPrimary()
        #expect(clipboard.writes == [.text("Hello world")] && paster.pasted.isEmpty && dismissals == 1)
    }

    // MARK: Accessibility

    @Test func withoutAccessibilityThePromptOpensInsteadOfAPaste() async throws {
        permission.isGranted = false
        clipboard.next = .text("copied")
        let run = try open()
        #expect(run.phase == .blocked(.noPermission) && reader.reads.isEmpty)
        run.moveSelection(by: 1)
        pass()
        model.performPrimary()
        pass()
        model.performPrimary()
        await run.streamTask?.value
        #expect(run.caption?.hasPrefix(
            "Pasting into Safari needs the Accessibility permission. Return shows how to allow it. "
        ) == true)
        // A Return pressed right after the send does not open the prompt.
        model.performPrimary()
        #expect(model.top === run)
        pass()
        model.performPrimary()
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        let prompt = try #require(model.top as? PasteAccessScreenModel)
        #expect(
            prompt.results[0].subtitle == "Loses this answer. Cancel to copy it first."
        )
        prompt.perform(command: PasteAccessCommand.cancel)
        #expect(model.top === run && run.phase == .done)

        model.performPrimary()
        let again = try #require(model.top as? PasteAccessScreenModel)
        again.select(1)
        model.performPrimary()
        #expect(clipboard.writes == [.text("Answer")] && paster.pasted.isEmpty && pasteSettings.copyInstead)
    }

    // MARK: Trust

    @Test func theFirstRunAsks() throws {
        trust(.notAsked)
        let run = try open()
        #expect(run.phase == .review && run.trust == .notAsked && run.promptID == prompt.id && active.reads == 1)
        #expect(Array(ids(run).prefix(2)) == ["send-trust", "send-review"] && ids(run).last == "cancel")
        #expect(Array(titles(run).prefix(2)) == ["Send and Trust Prompt", "Send, Review Every Time"])
        #expect(run.alternateAction?.id == "send-review" && model.footerAlternateTitle == "Send, Review Every Time")
        #expect(try model.keyLabel(for: #require(run.alternateAction)) == "Cmd Return")
        #expect(run.reviewNote == nil && run.trustNote == nil && run.sentLine == nil)

        // Held at first, and there is no plain Send here.
        model.performPrimary()
        model.performAlternate()
        pass()
        run.perform(command: AIPromptCommand.send)
        #expect(run.phase == .review && storedTrust == .notAsked && ai.requests.isEmpty)
        run.perform(command: AIPromptCommand.cancel)
        #expect(model.stack.count == 1 && storedTrust == .notAsked && ai.requests.isEmpty)
    }

    @Test func returnTrustsAndCmdReturnKeepsReviewing() async throws {
        trust(.notAsked)
        var run = try open()
        let request = run.preview?.request
        pass()
        model.performPrimary()
        #expect(storedTrust == .trusted && run.trust == .trusted && run.phase == .waiting)
        #expect(run.trustNote == "This prompt is now trusted. Change that in Settings > General > AI Prompts.")
        #expect(run.sentLine == nil && ai.requests == [request])
        await run.streamTask?.value
        #expect(run.phase == .done)
        model.pop()

        trust(.notAsked)
        run = try open()
        pass()
        model.performAlternate()
        #expect(storedTrust == .review && run.trust == .review && run.trustNote == nil && run.phase == .waiting)
        #expect(ai.requests.count == 2)
        model.pop()

        run = try open()
        #expect(run.phase == .review && run.alternateAction == nil)
        #expect(ids(run).first == "send" && !ids(run).contains("send-trust"))
    }

    @Test func withoutAKeyTheChoiceIsNotSaved() throws {
        trust(.notAsked)
        keys.key = nil
        let run = try open()
        pass()
        model.performPrimary()
        #expect(run.needsAPIKey && run.alternateAction == nil && storedTrust == .notAsked && ai.requests.isEmpty)
        #expect(run.saveAPIKey("new"))
        #expect(ids(run).first == "send-trust" && storedTrust == .notAsked)
        pass()
        model.performPrimary()
        #expect(storedTrust == .trusted && ai.keys == ["new"])
    }

    @Test func aChoiceThatCannotBeSavedStillSends() async throws {
        trust(.notAsked)
        let run = try open()
        try breakStore()
        ai.enqueue([], error: .overloaded)
        pass()
        model.performPrimary()
        #expect(ai.requests.count == 1 && run.trust == .notAsked && storedTrust == .notAsked)
        #expect(run.trustNote == "Your choice could not be saved, so this prompt asks again next time.")
        await run.streamTask?.value
        #expect(ids(run) == ["review", "cancel"])
    }

    @Test func aTrustedPromptSendsAtOnce() async throws {
        trust(.trusted)
        let run = try open()
        #expect(run.phase == .waiting && run.preview?.source == .selection)
        #expect(ai.requests == [try #require(run.preview?.request)] && ai.keys == ["k"])
        #expect(ai.requests == [AIPromptRequest.make(
            prompt: prompt, text: "helo wrld", model: AIModelCatalog.model(id: AIModelCatalog.defaultID)
        )])
        let name = try #require(run.preview?.model.name)
        let line = "Sent to Anthropic (\(name)): 9 characters selected in Safari, starting “helo wrld”."
        #expect(run.sentLine == line && run.trustNote == nil && run.reviewNote == nil)
        await run.streamTask?.value
        #expect(run.phase == .done && run.sentLine == line)
        #expect(clipboard.reads == 0 && active.reads == 1)

        // Hotkey, then Return on the answer: no hold beyond the one from the send.
        model.performPrimary()
        #expect(paster.pasted.isEmpty)
        pass()
        model.performPrimary()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("Answer")])
        #expect(ai.requests.count == 1 && storedTrust == .trusted)
    }

    @Test func oneCharacterIsSingular() throws {
        trust(.trusted)
        reader.select("x")
        #expect(try open().sentLine?.contains("): 1 character selected in Safari, starting “x”.") == true)
    }

    @Test func aTrustedPromptWithoutAKeySendsOnlyOnReturn() throws {
        trust(.trusted)
        keys.key = nil
        let run = try open()
        #expect(run.phase == .review && run.needsAPIKey && ai.requests.isEmpty)
        #expect(run.saveAPIKey("new"))
        #expect(run.phase == .review && ids(run).first == "send" && run.reviewNote == nil && ai.requests.isEmpty)
        pass()
        run.perform(command: "model:claude-haiku-5-5")
        pass()
        #expect(run.phase == .review && ai.requests.isEmpty)
        model.performPrimary()
        #expect(ai.requests.map(\.model) == ["claude-haiku-5-5"] && run.sentLine == nil)
    }

    @Test func aTrustedPromptWithNothingToSendSendsNothing() throws {
        trust(.trusted)
        reader.select(String(repeating: "a", count: AIPromptRequest.textLimit + 1))
        #expect(try open().phase == .blocked(.tooLong(count: 12_001, source: .selection)))
        model.pop()
        permission.isGranted = false
        #expect(try open().phase == .blocked(.noPermission))
        #expect(ai.requests.isEmpty)
    }

    @Test func withCutAndRunInFrontATrustedPromptIsReviewed() throws {
        trust(.trusted)
        active.isActive = true
        let run = try open()
        #expect(run.phase == .review && run.trust == .trusted && ai.requests.isEmpty)
        #expect(run.reviewNote == "Cut and Run was in front, so nothing was sent yet.")
        #expect(ids(run).first == "send" && run.alternateAction == nil)
        // The answer to the question is fixed for the run.
        active.isActive = false
        expectHeldSend(run)
        #expect(run.sentLine == nil && run.reviewNote == nil && active.reads == 1)
        model.pop()

        active.isActive = true
        reader.result = .failure(.noFocus)
        clipboard.next = .text("copied")
        let blocked = try open()
        #expect(copiedSubtitle == "Review first: “copied” · 6 characters")
        pass()
        model.performPrimary()
        #expect(blocked.phase == .review && blocked.preview?.text == "copied" && ai.requests.count == 1)
    }

    @Test func onlyATrustedPromptHasAReviewNote() throws {
        active.isActive = true
        #expect(try open().reviewNote == nil)
        model.pop()
        trust(.notAsked)
        #expect(try open().reviewNote == nil)
    }

    // MARK: Copied text on a trusted prompt

    @Test(arguments: [SelectionReadFailure.noFocus, .unsupported])
    func copiedTextIsSentAtOnceWhenTheAppSharesNothing(_ failure: SelectionReadFailure) async throws {
        trust(.trusted)
        reader.result = .failure(failure)
        clipboard.next = .text(" copied\n text ")
        let run = try open()
        #expect(copiedSubtitle == "Sends now: “copied text” · 14 characters" && clipboard.reads == 1)
        // The row sends the text it shows, not a newer copy.
        clipboard.next = .text("newer")
        model.performPrimary()
        #expect(ai.requests.isEmpty)
        pass()
        model.performPrimary()
        #expect(run.phase == .waiting && run.preview?.text == " copied\n text " && clipboard.reads == 1)
        #expect(ai.requests == [try #require(run.preview?.request)])
        #expect(run.sentLine?.hasSuffix("): 14 characters of copied text, starting “copied text”.") == true)
        await run.streamTask?.value
        #expect(titles(run) == ["Paste to Safari", "Copy Answer"])
    }

    @Test func copiedTextWithoutAKeyIsReviewed() throws {
        trust(.trusted)
        keys.key = nil
        reader.result = .failure(.noFocus)
        clipboard.next = .text("copied")
        let run = try open()
        pass()
        model.performPrimary()
        #expect(run.phase == .review && run.needsAPIKey && run.preview?.text == "copied" && ai.requests.isEmpty)
    }

    private func expectCopiedTextIsReviewed(_ problem: AIPromptInputProblem) throws {
        clipboard.next = .text("copied")
        let run = try open()
        #expect(run.phase == .blocked(problem))
        #expect(copiedSubtitle == "Review first: “copied” · 6 characters")
        let reads = clipboard.reads
        clipboard.next = .text("newer")
        pass()
        run.perform(command: AIPromptCommand.useClipboard)
        #expect(run.phase == .review && run.preview?.text == "copied" && clipboard.reads == reads)
        #expect(ids(run).first == "send" && ai.requests.isEmpty)
        model.pop()
    }

    @Test func copiedTextIsReviewedAfterEveryOtherProblem() throws {
        trust(.trusted)
        reader.result = .failure(.empty)
        try expectCopiedTextIsReviewed(.empty)
        reader.result = .failure(.noAnswer)
        try expectCopiedTextIsReviewed(.noAnswer)
        reader.select(String(repeating: "a", count: AIPromptRequest.textLimit + 1))
        try expectCopiedTextIsReviewed(.tooLong(count: 12_001, source: .selection))
        permission.isGranted = false
        try expectCopiedTextIsReviewed(.noPermission)
        frontApps.current = nil
        try expectCopiedTextIsReviewed(.noApp)
    }

    @Test func theClipboardIsNotReadBeforeTheRowIsChosen() throws {
        clipboard.next = .text("secret")
        for (choice, failure) in [
            (AIPromptTrust.trusted, SelectionReadFailure.secureField), (.review, .noFocus), (.notAsked, .noFocus),
        ] {
            trust(choice)
            reader.result = .failure(failure)
            let reads = clipboard.reads
            let run = try open()
            #expect(copiedSubtitle == "Nothing is sent yet" && clipboard.reads == reads)
            pass()
            model.performPrimary()
            #expect(run.phase == .review && clipboard.reads == reads + 1 && ai.requests.isEmpty)
            model.pop()
        }
    }

    @Test func copiedTextThatCannotBeUsedIsNotShown() throws {
        trust(.trusted)
        reader.result = .failure(.noFocus)
        for payload in [nil, .text(" \n"), .text(String(repeating: "b", count: 12_001))] as [ClipPayload?] {
            clipboard.next = payload
            let run = try open()
            #expect(copiedSubtitle == "Nothing is sent yet")
            // Text copied since then was not shown, so it is reviewed.
            clipboard.next = .text("later")
            pass()
            model.performPrimary()
            #expect(run.phase == .review && run.preview?.text == "later" && ai.requests.isEmpty)
            model.pop()
        }
    }

    // MARK: Try Again

    @Test(arguments: [false, true])
    func tryAgainSendsTheSameRequest(stopped: Bool) async throws {
        trust(.trusted)
        ai.enqueue([.text("Part")], error: stopped ? nil : .overloaded, hold: stopped)
        let run = try open()
        if stopped {
            await waitUntil { run.phase == .streaming }
            run.perform(command: AIPromptCommand.stop)
        } else {
            await run.streamTask?.value
        }
        #expect(ids(run) == ["retry", "cancel"] && titles(run).first == "Try Again" && run.answer == "Part")
        model.performPrimary()
        pass(0.5)
        run.perform(command: AIPromptCommand.review)
        model.performPrimary()
        #expect(ai.requests.count == 1)
        pass(0.5)
        run.perform(command: AIPromptCommand.review)
        #expect(ai.requests.count == 1 && ids(run).first == "retry")
        model.performPrimary()
        #expect(run.phase == .waiting && run.answer.isEmpty && run.sentLine != nil)
        #expect(ai.requests.count == 2 && ai.requests[0] == ai.requests[1])
        await run.streamTask?.value
        #expect(run.phase == .done)
    }

    @Test func tryAgainChecksTheKey() async throws {
        trust(.trusted)
        ai.enqueue([], error: .overloaded)
        let run = try open()
        await run.streamTask?.value
        keys.key = nil
        pass()
        model.performPrimary()
        #expect(run.phase == .review && run.needsAPIKey && ai.requests.count == 1)
    }

    // MARK: Return while the request runs

    @Test func returnDuringTheRequestDoesNothingAndHoldsThePaste() async throws {
        trust(.trusted)
        ai.enqueue([], hold: true)
        let run = try open()
        pass(5)
        model.performPrimary()
        model.performAlternate()
        #expect(run.phase == .waiting && ai.requests.count == 1 && !ai.heldTerminated)
        ai.finishHeld(with: [.text("Hello"), .finished(.endTurn)])
        await waitUntil { run.phase == .done }
        model.performPrimary()
        model.performAlternate()
        pass(0.99)
        model.performPrimary()
        #expect(paster.pasted.isEmpty && clipboard.writes.isEmpty)
        pass(0.01)
        model.performPrimary()
        #expect(paster.pasted == [safari])
    }

    @Test(arguments: [false, true])
    func returnWhileStreamingHoldsPasteAndCopy(alternate: Bool) async throws {
        trust(.trusted)
        ai.enqueue([.text("Hel")], hold: true)
        let run = try open()
        await waitUntil { run.phase == .streaming }
        pass(5)
        alternate ? model.performAlternate() : model.performPrimary()
        #expect(run.phase == .streaming && run.answer == "Hel" && ai.requests.count == 1 && dismissals == 0)
        ai.finishHeld(with: [.text("lo"), .finished(.endTurn)])
        await waitUntil { run.phase == .done }
        model.performAlternate()
        #expect(clipboard.writes.isEmpty)
        pass()
        model.performAlternate()
        #expect(clipboard.writes == [.text("Hello")] && paster.pasted.isEmpty)
    }

    @Test func withoutAPressTheAnswerCanBeUsedAtOnce() async throws {
        trust(.trusted)
        ai.enqueue([.text("Hello")], hold: true)
        let run = try open()
        await waitUntil { run.phase == .streaming }
        pass()
        ai.finishHeld(with: [.finished(.endTurn)])
        await waitUntil { run.phase == .done }
        model.performPrimary()
        #expect(paster.pasted == [safari])
    }

    // MARK: Text from the menu

    private static let unconfirmed = "Cut and Run could not confirm that the text from the menu is still selected in Safari"

    private func give(_ text: String = "helo wrld", target: FrontApp? = safari) throws {
        let handoff = try #require(AIPromptHandoff(text: text, target: target))
        given.handoff = handoff
    }

    /// Runs the trusted prompt on the given text to the end of the answer "Answer", and lets the hold pass.
    private func finishGiven() async throws -> AIPromptRunModel {
        trust(.trusted)
        let run = try open()
        #expect(run.phase == .waiting && run.preview?.source == .given)
        await run.streamTask?.value
        #expect(run.phase == .done)
        pass()
        return run
    }

    @Test func givenTextIsSentAsItCame() async throws {
        let text = " one\u{A0}two\r\nthree \n"
        try give(text)
        reader.select("one two\nthree")
        frontApps.current = Self.notes
        active.isActive = true
        trust(.trusted)
        let run = try open()
        #expect(run.phase == .waiting && run.target == safari && reader.reads == [safari])
        #expect(run.preview?.text == text && ai.requests == [AIPromptRequest.make(
            prompt: prompt, text: text, model: AIModelCatalog.model(id: AIModelCatalog.defaultID)
        )])
        #expect(ai.requests.first?.messages.first?.text.contains(text) == true)
        #expect(run.sentLine?.hasSuffix("): 16 characters from the menu, starting “one two three”.") == true)
        #expect(run.reviewNote == nil && active.reads == 0 && clipboard.reads == 0)
    }

    @Test func givenTextNeedsNoAccessibilityToBeSent() async throws {
        permission.isGranted = false
        try give()
        let run = try await finishGiven()
        #expect(ai.requests.count == 1 && reader.reads.isEmpty && run.givenCheck == .unreadable)
        #expect(titles(run) == ["Paste to Safari", "Copy Answer"])
        #expect(run.caption == "Pasting into Safari needs the Accessibility permission. Return shows how to allow it. "
            + "\(Self.plain) \(Self.always)")
        model.performPrimary()
        #expect(model.top is PasteAccessScreenModel && paster.pasted.isEmpty && clipboard.writes.isEmpty)
    }

    @Test(arguments: [AIPromptTrust.review, .notAsked])
    func givenTextIsReviewedForAPromptThatIsNotTrusted(_ choice: AIPromptTrust) throws {
        trust(choice)
        active.isActive = true
        try give()
        let run = try open()
        #expect(run.phase == .review && run.preview?.source == .given && ai.requests.isEmpty)
        #expect(run.reviewNote == nil && active.reads == 0)
        #expect(ids(run).first == (choice == .notAsked ? "send-trust" : "send"))
        expectHeldSend(run)
        let request = try #require(run.preview?.request)
        #expect(run.sentLine == nil && ai.requests == [request])
    }

    @Test func givenTextWithoutAKeyIsReviewed() throws {
        trust(.trusted)
        keys.key = nil
        try give()
        let run = try open()
        #expect(run.phase == .review && run.needsAPIKey && run.reviewNote == nil && ai.requests.isEmpty)
        #expect(run.saveAPIKey("new"))
        pass()
        run.perform(command: "model:claude-haiku-5-5")
        #expect(run.preview?.source == .given && run.givenCheck == .matched)
    }

    @Test func givenTextThatIsTooLongIsRefused() throws {
        trust(.trusted)
        try give(String(repeating: "a", count: AIPromptRequest.textLimit + 1))
        clipboard.next = .text("copied")
        let run = try open()
        #expect(run.phase == .blocked(.tooLong(count: 12_001, source: .given)) && run.preview == nil)
        #expect(run.options.compactMap(\.actions.first?.id) == ["use-clipboard", "cancel"])
        #expect(copiedSubtitle == "Review first: “copied” · 6 characters")
        #expect(ai.requests.isEmpty && reader.reads.isEmpty)
        pass()
        model.performPrimary()
        #expect(run.phase == .review && run.preview?.source == .clipboard && ai.requests.isEmpty)
        model.pop()
        try give(String(repeating: "a", count: AIPromptRequest.textLimit))
        #expect(try open().phase == .waiting)
    }

    @Test func givenTextWithoutATargetIsOnlyCopied() async throws {
        try give(target: nil)
        let run = try await finishGiven()
        #expect(run.target == nil && run.givenCheck == nil && reader.reads.isEmpty)
        #expect(titles(run) == ["Copy Answer"] && run.alternateAction == nil)
        #expect(run.caption == "Return copies the answer; there is no app to paste into. \(Self.always)")
        model.performPrimary()
        #expect(clipboard.writes == [.text("Answer")] && paster.pasted.isEmpty && dismissals == 1)
    }

    @Test func aHarmlessDifferenceStillMatches() async throws {
        try give("\n one two\nthree ")
        reader.select("one\u{A0}two\r\n\u{FFFC}three")
        let run = try await finishGiven()
        #expect(run.givenCheck == .matched)
        // The white space around the answer is that of the given text.
        #expect(run.output == "\n Answer ")
        #expect(titles(run) == ["Replace Selection in Safari", "Copy Answer"])
        #expect(
            run.caption == "Return replaces the selection in Safari; Cmd Z there brings the original back. "
                + "\(Self.plain) \(Self.always)"
        )
        model.performPrimary()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("\n Answer ")] && reader.reads.count == 2)
    }

    @Test func aNearMissIsNotConfirmed() async throws {
        try give("one two")
        reader.select("one  two", .readOnly)
        let run = try await finishGiven()
        #expect(run.givenCheck == .unconfirmed && run.preview?.editability == .unknown)
        #expect(titles(run) == ["Copy Answer", "Paste to Safari"])
        #expect(run.caption == "\(Self.unconfirmed), so Return copies the answer. \(Self.always)")
        model.performAlternate()
        #expect(run.pasteProblem == "\(Self.unconfirmed), so nothing was pasted.")
        #expect(paster.pasted.isEmpty && clipboard.writes.isEmpty)
        #expect(titles(run) == ["Copy Answer", "Paste to Safari Anyway"])
    }

    @Test func anAppThatSharesNothingIsPastedIntoWithAWarning() async throws {
        try give()
        reader.result = .failure(.unsupported)
        let run = try await finishGiven()
        #expect(run.givenCheck == .unreadable && titles(run) == ["Paste to Safari", "Copy Answer"])
        #expect(
            run.caption == "Cut and Run cannot read the selection in Safari, so it cannot check that your text is "
                + "still selected there. Return pastes the answer into Safari, over whatever is selected. "
                + "\(Self.plain) \(Self.always)"
        )
        model.performPrimary()
        #expect(paster.pasted == [safari] && clipboard.writes == [.text("Answer")])
    }

    @Test func aReadOnlyMatchCopiesFirst() async throws {
        try give()
        reader.select("helo wrld", .readOnly)
        let run = try await finishGiven()
        #expect(run.preview?.editability == .readOnly)
        #expect(titles(run) == ["Copy Answer", "Replace Selection in Safari"])
        #expect(run.caption?.hasPrefix("The selected text may not be editable in Safari, so Return copies") == true)
    }

    @Test func copyInsteadComesBeforeTheChecks() async throws {
        pasteSettings.copyInstead = true
        try give()
        reader.select("other")
        let run = try await finishGiven()
        #expect(titles(run) == ["Copy Answer", "Paste to Safari"])
        #expect(run.caption == "Return copies the answer, as set in Settings. \(Self.always)")
    }

    private static let same = Result<SelectedText, SelectionReadFailure>.success(
        SelectedText(text: "helo wrld", editability: .editable)
    )
    private static let other = Result<SelectedText, SelectionReadFailure>.success(
        SelectedText(text: "other", editability: .editable)
    )
    private static let failures: [Result<SelectedText, SelectionReadFailure>] = [
        .failure(.noFocus), .failure(.unsupported), .failure(.empty), .failure(.noAnswer), .failure(.secureField),
    ]

    @Test func theCheckComesFromTheFirstRead() throws {
        try give()
        let checks: [AIPromptGivenCheck] = [
            .matched, .unconfirmed, .unreadable, .unreadable, .unconfirmed, .unconfirmed, .unconfirmed,
        ]
        for (result, check) in zip([Self.same, Self.other] + Self.failures, checks) {
            reader.result = result
            #expect(try open().givenCheck == check)
            model.pop()
        }
    }

    @Test func givenTextIsPastedOnlyWhenItMatchesOrNothingCanBeRead() async throws {
        try give()
        let firstReads: [(Result<SelectedText, SelectionReadFailure>, AIPromptGivenCheck)] = [
            (Self.same, .matched), (.failure(.noFocus), .unreadable), (Self.other, .unconfirmed),
        ]
        for (first, check) in firstReads {
            for second in [Self.same, Self.other] + Self.failures {
                reader.result = first
                let run = try await finishGiven()
                #expect(run.givenCheck == check)
                let (pastes, reads) = (paster.pasted.count, reader.reads.count)
                reader.result = second
                run.perform(command: AIPromptCommand.paste)
                let unreadable = second == .failure(.noFocus) || second == .failure(.unsupported)
                let allowed = second == Self.same || check == .unreadable && unreadable
                #expect(reader.reads.count == reads + 1)
                #expect(paster.pasted.count == pastes + (allowed ? 1 : 0), "\(check) then \(second)")
                if !allowed {
                    #expect(run.pasteProblem == "\(Self.unconfirmed), so nothing was pasted.")
                    #expect(titles(run) == ["Copy Answer", "Paste to Safari Anyway"])
                    #expect(run.caption?.hasPrefix(
                        "\(Self.unconfirmed), so nothing was pasted. Return copies the answer. "
                    ) == true)
                    pass()
                    model.performAlternate()
                    #expect(paster.pasted.count == pastes + 1 && reader.reads.count == reads + 1)
                }
                model.pop()
            }
        }
    }

    @Test func givenTextIsNotPastedWithAnotherAppInFront() async throws {
        try give()
        reader.result = .failure(.noFocus)
        let run = try await finishGiven()
        frontApps.current = Self.notes
        model.performPrimary()
        #expect(run.pasteProblem == "Safari is no longer in front, so nothing was pasted.")
        #expect(paster.pasted.isEmpty && reader.reads.count == 1)
    }

    @Test func teardownDropsTheGivenText() throws {
        try give()
        let run = try open()
        #expect(run.preview != nil)
        model.panelDidHide()
        #expect(run.preview == nil)
    }

    @Test func aPlainSelectionIsStillComparedExactly() async throws {
        reader.select("one two")
        let run = try await finish()
        #expect(run.givenCheck == nil && run.preview?.source == .selection)
        pass()
        reader.select("one\u{A0}two")
        model.performPrimary()
        #expect(run.pasteProblem == "The selection in Safari changed, so nothing was pasted." && paster.pasted.isEmpty)
    }

    // MARK: A call while the panel shows a run

    @Test(arguments: [false, true])
    func aCallIsIgnoredWhileTheRequestRuns(streaming: Bool) async throws {
        let handoff = try #require(AIPromptHandoff(text: "new", target: safari))
        trust(.trusted)
        ai.enqueue(streaming ? [.text("Hel")] : [], hold: true)
        let run = try open()
        if streaming { await waitUntil { run.phase == .streaming } }
        #expect(run.phase == (streaming ? .streaming : .waiting) && run.isBusy)
        for call in [handoff, nil] {
            #expect(!model.prepareForShow(given: call))
            #expect(model.top === run && model.stack.count == 2 && run.preview?.text == "helo wrld")
        }
        #expect(!ai.heldTerminated && run.answer == (streaming ? "Hel" : ""))
        ai.finishHeld(with: [.text("lo"), .finished(.endTurn)])
        await waitUntil { run.phase == .done }
        #expect(!run.isBusy && model.prepareForShow(given: handoff) && model.handoffOnTop == handoff)
    }

    @Test(arguments: [false, true])
    func aCallReplacesARunThatIsNotBusy(done: Bool) async throws {
        let handoff = try #require(AIPromptHandoff(text: "new", target: Self.notes))
        let run = try await (done ? finish() : open())
        #expect(run.phase == (done ? .done : .review) && !run.isBusy)
        #expect(model.prepareForShow(given: handoff))
        #expect(model.stack.count == 2 && model.topScreenID == .aiPrompts && model.handoffOnTop == handoff)
        #expect(run.preview == nil && run.answer.isEmpty)
    }

    // MARK: Prompt hotkey

    @Test func theRunScreenIsFoundBelowThePastePrompt() async throws {
        #expect(!model.isShowing(prompt: prompt.id))
        let run = try await finish()
        #expect(model.isShowing(prompt: prompt.id) && !model.isShowing(prompt: AIPromptLibrary.builtIns[1].id))
        permission.isGranted = false
        pass()
        model.performPrimary()
        #expect(model.top is PasteAccessScreenModel && run.phase == .done)
        #expect(model.isShowing(prompt: prompt.id))
        model.panelDidHide()
        #expect(!model.isShowing(prompt: prompt.id))
    }

    // MARK: Keys and preview

    @Test func pageKeysScrollOnlyShownText() throws {
        let run = try open()
        var pages: [Int] = []
        run.onScrollPreview = { pages.append($0) }
        #expect(model.scrollPreview(pages: 1))
        #expect(pages == [1])
        model.pop()
        reader.result = .failure(.empty)
        let blocked = try open()
        blocked.onScrollPreview = { pages.append($0) }
        #expect(!model.scrollPreview(pages: 1))
        #expect(pages == [1])
    }
}

struct AIPromptSelectionDeadlineTests {
    @Test(arguments: [
        (AXError.success, true), (.noValue, true), (.attributeUnsupported, true),
        (.failure, false), (.cannotComplete, false), (.apiDisabled, false), (.invalidUIElement, false),
    ])
    func onlyAClearAnswerRulesOutAPasswordField(_ error: AXError, _ ruledOut: Bool) {
        #expect(SystemSelectionReader.rulesOutSecureField(error) == ruledOut)
    }

    @Test func givesTheTimeLeftUntilTooLittleIsLeft() throws {
        let deadline = SelectionDeadline(budget: 1, start: 100)
        #expect(deadline.timeout(at: 100) == 1)
        #expect(try #require(deadline.timeout(at: 100.75)) == 0.25)
        #expect(deadline.timeout(at: 100.9375) == 0.0625)
        #expect(deadline.timeout(at: 100.96875) == nil)
        #expect(deadline.timeout(at: 101) == nil)
        #expect(deadline.timeout(at: 500) == nil)
    }
}
