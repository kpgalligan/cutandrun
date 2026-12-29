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
    private let model: LauncherModel

    init() throws {
        pasteSettings = PasteSettings(defaults: defaults)
        let fixture = try Fixture(apps: [])
        let usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]), catalog: CommandCatalog.all, files: StubFiles(), usage: usage
        )
        let store = AIPromptStore(fileURL: fixture.base.appendingPathComponent("Prompts/prompts.json"))
        let (clock, log, reader, clipboard, frontApps) = (self.clock, self.log, self.reader, self.clipboard, self.frontApps)
        let (permission, paster, ai, keys) = (self.permission, self.paster, self.ai, self.keys)
        let (defaults, pasteSettings) = (self.defaults, self.pasteSettings)
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: StubPerformer(), usage: usage) { screen, query in
            switch screen {
            case .aiPromptRun:
                return AIPromptRunModel.make(
                    query: query, store: store, reader: reader, clipboard: clipboard, frontApps: frontApps,
                    permission: permission, paster: paster, pasteSettings: pasteSettings, service: ai, keys: keys,
                    defaults: defaults, now: { clock.now },
                    capture: { log.events.append("capture \(clipboard.writes.count)") },
                    dismiss: { launcher?.onDismiss?() },
                    askForAccess: { launcher?.push(.pasteAccess, query: "") },
                    onClose: { launcher?.pop() }
                )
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

    /// Opens the screen, sends the request and waits for the stream to end. The hold is still on.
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

    @Test func pasteAndCopyAreHeldAfterTheStream() async throws {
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
        #expect(ids(run).first == "stop" && run.output.isEmpty)
        // Stop is not held.
        model.performPrimary()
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
        // A Return meant for Stop does not open the prompt.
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
