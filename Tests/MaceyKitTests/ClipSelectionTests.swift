import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ClipSelectionTests {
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
    let model: LauncherModel
    let dismissCounter = LauncherModelTests.Counter()
    let clock = Clock()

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
        let clock = self.clock
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: StubPerformer(), usage: usage) { screen, query in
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
                    askForAccess: { launcher?.push(.pasteAccess, query: "") },
                    readImageText: { _ in },
                    imagePower: { .power },
                    now: { clock.now }
                )
            case .pasteAs:
                if query == ClipboardScreenModel.selectionQuery {
                    return (launcher?.top as? ClipboardScreenModel)?.makeSelectionPasteAs()
                }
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

    // MARK: Helpers

    private var dismissals: Int { dismissCounter.count }

    private var wroteNothing: Bool {
        clipboard.writes.isEmpty && paster.pasted.isEmpty && dismissals == 0
    }

    /// Records `texts` so that the first is listed first.
    private func record(_ texts: String...) {
        for (index, text) in texts.enumerated().reversed() {
            store.record(.text(text), source: safari, at: clock.now - Double(60 * (index + 1)))
        }
    }

    /// Records an image with `text` read in it, unread when it is nil. It is listed first.
    @discardableResult
    private func recordImage(text: String?) throws -> ClipItem {
        let png = ClipFixture.png()
        store.record(.image(png: png, width: 3, height: 2), source: safari, at: clock.now)
        if let text { store.setImageText(text, forImageFile: ClipFixture.sha(png) + ".png") }
        return try #require(store.history.items.first { $0.kind == .image })
    }

    private func id(_ text: String) throws -> UUID {
        try #require(store.history.items.first { $0.text == text }?.id)
    }

    private func open() throws -> ClipboardScreenModel {
        model.push(.clipboardHistory, query: "")
        return try #require(model.top as? ClipboardScreenModel)
    }

    /// Opens the history and picks the clips with `texts`, in that order.
    private func open(picking texts: String...) throws -> ClipboardScreenModel {
        let screen = try open()
        for text in texts { screen.click(id: try id(text), command: true, clickCount: 1) }
        #expect(try screen.picks == texts.map(id))
        return screen
    }

    private func key(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags = .command, repeated: Bool = false, code: UInt16 = 0
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: repeated, keyCode: code
        ))
    }

    /// Presses Cmd and a letter in the search field.
    private func press(_ letter: String, repeated: Bool = false) throws {
        let coordinator = SearchTextField.Coordinator(model: model)
        #expect(coordinator.handleKeyEquivalent(try key(letter, repeated: repeated)))
    }

    private func actionIDs(_ screen: ClipboardScreenModel) -> [String] {
        screen.selectedResult?.actions.map(\.id) ?? []
    }

    private func titles(_ screen: ClipboardScreenModel) -> [String] {
        screen.selectedResult?.actions.map(\.title) ?? []
    }

    /// Runs the row `id` of the Cmd K list.
    private func choose(_ id: String) throws {
        model.actionsVisible = true
        let index = try #require(model.filteredActions.firstIndex { $0.id == id })
        model.moveSelection(by: index)
        model.performPrimary()
    }

    // MARK: Selecting

    @Test func commandSSelectsAndDeselects() throws {
        record("a", "b", "c")
        let screen = try open()
        #expect(screen.picks.isEmpty && screen.picked == nil && !model.actionsVisible)
        let select = try #require(screen.selectedResult?.actions.first { $0.id == "select" })
        #expect(select.title == "Select to Paste Several" && model.keyLabel(for: select) == "Cmd S")
        #expect(screen.shortcuts.last == ScreenShortcut(key: "s", title: "Select", action: select, showsHint: false))

        try press("s")
        #expect(try screen.picks == [id("a")])
        for _ in 0..<3 { try press("s", repeated: true) }
        #expect(try screen.picks == [id("a")])

        screen.moveSelection(by: 2)
        try press("s")
        #expect(try screen.picks == [id("a"), id("c")] && screen.pickNumber(of: id("c")) == 2)
        #expect(try screen.pickNumber(of: id("b")) == nil)

        // From the Cmd K list, by its row and by its key.
        screen.moveSelection(by: -1)
        try choose("select")
        #expect(try screen.pickNumber(of: id("b")) == 3)
        model.actionsVisible = true
        try press("s")
        #expect(try screen.pickNumber(of: id("b")) == nil && !model.actionsVisible)

        screen.select(id: try id("a"))
        try press("s")
        #expect(try screen.picks == [id("c")] && screen.pickNumber(of: id("c")) == 1)
        #expect(wroteNothing)
    }

    @Test func clicks() throws {
        record("a", "b")
        let screen = try open()
        let (a, b) = (try id("a"), try id("b"))

        // Nothing picked: a plain click highlights and a plain double-click pastes.
        #expect(!screen.click(id: b, command: false, clickCount: 1))
        #expect(screen.selectedItem?.id == b && screen.picks.isEmpty)
        #expect(screen.click(id: b, command: false, clickCount: 2))
        #expect(screen.picks.isEmpty && screen.notice == nil)

        // Two quick Cmd-clicks select and then deselect.
        #expect(!screen.click(id: a, command: true, clickCount: 1))
        #expect(screen.picks == [a] && screen.selectedItem?.id == a)
        #expect(!screen.click(id: a, command: true, clickCount: 2))
        #expect(screen.picks.isEmpty)

        // A Cmd-click right after a plain click selects.
        #expect(!screen.click(id: b, command: false, clickCount: 1))
        #expect(!screen.click(id: b, command: true, clickCount: 2))
        #expect(screen.picks == [b])

        // With a pick a plain click still highlights, and a double-click only says why it does not paste.
        #expect(!screen.click(id: a, command: false, clickCount: 1))
        #expect(screen.selectedItem?.id == a && screen.picks == [b] && screen.notice == nil)
        #expect(!screen.click(id: a, command: false, clickCount: 2))
        #expect(screen.notice == "A double-click pastes one clip. Press Return to paste the selected clip, or Esc to deselect it.")
        #expect(!screen.click(id: a, command: true, clickCount: 1))
        #expect(screen.picks == [b, a] && screen.notice == nil)
        #expect(wroteNothing)
    }

    @Test func removingAPickRenumbersTheRest() throws {
        record("a", "b", "c")
        let screen = try open(picking: "c", "a", "b")
        screen.click(id: try id("c"), command: true, clickCount: 1)
        #expect(try screen.picks == [id("a"), id("b")])
        #expect(try screen.pickNumber(of: id("a")) == 1 && screen.pickNumber(of: id("b")) == 2)
        screen.click(id: try id("c"), command: true, clickCount: 1)
        #expect(try screen.pickNumber(of: id("c")) == 3)
        #expect(ClipboardScreenModel.pickLabel(number: 2, of: 3) == "Selected, 2 of 3")
    }

    @Test func picksOutliveSearchFilterAndCopies() throws {
        record("alpha", "beta", "https://example.com/")
        let screen = try open(picking: "beta", "alpha")
        let picks = screen.picks
        model.query = "alp"
        #expect(screen.selectedItem?.text == "alpha" && screen.picks == picks)
        model.query = ""
        screen.setFilter(.links)
        screen.moveSelection(by: 1)
        #expect(screen.picks == picks)
        try press("s")
        #expect(try screen.picks == picks + [id("https://example.com/")])
        screen.setFilter(.all)

        store.record(.text("new"), source: safari, at: clock.now)
        store.record(.text("beta"), source: safari, at: clock.now + 1)
        #expect(try screen.picks == picks + [id("https://example.com/")] && store.history.items.count == 4)

        store.remove(id: picks[0])
        #expect(try screen.picks == [picks[1], id("https://example.com/")] && screen.pickNumber(of: picks[1]) == 1)
        store.isEnabled = false
        #expect(screen.picks.isEmpty && screen.picked == nil && screen.selectedResult?.actions.map(\.id) == ["turn-on"])
    }

    // MARK: Refusals

    @Test func filesAndImagesWithoutTextSayWhy() throws {
        store.record(.files(["/tmp/a"]), source: safari, at: clock.now - 60)
        let image = try recordImage(text: nil)
        let file = try #require(image.imageFile)
        let screen = try open()
        #expect(!actionIDs(screen).contains("select"))
        func refuse(_ notice: String) throws {
            try press("s")
            #expect(screen.notice == notice && screen.picks.isEmpty)
        }
        try refuse("This image cannot be selected yet: the text in it is not read yet.")
        store.readsImageText = false
        // The reason is another one now, so the notice goes until the next press.
        #expect(screen.notice == nil)
        try refuse("This image cannot be selected: reading text in images is off in Settings.")
        store.readsImageText = true
        store.setImageText("", forImageFile: file)
        #expect(screen.notice == nil)
        try refuse("This image cannot be selected: no text was found in it.")
        store.setImageText(nil, forImageFile: file)
        try refuse("This image cannot be selected: Cut and Run could not read it.")

        screen.moveSelection(by: 1)
        #expect(screen.notice == nil && !actionIDs(screen).contains("select"))
        screen.click(id: try id("/tmp/a"), command: true, clickCount: 1)
        #expect(screen.notice == "Copied files cannot be selected: clips are pasted together as one text.")
        #expect(screen.picks.isEmpty && wroteNothing)

        // The key says so beside picks too, where no row and no hint offers it.
        record("a")
        screen.click(id: try id("a"), command: true, clickCount: 1)
        screen.select(id: try id("/tmp/a"))
        #expect(!actionIDs(screen).contains("select") && model.footerShortcuts.isEmpty)
        try press("s")
        #expect(screen.notice == "Copied files cannot be selected: clips are pasted together as one text.")
        #expect(try screen.picks == [id("a")] && wroteNothing)
    }

    @Test func anImageReadMomentsLaterCanBeSelected() throws {
        let image = try recordImage(text: nil)
        let screen = try open()
        try press("s")
        #expect(screen.notice?.contains("not read yet") == true)
        store.setImageText("harbour", forImageFile: try #require(image.imageFile))
        #expect(screen.notice == nil)
        try press("s")
        #expect(screen.picks == [image.id])
        #expect(screen.picked?.notes == ["An image adds the text read in it."])
        model.performPrimary()
        #expect(clipboard.writes == [.text("harbour")])
    }

    @Test func textRemovedFromAnImageTakesItOut() throws {
        record("a")
        let image = try recordImage(text: "harbour")
        let screen = try open()
        try press("s")
        screen.click(id: try id("a"), command: true, clickCount: 1)
        #expect(try screen.picks == [image.id, id("a")])
        store.readsImageText = false
        #expect(try screen.picks == [id("a")])
    }

    @Test func theLimitIsThatOfOneClip() throws {
        let big = String(repeating: "x", count: 60_000)
        let other = String(repeating: "y", count: 60_000)
        record("small", other, big)
        let screen = try open(picking: big)
        screen.select(id: try id(other))
        #expect(actionIDs(screen).contains("select"))
        #expect(screen.shortcuts.first { $0.key == "s" }?.showsHint == false && screen.showsAlternateHint)
        try press("s")
        #expect(screen.notice == "This clip does not fit: clips pasted together hold at most 100,000 characters.")
        #expect(try screen.picks == [id(big)])
        #expect(screen.picked?.notes == [
            "The preview stops after 10,000 of 60,000 characters. All of it is pasted or copied.",
        ])
        #expect(screen.picked?.preview.text.count == 10_000)

        store.remove(id: try id(big))
        #expect(screen.notice == nil && screen.selectedItem?.text == other)
        try press("s")
        #expect(try screen.picks == [id(other)])
        screen.click(id: try id("small"), command: true, clickCount: 1)
        #expect(screen.picks.count == 2)
    }

    @Test func oneNoticeAtATime() throws {
        try recordImage(text: nil)
        let screen = try open()
        let edit = "An image cannot be edited, only named. Press Cmd R to name it."
        let select = "This image cannot be selected yet: the text in it is not read yet."
        for (letter, notice) in [("e", edit), ("s", select), ("e", edit)] {
            try press(letter)
            #expect(screen.notice == notice)
        }
    }

    @Test func aNoticeWithACountFollowsIt() throws {
        record("a", "b", "c", "d")
        let screen = try open(picking: "a", "b", "c")
        screen.select(id: try id("d"))
        try press("d")
        #expect(screen.notice == "Cmd D works on one clip. Press Esc to deselect the 3 clips first.")
        store.remove(id: try id("a"))
        #expect(screen.notice == "Cmd D works on one clip. Press Esc to deselect the 2 clips first.")
        store.remove(id: try id("b"))
        #expect(screen.notice == "Cmd D works on one clip. Press Esc to deselect the clip first.")
        store.remove(id: try id("c"))
        #expect(screen.notice == nil)

        record("a", "b", "c")
        for text in ["a", "b", "c"] { screen.click(id: try id(text), command: true, clickCount: 1) }
        screen.click(id: try id("d"), command: false, clickCount: 2)
        #expect(screen.notice == "A double-click pastes one clip. Press Return to paste the 3 selected clips, or Esc to deselect them.")
        pasteSettings.copyInstead = true
        #expect(screen.notice == "A double-click copies one clip. Press Return to copy the 3 selected clips, or Esc to deselect them.")
        pasteSettings.copyInstead = false
        store.remove(id: try id("b"))
        #expect(screen.notice?.contains("the 2 selected clips") == true)
        store.remove(id: try id("a"))
        store.remove(id: try id("c"))
        #expect(screen.notice == nil)
    }

    // MARK: The result

    @Test func theResultCountsThePicks() throws {
        record("a", "b", "c", "d")
        let screen = try open(picking: "a")
        let one = try #require(screen.selectedResult)
        #expect(one.id == "clip-selection:1" && one.title == "1 Clip Selected")
        #expect(one.actions.map(\.id) == ["paste-clips", "copy-clips", "paste-as", "deselect", "deselect-all"])
        #expect(one.actions.map(\.title) == [
            "Paste 1 Clip to Safari", "Copy 1 Clip to Clipboard", "Paste 1 Clip As…", "Deselect This Clip", "Deselect All",
        ])
        #expect(screen.picked?.headline == "1 clip selected. Add more with Cmd S or a Cmd-click.")

        for text in ["b", "c"] { screen.click(id: try id(text), command: true, clickCount: 1) }
        screen.select(id: try id("d"))
        let three = try #require(screen.selectedResult)
        #expect(three.id == "clip-selection:3" && three.title == "3 Clips Selected")
        #expect(three.icon == .symbol(name: "checklist", tintHex: ClipboardScreenModel.tintHex))
        #expect(three.actions.map(\.id) == [
            "paste-clips", "copy-clips", "paste-clips-commas", "copy-clips-commas", "paste-as", "select", "deselect-all",
        ])
        #expect(three.actions.map(\.title) == [
            "Paste 3 Clips to Safari", "Copy 3 Clips to Clipboard", "Paste 3 Clips Separated by Commas",
            "Copy 3 Clips Separated by Commas", "Paste 3 Clips As…", "Select This Clip", "Deselect All",
        ])
        #expect(screen.picked?.headline == "3 clips selected. Return pastes them one per line.")
        #expect(three.actions.map { model.keyLabel(for: $0) } == [nil, "Cmd Return", nil, nil, "Cmd J", "Cmd S", nil])
        #expect(screen.shortcuts.map(\.key) == ["j", "s", "p", "o", "e", "r", "d", "t"])
        #expect(model.footerPrimaryTitle == "Paste 3 Clips to Safari")
        #expect(model.footerShortcuts.map(\.title) == ["Select"] && model.footerAlternateTitle == nil)
        screen.select(id: try id("a"))
        #expect(model.footerShortcuts.map(\.title) == ["Deselect"])

        pasteSettings.copyInstead = true
        #expect(actionIDs(screen).prefix(4) == ["copy-clips", "paste-clips", "copy-clips-commas", "paste-clips-commas"])
        #expect(screen.alternateAction?.title == "Paste" && screen.alternateAction?.id == "paste-clips")
        #expect(screen.picked?.headline == "3 clips selected. Return copies them one per line.")
    }

    @Test func withoutATargetOnlyCopies() throws {
        record("a", "b")
        frontApps.current = nil
        let screen = try open(picking: "a", "b")
        #expect(titles(screen) == [
            "Copy 2 Clips to Clipboard", "Copy 2 Clips Separated by Commas", "Paste 2 Clips As…", "Deselect This Clip",
            "Deselect All",
        ])
        #expect(screen.alternateAction == nil)
        #expect(screen.picked?.headline == "2 clips selected. Return copies them one per line.")
        model.performPrimary()
        #expect(clipboard.writes == [.text("a\nb")] && paster.pasted.isEmpty && dismissals == 1)
    }

    @Test func notesSayWhatIsLost() throws {
        for (index, text) in ["one", "two"].enumerated() {
            store.record(
                .formattedText(text, rtf: nil, html: Data("<b>\(text)</b>".utf8)), source: safari,
                at: clock.now - Double(index + 1)
            )
        }
        record("func a() {\n    b()\n}")
        let screen = try open(picking: "one")
        #expect(screen.picked?.notes == ["This is plain text: 1 clip loses its formatting."])
        #expect(screen.picked?.monospaced == false)
        screen.click(id: try id("two"), command: true, clickCount: 1)
        #expect(screen.picked?.notes == ["This is plain text: 2 clips lose their formatting."])
        screen.deselectAll()
        screen.click(id: try id("func a() {\n    b()\n}"), command: true, clickCount: 1)
        #expect(screen.picked?.monospaced == true && screen.picked?.notes == [])
    }

    // MARK: Paste and copy

    @Test func everyReturnActsOnThePicks() throws {
        record("a", "b", "c")
        let screen = try open(picking: "b", "a")
        let coordinator = SearchTextField.Coordinator(model: model)
        screen.select(id: try id("c"))
        for emptyList in [false, true] {
            model.query = emptyList ? "zzz" : ""
            #expect((screen.selectedItem == nil) == emptyList)
            let shown = try #require(screen.picked?.preview.text)
            let writes = clipboard.writes.count
            let pastes = paster.pasted.count
            #expect(shown == "b\na")
            #expect(coordinator.handleNewline(event: try key("\r", [], code: 36)))
            #expect(coordinator.handleNewline(event: try key("\r", .shift, code: 36)))
            model.perform(.primary)
            #expect(paster.pasted.count == pastes + 3)
            #expect(coordinator.handleKeyEquivalent(try key("\r", code: 36)))
            #expect(paster.pasted.count == pastes + 3)
            #expect(clipboard.writes.dropFirst(writes) == Array(repeating: .text(shown), count: 4)[...])
        }
        #expect(actionIDs(screen) == [
            "paste-clips", "copy-clips", "paste-clips-commas", "copy-clips-commas", "paste-as", "deselect-all",
        ])
        #expect(screen.scrollPreview(pages: 1) && dismissals == 8)
    }

    @Test func theEmptyListNeverPromisesReturn() throws {
        record("a")
        let screen = try open(picking: "a")
        screen.setFilter(.links)
        #expect(screen.emptyMessage == "No links in clipboard history.")
        model.query = "zzz"
        #expect(screen.emptyMessage == "No links match. Try a different word.")
        screen.deselectAll()
        #expect(screen.emptyMessage.contains("Press Return"))
    }

    @Test(arguments: ["p", "o", "e", "r", "d", "t"])
    func keysForOneClipOnlySayWhy(letter: String) throws {
        record("a", "https://example.com/")
        let screen = try open(picking: "a", "https://example.com/")
        let before = store.history
        try press(letter)
        #expect(screen.notice == "Cmd \(letter.uppercased()) works on one clip. Press Esc to deselect the 2 clips first.")
        #expect(store.history == before && wroteNothing && model.top === screen)
        for command in ["paste", "paste-plain", "copy", "copy-plain", "pin", "unpin", "open", "edit", "delete"] {
            screen.perform(command: command)
        }
        #expect(store.history == before && wroteNothing && model.top === screen)
    }

    @Test func pastedClipsEndOnTopInTheirOrder() throws {
        record("a", "b\n", "c", "d")
        let copies = store.copiesRecorded
        let screen = try open(picking: "d", "b\n", "c")
        let shown = try #require(screen.picked?.preview)
        let revision = store.revision
        clock.now += 5
        model.performPrimary()
        #expect(clipboard.writes == [.text("d\nb\nc")] && shown == PastePreview(text: "d\nb\nc", total: nil))
        #expect(paster.pasted == [safari] && dismissals == 1)
        #expect(store.history.items.map(\.text) == ["d", "b\n", "c", "a"])
        #expect(store.revision == revision + 1 && store.copiesRecorded == copies)
        #expect(!store.history.items.contains { $0.text == "d\nb\nc" })
    }

    @Test func commasAndCopies() throws {
        record("a, x", "b\nc", "d")
        let screen = try open(picking: "d", "b\nc", "a, x")
        let before = store.history
        try choose("copy-clips-commas")
        #expect(clipboard.writes == [.text("d, b c, a, x")] && paster.pasted.isEmpty && dismissals == 1)
        try choose("copy-clips")
        #expect(clipboard.writes.last == .text("d\nb\nc\na, x") && store.history == before && dismissals == 2)
        try choose("paste-clips-commas")
        #expect(clipboard.writes.last == .text("d, b c, a, x") && paster.pasted == [safari] && dismissals == 3)
        #expect(store.history.items.map(\.text) == ["d", "b\nc", "a, x"] && screen.picks.count == 3)
    }

    @Test func withoutAccessibilityThePromptOpens() throws {
        record("a", "b")
        permission.isGranted = false
        let screen = try open(picking: "b", "a")
        #expect(actionIDs(screen).last == "allow-paste")
        let before = store.history

        model.performPrimary()
        #expect(model.top is PasteAccessScreenModel && wroteNothing)
        model.moveSelection(by: 2)
        model.performPrimary()
        #expect(try model.top === screen && screen.picks == [id("b"), id("a")] && wroteNothing)

        for (command, text) in [("paste-clips-commas", "b, a"), ("paste-clips", "b\na")] {
            try choose(command)
            let prompt = try #require(model.top as? PasteAccessScreenModel)
            prompt.select(1)
            model.performPrimary()
            #expect(clipboard.writes.last == .text(text) && paster.pasted.isEmpty)
            pasteSettings.copyInstead = false
            model.pop()
            #expect(model.top === screen)
        }
        #expect(clipboard.writes.count == 2 && store.history == before)
    }

    // MARK: Paste As

    @Test func pasteAsTakesTheClipsOnePerLine() throws {
        record("one", "func a() {\n    b()\n}")
        let screen = try open(picking: "func a() {\n    b()\n}", "one")
        try press("j")
        let pasteAs = try #require(model.top as? PasteAsScreenModel)
        #expect(pasteAs.caption == "The 2 selected clips, one per line." && pasteAs.target == safari)
        // Code keeps its indentation: there is no Remove Extra Spaces.
        #expect(!pasteAs.results.contains { $0.id == "paste-as:trimSpaces" } && !pasteAs.previewIsMonospaced)

        model.escape()
        #expect(model.top === screen && screen.picks.count == 2)

        try press("j")
        let again = try #require(model.top as? PasteAsScreenModel)
        again.select(try #require(again.results.firstIndex { $0.title == "UPPER CASE" }))
        clock.now += 5
        model.performPrimary()
        #expect(clipboard.writes == [.text("FUNC A() {\n    B()\n}\nONE")] && paster.pasted == [safari])
        #expect(store.history.items.map(\.text) == ["func a() {\n    b()\n}", "one"] && dismissals == 1)
        #expect(store.history.items.allSatisfy { $0.copiedAt == clock.now })
    }

    @Test func pasteAsNoticesAChangedSelection() throws {
        store.record(.formattedText("b", rtf: nil, html: Data("<b>b</b>".utf8)), source: safari, at: clock.now - 90)
        record("a")
        let screen = try open(picking: "b")
        #expect(screen.makeSelectionPasteAs()?.caption == "The selected clip. Paste As gives plain text.")
        screen.click(id: try id("a"), command: true, clickCount: 1)
        try press("j")
        let pasteAs = try #require(model.top as? PasteAsScreenModel)
        #expect(pasteAs.caption == "The 2 selected clips, one per line. Paste As gives plain text.")
        store.record(.text("new"), source: safari, at: clock.now)
        #expect(pasteAs.notice == nil && pasteAs.selectedResult != nil)

        store.remove(id: try id("a"))
        #expect(pasteAs.notice == "The selected clips changed while Paste As was open, so nothing here can be pasted "
            + "or copied. Press Esc to go back.")
        #expect(pasteAs.selectedResult == nil)
        model.performPrimary()
        #expect(wroteNothing)
        model.escape()
        #expect(try model.top === screen && screen.picks == [id("b")])
        screen.deselectAll()
        #expect(screen.makeSelectionPasteAs() == nil)
    }

    // MARK: Leaving

    @Test func escapeDeselectsFirst() throws {
        record("a", "b")
        let screen = try open()
        #expect(model.escapeHint == "Esc to go back")
        for text in ["a", "b"] { screen.click(id: try id(text), command: true, clickCount: 1) }
        #expect(model.escapeHint == "Esc to deselect all")
        model.actionsVisible = true
        #expect(model.escapeHint == "Esc to go back")
        model.escape()
        #expect(!model.actionsVisible && screen.picks.count == 2)
        model.escape()
        #expect(model.top === screen && screen.picks.isEmpty && model.escapeHint == "Esc to go back")
        #expect(!screen.deselectAll())
        model.escape()
        #expect(model.top === model.root && wroteNothing)
    }

    @Test func theOpenListClosesWhenTheCountChanges() throws {
        record("a", "b", "c")
        let screen = try open(picking: "a", "b")
        screen.select(id: try id("c"))
        model.actionsVisible = true
        store.record(.text("new"), source: safari, at: clock.now)
        #expect(model.actionsVisible)
        store.remove(id: try id("a"))
        #expect(!model.actionsVisible)
        model.performPrimary()
        #expect(try wroteNothing && screen.picks == [id("b")])
    }

    @Test func nothingIsKeptWhenThePanelCloses() throws {
        record("a", "b")
        let screen = try open(picking: "a", "b")
        try press("d")
        model.panelDidHide()
        #expect(screen.picks.isEmpty && screen.picked == nil && screen.notice == nil)
        #expect(try open().picks.isEmpty && store.history.items.map(\.text) == ["a", "b"])
    }

    /// Cmd E is refused while clips are selected, so the notice must not offer it.
    @Test func theDraftNoticeOffersNoRefusedKey() throws {
        record("one", "two")
        model.push(.clipboardHistory, query: "")
        let screen = try #require(model.top as? ClipboardScreenModel)
        let id = try #require(screen.selectedItem?.id)
        store.setEditDraft(ClipEditDraft(name: "", text: "changed"), id: id)
        #expect(screen.notice == "This clip has unsaved changes. Press Cmd E to continue.")
        model.performShortcut("s")
        #expect(screen.picks == [id] && screen.notice == "This clip has unsaved changes.")
        model.escape()
        #expect(screen.picks.isEmpty && screen.notice == "This clip has unsaved changes. Press Cmd E to continue.")
    }
}
