import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ClipEditorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    private let html = Data("<b>hello</b>".utf8)

    private let fixture: Fixture
    private let clip = ClipFixture()
    private let store: ClipboardStore
    private let clipboard = FakeClipboard()
    private let frontApps: FakeFrontApps
    private let permission = FakePermission(granted: true)
    private let paster = FakePaster()
    private let pasteSettings: PasteSettings
    private let performer = StubPerformer()
    private let model: LauncherModel
    private let dismissCounter = LauncherModelTests.Counter()

    init() throws {
        fixture = try Fixture(apps: [])
        store = ClipboardStore(directory: clip.directory, defaults: clip.defaults)
        store.isEnabled = true
        frontApps = FakeFrontApps(safari)
        pasteSettings = PasteSettings(defaults: clip.defaults)
        let usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]),
            catalog: CommandCatalog.all,
            files: StubFiles(),
            usage: usage
        )
        let store = self.store
        let clipboard = self.clipboard
        let frontApps = self.frontApps
        let permission = self.permission
        let paster = self.paster
        let pasteSettings = self.pasteSettings
        let now = self.now
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: performer, usage: usage) { screen, query in
            switch screen {
            case .clipEditor:
                return ClipEditorModel.make(
                    query: query, store: store, clipboard: clipboard, frontApps: frontApps, permission: permission,
                    paster: paster, pasteSettings: pasteSettings, now: { now },
                    dismiss: { launcher?.onDismiss?() }, askForAccess: { launcher?.push(.pasteAccess, query: "") },
                    onClose: { launcher?.pop() }
                )
            case .pasteAccess:
                return PasteAccessScreenModel.make(
                    source: launcher?.top, permission: permission, settings: pasteSettings
                ) { launcher?.pop() }
            case .clipboardHistory:
                return ClipboardScreenModel(
                    query: query, store: store, clipboard: clipboard, frontApps: frontApps, permission: permission,
                    paster: paster, pasteSettings: pasteSettings, open: { _ in },
                    dismiss: { launcher?.onDismiss?() }, askForAccess: {}, readImageText: { _ in },
                    calendar: ClipboardScreenModelTests.calendar, now: { now }
                )
            default:
                return nil
            }
        }
        launcher = model
        let counter = dismissCounter
        model.onDismiss = { counter.count += 1 }
    }

    private var dismissals: Int { dismissCounter.count }
    private var formatFiles: [String] { [ClipFixture.sha(html) + ".html"] }

    /// Records `payload`, shows the list with its clip selected and returns both.
    private func list(_ payload: ClipPayload = .text("hello")) throws -> (list: ClipboardScreenModel, item: ClipItem) {
        store.record(payload, source: safari, at: now - 60)
        if model.topScreenID != .clipboardHistory { model.push(.clipboardHistory, query: "") }
        let list = try #require(model.top as? ClipboardScreenModel)
        let item = try #require(store.history.items.first)
        list.select(id: item.id)
        return (list, item)
    }

    /// Presses Cmd E or Cmd R on the list and returns the editor it opens.
    private func press(_ key: String) throws -> ClipEditorModel {
        #expect(model.performShortcut(key))
        return try #require(model.top as? ClipEditorModel)
    }

    private func item(_ id: UUID) -> ClipItem? {
        store.history.items.first { $0.id == id }
    }

    private func breakSaving() throws {
        let file = clip.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    }

    private func returnKey(repeated: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
        ))
    }

    private static let missing = "This clip is no longer in the history, so it cannot be saved. "
        + "Select your text and copy it to keep it."
    private static let restored = "Your unsaved changes are back. Discard Changes in Cmd K returns to the saved clip."

    // MARK: Opening

    @Test func fieldsFocusAndActions() throws {
        let (_, item) = try list(.formattedText("hello", rtf: nil, html: html))
        let editor = try press("e")
        #expect(editor.title == "Edit Clip" && editor.placeholder == "Name (optional)")
        #expect(editor.editsText && editor.hasFormatting && editor.focus == .text)
        #expect(editor.query.isEmpty && editor.text == "hello" && editor.notice == nil)
        let result = try #require(editor.selectedResult)
        #expect(result.id == "macey.clip-editor")
        #expect(result.actions.map(\.title) == ["Save Clip", "Save and Paste to Safari", "Discard Changes"])
        #expect(result.actions.map { model.keyLabel(for: $0) } == ["Cmd S", "Cmd Return", nil])
        // Return adds a line in the text, so the footer offers it only from the name.
        #expect(model.footerPrimaryTitle == nil && model.footerAlternateTitle == "Save and Paste")
        #expect(model.footerShortcuts.map(\.key) == ["s"])
        model.actionsVisible = true
        #expect(model.footerPrimaryTitle == "Save Clip")
        model.actionsVisible = false
        model.handleTab()
        #expect(editor.focus == .name)
        #expect(model.footerPrimaryTitle == "Save Clip" && model.footerShortcuts.isEmpty)
        editor.textDidTakeFocus()
        #expect(editor.focus == .text)
        SearchTextField.Coordinator(model: model).fieldDidTakeFocus()
        #expect(editor.focus == .name)
        model.handleTab()
        #expect(editor.focus == .text)
        model.escape()

        let renaming = try press("r")
        #expect(renaming.focus == .name && renaming.editsText && renaming.text == item.text)
    }

    @Test func onlyClipsInTheHistoryOpen() throws {
        let (list, item) = try list()
        for query in ["", item.id.uuidString, "edit:", "edit:bad", "rename:\(UUID())", "clip:\(item.id)"] {
            model.push(.clipEditor, query: query)
            #expect(model.top === list)
        }
        store.isEnabled = false
        model.push(.clipEditor, query: "edit:\(item.id)")
        #expect(model.top === list)
    }

    // MARK: Saving

    @Test func saveKeepsTheClipAndReturnsToTheList() throws {
        let (list, item) = try list(.formattedText("hello", rtf: nil, html: html))
        let editor = try press("e")
        model.query = " My  clip "
        editor.text = "edited"
        #expect(model.performShortcut("s"))
        #expect(model.top === list && list.selectedItem?.id == item.id)
        let saved = try #require(self.item(item.id))
        #expect(saved.text == "edited" && saved.name == "My clip" && saved.copiedAt == item.copiedAt)
        #expect(!saved.hasFormatting && clip.formatFiles.isEmpty)
        #expect(list.notice == nil && store.editDrafts.isEmpty)
        #expect(clipboard.writes.isEmpty && dismissals == 0 && performer.effects.isEmpty)
    }

    @Test func problemsKeepTheTextAndTheScreen() throws {
        store.record(.text("other"), source: safari, at: now - 120)
        let (_, item) = try list()
        let editor = try press("e")
        func fails(_ text: String, _ notice: String) {
            editor.text = text
            #expect(editor.notice == nil)
            for _ in 0..<2 {
                #expect(model.performShortcut("s"))
                #expect(editor.notice == notice)
                model.performAlternate()
                #expect(editor.notice == notice)
            }
            #expect(model.top === editor && editor.text == text)
            #expect(self.item(item.id) == item && store.editDrafts[item.id]?.text == text)
        }
        fails(" \n", "A clip cannot be empty. Press Esc, then delete it with Cmd D.")
        fails(String(repeating: "x", count: 100_001), "A clip holds at most 100,000 characters.")
        fails("other", "Another clip already has exactly this text.")
        try breakSaving()
        fails(
            "edited",
            "The clipboard history could not be saved, so the clip is unchanged. Your text is still here. Try again."
        )
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
    }

    @Test func imageIsRenamed() throws {
        let (list, item) = try list(.image(png: ClipFixture.png(), width: 3, height: 2))
        let editor = try press("r")
        #expect(editor.title == "Rename Clip" && !editor.editsText && editor.focus == .name)
        #expect(editor.selectedResult?.actions.map(\.title) == ["Save Clip", "Discard Changes"])
        #expect(editor.alternateAction == nil)
        model.handleTab()
        editor.textDidTakeFocus()
        #expect(editor.focus == .name)
        editor.perform(command: ClipEditCommand.saveAndUse)
        #expect(model.top === editor && clipboard.writes.isEmpty)
        model.query = "Diagram"
        model.performPrimary()
        #expect(model.top === list && list.selectedResult?.title == "Diagram")
        #expect(self.item(item.id)?.imageFile == item.imageFile)
        #expect(self.item(item.id).flatMap { store.imageURL(for: $0) } != nil)
    }

    @Test func blankNameOnAnUnnamedClipLeavesNoDraft() throws {
        let (list, item) = try list()
        _ = try press("r")
        let revision = store.revision
        model.query = " "
        #expect(store.editDrafts[item.id] != nil)
        model.performPrimary()
        #expect(model.top === list && list.notice == nil)
        #expect(store.editDrafts.isEmpty && store.revision == revision && self.item(item.id) == item)
    }

    // MARK: Save and paste

    @Test func saveAndPasteUsesTheNewText() throws {
        let (_, item) = try list()
        store.record(.text("newer"), source: safari, at: now - 30)
        model.query = "hello"
        let editor = try press("e")
        editor.text = "edited"
        model.performAlternate()
        #expect(clipboard.writes == [.text("edited")] && paster.pasted == [safari])
        #expect(store.history.items.map(\.text) == ["edited", "newer"])
        #expect(self.item(item.id)?.copiedAt == now && store.editDrafts.isEmpty)
        #expect(dismissals == 1)
    }

    @Test(arguments: ["no app", "copy instead"])
    func saveAndCopy(reason: String) throws {
        switch reason {
        case "no app": frontApps.current = nil
        default: pasteSettings.copyInstead = true
        }
        _ = try list()
        store.record(.text("newer"), source: safari, at: now - 30)
        model.query = "hello"
        let editor = try press("e")
        #expect(editor.selectedResult?.actions[1].title == "Save and Copy to Clipboard")
        #expect(editor.alternateAction?.title == "Save and Copy")
        editor.text = "edited"
        model.performAlternate()
        #expect(clipboard.writes == [.text("edited")] && paster.pasted.isEmpty)
        #expect(store.history.items.map(\.text) == ["newer", "edited"])
        #expect(dismissals == 1 && permission.requests == 0)
    }

    @Test(arguments: [false, true])
    func saveAndPasteWithoutAccessibilitySavesAndExplains(copies: Bool) throws {
        permission.isGranted = false
        let (_, item) = try list(.formattedText("hello", rtf: nil, html: html))
        let editor = try press("e")
        #expect(editor.selectedResult?.actions[1].title == "Save and Paste to Safari" && editor.usesPaste)
        #expect(editor.alternateAction?.title == "Save and Paste")
        editor.text = "edited"
        model.performAlternate()
        let prompt = try #require(model.top as? PasteAccessScreenModel)
        #expect(prompt.headline == "Cut and Run cannot paste into Safari")
        #expect(self.item(item.id)?.text == "edited" && store.editDrafts.isEmpty)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
        #expect(!pasteSettings.copyInstead && permission.requests == 0)
        if copies {
            model.moveSelection(by: 1)
            model.performPrimary()
            #expect(clipboard.writes == [.text("edited")] && pasteSettings.copyInstead && dismissals == 1)
        } else {
            model.moveSelection(by: 2)
            model.performPrimary()
            #expect(model.top === editor && editor.text == "edited" && clipboard.writes.isEmpty && dismissals == 0)
            #expect(!editor.hasFormatting)
        }
        #expect(paster.pasted.isEmpty)
    }

    @Test func aProblemComesBeforeTheAccessibilityPrompt() throws {
        permission.isGranted = false
        _ = try list()
        let editor = try press("e")
        editor.text = " "
        model.performAlternate()
        #expect(model.top === editor && editor.notice == "A clip cannot be empty. Press Esc, then delete it with Cmd D.")
    }

    @Test func namingAnImageEndsTheEditRefusal() throws {
        let (list, _) = try list(.image(png: ClipFixture.png(), width: 3, height: 2))
        let refusal = "An image cannot be edited, only named. Press Cmd R to name it."
        #expect(model.performShortcut("e") && list.notice == refusal)
        _ = try press("r")
        model.escape()
        #expect(model.top === list && list.notice == refusal)
        _ = try press("r")
        model.query = "Diagram"
        model.escape()
        #expect(list.notice == "This clip has unsaved changes. Press Cmd R to continue.")
        _ = try press("r")
        model.performPrimary()
        #expect(model.top === list && list.notice == nil)
    }

    @Test(arguments: [false, true])
    func pastingAnUnchangedTextFollowsThePlainTextSetting(plainText: Bool) throws {
        pasteSettings.plainText = plainText
        let formatted = ClipPayload.formattedText("hello", rtf: nil, html: html)
        _ = try list(formatted)
        _ = try press("e")
        model.query = "Named"
        model.performAlternate()
        #expect(clipboard.writes == [plainText ? .text("hello") : formatted])
        #expect(clip.formatFiles == formatFiles)
    }

    // MARK: Drafts

    @Test(arguments: [false, true])
    func draftSurvivesEscAndHiding(hide: Bool) throws {
        let (_, item) = try list()
        let editor = try press("e")
        model.query = "Name"
        editor.text = "draft"
        if hide {
            model.panelDidHide()
            model.push(.clipboardHistory, query: "")
        } else {
            model.escape()
        }
        let list = try #require(model.top as? ClipboardScreenModel)
        #expect(list.notice == "This clip has unsaved changes. Press Cmd E to continue.")
        #expect(self.item(item.id) == item)

        let restored = try press("e")
        #expect(restored.query == "Name" && restored.text == "draft" && restored.notice == Self.restored)
        restored.text = "draft 2"
        #expect(restored.notice == nil)
        restored.text = "hello"
        model.query = ""
        #expect(store.editDrafts.isEmpty)
    }

    @Test func discardReturnsToTheSavedClip() throws {
        let (list, item) = try list()
        try press("e").text = "draft"
        model.actionsVisible = true
        model.moveSelection(by: 2)
        model.performPrimary()
        #expect(model.top === list && list.notice == nil && store.editDrafts.isEmpty)
        #expect(self.item(item.id) == item)
        let editor = try press("e")
        #expect(editor.text == "hello" && editor.notice == nil)
    }

    @Test func heldReturnDoesNotSaveTheRestoredDraft() throws {
        let (_, item) = try list(.formattedText("hello", rtf: nil, html: html))
        try press("e").text = "draft"
        model.escape()
        let before = store.history
        let drafts = store.editDrafts
        #expect(drafts.count == 1)
        let coordinator = SearchTextField.Coordinator(model: model)
        model.actionsVisible = true
        model.moveSelection(by: try #require(model.filteredActions.firstIndex { $0.id == ClipboardCommand.rename }))
        #expect(coordinator.handleNewline(event: try returnKey(repeated: false)))
        let editor = try #require(model.top as? ClipEditorModel)
        #expect(editor.focus == .name)
        for _ in 0..<3 {
            #expect(coordinator.handleNewline(event: try returnKey(repeated: true)))
        }
        #expect(model.top === editor && store.history == before && store.editDrafts == drafts)
        #expect(clip.formatFiles == formatFiles)

        #expect(coordinator.handleNewline(event: try returnKey(repeated: false)))
        #expect(model.top is ClipboardScreenModel)
        #expect(self.item(item.id)?.text == "draft" && clip.formatFiles.isEmpty && store.editDrafts.isEmpty)
    }

    @Test func aClipThatIsGoneKeepsOnlyTheFieldsOnScreen() throws {
        let (list, item) = try list()
        let editor = try press("e")
        editor.text = "draft"
        store.remove(id: item.id)
        #expect(editor.notice == Self.missing && store.editDrafts.isEmpty)
        editor.text = "draft 2"
        model.query = "Name"
        #expect(editor.notice == Self.missing && store.editDrafts.isEmpty)
        #expect(model.performShortcut("s"))
        model.performAlternate()
        #expect(model.top === editor && editor.text == "draft 2" && editor.notice == Self.missing)
        #expect(store.history.items.isEmpty && clipboard.writes.isEmpty && dismissals == 0)
        model.escape()
        #expect(model.top === list && store.editDrafts.isEmpty)
    }
}
