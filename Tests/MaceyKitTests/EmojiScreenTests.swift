import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct EmojiScreenTests {
    private static let data = """
    @Faces
    😀|grinning face|happy
    😂|face with tears of joy|happy
    👍|thumbs up|hand|👍🏻
    👋|waving hand|hand|👋🏻
    \((0..<30).map { "x\($0)|filler \($0)|" }.joined(separator: "\n"))
    @Text Symbols
    →|right arrow|
    ⌘|command key|cmd
    """

    private let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("MaceyEmojiTests-\(UUID().uuidString)", isDirectory: true)
    private let clipboard = FakeClipboard()
    private let frontApps: FakeFrontApps
    private let permission = FakePermission(granted: true)
    private let paster = FakePaster()
    private let settings = PasteSettings(defaults: UserDefaults(suiteName: "MaceyEmojiTests-\(UUID().uuidString)")!)
    private let performer = StubPerformer()
    private let usage: UsageStore
    private let model: LauncherModel
    private let dismissals = LauncherModelTests.Counter()
    private let stores = Stores()

    @MainActor
    private final class Stores {
        var emoji: EmojiStore?
    }

    private var file: URL { folder.appendingPathComponent("Emoji/emoji.json") }

    init() throws {
        let fixture = try Fixture(apps: [])
        frontApps = FakeFrontApps(safari)
        usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]), catalog: CommandCatalog.all, files: StubFiles(), usage: usage
        )
        let (clipboard, frontApps, permission, paster) = (clipboard, frontApps, permission, paster)
        let (settings, stores) = (settings, stores)
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: performer, usage: usage) { screen, query in
            switch screen {
            case .emojiPicker:
                guard let store = stores.emoji else { return nil }
                return EmojiScreenModel(
                    query: query, catalog: EmojiCatalog(data: Self.data), store: store, clipboard: clipboard,
                    frontApps: frontApps, permission: permission, paster: paster, pasteSettings: settings
                )
            case .pasteAccess:
                return PasteAccessScreenModel.make(
                    source: launcher?.top, permission: permission, settings: settings
                ) { launcher?.pop() }
            default:
                return nil
            }
        }
        launcher = model
        let dismissals = dismissals
        model.onDismiss = { dismissals.count += 1 }
    }

    private var store: EmojiStore { stores.emoji! }

    private func open(savedFile json: String? = nil) throws -> EmojiScreenModel {
        if let json {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(json.utf8).write(to: file)
        }
        stores.emoji = EmojiStore(fileURL: file)
        model.push(.emojiPicker, query: "")
        return try #require(model.top as? EmojiScreenModel)
    }

    private func titles(_ screen: EmojiScreenModel) -> [String] {
        screen.selectedResult?.actions.map(\.title) ?? []
    }

    // MARK: Paste and copy

    @Test func returnPastesAndCmdReturnCopies() throws {
        let screen = try open()
        #expect(screen.selectedResult?.id == "emoji:😀")
        #expect(screen.selectedResult?.title == "😀 grinning face")
        #expect(screen.selectedResult?.subtitle == "Faces")
        #expect(screen.selectedResult?.icon == .emoji("😀"))
        #expect(titles(screen) == [
            "Paste to Safari", "Copy to Clipboard", "Pin", "Skin Tone: Light 👋🏻", "Skin Tone: Medium-Light 👋🏼",
            "Skin Tone: Medium 👋🏽", "Skin Tone: Medium-Dark 👋🏾", "Skin Tone: Dark 👋🏿",
        ])
        #expect(screen.notice == nil)
        #expect(screen.alternateAction?.title == "Copy")

        model.performPrimary()
        #expect(clipboard.writes == [.text("😀")] && paster.pasted == [safari])
        #expect(store.preferences.recent == ["😀"])
        #expect(dismissals.count == 1 && performer.effects.isEmpty)

        screen.query = "arrow"
        model.performAlternate()
        #expect(clipboard.writes == [.text("😀"), .text("→")] && paster.pasted == [safari])
        #expect(store.preferences.recent == ["→", "😀"])
        #expect(dismissals.count == 2)
    }

    @Test func copyInsteadSwapsTheKeys() throws {
        settings.copyInstead = true
        let screen = try open()
        #expect(titles(screen).prefix(2) == ["Copy to Clipboard", "Paste to Safari"])
        #expect(screen.notice == PasteSettings.copyNotice)
        #expect(screen.alternateAction?.title == "Paste")
        model.performPrimary()
        #expect(clipboard.writes == [.text("😀")] && paster.pasted.isEmpty)
        screen.query = "thumbs"
        model.performAlternate()
        #expect(clipboard.writes.last == .text("👍") && paster.pasted == [safari])
        #expect(settings.copyInstead)
    }

    @Test func withoutATargetReturnCopies() throws {
        frontApps.current = nil
        permissionOff()
        let screen = try open()
        #expect(screen.notice == "No app to paste into, so Return copies.")
        #expect(titles(screen).prefix(2) == ["Copy to Clipboard", "Pin"])
        #expect(!titles(screen).contains("Allow Paste to Apps"))
        #expect(screen.alternateAction == nil)
        model.performAlternate()
        #expect(clipboard.writes.isEmpty)
        model.performPrimary()
        #expect(clipboard.writes == [.text("😀")] && paster.pasted.isEmpty)
    }

    private func permissionOff() {
        permission.isGranted = false
    }

    @Test func withoutPermissionThePromptOpensAndUseCopyCopies() throws {
        permissionOff()
        let screen = try open()
        #expect(titles(screen).last == "Allow Paste to Apps")
        screen.query = "thumbs"
        model.performPrimary()
        let prompt = try #require(model.top as? PasteAccessScreenModel)
        #expect(clipboard.writes.isEmpty && paster.pasted.isEmpty && store.preferences.recent.isEmpty)
        #expect(dismissals.count == 0)

        prompt.select(1)
        model.performPrimary()
        #expect(clipboard.writes == [.text("👍")] && paster.pasted.isEmpty)
        #expect(settings.copyInstead && store.preferences.recent == ["👍"])
        #expect(dismissals.count == 1)
    }

    @Test func allowPasteOpensSettings() throws {
        permissionOff()
        try open().perform(command: EmojiCommand.allowPaste)
        #expect(permission.requests == 1 && permission.settingsOpens == 1)
    }

    @Test func aReadOnlyStoreStillPastes() throws {
        let screen = try open(savedFile: #"{"version":9}"#)
        let bytes = try Data(contentsOf: file)
        #expect(screen.notice?.hasPrefix("Pins, recent emoji and the skin tone cannot be saved") == true)
        model.performPrimary()
        #expect(clipboard.writes == [.text("😀")] && paster.pasted == [safari])
        #expect(store.preferences.recent.isEmpty)
        #expect(try Data(contentsOf: file) == bytes)
    }

    // MARK: Pins, recents and tone

    @Test func toneChangesWhatIsShownAndPasted() throws {
        let screen = try open()
        screen.select(index: 2)
        screen.perform(command: EmojiCommand.tonePrefix + "medium")
        #expect(screen.tone == .medium && store.preferences.skinTone == .medium)
        #expect(screen.selectedEntry?.id == "👍")
        #expect(screen.selectedResult?.title == "👍🏽 thumbs up")
        #expect(titles(screen).contains("Skin Tone: Default 👋"))
        #expect(!titles(screen).contains { $0.hasPrefix("Skin Tone: Medium ") })
        model.performPrimary()
        #expect(clipboard.writes == [.text("👍🏽")])
        // Pins and recents hold the untoned string.
        #expect(store.preferences.recent == ["👍"])
        screen.perform(command: EmojiCommand.tonePrefix + "green")
        #expect(screen.tone == .medium)
        screen.perform(command: EmojiCommand.tonePrefix + "default")
        #expect(screen.tone == nil)
    }

    @Test func cmdPPinsAndTheSelectionStays() throws {
        let screen = try open()
        screen.select(index: 2)
        #expect(model.performShortcut("p"))
        #expect(store.preferences.pinned == ["👍"])
        // One more cell above, the same one selected.
        #expect(screen.selectedIndex == 3 && screen.selectedEntry?.id == "👍")
        #expect(screen.rows.first?.title == "Pinned")
        #expect(titles(screen).contains("Unpin"))
        #expect(dismissals.count == 0)

        // From its cell under Pinned, which goes away.
        screen.select(index: 0)
        #expect(model.performShortcut("p"))
        #expect(store.preferences.pinned.isEmpty)
        #expect(screen.selectedIndex == 0 && screen.selectedEntry?.id == "😀")
    }

    @Test func theActionListShowsTheKeys() throws {
        let screen = try open()
        let actions = try #require(screen.selectedResult?.actions)
        #expect(actions.prefix(3).map(model.keyLabel(for:)) == [nil, "Cmd Return", "Cmd P"])
        #expect(model.footerShortcuts.isEmpty)
    }

    @Test func clearRecentlyUsed() throws {
        let screen = try open(savedFile: #"{"version":1,"recent":["👍","😂"]}"#)
        #expect(titles(screen).contains("Clear Recently Used"))
        screen.select(index: 3)
        #expect(screen.selectedEntry?.id == "😂")
        screen.perform(command: EmojiCommand.clearRecent)
        #expect(store.preferences.recent.isEmpty)
        #expect(screen.selectedIndex == 1 && screen.selectedEntry?.id == "😂")
        #expect(!titles(screen).contains("Clear Recently Used"))
    }

    @Test func aFailedChangeSaysSoUntilTheQueryChanges() throws {
        let screen = try open()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A file where the folder should be.
        try Data().write(to: file.deletingLastPathComponent())
        screen.perform(command: EmojiCommand.pin)
        #expect(screen.notice?.hasPrefix("Could not save that change.") == true)
        #expect(store.preferences.pinned.isEmpty)
        screen.query = "face"
        #expect(screen.notice == nil)

        screen.perform(command: EmojiCommand.pin)
        #expect(screen.notice != nil)
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        screen.perform(command: EmojiCommand.pin)
        #expect(screen.notice == nil && store.preferences.pinned == ["😂"])
    }

    // MARK: Moving

    @Test func arrowsMoveInTheGrid() throws {
        let screen = try open()
        #expect(screen.rows.map(\.entries.count) == [0, 16, 16, 2, 0, 2])
        #expect(screen.selectedIndex == 0 && screen.selectedRowID == 1)
        #expect(model.moveSelectionSideways(by: 1))
        #expect(screen.selectedIndex == 1)
        model.moveSelection(by: 1)
        #expect(screen.selectedIndex == 17 && screen.selectedRowID == 2)
        model.moveSelection(by: 2)
        #expect(screen.selectedEntry?.id == "⌘" && screen.selectedRowID == 5)
        model.moveSelection(by: 1)
        #expect(screen.selectedEntry?.id == "⌘")
        #expect(model.moveSelectionSideways(by: -1) && model.moveSelectionSideways(by: -1))
        #expect(screen.selectedIndex == 33)
        screen.select(index: 99)
        #expect(screen.selectedIndex == 33)
        model.query = "hand"
        #expect(screen.selectedIndex == 0 && screen.selectedEntry?.id == "👋")
    }

    @Test func scrollRequestsFollowKeysNotClicks() throws {
        let screen = try open()
        var last = screen.scrollRequest
        func wentUp() -> Bool {
            defer { last = screen.scrollRequest }
            return screen.scrollRequest == last + 1
        }
        model.query = "f"
        #expect(screen.selectedIndex == 0 && wentUp())
        model.query = "fa"
        #expect(screen.selectedIndex == 0 && wentUp())
        let row = screen.selectedRowID
        model.moveSelectionSideways(by: 1)
        #expect(screen.selectedRowID == row && wentUp())
        model.moveSelectionSideways(by: -1)
        #expect(wentUp())
        model.moveSelectionSideways(by: -1)
        #expect(screen.selectedIndex == 0 && wentUp())
        model.moveSelection(by: -1)
        #expect(screen.selectedIndex == 0 && wentUp())
        for command in [EmojiCommand.pin, EmojiCommand.unpin, EmojiCommand.clearRecent, "tone:dark"] {
            screen.perform(command: command)
            #expect(wentUp())
        }
        screen.select(index: 1)
        #expect(screen.selectedIndex == 1 && screen.scrollRequest == last)
    }

    @Test func leftAndRightMoveTheCaretElsewhere() throws {
        #expect(!model.moveSelectionSideways(by: 1))
        let screen = try open()
        model.actionsVisible = true
        #expect(!model.moveSelectionSideways(by: 1))
        #expect(screen.selectedIndex == 0 && model.actionsVisible)
        model.actionsVisible = false

        model.query = "zzqx"
        let requests = screen.scrollRequest
        #expect(screen.rows.isEmpty && screen.selectedIndex == nil && screen.selectedRowID == nil)
        #expect(screen.selectedResult == nil && screen.shortcuts.isEmpty && screen.alternateAction == nil)
        #expect(!model.moveSelectionSideways(by: 1))
        model.moveSelection(by: 1)
        #expect(screen.scrollRequest == requests)
        model.performPrimary()
        #expect(clipboard.writes.isEmpty)
    }

    @Test func onlyPlainLeftAndRightReachTheGrid() throws {
        let screen = try open()
        let coordinator = SearchTextField.Coordinator(model: model)
        func press(_ selector: Selector) -> Bool {
            coordinator.control(NSTextField(), textView: NSTextView(), doCommandBy: selector)
        }
        #expect(press(#selector(NSResponder.moveRight(_:))) && screen.selectedIndex == 1)
        #expect(press(#selector(NSResponder.moveLeft(_:))) && screen.selectedIndex == 0)
        for selector in [
            #selector(NSResponder.moveForward(_:)), #selector(NSResponder.moveBackward(_:)),
            #selector(NSResponder.moveWordRight(_:)), #selector(NSResponder.moveRightAndModifySelection(_:)),
            #selector(NSResponder.moveToEndOfLine(_:)),
        ] {
            #expect(!press(selector))
        }
        #expect(screen.selectedIndex == 0)
        model.pop()
        #expect(!press(#selector(NSResponder.moveRight(_:))))
    }

    // MARK: What macOS draws

    @Test func drawsOnlyWhatMacOSCanShow() throws {
        func entry(_ string: String, group: String) throws -> EmojiEntry {
            try #require(EmojiCatalog(data: "@\(group)\n\(string)|name|").entries.first)
        }
        for string in ["😀", "👩‍❤️‍💋‍👨", "👨‍❤️‍💋‍👨", "👩‍❤️‍💋‍👩", "👩‍❤️‍👨", "👨‍❤️‍👨", "👩‍❤️‍👩"] {
            #expect(EmojiSupport.draws(try entry(string, group: "Emoji")), "\(string)")
        }
        #expect(!EmojiSupport.draws(try entry("😀\u{200D}😀", group: "Emoji")))
        for string in ["→", "⌘"] {
            #expect(EmojiSupport.draws(try entry(string, group: EmojiCatalog.symbolGroup)), "\(string)")
        }
        #expect(!EmojiSupport.draws(try entry("\u{10FFFF}", group: EmojiCatalog.symbolGroup)))
    }

    @Test func theCatalogIsBuiltOnceOnFirstRead() {
        let checks = LauncherModelTests.Counter()
        let source = EmojiCatalogSource { entry in
            checks.count += 1
            return entry.id == "😀"
        }
        #expect(checks.count == 0)
        #expect(source.catalog.entries.map(\.id) == ["😀"])
        let count = checks.count
        _ = source.catalog
        #expect(checks.count == count && count > 2_000)
    }
}
