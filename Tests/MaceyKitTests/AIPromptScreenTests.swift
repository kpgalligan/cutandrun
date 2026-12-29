import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

/// The prompt list, the editor and the root rows, wired as `AppDelegate` wires them.
@MainActor
struct AIPromptScreenTests {
    private let fixture: Fixture
    private let file: URL
    private let store: AIPromptStore
    private let root: RootScreenModel
    private let usage: UsageStore
    private let model: LauncherModel
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let runs = Runs()

    /// What `handoffOnTop` was when each run screen was made.
    private final class Runs {
        var given: [AIPromptHandoff?] = []
    }

    init() throws {
        fixture = try Fixture(apps: [])
        file = fixture.base.appendingPathComponent("Prompts/prompts.json")
        store = AIPromptStore(fileURL: file)
        usage = UsageStore(fileURL: fixture.usageURL)
        root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]),
            catalog: CommandCatalog.all,
            files: StubFiles(),
            usage: usage
        )
        let store = self.store
        let now = self.now
        let runs = self.runs
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: StubPerformer(), usage: usage) { screen, query in
            switch screen {
            case .aiPrompts:
                return AIPromptsScreenModel(query: query, store: store)
            case .aiPromptEditor:
                return AIPromptEditorModel(promptID: UUID(uuidString: query), store: store, now: { now }) { savedID in
                    launcher?.pop()
                    if let savedID { (launcher?.top as? AIPromptsScreenModel)?.select(id: savedID) }
                }
            case .aiPromptRun:
                runs.given.append(launcher?.handoffOnTop)
                return FileSearchScreenModel(query: query, files: StubFiles())
            default:
                return nil
            }
        }
        launcher = model
        let root = self.root
        store.onChange = { root.updatePromptResults($0) }
        root.updatePromptResults(store.rootResults)
    }

    private func list(_ query: String = "") throws -> AIPromptsScreenModel {
        model.push(.aiPrompts, query: query)
        return try #require(model.top as? AIPromptsScreenModel)
    }

    private func perform(_ id: String) throws {
        let result = try #require(model.top.selectedResult)
        model.perform(try #require(result.actions.first { $0.id == id }), on: result)
    }

    private func editor() throws -> AIPromptEditorModel {
        try #require(model.top as? AIPromptEditorModel)
    }

    // MARK: List

    @Test func listsPromptsWithTheirActions() throws {
        let list = try list()
        #expect(list.results.map(\.title) == ["Fix Spelling and Grammar", "Improve Writing", "Make Shorter"])
        #expect(list.results[0].subtitle == "Fix spelling, grammar and punctuation. Change nothing else.")
        let id = AIPromptLibrary.builtIns[1].id
        #expect(list.selectedResult?.actions == [
            ResultAction(
                id: "run", title: "Run on Selected Text", effect: .pushScreen(.aiPromptRun, query: id.uuidString)
            ),
            ResultAction(id: "edit", title: "Edit Prompt", effect: .pushScreen(.aiPromptEditor, query: id.uuidString)),
            ResultAction(
                id: "set-hotkey", title: "Set Hotkey\u{2026}", effect: .configureHotKey("prompt:\(id.uuidString)")
            ),
            ResultAction(id: "trust", title: "Trust Prompt", effect: .screenCommand("trust")),
            ResultAction(id: "review-always", title: "Review Every Time", effect: .screenCommand("review-always")),
            ResultAction(id: "new", title: "New Prompt", effect: .pushScreen(.aiPromptEditor, query: "")),
            ResultAction(id: "delete", title: "Delete Prompt", effect: .screenCommand("delete")),
            ResultAction(
                id: "restore-built-ins", title: "Restore Built-in Prompts", effect: .screenCommand("restore-built-ins")
            ),
        ])
        #expect(list.shortcuts.map(\.key) == ["e", "n"])
        #expect(list.notice == nil)

        list.moveSelection(by: 9)
        #expect(list.selection == 2)
        list.query = "WRIT"
        #expect(list.results.map(\.title) == ["Improve Writing"] && list.selection == 0)
        list.query = "nothing like it"
        #expect(list.results.isEmpty)
        #expect(list.selectedResult?.actions.map(\.id) == ["new", "restore-built-ins"])
        #expect(list.shortcuts.map(\.key) == ["n"])
    }

    @Test func subtitleIsTheFirstLine() throws {
        store.save(AIPrompt(name: "A", instruction: "One\nTwo", modifiedAt: now))
        #expect(try list().results.first?.subtitle == "One")
    }

    @Test func deleteAndRestore() throws {
        let list = try list()
        list.moveSelection(by: 1)
        try perform(AIPromptCommand.delete)
        #expect(list.results.map(\.title) == ["Fix Spelling and Grammar", "Make Shorter"])
        #expect(list.selectedResult?.title == "Make Shorter")
        try perform(AIPromptCommand.delete)
        #expect(list.selectedResult?.title == "Fix Spelling and Grammar")
        try perform(AIPromptCommand.restoreBuiltIns)
        #expect(list.results.count == 3 && list.selectedResult?.title == "Fix Spelling and Grammar")
        #expect(list.notice == nil)
    }

    @Test func readOnlyAndFailedDeleteAreReported() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        let readOnly = AIPromptsScreenModel(query: "", store: AIPromptStore(fileURL: file))
        #expect(readOnly.notice == AIPromptsScreenModel.readOnlyNotice)
        // That prompts run on the selection matters more than that nothing can be changed.
        readOnly.take(nil)
        #expect(readOnly.notice == AIPromptsScreenModel.noTextNotice)
        #expect(readOnly.results.count == 3)

        // `store` opened before the file was there. Its folder is now a file, so a write fails.
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        try Data().write(to: file.deletingLastPathComponent())
        let list = try list()
        try perform(AIPromptCommand.delete)
        #expect(list.results.count == 3 && list.notice == AIPromptsScreenModel.deleteFailedNotice)
        list.moveSelection(by: 1)
        #expect(list.notice == nil)
    }

    @Test func trustActionsOfferTheOtherChoices() throws {
        let list = try list()
        list.moveSelection(by: 1)
        let id = AIPromptLibrary.builtIns[0].id
        func trustIDs() -> [String] {
            list.selectedResult?.actions.map(\.id).filter { ["trust", "review-always"].contains($0) } ?? []
        }
        try perform(AIPromptCommand.trust)
        #expect(store.library.prompt(id: id)?.trust == .trusted && trustIDs() == ["review-always"])
        try perform(AIPromptCommand.reviewAlways)
        #expect(store.library.prompt(id: id)?.trust == .review && trustIDs() == ["trust"])
        #expect(list.selectedResult?.title == "Improve Writing" && list.notice == nil)

        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        try Data().write(to: file.deletingLastPathComponent())
        try perform(AIPromptCommand.trust)
        #expect(store.library.prompt(id: id)?.trust == .review)
        #expect(list.notice == "Could not save the change. Try again.")
    }

    @Test(arguments: [AIPromptTrust.trusted, .review])
    func anEditKeepsTheTrustChoice(_ trust: AIPromptTrust) throws {
        let list = try list()
        let id = AIPromptLibrary.builtIns[1].id
        store.setTrust(trust, for: id)
        try perform(AIPromptCommand.edit)
        try editor().instruction = "Changed"
        #expect(model.performShortcut("s"))
        #expect(model.top === list)
        let saved = try #require(AIPromptStore(fileURL: file).library.prompt(id: id))
        #expect(saved.instruction == "Changed" && saved.trust == trust)
    }

    // MARK: Text from the menu

    private static let notes = FrontApp(name: "Notes", bundleID: "com.apple.Notes", pid: 43)

    private func handoff(_ text: String = "helo wrld", target: FrontApp? = notes) throws -> AIPromptHandoff {
        try #require(AIPromptHandoff(text: text, target: target))
    }

    /// Opens the list as a call of the menu item does.
    private func given(_ handoff: AIPromptHandoff?) throws -> AIPromptsScreenModel {
        #expect(model.prepareForShow(given: handoff))
        #expect(model.topScreenID == .aiPrompts && model.stack.count == 2)
        return try #require(model.top as? AIPromptsScreenModel)
    }

    @Test func theListSaysWhatTheGivenTextIs() throws {
        let long = " It was a bright cold day in April,\nand the clocks were striking thirteen."
        let list = try given(handoff(long))
        #expect(list.given?.text == long && model.handoffOnTop == list.given && list.notice == nil)
        #expect(
            list.givenLine == "Text from the menu: 74 characters, starting “It was a bright cold day in April, "
                + "and t…”. The answer goes to Notes."
        )
        list.take(try handoff("x", target: nil))
        #expect(
            list.givenLine == "Text from the menu: 1 character, starting “x”. There is no app to paste into, so the "
                + "answer is copied."
        )
    }

    @Test func givenTextChangesOnlyTheFirstActionsTitle() throws {
        let list = try list()
        let before = list.results.map(\.actions)
        #expect(list.given == nil && list.givenLine == nil && model.handoffOnTop == nil)
        list.take(try handoff())
        let after = list.results.map(\.actions)
        #expect(after.compactMap(\.first?.title) == Array(repeating: "Run on Text from the Menu", count: 3))
        #expect(after.map { $0.first?.id } == before.map { $0.first?.id })
        #expect(after.map { $0.first?.effect } == before.map { $0.first?.effect })
        #expect(after.map { Array($0.dropFirst()) } == before.map { Array($0.dropFirst()) })
        #expect(store.rootResults.allSatisfy { $0.actions.first?.title == "Run on Selected Text" })
    }

    @Test func onlyARunFromTheListGetsTheText() throws {
        let handoff = try handoff()
        let list = try given(handoff)
        model.performPrimary()
        #expect(model.topScreenID == .aiPromptRun && model.handoffOnTop == nil)
        model.pop()
        #expect(model.top === list && list.given == handoff)
        model.pop()
        model.push(.aiPromptRun, query: AIPromptLibrary.builtIns[0].id.uuidString)
        #expect(runs.given == [handoff, nil])
    }

    @Test func newAndEditKeepTheText() throws {
        let handoff = try handoff()
        let list = try given(handoff)
        #expect(model.performShortcut("n"))
        #expect(model.handoffOnTop == nil)
        model.escape()
        #expect(model.top === list && model.handoffOnTop == handoff)
        #expect(model.performShortcut("e"))
        try editor().instruction = "Changed"
        #expect(model.performShortcut("s"))
        #expect(model.top === list && model.handoffOnTop == handoff)
    }

    @Test func leavingTheListDropsTheText() throws {
        var list = try given(handoff())
        model.escape()
        #expect(model.stack.count == 1 && list.given == nil)
        list = try given(handoff())
        model.panelDidHide()
        #expect(list.given == nil)
        #expect(try self.list().given == nil)
    }

    @Test func aCallWithoutTextSaysSo() throws {
        let list = try given(nil)
        #expect(list.given == nil && list.givenLine == nil && list.notice == AIPromptsScreenModel.noTextNotice)
        #expect(list.selectedResult?.actions.first?.title == "Run on Selected Text")
        list.take(try handoff())
        #expect(list.given != nil && list.notice == nil)
        list.take(nil)
        #expect(
            list.given == nil && list.notice
                == "The menu item came with no text, so prompts run on the text selected in the front app."
        )
    }

    @Test func aSecondCallReplacesTheText() throws {
        let first = try given(handoff("first"))
        model.push(.aiPromptEditor, query: "")
        let second = try given(handoff("second"))
        #expect(first !== second && first.given == nil && second.given?.text == "second")
    }

    // MARK: Editor

    @Test func newPromptIsSavedAndSelected() throws {
        let list = try list()
        #expect(model.performShortcut("n"))
        let editor = try editor()
        #expect(editor.title == "New Prompt" && editor.focus == .name)
        model.query = "  Mine "
        model.handleTab()
        #expect(editor.focus == .instruction)
        editor.instruction = "Say it\nbetter. "
        #expect(model.performShortcut("s"))

        #expect(model.top === list)
        #expect(list.selectedResult?.title == "Mine")
        let saved = try #require(store.library.prompts.last)
        #expect(saved.instruction == "Say it\nbetter." && saved.modifiedAt == now && saved.trust == .notAsked)
        #expect(store.draft == nil)
        #expect(AIPromptStore(fileURL: file).library == store.library)
    }

    @Test func returnInTheNameSavesAnEdit() throws {
        let list = try list()
        #expect(model.performShortcut("e"))
        let editor = try editor()
        #expect(editor.title == "Edit Prompt" && editor.focus == .instruction)
        #expect(editor.query == "Fix Spelling and Grammar")
        model.query = "Z last"
        model.performPrimary()
        #expect(model.top === list)
        #expect(list.selection == 2 && list.selectedResult?.title == "Z last")
        #expect(store.library.prompts.count == 3)
    }

    @Test func problemsKeepTheEditorOpen() throws {
        _ = try list()
        try perform(AIPromptCommand.new)
        let editor = try editor()
        model.performPrimary()
        #expect(editor.problem == "Give the prompt a name.")
        model.query = "Name"
        #expect(editor.problem == nil)
        model.performPrimary()
        #expect(editor.problem == "Add the instruction this prompt gives.")
        #expect(model.top === editor && store.library == AIPromptLibrary())
    }

    @Test func draftSurvivesEscapeUntilDiscarded() throws {
        _ = try list()
        try perform(AIPromptCommand.edit)
        try editor().instruction = "Half done"
        model.escape()
        try perform(AIPromptCommand.new)
        #expect(try editor().instruction.isEmpty)
        model.escape()
        try perform(AIPromptCommand.edit)
        #expect(try editor().instruction == "Half done")
        try perform(AIPromptCommand.discard)
        #expect(store.draft == nil && store.library == AIPromptLibrary())
        try perform(AIPromptCommand.edit)
        #expect(try editor().instruction == AIPromptLibrary.builtIns[1].instruction)
    }

    @Test func editorDeletes() throws {
        let list = try list()
        try perform(AIPromptCommand.new)
        #expect(model.top.selectedResult?.actions.map(\.id) == ["save", "discard"])
        model.escape()
        try perform(AIPromptCommand.edit)
        try perform(AIPromptCommand.delete)
        #expect(model.top === list && list.results.count == 2)
    }

    @Test func readOnlyStoreKeepsTheTextInTheEditor() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        var closes = 0
        let store = AIPromptStore(fileURL: file)
        let editor = AIPromptEditorModel(promptID: nil, store: store, now: { now }) { _ in closes += 1 }
        editor.query = "Name"
        editor.instruction = "Text"
        editor.perform(command: AIPromptCommand.save)
        #expect(editor.problem == AIPromptsScreenModel.readOnlyNotice)
        #expect(editor.instruction == "Text" && store.draft != nil && closes == 0)
    }

    @Test func returnIsNotShownAsSaveWhileItAddsALine() throws {
        let editor = AIPromptEditorModel(promptID: nil, store: store, onClose: { _ in })
        #expect(editor.focus == .name && editor.showsPrimaryHint && editor.shortcuts.map(\.showsHint) == [false])
        editor.didTakeFocus(.instruction)
        #expect(editor.focus == .instruction && !editor.showsPrimaryHint && editor.shortcuts.map(\.showsHint) == [true])
        editor.didTakeFocus(.name)
        #expect(editor.showsPrimaryHint)
    }

    // MARK: Root

    @Test func promptsAreFoundFromTheRoot() throws {
        root.updateScriptResults([])
        model.query = "improve writ"
        let row = try #require(root.selectedResult)
        #expect(row.title == "Improve Writing")
        model.performPrimary()
        #expect(model.topScreenID == .aiPromptRun)
        #expect(model.top.query == AIPromptLibrary.builtIns[0].id.uuidString)
        #expect(usage.history.records.isEmpty)
        model.pop()

        store.remove(id: AIPromptLibrary.builtIns[0].id)
        #expect(!root.flatResults.contains { $0.title == "Improve Writing" })
        model.query = "pr"
        #expect(root.selectedResult?.id == CommandCatalog.aiPrompts.id)
        model.query = ""
        #expect(!root.flatResults.contains { $0.id == CommandCatalog.aiPrompts.id || $0.id.hasPrefix("prompt:") })
    }
}
