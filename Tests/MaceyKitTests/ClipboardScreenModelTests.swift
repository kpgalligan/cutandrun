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
    let opener = Opener()
    let textRequests = TextRequests()
    let power = Power()

    /// What the screen is told this Mac runs on.
    @MainActor
    final class Power {
        var kind = ImageReadingPower.power
        private(set) var reads = 0

        func read() -> ImageReadingPower {
            reads += 1
            return kind
        }
    }

    /// The files of the images whose text the screen asked for.
    @MainActor
    final class TextRequests {
        var files: [String] = []
    }

    /// The URLs of every Open, in place of opening them.
    @MainActor
    final class Opener {
        var batches: [[URL]] = []
    }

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
        let opener = self.opener
        let textRequests = self.textRequests
        let power = self.power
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
                open: { opener.batches.append($0) },
                dismiss: { launcher?.onDismiss?() },
                askForAccess: {},
                readImageText: { textRequests.files.append($0) },
                imagePower: { power.read() },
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
        #expect(result.actions.map(\.id) == [
            "paste", "copy", "paste-as", "select", "pin", "edit", "rename", "create-snippet", "delete", "clear",
            "turn-off",
        ])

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
        #expect(actionIDs(screen) == [
            "copy", "paste-as", "select", "pin", "edit", "rename", "create-snippet", "delete", "clear", "turn-off",
        ])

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
    private let tail = [
        "paste-as", "select", "pin", "edit", "rename", "create-snippet", "delete", "clear", "turn-off",
    ]

    private func recordFormatted() {
        store.isEnabled = true
        store.record(formatted, source: safari, at: now - 60)
    }

    /// The leading action ids and titles, without Paste As and later actions.
    private func leading(_ screen: ClipboardScreenModel) -> [String] {
        (screen.selectedResult?.actions ?? []).prefix { $0.id != "paste-as" && $0.id != "pin" }.map { "\($0.id): \($0.title)" }
    }

    private func plainShortcuts(_ screen: ClipboardScreenModel) -> [ScreenShortcut] {
        screen.shortcuts.filter { $0.key == ScreenShortcut.shiftReturn }
    }

    /// Performs every leading action, then Shift Return, and returns what each wrote.
    private func written(_ screen: ClipboardScreenModel) throws -> [ClipPayload] {
        let start = clipboard.writes.count
        let result = try #require(screen.selectedResult)
        for action in result.actions.prefix(while: { $0.id != "paste-as" && $0.id != "pin" }) {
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
        #expect(plainShortcuts(screen).map(\.showsHint) == [true])
        #expect(Array(actionIDs(screen).dropFirst(4)) == tail)
        #expect(plainShortcuts(screen).map(\.title) == ["Paste Plain Text"])
        #expect(try written(screen) == [formatted, formatted, .text("hello"), .text("hello"), .text("hello")])
        #expect(paster.pasted.count == 3)
        #expect(dismissals == 5)

        pasteSettings.copyInstead = true
        #expect(leading(screen) == paste.reversed() + plain.reversed())
        #expect(plainShortcuts(screen).map(\.title) == ["Copy Plain Text"])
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
        #expect(plainShortcuts(screen).map(\.showsHint) == [false])
        #expect(Array(actionIDs(screen).dropFirst(4)) == tail)
        #expect(plainShortcuts(screen).map(\.title) == ["Paste Plain Text"])
        #expect(try written(screen) == [.text("hello"), .text("hello"), formatted, formatted, .text("hello")])
        #expect(paster.pasted.count == 3)

        pasteSettings.copyInstead = true
        #expect(leading(screen) == plain.reversed() + kept.reversed())
        #expect(plainShortcuts(screen).map(\.title) == ["Copy Plain Text"])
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
        #expect(plainShortcuts(screen).map(\.title) == ["Copy Plain Text"])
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
            #expect(plainShortcuts(screen).map(\.action.title) == ["Paste as Plain Text to Safari"])
            #expect(plainShortcuts(screen).map(\.showsHint) == [false])
            #expect(try written(screen) == Array(repeating: .text(item.text), count: 3))
        }
        store.record(.files(["/tmp/a"]), source: nil, at: now)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now)
        let writes = clipboard.writes
        for item in store.history.items.filter({ $0.kind == .file || $0.kind == .image }) {
            screen.select(id: item.id)
            #expect(leading(screen) == ["paste: Paste to Safari", "copy: Copy to Clipboard"])
            #expect(plainShortcuts(screen).isEmpty)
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
        #expect(plainShortcuts(screen).isEmpty)
        #expect(!model.performShortcut(ScreenShortcut.shiftReturn))

        recordFormatted()
        #expect(plainShortcuts(screen).count == 1)
        store.isEnabled = false
        #expect(screen.selectedItem != nil)
        #expect(plainShortcuts(screen).isEmpty)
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

        // With the action list open it performs the row that shows it, not the selected one.
        model.actionsVisible = true
        try press(.shift)
        #expect(clipboard.writes.count == 5 && clipboard.writes.last == .text("hello"))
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
        #expect(clipboard.writes.count == 4 && clipboard.writes.last == formatted)
    }

    // MARK: Direct shortcuts

    private func key(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags = .command, repeated: Bool = false, code: UInt16 = 0
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: repeated, keyCode: code
        ))
    }

    private func commandReturn(_ modifiers: NSEvent.ModifierFlags = .command, repeated: Bool = false) throws -> NSEvent {
        try key("\r", modifiers, repeated: repeated, code: 36)
    }

    private func shiftReturn() throws -> NSEvent {
        try key("\r", .shift, code: 36)
    }

    /// Opens the action list and selects the row `id`.
    private func openList(selecting id: String) throws {
        model.actionsVisible = true
        model.moveSelection(by: try #require(model.filteredActions.firstIndex { $0.id == id }))
        #expect(model.filteredActions[model.actionSelection].id == id)
    }

    @Test func commandReturnDoesTheOtherVerb() throws {
        recordFormatted()
        let screen = try open()
        #expect(screen.alternateAction?.title == "Copy")
        model.performAlternate()
        #expect(clipboard.writes == [formatted] && paster.pasted.isEmpty && dismissals == 1)

        pasteSettings.copyInstead = true
        #expect(screen.alternateAction?.title == "Paste")
        model.performAlternate()
        #expect(clipboard.writes == [formatted, formatted] && paster.pasted == [safari])

        pasteSettings.plainText = true
        model.performAlternate()
        #expect(clipboard.writes.last == .text("hello") && paster.pasted.count == 2)
        pasteSettings.copyInstead = false
        #expect(screen.alternateAction?.title == "Copy")
        model.performAlternate()
        #expect(clipboard.writes.count == 4 && clipboard.writes.last == .text("hello"))
        #expect(paster.pasted.count == 2)
    }

    @Test func commandReturnWithoutATargetDoesNothing() throws {
        frontApps.current = nil
        record(["hello"])
        let screen = try open()
        #expect(screen.alternateAction == nil)
        model.performAlternate()
        #expect(clipboard.writes.isEmpty && dismissals == 0)
    }

    @Test(arguments: [false, true])
    func blockedCommandReturnOpensThePrompt(plainText: Bool) throws {
        permission.isGranted = false
        pasteSettings.copyInstead = true
        pasteSettings.plainText = plainText
        recordFormatted()
        let screen = try open()
        let query = plainText ? PasteAccessScreenModel.plainTextQuery : ""
        #expect(screen.alternateAction?.effect == .pushScreen(.pasteAccess, query: query))
        model.performAlternate()
        #expect(model.top is PasteAccessScreenModel)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && permission.requests == 0)
    }

    @Test func pinAndDeleteKeys() throws {
        record(["a", "b", "c"])
        let screen = try open()
        screen.moveSelection(by: 1)
        #expect(model.performShortcut("p"))
        #expect(screen.selectedItem?.text == "b" && screen.selectedItem?.pinned == true)
        #expect(model.performShortcut("p"))
        #expect(screen.selectedItem?.text == "b" && screen.selectedItem?.pinned == false)

        #expect(model.performShortcut("d", isRepeat: true))
        #expect(store.history.items.count == 3)
        #expect(model.performShortcut("d"))
        #expect(store.history.items.map(\.text) == ["c", "a"] && screen.selectedItem?.text == "a")
        #expect(model.performShortcut("d"))
        #expect(store.history.items.map(\.text) == ["c"] && screen.selectedItem?.text == "c")
        #expect(clipboard.writes.isEmpty && dismissals == 0)
    }

    @Test func keyEventsReachTheShortcuts() throws {
        record(["a", "b"])
        let screen = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        #expect(coordinator.handleKeyEquivalent(try commandReturn(repeated: true)))
        #expect(clipboard.writes.isEmpty)
        #expect(coordinator.handleKeyEquivalent(try commandReturn()))
        #expect(coordinator.handleKeyEquivalent(try commandReturn([.command, .capsLock])))
        #expect(coordinator.handleKeyEquivalent(try key("\u{3}", [.command, .numericPad], code: 76)))
        #expect(clipboard.writes.count == 3 && paster.pasted.isEmpty)

        #expect(coordinator.handleKeyEquivalent(try key("p", repeated: true)))
        #expect(screen.selectedItem?.pinned == false)
        #expect(coordinator.handleKeyEquivalent(try key("P", [.command, .capsLock])))
        #expect(screen.selectedItem?.pinned == true)

        #expect(try !coordinator.handleKeyEquivalent(commandReturn([.command, .shift])))
        #expect(try !coordinator.handleKeyEquivalent(key("P", [.command, .shift])))
        #expect(try !coordinator.handleKeyEquivalent(key("p", [])))
        #expect(screen.selectedItem?.pinned == true && clipboard.writes.count == 3)

        #expect(coordinator.handleKeyEquivalent(try key("k")))
        #expect(model.actionsVisible)
        for letter in ["c", "v", "x", "a", "z"] {
            #expect(try !coordinator.handleKeyEquivalent(key(letter)))
            #expect(!model.performShortcut(letter))
        }
        #expect(coordinator.handleKeyEquivalent(try key("k")))
        for letter in ["c", "v", "x", "a", "z"] {
            #expect(try !coordinator.handleKeyEquivalent(key(letter)))
        }
        #expect(store.history.items.count == 2 && clipboard.writes.count == 3)
    }

    @Test func noShortcutsWithoutAVisibleClip() throws {
        record(["hello"])
        let screen = try open()
        func nothingWorks() {
            #expect(screen.alternateAction == nil && screen.shortcuts.isEmpty)
            model.performAlternate()
            for letter in ["p", "o", "d"] {
                #expect(!model.performShortcut(letter))
            }
            #expect(!screen.scrollPreview(pages: 1))
        }
        model.query = "zzqx"
        nothingWorks()
        model.query = ""
        store.isEnabled = false
        nothingWorks()
        screen.perform(command: ClipboardCommand.open)
        #expect(store.history.items.map(\.text) == ["hello"] && store.history.items.first?.pinned == false)
        #expect(clipboard.writes.isEmpty && opener.batches.isEmpty && dismissals == 0)
    }

    @Test func footerContents() throws {
        record(["plain"])
        store.record(formatted, source: safari, at: now)
        let screen = try open()
        #expect(model.footerPrimaryTitle == "Paste to Safari")
        #expect(model.footerAlternateTitle == nil)
        #expect(model.footerShortcuts.map(\.title) == ["Paste Plain Text"])

        pasteSettings.plainText = true
        #expect(model.footerAlternateTitle == "Copy" && model.footerShortcuts.isEmpty)
        pasteSettings.plainText = false

        screen.moveSelection(by: 1)
        #expect(screen.selectedItem?.text == "plain")
        #expect(model.footerAlternateTitle == "Copy" && model.footerShortcuts.isEmpty)
        pasteSettings.copyInstead = true
        #expect(model.footerPrimaryTitle == "Copy to Clipboard" && model.footerAlternateTitle == "Paste")
        pasteSettings.copyInstead = false

        try openList(selecting: "delete")
        #expect(model.footerPrimaryTitle == "Delete")
        #expect(model.footerAlternateTitle == nil && model.footerShortcuts.isEmpty)
        model.actionsVisible = false

        frontApps.current = nil
        model.pop()
        _ = try open()
        #expect(model.footerPrimaryTitle == "Copy to Clipboard" && model.footerAlternateTitle == nil)
        #expect(model.footerShortcuts.map(\.title) == ["Copy Plain Text"])
    }

    @Test func rowsShowTheirKeys() throws {
        recordFormatted()
        let screen = try open()
        let actions = try #require(screen.selectedResult?.actions)
        let labels = actions.map { "\($0.id): \(model.keyLabel(for: $0) ?? "-")" }
        #expect(labels == [
            "paste: -", "copy: Cmd Return", "paste-plain: Shift Return", "copy-plain: -",
            "paste-as: Cmd J", "select: Cmd S", "pin: Cmd P", "edit: Cmd E", "rename: Cmd R", "create-snippet: -",
            "delete: Cmd D", "clear: -", "turn-off: -",
        ])
        #expect(ActionsOverlay.accessibilityLabel(title: "Pin", key: "Cmd P") == "Pin, Cmd P")
        #expect(ActionsOverlay.accessibilityLabel(title: "Pin", key: nil) == "Pin")
    }

    @Test func listedRowsRunOnTheirKeys() throws {
        record(["https://example.com"])
        recordFormatted()
        let screen = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        try openList(selecting: "clear")
        #expect(coordinator.handleKeyEquivalent(try commandReturn()))
        #expect(clipboard.writes == [formatted] && paster.pasted.isEmpty && !model.actionsVisible)

        try openList(selecting: "clear")
        #expect(coordinator.handleNewline(event: try shiftReturn()))
        #expect(clipboard.writes == [formatted, .text("hello")] && paster.pasted == [safari])

        try openList(selecting: "clear")
        #expect(model.performShortcut("p"))
        #expect(screen.selectedItem?.pinned == true && store.history.items.count == 2)

        try openList(selecting: "clear")
        #expect(model.performShortcut("d"))
        #expect(store.history.items.map(\.text) == ["https://example.com"])

        try openList(selecting: "clear")
        #expect(model.performShortcut("o"))
        #expect(opener.batches == [[try #require(URL(string: "https://example.com"))]])
        #expect(store.history.items.count == 1)
    }

    @Test func hiddenRowsDoNotRun() throws {
        recordFormatted()
        _ = try open()
        model.actionsVisible = true
        model.actionQuery = "Del"
        #expect(model.filteredActions.map(\.id) == ["delete"])
        model.performAlternate()
        #expect(!model.performShortcut("p"))
        #expect(model.actionsVisible)
        #expect(clipboard.writes.isEmpty && store.history.items.first?.pinned == false)

        #expect(SearchTextField.Coordinator(model: model).handleNewline(event: try shiftReturn()))
        #expect(store.history.items.isEmpty && clipboard.writes.isEmpty)
    }

    @Test func shiftReturnWithoutItsRowRunsTheSelectedOne() throws {
        store.isEnabled = true
        store.record(.text("hello"), source: nil, at: now - 3)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now - 2)
        store.record(.files(["/tmp/a"]), source: nil, at: now - 1)
        _ = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        for left in [2, 1, 0] {
            try openList(selecting: "delete")
            #expect(coordinator.handleNewline(event: try shiftReturn()))
            #expect(store.history.items.count == left)
        }
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty)
    }

    // MARK: Open

    /// Paths `0...count - 1` in a temp folder; only the first `existing` are there.
    private func recordFiles(_ count: Int, existing: Int) throws -> [URL] {
        let folder = clip.directory.deletingLastPathComponent().appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (0..<count).map { folder.appendingPathComponent("\($0).txt") }
        for url in urls.prefix(existing) {
            try Data().write(to: url)
        }
        store.isEnabled = true
        store.record(.files(urls.map(\.path)), source: nil, at: now)
        return urls
    }

    private func openTitle(_ screen: ClipboardScreenModel) -> String? {
        screen.selectedResult?.actions.first { $0.id == ClipboardCommand.open }?.title
    }

    @Test func linkOpensInTheBrowser() throws {
        record(["older", " https://example.com/a?b=c "])
        let before = store.history
        let screen = try open()
        #expect(actionIDs(screen) == [
            "paste", "copy", "paste-as", "select", "pin", "open", "edit", "rename", "create-snippet", "delete",
            "clear", "turn-off",
        ])
        #expect(openTitle(screen) == "Open in Browser")
        #expect(model.performShortcut("o"))
        #expect(opener.batches.map { $0.map(\.absoluteString) } == [["https://example.com/a?b=c"]])
        #expect(dismissals == 1 && screen.notice == nil)
        #expect(clipboard.writes.isEmpty && store.history == before && performer.effects.isEmpty)
    }

    @Test func textCodeAndColorsDoNotOpen() throws {
        record(["#123", "func example() {\n    run()\n}", "text"])
        let screen = try open()
        for item in store.history.items {
            screen.select(id: item.id)
            #expect(openTitle(screen) == nil && !model.performShortcut("o"))
            screen.perform(command: ClipboardCommand.open)
        }
        #expect(opener.batches.isEmpty && dismissals == 0)
    }

    @Test(arguments: [1, 3])
    func existingFilesOpenAtOnce(count: Int) throws {
        let urls = try recordFiles(count, existing: count)
        let screen = try open()
        #expect(openTitle(screen) == (count == 1 ? "Open File" : "Open 3 Files"))
        #expect(model.performShortcut("o"))
        #expect(opener.batches.map { $0.map(\.path) } == [urls.map(\.path)])
        #expect(dismissals == 1 && screen.notice == nil)
    }

    @Test(arguments: [
        (12, 12, "This clip has 12 files. Press Cmd O again to open the first 10."),
        (12, 11, "Only 11 of 12 files still exist. Press Cmd O again to open the first 10."),
        (12, 2, "Only 2 of 12 files still exist. Press Cmd O again to open those 2."),
        (3, 1, "Only 1 of 3 files still exists. Press Cmd O again to open it."),
    ])
    func openingFewerFilesTakesTwoPresses(count: Int, existing: Int, notice: String) throws {
        let urls = try recordFiles(count, existing: existing)
        let screen = try open()
        #expect(openTitle(screen) == (count == 12 ? "Open First 10 of 12 Files" : "Open 3 Files"))
        let result = screen.selectedResult
        #expect(model.performShortcut("o"))
        #expect(screen.openNotice == notice && screen.notice == notice)
        #expect(screen.selectedResult == result)
        #expect(opener.batches.isEmpty && dismissals == 0)

        #expect(model.performShortcut("o"))
        #expect(opener.batches.map { $0.map(\.path) } == [urls.prefix(min(existing, 10)).map(\.path)])
        #expect(dismissals == 1 && screen.notice == nil)

        // The confirmation is used up.
        #expect(model.performShortcut("o"))
        #expect(screen.notice == notice && opener.batches.count == 1)
    }

    @Test(arguments: [(1, "This file no longer exists."), (3, "None of these 3 files exist any more.")])
    func missingFilesKeepThePanel(count: Int, notice: String) throws {
        _ = try recordFiles(count, existing: 0)
        let screen = try open()
        for _ in 0..<2 {
            #expect(model.performShortcut("o"))
            #expect(screen.notice == notice)
        }
        #expect(opener.batches.isEmpty && dismissals == 0)
    }

    @Test func filesGoneBeforeTheSecondPress() throws {
        let urls = try recordFiles(3, existing: 1)
        let screen = try open()
        model.performShortcut("o")
        try FileManager.default.removeItem(at: urls[0])
        model.performShortcut("o")
        #expect(screen.notice == "None of these 3 files exist any more.")
        #expect(opener.batches.isEmpty && dismissals == 0)
    }

    @Test func changingTheSelectionResetsTheConfirmation() throws {
        record(["other"])
        _ = try recordFiles(3, existing: 2)
        let screen = try open()
        let id = try #require(screen.selectedItem?.id)
        let resets: [() -> Void] = [
            { model.moveSelection(by: 1); model.moveSelection(by: -1) },
            { screen.select(id: id) },
            { model.query = "files"; model.query = "" },
            { screen.setFilter(.files); screen.setFilter(.all) },
        ]
        for reset in resets {
            model.performShortcut("o")
            #expect(screen.openNotice != nil)
            reset()
            #expect(screen.openNotice == nil && screen.selectedItem?.id == id)
        }
        model.performShortcut("o")
        model.moveSelection(by: 1)
        #expect(screen.openNotice == nil)
        #expect(opener.batches.isEmpty)
    }

    private func recordImage() throws -> (png: Data, stored: URL) {
        let png = ClipFixture.png()
        store.isEnabled = true
        store.record(.image(png: png, width: 3, height: 2), source: nil, at: now)
        return (png, try #require(store.history.items.first.flatMap { store.imageURL(for: $0) }))
    }

    @Test func imageOpensAsACopy() throws {
        let image = try recordImage()
        let screen = try open()
        #expect(openTitle(screen) == "Open Image")
        #expect(model.performShortcut("o"))
        #expect(opener.batches.count == 1 && opener.batches.first?.count == 1)
        let opened = try #require(opener.batches.first?.first)
        #expect(opened.deletingLastPathComponent().path == clip.openedImagesDirectory.path)
        #expect(try Data(contentsOf: opened) == image.png)
        #expect(try Data(contentsOf: image.stored) == image.png)
        #expect(dismissals == 1 && screen.notice == nil && clipboard.writes.isEmpty)
    }

    @Test func missingStoredImageSaysSo() throws {
        let image = try recordImage()
        try FileManager.default.removeItem(at: image.stored)
        let screen = try open()
        #expect(model.performShortcut("o"))
        #expect(screen.notice == "This image is no longer on disk, so it cannot be opened.")
        #expect(opener.batches.isEmpty && dismissals == 0)
    }

    @Test func failedImageCopySaysSo() throws {
        let image = try recordImage()
        try Data("not a folder".utf8).write(to: clip.openedImagesDirectory)
        let screen = try open()
        #expect(model.performShortcut("o"))
        #expect(screen.notice == "Cut and Run could not make a temporary copy of this image to open.")
        #expect(FileManager.default.fileExists(atPath: image.stored.path))
        #expect(opener.batches.isEmpty && dismissals == 0)
    }

    @Test func openingTheScreenSweepsOldCopies() throws {
        let files = FileManager.default
        try files.createDirectory(at: clip.openedImagesDirectory, withIntermediateDirectories: true)
        let old = clip.openedImagesDirectory.appendingPathComponent("Clipboard Image 0123456789ab.png")
        try Data("old".utf8).write(to: old)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: old.path)
        _ = try open()
        #expect(!files.fileExists(atPath: old.path))
    }

    // MARK: Text in images

    private static let words = "zanzibar harbour\nmeeting"

    /// Records an image of `width` by 2 pixels, unread when `text` is nil, and returns its clip. `codes` are
    /// the payloads of its codes, nil when only its text is read.
    private func recordImage(
        width: Int = 3, text: String?, codes: [String]? = [], at date: Date? = nil
    ) throws -> ClipItem {
        store.isEnabled = true
        let png = ClipFixture.png(width: width)
        store.record(.image(png: png, width: width, height: 2), source: safari, at: date ?? now)
        let file = ClipFixture.sha(png) + ".png"
        if let text {
            store.setImageText(text, forImageFile: file)
            if let codes { store.setImageCodes(codes, forImageFile: file) }
        }
        return try #require(store.history.items.first { $0.imageFile == file })
    }

    private var image: ClipPayload { .image(png: ClipFixture.png(), width: 3, height: 2) }

    private func leadingTitles(_ screen: ClipboardScreenModel) -> [String] {
        screen.selectedResult?.actions.prefix { $0.id != "pin" && $0.id != "unpin" }.map(\.title) ?? []
    }

    @Test func imageTextActionsAndKeys() throws {
        _ = try recordImage(text: Self.words)
        let screen = try open()
        #expect(leadingTitles(screen) == [
            "Paste to Safari", "Copy to Clipboard", "Paste Text to Safari", "Copy Text", "Paste Text As…",
            "Select to Paste Several",
        ])
        #expect(actionIDs(screen) == [
            "paste", "copy", "paste-plain", "copy-plain", "paste-as", "select", "pin", "open", "rename", "delete",
            "clear", "turn-off",
        ])
        let copyText = try #require(screen.selectedResult?.actions.first { $0.id == "copy-plain" })
        #expect(model.keyLabel(for: copyText) == "Cmd T")
        #expect(screen.shortcuts.map(\.key) == ["t", "p", "o", "e", "r", "d", "j", "s"])
        #expect(model.footerPrimaryTitle == "Paste to Safari")
        #expect(model.footerShortcuts.map(\.title) == ["Copy Text"] && model.footerAlternateTitle == nil)

        model.performPrimary()
        #expect(clipboard.writes == [image] && paster.pasted == [safari])
        model.performAlternate()
        #expect(clipboard.writes == [image, image] && paster.pasted.count == 1)

        pasteSettings.copyInstead = true
        #expect(leadingTitles(screen) == [
            "Copy to Clipboard", "Paste to Safari", "Copy Text", "Paste Text to Safari", "Paste Text As…",
            "Select to Paste Several",
        ])
        #expect(model.performShortcut("t"))
        #expect(clipboard.writes.last == .text(Self.words) && paster.pasted.count == 1)
        pasteSettings.copyInstead = false

        frontApps.current = nil
        model.pop()
        let untargeted = try open()
        #expect(leadingTitles(untargeted) == ["Copy to Clipboard", "Copy Text", "Paste Text As…", "Select to Paste Several"])
        #expect(model.performShortcut("t"))
        #expect(clipboard.writes.count == 4 && clipboard.writes.last == .text(Self.words))
    }

    @Test(arguments: [false, true])
    func commandTCopiesTheTextOnce(listOpen: Bool) throws {
        _ = try recordImage(text: Self.words)
        _ = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        if listOpen { try openList(selecting: "clear") }
        #expect(coordinator.handleKeyEquivalent(try key("t", repeated: true)))
        #expect(clipboard.writes.isEmpty)
        #expect(coordinator.handleKeyEquivalent(try key("t")))
        #expect(clipboard.writes == [.text(Self.words)])
        #expect(paster.pasted.isEmpty && dismissals == 1 && store.history.items.count == 1)
    }

    @Test func imagesWithoutTextHaveNoTextActions() throws {
        let item = try recordImage(text: nil)
        let screen = try open()
        func hasNone() {
            #expect(actionIDs(screen) == ["paste", "copy", "pin", "open", "rename", "delete", "clear", "turn-off"])
            #expect(!model.performShortcut("t"))
            #expect(model.footerAlternateTitle == "Copy" && model.footerShortcuts.isEmpty)
        }
        hasNone()
        for text in ["", nil] {
            store.setImageText(text, forImageFile: try #require(item.imageFile))
            #expect(screen.selectedItem?.imageTextState == (text == nil ? .unreadable : .noText))
            hasNone()
        }
        #expect(clipboard.writes.isEmpty)
    }

    @Test func pasteTextMovesTheImageToTheTop() throws {
        let item = try recordImage(text: Self.words, at: now - 120)
        store.record(.text("newer"), source: safari, at: now - 60)
        let screen = try open()
        screen.select(id: item.id)
        try openList(selecting: "paste-plain")
        model.performPrimary()
        #expect(clipboard.writes == [.text(Self.words)] && paster.pasted == [safari])
        #expect(store.history.items.first?.id == item.id && dismissals == 1)
    }

    @Test func blockedPasteTextThenUseCopy() throws {
        permission.isGranted = false
        _ = try recordImage(text: Self.words)
        _ = try open()
        try openList(selecting: "paste-plain")
        let prompt = try openPrompt()
        #expect(clipboard.writes.isEmpty && permission.requests == 0)
        prompt.perform(command: PasteAccessCommand.useCopy)
        #expect(clipboard.writes == [.text(Self.words)] && paster.pasted.isEmpty)
        #expect(permission.requests == 0)
    }

    @Test func textArrivingKeepsTheHighlightedAction() throws {
        let item = try recordImage(text: nil)
        _ = try recordImage(width: 9, text: nil, at: now - 60)
        let screen = try open()
        screen.select(id: item.id)
        try openList(selecting: "delete")
        let before = model.filteredActions.map(\.id)

        store.setImageText(Self.words, forImageFile: try #require(item.imageFile))
        #expect(model.actionsVisible)
        let added = model.filteredActions.map(\.id).filter { !before.contains($0) }
        #expect(added == ["paste-plain", "copy-plain", "paste-as", "select"])
        #expect(model.filteredActions.count == before.count + 4)
        #expect(model.filteredActions[model.actionSelection].id == "delete")

        model.performPrimary()
        #expect(store.history.items.count == 1 && !store.history.items.contains { $0.id == item.id })
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
    }

    @Test func textArrivingListsTheImageAndKeepsTheSelection() throws {
        let older = try recordImage(width: 9, text: nil, at: now - 120)
        store.setPinned(true, id: older.id)
        let newer = try recordImage(text: nil, at: now - 60)
        let screen = try open()
        model.query = "zanzibar"
        #expect(screen.selectedItem == nil && screen.sections.isEmpty)
        let builds = screen.sectionBuilds

        store.setImageText(Self.words, forImageFile: try #require(newer.imageFile))
        #expect(screen.sections.flatMap(\.items).map(\.id) == [newer.id])
        #expect(screen.selectedItem?.id == newer.id)
        #expect(screen.sectionBuilds == builds + 1)

        store.setImageText("zanzibar too", forImageFile: try #require(older.imageFile))
        #expect(screen.sections.flatMap(\.items).map(\.id) == [older.id, newer.id])
        #expect(screen.selectedItem?.id == newer.id)
        #expect(screen.selectedResult?.id == "clip:\(newer.id.uuidString)")
        model.performPrimary()
        #expect(clipboard.writes == [image] && paster.pasted == [safari])

        model.query = "zanzibar t"
        #expect(screen.selectedItem?.id == older.id)
    }

    @Test func textArrivingForAnotherImageKeepsTheSelection() throws {
        store.isEnabled = true
        store.record(.text("zanzibar note"), source: safari, at: now - 120)
        let item = try recordImage(text: nil, at: now - 60)
        let screen = try open()
        model.query = "zanzibar"
        let selected = try #require(screen.selectedItem)
        #expect(selected.text == "zanzibar note")
        store.setImageText(Self.words, forImageFile: try #require(item.imageFile))
        #expect(screen.sections.flatMap(\.items).map(\.id) == [item.id, selected.id])
        #expect(screen.selectedItem?.id == selected.id)
    }

    @Test func imageTextNotesAndRequests() throws {
        let item = try recordImage(text: nil)
        let file = try #require(item.imageFile)
        let screen = try open()
        func note() -> String? { screen.selectedItem.flatMap { screen.imageTextNote(for: $0) } }
        func request() throws { screen.requestImageText(for: try #require(screen.selectedItem)) }
        #expect(note() == "Reading text and QR codes…")
        #expect(textRequests.files.isEmpty)
        try request()
        #expect(textRequests.files == [file])

        store.readsImageText = false
        #expect(note() == nil)
        try request()
        store.readsImageText = true
        store.isEnabled = false
        try request()
        store.isEnabled = true
        store.setImageCodes([], forImageFile: file)
        #expect(note() == "Reading text…")
        try request()
        #expect(textRequests.files == [file, file])
        for (text, expected) in [
            (nil, "Cut and Run could not read this image"), ("", "No text or QR code found in this image"),
            (Self.words, nil),
        ] as [(String?, String?)] {
            store.setImageText(text, forImageFile: file)
            #expect(note() == expected)
            try request()
        }
        store.setImageText("", forImageFile: file)
        store.setImageCodes(nil, forImageFile: file)
        #expect(note() == "No text found. Cut and Run could not check this image for QR codes.")
        store.setImageCodes(["a"], forImageFile: file)
        #expect(note() == nil)
        store.setImageText(nil, forImageFile: file)
        #expect(note() == nil)
        try request()
        #expect(textRequests.files == [file, file])

        let text = ClipItem(kind: .text, text: "a", copiedAt: now)
        #expect(screen.imageTextNote(for: text) == nil && screen.imagePreviewText(for: text) == nil)
        screen.requestImageText(for: text)
        #expect(textRequests.files == [file, file])
    }

    @Test func imageWithItsTextReadAsksForItsCodes() throws {
        let item = try recordImage(text: "", codes: nil)
        let screen = try open()
        #expect(screen.imageTextNote(for: item) == "Reading QR codes…")
        screen.requestImageText(for: item)
        #expect(textRequests.files == [item.imageFile])
    }

    // MARK: QR codes in images

    private static let mixed = [
        "https://Example.com/a", "WIFI:S:Harbour;P:hunter22;;", "https://user@evil.example/", "plain\u{202E}words",
    ]

    @Test func oneCodeHasItsActions() throws {
        _ = try recordImage(text: Self.words, codes: ["https://Example.com/a"])
        let screen = try open()
        #expect(leadingTitles(screen) == [
            "Paste to Safari", "Copy to Clipboard", "Paste Text to Safari", "Copy Text", "Copy QR Code Text",
            "Open Link to example.com", "Paste Text As…", "Select to Paste Several",
        ])
        #expect(actionIDs(screen).dropFirst(4).prefix(5) == ["copy-code:0", "open-code:0", "paste-as", "select", "pin"])
        #expect(screen.shortcuts.map(\.key) == ["t", "p", "o", "e", "r", "d", "j", "s"])
        let codeActions = screen.selectedResult?.actions.filter { $0.id.contains("-code:") } ?? []
        #expect(codeActions.count == 2 && codeActions.allSatisfy { model.keyLabel(for: $0) == nil })
        #expect(model.footerPrimaryTitle == "Paste to Safari" && model.footerShortcuts.map(\.title) == ["Copy Text"])

        model.performPrimary()
        #expect(clipboard.writes == [image] && paster.pasted == [safari])
    }

    @Test func severalCodesAreNumbered() throws {
        _ = try recordImage(text: "", codes: Self.mixed)
        let screen = try open()
        // The Wi-Fi code, the second, has no action.
        #expect(leadingTitles(screen) == [
            "Paste to Safari", "Copy to Clipboard", "Copy QR Code 1 Text", "Open Link to example.com (QR Code 1)",
            "Copy QR Code 3 Text", "Copy QR Code 4 Text",
        ])
        #expect(actionIDs(screen).filter { $0.contains("-code:") } == ["copy-code:0", "open-code:0", "copy-code:2", "copy-code:3"])
    }

    @Test func copyingACodeCopiesWhatItSays() throws {
        _ = try recordImage(text: "", codes: Self.mixed)
        _ = try open()
        try openList(selecting: "copy-code:3")
        model.performPrimary()
        #expect(clipboard.writes == [.text("plain\u{202E}words")] && paster.pasted.isEmpty && opener.batches.isEmpty)
        #expect(dismissals == 1)
    }

    @Test func openingACodeOpensItsLink() throws {
        _ = try recordImage(text: "", codes: Self.mixed)
        _ = try open()
        try openList(selecting: "open-code:0")
        model.performPrimary()
        #expect(opener.batches == [[try #require(URL(string: "https://Example.com/a"))]])
        #expect(clipboard.writes.isEmpty && dismissals == 1)
    }

    @Test func codeCommandsCheckTheClipAgain() throws {
        let item = try recordImage(text: "", codes: Self.mixed)
        let screen = try open()
        // Withheld, not a plain link, out of range, not a number.
        for command in ["copy-code:1", "open-code:1", "open-code:2", "open-code:3", "copy-code:4", "copy-code:-1", "copy-code:x", "open-code:"] {
            screen.perform(command: command)
        }
        store.isEnabled = false
        screen.perform(command: "copy-code:0")
        screen.perform(command: "open-code:0")
        store.isEnabled = true
        store.setImageCodes([], forImageFile: try #require(item.imageFile))
        screen.perform(command: "copy-code:0")
        screen.perform(command: "open-code:0")
        #expect(clipboard.writes.isEmpty && opener.batches.isEmpty && dismissals == 0)
    }

    @Test func aWithheldCodeAloneHasNoActions() throws {
        _ = try recordImage(text: "", codes: ["WIFI:S:Harbour;P:hunter22;;"])
        let screen = try open()
        #expect(leadingTitles(screen) == ["Paste to Safari", "Copy to Clipboard"])
    }

    @Test func previewShowsCodesThenText() throws {
        let item = try recordImage(text: nil)
        let file = try #require(item.imageFile)
        let screen = try open()
        func preview(_ text: String?, _ codes: [String]?) -> String? {
            store.setImageText(text, forImageFile: file)
            store.setImageCodes(codes, forImageFile: file)
            return screen.selectedItem.flatMap { screen.imagePreviewText(for: $0) }
        }
        #expect(screen.imagePreviewText(for: item) == nil)
        for (text, codes) in [("", []), (nil, []), ("", nil), (nil, nil)] as [(String?, [String]?)] {
            #expect(preview(text, codes) == nil)
        }
        #expect(preview(Self.words, []) == Self.words)
        #expect(preview(Self.words, nil) == Self.words + "\n\nCut and Run could not check this image for QR codes.")
        #expect(preview("", ["hello"]) == "QR code:\nhello")
        #expect(preview(nil, ["https://Example.com/a"]) == "QR code, link to example.com:\nhttps://Example.com/a")
        #expect(preview("", ["https://user@evil.example/"]) == """
            QR code, an address Cut and Run will not open (it has a user name, unusual characters or more than 2,048 characters):
            https://user@evil.example/
            """)
        #expect(preview(Self.words, Self.mixed) == """
            QR code 1 of 4, link to example.com: https://Example.com/a
            QR code 2 of 4: Wi-Fi network: Harbour (password not kept)
            QR code 3 of 4, an address Cut and Run will not open (it has a user name, unusual characters or more than 2,048 characters): https://user@evil.example/
            QR code 4 of 4: plain<U+202E>words

            Text in the image:
            zanzibar harbour
            meeting
            """)
    }

    @Test func unreadNoticeAndItsPlace() throws {
        _ = try recordImage(text: nil, at: now - 60)
        let screen = try open()
        #expect(screen.unreadNotice == nil && screen.notice == nil)
        model.query = "  "
        #expect(screen.unreadNotice == nil)
        model.query = "image"
        let one = "1 image is not read yet, so search cannot find its text or QR codes. Older images are read while on power."
        #expect(screen.unreadNotice == one && screen.notice == one)
        let second = try recordImage(width: 9, text: nil)
        let two = "2 images are not read yet, so search cannot find their text or QR codes. Older images are read while on power."
        #expect(screen.notice == two)

        for filter in ClipFilter.allCases {
            screen.setFilter(filter)
            #expect((screen.unreadNotice != nil) == (filter == .all || filter == .images))
        }
        screen.setFilter(.all)

        pasteSettings.copyInstead = true
        #expect(screen.accessNotice == PasteSettings.copyNotice && screen.notice == two)
        clipboard.accessState = .denied
        #expect(screen.notice == screen.accessNotice && screen.notice != two)
        clipboard.accessState = .allowed
        screen.select(id: second.id)
        try FileManager.default.removeItem(at: try #require(store.imageURL(for: second)))
        #expect(model.performShortcut("o"))
        #expect(screen.notice == "This image is no longer on disk, so it cannot be opened.")

        model.query = "imag"
        store.readsImageText = false
        #expect(screen.notice == PasteSettings.copyNotice)
        store.readsImageText = true
        store.isEnabled = false
        #expect(screen.notice == nil)
    }

    @Test func unreadNoticeSpeaksOfOneKindOfImage() throws {
        // Two of each kind: neither read, only the codes read, only the text read.
        let files = try (0..<6).map { try #require(try recordImage(width: 3 + $0, text: nil).imageFile) }
        for file in files[2...3] { store.setImageCodes([], forImageFile: file) }
        for file in files[4...5] { store.setImageText("", forImageFile: file) }
        let screen = try open()
        #expect(screen.unreadNotice == nil && power.reads == 0)
        model.query = "image"
        let end = " Older images are read while on power."
        func finish(_ index: Int) {
            store.setImageText("", forImageFile: files[index])
            store.setImageCodes([], forImageFile: files[index])
        }
        #expect(store.unreadImageCounts == (2, 2, 2))
        #expect(screen.unreadNotice == "2 images are not read yet, so search cannot find their text or QR codes." + end)
        finish(0)
        #expect(screen.unreadNotice == "1 image is not read yet, so search cannot find its text or QR codes." + end)
        finish(1)
        #expect(screen.unreadNotice == "The text in 2 images is not read yet, so search cannot find it." + end)
        finish(2)
        #expect(screen.unreadNotice == "The text in 1 image is not read yet, so search cannot find it." + end)
        finish(3)
        #expect(screen.unreadNotice == "The QR codes in 2 images are not read yet, so search cannot find them." + end)
        finish(4)
        let codes = "The QR codes in 1 image are not read yet, so search cannot find them."
        #expect(screen.unreadNotice == codes + end)
        power.kind = .battery
        #expect(screen.unreadNotice == codes + " Older images wait: this Mac is on battery.")
        power.kind = .lowPowerMode
        #expect(screen.unreadNotice == codes + " Older images wait: Low Power Mode is on.")
        finish(5)
        let reads = power.reads
        #expect(screen.unreadNotice == nil && power.reads == reads)
    }

    // MARK: Page keys and held Return

    @Test func pageKeysScrollThePreview() throws {
        record(["hello"])
        let coordinator = SearchTextField.Coordinator(model: model)
        func press(_ selector: Selector) -> Bool {
            coordinator.control(NSTextField(), textView: NSTextView(), doCommandBy: selector)
        }
        let up = #selector(NSResponder.scrollPageUp(_:))
        let down = #selector(NSResponder.scrollPageDown(_:))
        #expect(!press(up) && !press(down))

        let screen = try open()
        var pages: [Int] = []
        screen.onScrollPreview = { pages.append($0) }
        #expect(press(down) && press(up))
        #expect(pages == [1, -1])

        model.actionsVisible = true
        #expect(!press(down))
        model.actionsVisible = false
        store.isEnabled = false
        #expect(!press(down))
        #expect(pages == [1, -1])
    }

    @Test func heldReturnOnlyTurnsHistoryOn() throws {
        record(["hello"])
        store.isEnabled = false
        _ = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        #expect(coordinator.handleNewline(event: try key("\r", [], code: 36)))
        for _ in 0..<3 {
            #expect(coordinator.handleNewline(event: try key("\r", [], repeated: true, code: 36)))
        }
        #expect(store.isEnabled)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0)
    }

    // MARK: Edit and rename

    @Test func editAndRenameOpenTheEditor() throws {
        recordFormatted()
        let item = try #require(store.history.items.first)
        let screen = try open()
        #expect(screen.shortcuts.map(\.key) == [ScreenShortcut.shiftReturn, "p", "e", "r", "d", "j", "s"])
        let actions = try #require(screen.selectedResult?.actions)
        #expect(actions.first { $0.id == "edit" } == ResultAction(
            id: "edit", title: "Edit Clip", effect: .pushScreen(.clipEditor, query: "edit:\(item.id.uuidString)")
        ))
        #expect(actions.first { $0.id == "rename" } == ResultAction(
            id: "rename", title: "Rename Clip", effect: .pushScreen(.clipEditor, query: "rename:\(item.id.uuidString)")
        ))
        #expect(model.footerShortcuts.map(\.title) == ["Paste Plain Text"])
    }

    @Test func imagesAndFilesAreOnlyNamed() throws {
        store.isEnabled = true
        store.record(.files(["/tmp/a"]), source: nil, at: now - 60)
        _ = try recordImage()
        let screen = try open()
        let notices = [
            "An image cannot be edited, only named. Press Cmd R to name it.",
            "Copied files cannot be edited, only named. Press Cmd R to name the clip.",
        ]
        for notice in notices {
            #expect(actionIDs(screen).contains("rename") && !actionIDs(screen).contains("edit"))
            #expect(screen.notice == nil)
            #expect(model.performShortcut("e"))
            #expect(screen.notice == notice && model.top === screen && dismissals == 0)
            screen.moveSelection(by: 1)
        }
        // With the list open, a key no row shows does nothing.
        model.actionsVisible = true
        #expect(!model.performShortcut("e") && screen.notice == nil)
    }

    @Test func draftNoticeAndItsPlace() throws {
        record(["hello"])
        let text = try #require(store.history.items.first)
        let image = try recordImage(text: nil)
        store.setEditDraft(ClipEditDraft(name: "a", text: "b"), id: text.id)
        store.setEditDraft(ClipEditDraft(name: "a", text: ""), id: image.id)
        let screen = try open()
        model.query = "image"
        #expect(screen.unreadNotice != nil)
        #expect(screen.notice == "This clip has unsaved changes. Press Cmd R to continue.")
        #expect(model.performShortcut("e"))
        #expect(screen.notice == "An image cannot be edited, only named. Press Cmd R to name it.")
        model.query = "hello"
        #expect(screen.notice == "This clip has unsaved changes. Press Cmd E to continue.")
        clipboard.accessState = .denied
        #expect(screen.notice == screen.accessNotice)
        clipboard.accessState = .allowed
        store.isEnabled = false
        #expect(screen.notice == nil)
    }

    @Test func nameIsSearchedAndTitlesTheClip() throws {
        record(["hello", "other"])
        let hello = try #require(store.history.items.last)
        store.update(id: hello.id, name: "Greeting", text: nil)
        let screen = try open()
        model.query = "greet"
        #expect(screen.sections.flatMap(\.items).map(\.id) == [hello.id])
        #expect(screen.selectedResult?.title == "Greeting")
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
        store.deleteUnpinned()
        #expect(store.history.items.map(\.text) == ["c"])
        #expect(store.history.items.first?.pinned == true)
    }

    // MARK: Filters, query and selection

    @Test func tabCyclesFilters() throws {
        store.isEnabled = true
        let screen = try open()
        var seen: [ClipFilter] = []
        for _ in 0..<7 {
            let previous = screen.filter
            model.actionsVisible = true
            model.handleTab()
            #expect(model.actionsVisible && screen.filter == previous)
            model.escape()
            model.handleTab()
            #expect(!model.actionsVisible)
            seen.append(screen.filter)
        }
        #expect(seen == [.text, .emails, .links, .images, .colors, .files, .all])
    }

    @Test func emailsFilterListsAddresses() throws {
        record(["kevin@example.com", "Write to kevin@example.com", "hello"])
        let screen = try open()
        #expect(screen.selectedResult?.subtitle == "Text")

        screen.perform(command: "filter:emails")

        #expect(screen.filter == .emails)
        #expect(screen.sections.flatMap(\.items).map(\.text) == ["kevin@example.com"])
        let result = try #require(screen.selectedResult)
        #expect(result.subtitle == "Email")
        #expect(result.icon == .symbol(name: "envelope", tintHex: ClipKind.text.tintHex))
    }

    @Test func emptyMessages() throws {
        store.isEnabled = true
        let screen = try open()
        let nothing = "Nothing copied yet. Copy something and it shows up here."
        for filter in ClipFilter.allCases {
            screen.setFilter(filter)
            #expect(screen.emptyMessage == nothing)
        }

        record(["hello"])
        screen.setFilter(.all)
        model.query = "zzqx"
        #expect(screen.emptyMessage == "No clips match. Try a different word or type.")
        for (filter, noun) in [(ClipFilter.emails, "email addresses"), (.links, "links")] {
            screen.setFilter(filter)
            model.query = " "
            #expect(screen.sections.isEmpty)
            #expect(screen.emptyMessage == "No \(noun) in clipboard history. Press Return to show all types.")
            model.query = "hello"
            #expect(screen.sections.isEmpty)
            #expect(screen.emptyMessage == "No \(noun) match. Press Return to search all types, or try a different word.")
        }
    }

    @Test func returnOnNoEmailsShowsAllTypes() throws {
        record(["hello"])
        let screen = try open()
        screen.setFilter(.emails)
        model.query = "hel"
        #expect(screen.selectedItem == nil)

        model.performPrimary()

        #expect(screen.filter == .all && screen.query == "hel")
        #expect(screen.selectedItem?.text == "hello")
        #expect(dismissals == 0)
    }

    @Test func emailsListFollowsAnEdit() throws {
        record(["kevin@example.com"])
        let screen = try open()
        screen.setFilter(.emails)
        let id = try #require(screen.selectedItem?.id)

        let removed = store.update(id: id, name: nil, text: "kevin at example.com")
        #expect(removed == nil && screen.sections.isEmpty)

        let added = store.update(id: id, name: nil, text: "k@example.com")
        #expect(added == nil && screen.selectedItem?.id == id)
        #expect(screen.sections.flatMap(\.items).map(\.text) == ["k@example.com"])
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
