import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct PasteAsScreenTests {
    @MainActor
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    let fixture: Fixture
    let clip = ClipFixture()
    let store: ClipboardStore
    let clipboard = FakeClipboard()
    let frontApps: FakeFrontApps
    let permission = FakePermission(granted: true)
    let paster = FakePaster()
    let pasteSettings: PasteSettings
    let performer = StubPerformer()
    let usage: UsageStore
    let model: LauncherModel
    let dismissCounter = LauncherModelTests.Counter()
    let clock = Clock()

    init() throws {
        fixture = try Fixture(apps: [])
        store = ClipboardStore(directory: clip.directory, defaults: clip.defaults)
        store.isEnabled = true
        frontApps = FakeFrontApps(safari)
        pasteSettings = PasteSettings(defaults: clip.defaults)
        usage = UsageStore(fileURL: fixture.usageURL)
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
        let clock = self.clock
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: performer, usage: usage) { screen, query in
            switch screen {
            case .clipboardHistory:
                return ClipboardScreenModel(
                    query: query,
                    store: store,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    open: { _ in },
                    dismiss: { launcher?.onDismiss?() },
                    askForAccess: {},
                    readImageText: { _ in },
                    imagePower: { .power },
                    now: { clock.now }
                )
            case .pasteAs:
                return PasteAsScreenModel.make(
                    query: query,
                    store: store,
                    clipboard: clipboard,
                    frontApps: frontApps,
                    permission: permission,
                    paster: paster,
                    pasteSettings: pasteSettings,
                    now: { clock.now },
                    dismiss: { launcher?.onDismiss?() }
                )
            case .pasteAccess:
                return PasteAccessScreenModel.make(
                    source: launcher?.top, permission: permission, settings: pasteSettings,
                    plainText: query == PasteAccessScreenModel.plainTextQuery
                ) {
                    launcher?.pop()
                }
            default:
                return nil
            }
        }
        launcher = model
        let counter = dismissCounter
        model.onDismiss = { counter.count += 1 }
    }

    private var dismissals: Int { dismissCounter.count }

    private var wroteNothing: Bool {
        clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0
    }

    private func record(_ payload: ClipPayload, from source: FrontApp? = nil) {
        store.record(payload, source: source ?? safari, at: clock.now - 60)
    }

    /// Records an image with `text` read in it, unread when it is nil.
    private func recordImage(text: String?) {
        let png = ClipFixture.png()
        record(.image(png: png, width: 3, height: 2))
        if let text { store.setImageText(text, forImageFile: ClipFixture.sha(png) + ".png") }
    }

    /// Opens the history on its first clip and presses Cmd J.
    private func open() throws -> PasteAsScreenModel {
        model.push(.clipboardHistory, query: "")
        #expect(model.performShortcut("j"))
        return try #require(model.top as? PasteAsScreenModel)
    }

    private func select(_ transform: PasteTransform, on screen: PasteAsScreenModel) throws {
        screen.select(try #require(ids(screen).firstIndex(of: transform.rawValue)))
    }

    private func ids(_ screen: PasteAsScreenModel) -> [String] {
        screen.results.map { String($0.id.dropFirst("paste-as:".count)) }
    }

    private func wait(until condition: () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
        let deadline = Date() + 30
        while !condition() {
            guard Date() < deadline else {
                Issue.record("nothing happened", sourceLocation: location)
                return
            }
            await Task.yield()
        }
    }

    private func returnKey(repeated: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
        ))
    }

    // MARK: Opening

    @Test(arguments: [
        ("hello", ClipKind.text), ("func a() {\n    b()\n}", .code), ("https://example.com/?gclid=1", .link), ("#a1b2c3", .color),
    ])
    func textClipsHaveTheActionAndItsKey(text: String, kind: ClipKind) throws {
        record(.text(text))
        let item = try #require(store.history.items.first)
        #expect(item.kind == kind && PasteAsScreenModel.offers(item))
        model.push(.clipboardHistory, query: "")
        let action = ResultAction(
            id: "paste-as", title: "Paste As…", effect: .pushScreen(.pasteAs, query: item.id.uuidString)
        )
        #expect(model.top.selectedResult?.actions.first { $0.id == "paste-as" } == action)
        #expect(model.top.shortcuts.first { $0.key == "j" }
            == ScreenShortcut(key: "j", title: "Paste As", action: action, showsHint: false))
        #expect(model.keyLabel(for: action) == "Cmd J")

        model.actionsVisible = true
        model.actionQuery = "Paste As…"
        model.performPrimary()
        let screen = try #require(model.top as? PasteAsScreenModel)
        #expect(screen.caption == nil && !screen.results.isEmpty && screen.target == safari)
        #expect(wroteNothing && usage.history.records.isEmpty && performer.effects.isEmpty)
    }

    @Test func imagesNeedText() throws {
        for text in [nil, ""] {
            recordImage(text: text)
            #expect(!PasteAsScreenModel.offers(try #require(store.history.items.first)))
            model.push(.clipboardHistory, query: "")
            #expect(model.top.selectedResult?.actions.contains { $0.id == "paste-as" } == false)
            #expect(!model.performShortcut("j"))
            model.pop()
        }
        recordImage(text: "Harbour\n  light")
        model.push(.clipboardHistory, query: "")
        #expect(model.top.selectedResult?.actions.first { $0.id == "paste-as" }?.title == "Paste Text As…")
        model.pop()
        let screen = try open()
        #expect(screen.caption == "This is the text read in the image." && !screen.previewIsMonospaced)
        try select(.oneLine, on: screen)
        model.performPrimary()
        #expect(clipboard.writes == [.text("Harbour light")])
    }

    @Test func filesHaveNoPasteAs() throws {
        record(.files(["/tmp/a"]))
        #expect(!PasteAsScreenModel.offers(try #require(store.history.items.first)))
        model.push(.clipboardHistory, query: "")
        #expect(!model.performShortcut("j"))
        #expect(model.top.selectedResult?.actions.contains { $0.id == "paste-as" } == false)
    }

    @Test func onlyAClipOfTheHistoryOpens() throws {
        record(.text("hello"))
        let id = try #require(store.history.items.first?.id.uuidString)
        for query in ["", "hello", UUID().uuidString] {
            model.push(.pasteAs, query: query)
            #expect(model.stack.count == 1)
        }
        store.isEnabled = false
        model.push(.pasteAs, query: id)
        #expect(model.stack.count == 1)
        store.isEnabled = true
        model.push(.pasteAs, query: id)
        #expect(model.top is PasteAsScreenModel)
    }

    @Test func aFormattedClipGivesPlainText() throws {
        record(.formattedText("hello", rtf: nil, html: Data("<b>hello</b>".utf8)))
        let screen = try open()
        #expect(screen.caption == "This clip has formatting. Paste As gives plain text.")
        model.performPrimary()
        #expect(clipboard.writes == [.text("HELLO")])
    }

    // MARK: The list

    @Test func aShortClipIsListedAtOnce() throws {
        record(.text("Hello  there"))
        let screen = try open()
        #expect(!screen.isWorking && screen.emptyMessage == nil && screen.work == nil)
        #expect(ids(screen) == ["upper", "lower", "spaces"])
        #expect(screen.results.map(\.title) == ["UPPER CASE", "lower case", "Remove Extra Spaces"])
        #expect(screen.results.first?.subtitle == "Every letter as a capital")
        #expect(screen.preview == PastePreview(text: "HELLO  THERE", total: nil) && screen.previewNote == nil)

        model.performPrimary()
        #expect(clipboard.writes == [.text("HELLO  THERE")] && paster.pasted == [safari] && dismissals == 1)
    }

    @Test func aLongClipIsWorkedOutFirst() async throws {
        let text = String(repeating: "Harbour ", count: 12_500)
        record(.text(text))
        let screen = try open()
        #expect(screen.isWorking && screen.results.isEmpty && screen.selectedResult == nil)
        #expect(screen.emptyMessage == "Working out the changes…" && screen.preview == nil)
        #expect(!screen.scrollPreview(pages: 1))
        model.performPrimary()
        model.performAlternate()
        screen.perform(command: PasteAsCommand.paste)
        screen.perform(command: PasteAsCommand.copy)
        #expect(wroteNothing)

        await wait { !screen.isWorking }
        #expect(ids(screen) == ["upper", "lower", "spaces"] && screen.emptyMessage == nil)
        #expect(wroteNothing)
        #expect(screen.preview?.text.count == PasteTransforms.previewLimit && screen.preview?.total == 100_000)
        #expect(screen.previewNote
            == "The preview stops after 10,000 of 100,000 characters. All of it is pasted or copied.")
        model.performPrimary()
        #expect(clipboard.writes == [.text(text.uppercased())])
    }

    @Test func aClipWithNothingToChangeSaysSo() throws {
        record(.text("123"))
        let screen = try open()
        #expect(screen.results.isEmpty && screen.selectedResult == nil && screen.preview == nil)
        #expect(screen.emptyMessage
            == "Nothing to change here. Every change that fits this text would leave it exactly as it is.")
        model.performPrimary()
        #expect(wroteNothing)
    }

    @Test func typingFiltersTheTitles() throws {
        record(.text("Hello  there"))
        let screen = try open()
        model.moveSelection(by: 5)
        #expect(screen.selection == 2)
        model.query = "CASE"
        #expect(ids(screen) == ["upper", "lower"] && screen.selection == 0)
        model.moveSelection(by: 1)
        #expect(screen.preview?.text == "hello  there")
        // The summary is not searched.
        model.query = "capital"
        #expect(screen.results.isEmpty && screen.selectedResult == nil && screen.preview == nil)
        #expect(screen.emptyMessage == "No change matches “capital”.")
        model.moveSelection(by: 1)
        #expect(screen.selection == 0)
        model.performPrimary()
        #expect(wroteNothing)
        model.query = "extra"
        model.performPrimary()
        #expect(clipboard.writes == [.text("Hello there")])
    }

    @Test func codeKeepsItsIndentation() throws {
        record(.text("def a():\n    return 1"), from: FrontApp(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 7))
        let screen = try open()
        #expect(ids(screen) == ["upper", "one-line"] && screen.previewIsMonospaced)
    }

    @Test func linksAndJSONAreMonospaced() throws {
        record(.text("{\"a\":1}"))
        let json = try open()
        #expect(ids(json).first == "json" && json.previewIsMonospaced)
        json.moveSelection(by: 1)
        #expect(!json.previewIsMonospaced)
        model.panelDidHide()

        record(.text("https://example.com/?gclid=1&a=2"))
        let link = try open()
        #expect(ids(link) == ["link"] && link.previewIsMonospaced)
        #expect(link.results.first?.subtitle == "Removes gclid")
        #expect(link.preview?.text == "https://example.com/?a=2")
    }

    @Test func invalidJSONIsFirstAndPastesNothing() throws {
        record(.text("{\"a\": 1,}"))
        let screen = try open()
        let problem = "Not valid JSON. Line 1, column 8: this comma has nothing after it."
        #expect(ids(screen).first == "json" && screen.selection == 0)
        #expect(screen.results.first?.subtitle == "Not valid JSON at line 1, column 8"
            && screen.results.first?.actions.isEmpty == false)
        #expect(screen.previewNote == problem + " Nothing is pasted or copied.")
        #expect(screen.preview == nil && screen.selectedResult == nil && screen.alternateAction == nil)
        #expect(!model.scrollPreview(pages: 1))
        model.performPrimary()
        model.performAlternate()
        screen.perform(command: PasteAsCommand.paste)
        screen.perform(command: PasteAsCommand.copy)
        screen.copySelection()
        #expect(wroteNothing && model.top === screen)
        #expect(model.footerPrimaryTitle == nil && model.footerAlternateTitle == nil && !model.footerShowsActions)

        model.moveSelection(by: 1)
        model.performPrimary()
        #expect(clipboard.writes == [.text("{\"A\": 1,}")])
    }

    // MARK: Paste and copy

    @Test func pasteAndCopyTheChangedText() throws {
        record(.text("Hello"))
        record(.text("newer"))
        let before = store.history
        model.push(.clipboardHistory, query: "")
        model.moveSelection(by: 1)
        #expect(model.performShortcut("j"))
        let screen = try #require(model.top as? PasteAsScreenModel)
        #expect(screen.selectedResult?.actions.map(\.title) == ["Paste to Safari", "Copy to Clipboard"])
        #expect(screen.selectedResult?.actions.map(\.effect) == [.screenCommand("paste"), .screenCommand("copy")])
        #expect(model.footerPrimaryTitle == "Paste to Safari" && model.footerAlternateTitle == "Copy")

        model.performAlternate()
        #expect(clipboard.writes == [.text("HELLO")] && paster.pasted.isEmpty && dismissals == 1)
        #expect(store.history == before)

        model.performPrimary()
        #expect(clipboard.writes == [.text("HELLO"), .text("HELLO")] && paster.pasted == [safari] && dismissals == 2)
        #expect(store.history.items.map(\.text) == ["Hello", "newer"])
        #expect(store.history.items.first?.copiedAt == clock.now)
        #expect(Set(store.history.items.map(\.id)) == Set(before.items.map(\.id)))
        #expect(usage.history.records.isEmpty && performer.effects.isEmpty && clipboard.reads == 0)
    }

    @Test func copyInsteadSwapsTheKeys() throws {
        pasteSettings.copyInstead = true
        record(.text("Hello"))
        let screen = try open()
        #expect(screen.selectedResult?.actions.map(\.id) == ["copy", "paste"])
        #expect(screen.alternateAction?.title == "Paste")
        model.performPrimary()
        #expect(clipboard.writes == [.text("HELLO")] && paster.pasted.isEmpty)
        model.performAlternate()
        #expect(clipboard.writes.count == 2 && paster.pasted == [safari])
    }

    @Test func withoutATargetItOnlyCopies() throws {
        frontApps.current = nil
        record(.text("Hello"))
        let screen = try open()
        #expect(screen.selectedResult?.actions.map(\.id) == ["copy"] && screen.alternateAction == nil)
        screen.perform(command: PasteAsCommand.paste)
        model.performAlternate()
        #expect(wroteNothing)
        model.performPrimary()
        #expect(clipboard.writes == [.text("HELLO")] && paster.pasted.isEmpty && dismissals == 1)
    }

    @Test func aBlockedPasteCanCopyTheChangedText() throws {
        permission.isGranted = false
        record(.text("Hello"))
        let screen = try open()
        try select(.lowerCase, on: screen)
        screen.perform(command: PasteAsCommand.paste)
        #expect(wroteNothing)

        model.performPrimary()
        #expect(model.top is PasteAccessScreenModel && wroteNothing)
        model.escape()
        #expect(model.top === screen && screen.preview?.text == "hello")

        model.performPrimary()
        model.moveSelection(by: 1)
        model.performPrimary()
        #expect(clipboard.writes == [.text("hello")] && paster.pasted.isEmpty && dismissals == 1)
        #expect(pasteSettings.copyInstead && store.history.items.map(\.text) == ["Hello"])
    }

    @Test func aHeldReturnActsOnce() throws {
        record(.text("Hello"))
        _ = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        for _ in 0..<3 {
            #expect(coordinator.handleNewline(event: try returnKey(repeated: true)))
        }
        #expect(wroteNothing)
        #expect(coordinator.handleNewline(event: try returnKey(repeated: false)))
        #expect(clipboard.writes == [.text("HELLO")])
    }

    @Test func aDoubleClickWaits() throws {
        record(.text("Hello"))
        let screen = try open()
        #expect(!screen.activatesOnDoubleClick)
        clock.now += PasteAsScreenModel.clickHold / 2
        #expect(!screen.activatesOnDoubleClick)
        clock.now += PasteAsScreenModel.clickHold / 2
        #expect(screen.activatesOnDoubleClick)
    }

    @Test func pagesReachThePreview() throws {
        record(.text("Hello"))
        let screen = try open()
        var pages: [Int] = []
        screen.onScrollPreview = { pages.append($0) }
        #expect(model.scrollPreview(pages: 1) && model.scrollPreview(pages: -1))
        #expect(pages == [1, -1])
    }

    // MARK: A clip that changes

    private func expectRefusal(_ screen: PasteAsScreenModel, _ start: String) {
        #expect(screen.notice?.hasPrefix(start) == true)
        #expect(screen.selectedResult == nil && screen.alternateAction == nil && !screen.results.isEmpty)
        model.performPrimary()
        model.performAlternate()
        screen.perform(command: PasteAsCommand.paste)
        screen.perform(command: PasteAsCommand.copy)
        screen.copySelection()
        #expect(wroteNothing)
    }

    @Test func aGoneClipIsRefused() throws {
        record(.text("Hello"))
        let screen = try open()
        #expect(screen.notice == nil)
        store.remove(id: try #require(store.history.items.first?.id))
        expectRefusal(screen, "This clip is no longer in the clipboard history")
    }

    @Test func aChangedClipIsRefused() throws {
        record(.text("Hello"))
        let id = try #require(store.history.items.first?.id)
        let screen = try open()
        store.setPinned(true, id: id)
        #expect(store.update(id: id, name: "Greeting", text: "Hello") == nil)
        #expect(screen.notice == nil && screen.selectedResult != nil)
        #expect(store.update(id: id, name: "Greeting", text: "Goodbye") == nil)
        expectRefusal(screen, "This clip changed while Paste As was open")
    }

    /// The note under a cut preview says that all of the text is pasted, which is not true then.
    @Test func aRefusalDropsTheNoteUnderACutPreview() async throws {
        record(.text(String(repeating: "word ", count: 4_000)))
        let screen = try open()
        await wait { !screen.isWorking }
        #expect(screen.previewNote != nil)
        store.remove(id: try #require(store.history.items.first?.id))
        #expect(screen.notice != nil && screen.previewNote == nil)
    }

    @Test func imageTextThatIsGoneIsRefused() throws {
        recordImage(text: "Hello")
        let screen = try open()
        store.setImageText("", forImageFile: try #require(store.history.items.first?.imageFile))
        expectRefusal(screen, "This clip changed while Paste As was open")
    }

    // MARK: Teardown

    @Test func teardownDropsEverything() throws {
        record(.text("Hello"))
        let screen = try open()
        model.escape()
        #expect(model.top is ClipboardScreenModel)
        #expect(screen.results.isEmpty && screen.preview == nil && screen.notice == nil)
        screen.perform(command: PasteAsCommand.copy)
        #expect(wroteNothing)
    }

    @Test func aLateResultIsDropped() async throws {
        record(.text(String(repeating: "Harbour ", count: 12_500)))
        let screen = try open()
        let work = try #require(screen.work)
        model.panelDidHide()
        #expect(!screen.isWorking && screen.work == nil)
        await work.value
        #expect(screen.results.isEmpty && screen.preview == nil && !screen.isWorking)
        #expect(wroteNothing)
    }
}
