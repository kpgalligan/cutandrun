import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ClipboardScreenModelTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)

    let fixture: Fixture
    let clip = ClipFixture()
    let store: ClipboardStore
    let snippets = SnippetStore(fileURL: SnippetFixture().fileURL)
    let clipboard = FakeClipboard()
    let frontApps: FakeFrontApps
    let permission = FakePermission(granted: true)
    let paster = FakePaster()
    let pasteSettings: PasteSettings
    let performer = StubPerformer()
    let usage: UsageStore
    let model: LauncherModel
    let dismissCounter = LauncherModelTests.Counter()

    init() throws {
        fixture = try Fixture(apps: [])
        store = ClipboardStore(directory: clip.directory, defaults: clip.defaults)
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
        let now = self.now
        let snippets = self.snippets
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: performer, usage: usage) { screen, query in
            if screen == .snippetEditor {
                return SnippetEditorModel.make(query: query, clipboardStore: store, store: snippets, now: { now }) { _ in
                    launcher?.pop()
                }
            }
            if screen == .pasteAccess {
                return PasteAccessScreenModel.make(
                    source: launcher?.top, permission: permission, settings: pasteSettings,
                    plainText: query == PasteAccessScreenModel.plainTextQuery
                ) {
                    launcher?.pop()
                }
            }
            guard screen == .clipboardHistory else { return nil }
            return ClipboardScreenModel(
                query: query,
                store: store,
                clipboard: clipboard,
                frontApps: frontApps,
                permission: permission,
                paster: paster,
                pasteSettings: pasteSettings,
                calendar: Self.calendar,
                now: { now }
            )
        }
        launcher = model
        let counter = dismissCounter
        model.onDismiss = { counter.count += 1 }
    }

    private var dismissals: Int { dismissCounter.count }

    private func open() throws -> ClipboardScreenModel {
        model.push(.clipboardHistory, query: "")
        return try #require(model.top as? ClipboardScreenModel)
    }

    /// Performs the blocked paste and returns the prompt it opens.
    private func openPrompt() throws -> PasteAccessScreenModel {
        model.performPrimary()
        return try #require(model.top as? PasteAccessScreenModel)
    }

    /// Turns history on and records `texts` oldest first, one minute apart.
    private func record(_ texts: [String]) {
        store.isEnabled = true
        for (index, text) in texts.enumerated() {
            store.record(.text(text), source: safari, at: now - Double(60 * (texts.count - index)))
        }
    }

    private func actionIDs(_ screen: ClipboardScreenModel) -> [String] {
        screen.selectedResult?.actions.map(\.id) ?? []
    }

    // MARK: Off and empty

    @Test func offStateTurnsOn() throws {
        let screen = try open()
        #expect(!screen.isEnabled)
        #expect(actionIDs(screen) == [ClipboardCommand.turnOn])

        model.performPrimary()

        #expect(store.isEnabled)
        #expect(dismissals == 0)
    }

    @Test func emptyHistoryActionsAreReachable() throws {
        store.isEnabled = true
        let screen = try open()
        let result = try #require(screen.selectedResult)
        #expect(result.id == "macey.clipboard-history")
        #expect(result.actions.map(\.id) == ["filter:all", "clear", "turn-off"])

        model.performPrimary()
        #expect(store.isEnabled)
        #expect(dismissals == 0)
        #expect(model.stack.count == 2)

        model.actionsVisible = true
        #expect(model.actionsVisible)
        model.moveSelection(by: 2)
        model.performPrimary()
        #expect(!store.isEnabled)
        #expect(dismissals == 0)
    }

    @Test func noMatchPrimaryShowsAllTypes() throws {
        record(["hello"])
        let screen = try open()
        screen.setFilter(.links)
        model.query = "zzqx"
        #expect(screen.selectedItem == nil)

        model.performPrimary()

        #expect(screen.filter == .all)
    }

    // MARK: Paste and copy

    @Test func grantedPastePastesIntoTarget() throws {
        record(["hello"])
        let screen = try open()
        let result = try #require(screen.selectedResult)
        #expect(result.actions.first?.title == "Paste to Safari")
        #expect(result.actions.map(\.id) == ["paste", "copy", "pin", "create-snippet", "delete", "clear", "turn-off"])

        model.performPrimary()

        #expect(clipboard.writes == [.text("hello")])
        #expect(paster.pasted == [safari])
        #expect(dismissals == 1)
        #expect(performer.effects.isEmpty)
        #expect(usage.history.records.isEmpty)
        #expect(store.history.items.map(\.text) == ["hello"])
    }

    @Test func pasteMovesItemToTop() throws {
        store.isEnabled = true
        let yesterday = now - 86_400
        for (offset, text) in ["oldest", "older", "newest"].enumerated() {
            store.record(.text(text), source: safari, at: offset == 2 ? now - 60 : yesterday + Double(offset))
        }
        let screen = try open()
        let oldest = try #require(store.history.items.last)
        screen.select(id: oldest.id)

        model.performPrimary()

        #expect(clipboard.writes == [.text("oldest")])
        #expect(store.history.items.map(\.text) == ["oldest", "newest", "older"])
        #expect(store.history.items.first?.id == oldest.id)
        #expect(screen.sections.first?.title == "Today")
        #expect(screen.sections.first?.items.map(\.text) == ["oldest", "newest"])
        let reloaded = ClipboardStore(directory: clip.directory, defaults: clip.defaults)
        #expect(reloaded.history == store.history)
    }

    @Test func pasteOfFirstItemAndCopyKeepOrder() throws {
        record(["first", "second"])
        let before = store.history
        let screen = try open()
        model.performPrimary()
        #expect(store.history == before)

        screen.select(id: try #require(store.history.items.last?.id))
        screen.perform(command: ClipboardCommand.copy)
        #expect(clipboard.writes == [.text("second"), .text("first")])
        #expect(store.history == before)
    }

    @Test func missingImageFilePastesNothing() throws {
        store.isEnabled = true
        let png = ClipFixture.png()
        store.record(.image(png: png, width: 3, height: 2), source: safari, at: now)
        let item = try #require(store.history.items.first)
        try FileManager.default.removeItem(at: try #require(store.imageURL(for: item)))
        let screen = try open()
        #expect(screen.selectedResult?.actions.first?.id == "paste")

        model.performPrimary()

        #expect(clipboard.writes.isEmpty)
        #expect(paster.pasted.isEmpty)
        #expect(permission.requests == 0)
        #expect(dismissals == 1)
    }

    @Test func blockedPasteOpensThePrompt() throws {
        permission.isGranted = false
        record(["hello"])
        let screen = try open()
        let paste = try #require(screen.selectedResult?.actions.first)
        #expect(paste.title == "Paste to Safari")
        #expect(paste.effect == .pushScreen(.pasteAccess, query: ""))
        #expect(actionIDs(screen).last == "allow-paste")

        let prompt = try openPrompt()

        #expect(prompt.headline == "Cut and Run cannot paste into Safari")
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        #expect(permission.requests == 0 && permission.settingsOpens == 0)
        #expect(dismissals == 0)
        #expect(!pasteSettings.copyInstead)
    }

    @Test func promptOpensAccessibilitySettings() throws {
        permission.isGranted = false
        record(["hello"])
        _ = try open()
        _ = try openPrompt()

        model.performPrimary()

        #expect(permission.requests == 1 && permission.settingsOpens == 1)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        #expect(dismissals == 1)
        #expect(!pasteSettings.copyInstead)
    }

    @Test func promptSwitchesToCopying() throws {
        permission.isGranted = false
        record(["hello"])
        _ = try open()
        _ = try openPrompt()

        model.moveSelection(by: 1)
        model.performPrimary()

        #expect(clipboard.writes == [.text("hello")])
        #expect(pasteSettings.copyInstead)
        #expect(paster.pasted.isEmpty)
        #expect(permission.requests == 0 && permission.settingsOpens == 0)
        #expect(dismissals == 1)

        model.prepareForShow()
        let next = try open()
        #expect(Array(actionIDs(next).prefix(2)) == ["copy", "paste"])
        #expect(next.accessNotice == PasteSettings.copyNotice)
    }

    @Test func promptCancelAndEscapeReturnToTheList() throws {
        permission.isGranted = false
        record(["hello"])
        let screen = try open()
        model.query = "hel"

        _ = try openPrompt()
        model.moveSelection(by: 2)
        model.performPrimary()
        #expect(model.top === screen)

        _ = try openPrompt()
        model.escape()
        #expect(model.top === screen)

        #expect(model.query == "hel")
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        #expect(permission.requests == 0 && permission.settingsOpens == 0)
        #expect(dismissals == 0)
        #expect(!pasteSettings.copyInstead)
    }

    @Test func copyInsteadHoldsWhenAccessIsGranted() throws {
        pasteSettings.copyInstead = true
        record(["hello"])
        let screen = try open()
        #expect(Array(actionIDs(screen).prefix(2)) == ["copy", "paste"])
        #expect(screen.accessNotice == PasteSettings.copyNotice)

        model.performPrimary()
        #expect(clipboard.writes == [.text("hello")])
        #expect(paster.pasted.isEmpty)

        let result = try #require(screen.selectedResult)
        let paste = try #require(result.actions.first { $0.id == "paste" })
        model.perform(paste, on: result)
        #expect(paster.pasted == [safari])
        #expect(pasteSettings.copyInstead)
        #expect(dismissals == 2)
    }

    @Test func pasteCommandWithoutAccessDoesNothing() throws {
        permission.isGranted = false
        record(["hello"])
        let screen = try open()

        screen.perform(command: "paste")
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        #expect(permission.requests == 0)

        screen.perform(command: "allow-paste")
        #expect(permission.requests == 1 && permission.settingsOpens == 1)
    }

    @Test func heldReturnStopsAtThePrompt() throws {
        permission.isGranted = false
        record(["hello"])
        _ = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        func event(_ repeated: Bool) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
            ))
        }
        let fresh = try event(false)
        let repeated = try event(true)

        #expect(coordinator.handleNewline(event: fresh))
        let prompt = try #require(model.top as? PasteAccessScreenModel)
        for _ in 0..<3 {
            #expect(coordinator.handleNewline(event: repeated))
        }
        #expect(model.top === prompt)
        #expect(permission.requests == 0 && permission.settingsOpens == 0)
        #expect(clipboard.writes.isEmpty)
        #expect(dismissals == 0)

        #expect(coordinator.handleNewline(event: fresh))
        #expect(permission.requests == 1 && permission.settingsOpens == 1)
        #expect(dismissals == 1)
    }

    @Test func noTargetCopies() throws {
        frontApps.current = nil
        permission.isGranted = false
        record(["hello"])
        let screen = try open()
        #expect(screen.target == nil)
        #expect(actionIDs(screen) == ["copy", "pin", "create-snippet", "delete", "clear", "turn-off"])

        model.performPrimary()

        #expect(clipboard.writes == [.text("hello")])
        #expect(paster.pasted.isEmpty)
        #expect(permission.requests == 0)
        #expect(dismissals == 1)
    }

    @Test func clipEditorDraftAndSave() throws {
        let body = "   first\nsecond {time}\n" + String(repeating: "x", count: 200)
        record([body])
        let before = store.history
        let draft = SnippetDraft(snippetID: nil, name: "Other", keyword: ";o", folder: "Work", body: "draft")
        snippets.draft = draft
        let screen = try open()
        let result = try #require(screen.selectedResult)
        let action = try #require(result.actions.first { $0.id == ClipboardCommand.createSnippet })
        #expect(action.effect == .pushScreen(.snippetEditor, query: result.id))
        model.perform(action, on: result)
        let editor = try #require(model.top as? SnippetEditorModel)
        #expect(editor.focus == .name && editor.query.isEmpty && editor.keyword.isEmpty)
        #expect(editor.folder == "General" && editor.body == body)
        editor.query = "New"
        editor.body = "Updated"
        model.escape()
        #expect(snippets.draft == draft && snippets.library.snippets.isEmpty)
        model.perform(action, on: result)
        let restored = try #require(model.top as? SnippetEditorModel)
        #expect(restored.query == "New" && restored.body == "Updated")
        restored.perform(command: SnippetCommand.discard)
        #expect(snippets.clipDraft == nil && snippets.draft == draft)
        model.perform(action, on: result)
        let clean = try #require(model.top as? SnippetEditorModel)
        #expect(clean.body == body)
        clean.query = "Saved"
        clean.perform(command: SnippetCommand.save)
        #expect(snippets.library.snippets.first?.body == body)
        #expect(snippets.draft == draft && snippets.clipDraft == nil)
        #expect(store.history == before && usage.history.records.isEmpty)
        #expect(clipboard.reads == 0 && clipboard.writes.isEmpty && permission.requests == 0)
        #expect(paster.pasted.isEmpty && dismissals == 0)
    }

    @Test func onlyEligibleCurrentClipsOpenEditor() throws {
        record(["#123", "https://example.com", "func example() {", "text"])
        let screen = try open()
        for item in store.history.items {
            screen.select(id: item.id)
            #expect(actionIDs(screen).contains(ClipboardCommand.createSnippet))
        }
        store.record(.files(["/tmp/a"]), source: nil, at: now)
        let file = try #require(screen.store.history.items.first)
        screen.select(id: file.id)
        #expect(!actionIDs(screen).contains(ClipboardCommand.createSnippet))
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now)
        let image = try #require(store.history.items.first)
        screen.select(id: image.id)
        #expect(!actionIDs(screen).contains(ClipboardCommand.createSnippet))
        let clip = try #require(store.history.items.last)
        screen.select(id: clip.id)
        let result = try #require(screen.selectedResult)
        let action = try #require(result.actions.first { $0.id == ClipboardCommand.createSnippet })
        store.isEnabled = false
        model.push(.snippetEditor, query: result.id)
        #expect(model.top === screen)
        store.isEnabled = true
        store.remove(id: clip.id)
        model.perform(action, on: result)
        for route in [result.id, "clip:bad", "clip:\(file.id)", "clip:\(image.id)"] {
            model.push(.snippetEditor, query: route)
            #expect(model.top === screen)
        }
    }

    // MARK: Formatting

    private let html = Data("<b>hello</b>".utf8)
    private var formatted: ClipPayload { .formattedText("hello", rtf: nil, html: html) }
    private let tail = ["pin", "create-snippet", "delete", "clear", "turn-off"]

    private func recordFormatted() {
        store.isEnabled = true
        store.record(formatted, source: safari, at: now - 60)
    }

    /// The leading action ids and titles, without the pin and later actions.
    private func leading(_ screen: ClipboardScreenModel) -> [String] {
        (screen.selectedResult?.actions ?? []).prefix { $0.id != "pin" }.map { "\($0.id): \($0.title)" }
    }

    /// Performs every leading action, then Shift Return, and returns what each wrote.
    private func written(_ screen: ClipboardScreenModel) throws -> [ClipPayload] {
        let start = clipboard.writes.count
        let result = try #require(screen.selectedResult)
        for action in result.actions.prefix(while: { $0.id != "pin" }) {
            model.perform(action, on: result)
        }
        #expect(model.performShortcut(ScreenShortcut.shiftReturn))
        return Array(clipboard.writes.dropFirst(start))
    }

    @Test func formattedClipKeepingFormatting() throws {
        recordFormatted()
        let screen = try open()
        let paste = ["paste: Paste to Safari", "copy: Copy to Clipboard"]
        let plain = ["paste-plain: Paste as Plain Text to Safari", "copy-plain: Copy as Plain Text"]
        #expect(leading(screen) == paste + plain)
        #expect(screen.shortcuts.map(\.showsHint) == [true])
        #expect(Array(actionIDs(screen).dropFirst(4)) == tail)
        #expect(screen.shortcuts.map(\.title) == ["Paste Plain Text"])
        #expect(try written(screen) == [formatted, formatted, .text("hello"), .text("hello"), .text("hello")])
        #expect(paster.pasted.count == 3)
        #expect(dismissals == 5)

        pasteSettings.copyInstead = true
        #expect(leading(screen) == paste.reversed() + plain.reversed())
        #expect(screen.shortcuts.map(\.title) == ["Copy Plain Text"])
        #expect(try written(screen) == [formatted, formatted, .text("hello"), .text("hello"), .text("hello")])
        #expect(paster.pasted.count == 5)
    }

    @Test func formattedClipAsPlainText() throws {
        pasteSettings.plainText = true
        recordFormatted()
        let screen = try open()
        let plain = ["paste-plain: Paste as Plain Text to Safari", "copy-plain: Copy as Plain Text"]
        let kept = ["paste: Paste with Formatting to Safari", "copy: Copy with Formatting"]
        #expect(leading(screen) == plain + kept)
        // Return already pastes plain text, so the footer leaves the hint out.
        #expect(screen.shortcuts.map(\.showsHint) == [false])
        #expect(Array(actionIDs(screen).dropFirst(4)) == tail)
        #expect(screen.shortcuts.map(\.title) == ["Paste Plain Text"])
        #expect(try written(screen) == [.text("hello"), .text("hello"), formatted, formatted, .text("hello")])
        #expect(paster.pasted.count == 3)

        pasteSettings.copyInstead = true
        #expect(leading(screen) == plain.reversed() + kept.reversed())
        #expect(screen.shortcuts.map(\.title) == ["Copy Plain Text"])
        #expect(try written(screen) == [.text("hello"), .text("hello"), formatted, formatted, .text("hello")])
        #expect(paster.pasted.count == 5)
    }

    @Test func formattedClipWithoutATarget() throws {
        frontApps.current = nil
        recordFormatted()
        let screen = try open()
        #expect(leading(screen) == ["copy: Copy to Clipboard", "copy-plain: Copy as Plain Text"])
        #expect(try written(screen) == [formatted, .text("hello"), .text("hello")])
        pasteSettings.plainText = true
        #expect(leading(screen) == ["copy-plain: Copy as Plain Text", "copy: Copy with Formatting"])
        #expect(screen.shortcuts.map(\.title) == ["Copy Plain Text"])
        #expect(try written(screen) == [.text("hello"), formatted, .text("hello")])
        #expect(paster.pasted.isEmpty)
    }

    @Test(arguments: [false, true])
    func unformattedClipsKeepTheirActions(plainText: Bool) throws {
        pasteSettings.plainText = plainText
        record(["func example() {", "https://example.com", "#123", "hello"])
        let screen = try open()
        for item in store.history.items {
            screen.select(id: item.id)
            #expect(leading(screen) == ["paste: Paste to Safari", "copy: Copy to Clipboard"])
            #expect(screen.shortcuts.map(\.action.title) == ["Paste as Plain Text to Safari"])
            #expect(screen.shortcuts.map(\.showsHint) == [false])
            #expect(try written(screen) == Array(repeating: .text(item.text), count: 3))
        }
        store.record(.files(["/tmp/a"]), source: nil, at: now)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now)
        let writes = clipboard.writes
        for item in store.history.items.filter({ $0.kind == .file || $0.kind == .image }) {
            screen.select(id: item.id)
            #expect(leading(screen) == ["paste: Paste to Safari", "copy: Copy to Clipboard"])
            #expect(screen.shortcuts.isEmpty)
            #expect(!model.performShortcut(ScreenShortcut.shiftReturn))
        }
        #expect(clipboard.writes == writes)
    }

    @Test func plainPasteMovesItemToTop() throws {
        recordFormatted()
        store.record(.text("newer"), source: safari, at: now - 30)
        let screen = try open()
        screen.moveSelection(by: 1)
        #expect(model.performShortcut(ScreenShortcut.shiftReturn))
        #expect(store.history.items.map(\.text) == ["hello", "newer"])
        #expect(store.history.items.first?.hasFormatting == true)
    }

    @Test(arguments: [false, true])
    func blockedPasteThenUseCopy(shortcut: Bool) throws {
        permission.isGranted = false
        recordFormatted()
        let screen = try open()
        screen.perform(command: ClipboardCommand.pastePlain)
        #expect(clipboard.writes.isEmpty)
        if shortcut {
            #expect(model.performShortcut(ScreenShortcut.shiftReturn))
        } else {
            model.performPrimary()
        }
        #expect(model.top is PasteAccessScreenModel)
        #expect(clipboard.writes.isEmpty)
        model.moveSelection(by: 1)
        model.performPrimary()
        #expect(clipboard.writes == [shortcut ? .text("hello") : formatted])
        #expect(paster.pasted.isEmpty)
        #expect(pasteSettings.copyInstead && !pasteSettings.plainText)
        #expect(dismissals == 1)
    }

    @Test func noPlainPasteWithoutAVisibleClip() throws {
        store.isEnabled = true
        let screen = try open()
        #expect(screen.shortcuts.isEmpty)
        #expect(!model.performShortcut(ScreenShortcut.shiftReturn))

        recordFormatted()
        #expect(screen.shortcuts.count == 1)
        store.isEnabled = false
        #expect(screen.selectedItem != nil)
        #expect(screen.shortcuts.isEmpty)
        #expect(!model.performShortcut(ScreenShortcut.shiftReturn))
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
        #expect(dismissals == 0)
    }

    @Test func shiftReturnUsesPlainText() throws {
        recordFormatted()
        let coordinator = SearchTextField.Coordinator(model: model)
        func press(_ modifiers: NSEvent.ModifierFlags) throws {
            #expect(coordinator.handleNewline(event: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))))
        }
        _ = try open()
        try press([])
        try press([.shift, .control])
        #expect(clipboard.writes == [formatted, formatted])
        try press(.shift)
        try press([.shift, .capsLock])
        #expect(clipboard.writes == [formatted, formatted, .text("hello"), .text("hello")])

        // With the action list open it performs the selected action, as Return does.
        model.actionsVisible = true
        try press(.shift)
        #expect(clipboard.writes.last == formatted)
    }

    @Test func shiftReturnIsReturnWithoutPlainText() throws {
        store.isEnabled = true
        store.record(.files(["/tmp/a"]), source: nil, at: now)
        _ = try open()
        #expect(SearchTextField.Coordinator(model: model).handleNewline(event: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))))
        #expect(clipboard.writes == [.files(["/tmp/a"])])
    }

    @Test func footerHintsDoWhatTheirKeysDo() throws {
        recordFormatted()
        let screen = try open()
        model.perform(.primary)
        #expect(clipboard.writes == [formatted])
        model.perform(.shortcut(try #require(screen.shortcuts.first)))
        #expect(clipboard.writes == [formatted, .text("hello")])
        model.perform(.actions)
        #expect(model.actionsVisible)
        // Return belongs to the action list while it is open.
        model.moveSelection(by: 3)
        model.perform(.primary)
        #expect(!model.actionsVisible)
        #expect(clipboard.writes.last == .text("hello") && clipboard.writes.count == 3)
        model.perform(.actions)
        model.perform(.actions)
        #expect(!model.actionsVisible)
        model.perform(.alternate)
        #expect(clipboard.writes.count == 3)
    }

    // MARK: Pin, delete, clear

    @Test func pinUnpinDeleteAndClear() throws {
        record(["a", "b", "c"])
        let screen = try open()
        #expect(screen.selectedItem?.text == "c")

        screen.perform(command: ClipboardCommand.pin)
        #expect(screen.sections.map(\.title) == ["Pinned", "Today"])
        #expect(screen.selectedItem?.text == "c")
        #expect(actionIDs(screen).contains("unpin"))

        screen.perform(command: ClipboardCommand.unpin)
        #expect(screen.sections.map(\.title) == ["Today"])
        #expect(actionIDs(screen).contains("pin"))

        screen.moveSelection(by: 1)
        #expect(screen.selectedItem?.text == "b")
        screen.perform(command: ClipboardCommand.delete)
        #expect(store.history.items.map(\.text) == ["c", "a"])
        #expect(screen.selectedItem?.text == "a")

        screen.perform(command: ClipboardCommand.delete)
        #expect(screen.selectedItem?.text == "c")

        screen.perform(command: ClipboardCommand.pin)
        record(["d"])
        screen.perform(command: ClipboardCommand.clear)
        #expect(store.history.items.map(\.text) == ["c"])
        #expect(store.history.items.first?.pinned == true)
    }

    // MARK: Filters, query and selection

    @Test func tabCyclesFilters() throws {
        store.isEnabled = true
        let screen = try open()
        var seen: [ClipFilter] = []
        for _ in 0..<6 {
            let previous = screen.filter
            model.actionsVisible = true
            model.handleTab()
            #expect(model.actionsVisible && screen.filter == previous)
            model.escape()
            model.handleTab()
            #expect(!model.actionsVisible)
            seen.append(screen.filter)
        }
        #expect(seen == [.text, .links, .images, .colors, .files, .all])
    }

    @Test func queryNarrowsAndReselectsFirst() throws {
        record(["apple pie", "banana", "apple tart"])
        let screen = try open()
        screen.moveSelection(by: 1)
        #expect(screen.selectedItem?.text == "banana")

        model.query = "apple"

        #expect(screen.sections.flatMap(\.items).map(\.text) == ["apple tart", "apple pie"])
        #expect(screen.selectedItem?.text == "apple tart")
    }

    @Test func newCopyKeepsSelection() throws {
        record(["a", "b"])
        let screen = try open()
        screen.moveSelection(by: 1)
        let selected = try #require(screen.selectedItem?.id)

        store.record(.text("c"), source: safari, at: now)

        #expect(store.history.items.first?.text == "c")
        #expect(screen.selectedItem?.id == selected)
        #expect(screen.selectedResult?.id == "clip:\(selected.uuidString)")
    }

    @Test func listsAreBuiltOncePerChange() throws {
        record(["apple", "banana", "apple tart"])
        let screen = try open()
        func readAll() {
            _ = screen.sections
            _ = screen.selectedItem
            _ = screen.selectedResult
            _ = screen.shortcuts
        }
        readAll()
        let builds = screen.sectionBuilds
        readAll()
        screen.moveSelection(by: 1)
        readAll()
        #expect(screen.sectionBuilds == builds)

        screen.query = "apple"
        readAll()
        #expect(screen.sectionBuilds == builds + 1)
        #expect(screen.sections.flatMap(\.items).map(\.text) == ["apple tart", "apple"])

        screen.setFilter(.text)
        readAll()
        #expect(screen.sectionBuilds == builds + 2)

        store.record(.text("apple pie"), source: safari, at: now)
        readAll()
        #expect(screen.sectionBuilds == builds + 3)
        #expect(screen.sections.flatMap(\.items).map(\.text) == ["apple pie", "apple tart", "apple"])
    }
}
