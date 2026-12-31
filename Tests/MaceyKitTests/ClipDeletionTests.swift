import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

/// A launcher whose clipboard list opens Clear History, on a store with a settable clock.
@MainActor
private final class DeletionRig {
    let clip = ClipFixture()
    let clipboard = FakeClipboard()
    let store: ClipboardStore
    private(set) var model: LauncherModel!
    private(set) lazy var coordinator = SearchTextField.Coordinator(model: model)
    private let clock: Clock

    @MainActor
    private final class Clock {
        var time = Date(timeIntervalSince1970: 1_800_000_000)
    }

    var time: Date {
        get { clock.time }
        set { clock.time = newValue }
    }

    /// `items`, newest first, are the saved history.
    init(_ items: [ClipItem] = []) throws {
        try FileManager.default.createDirectory(at: clip.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(["items": items]).write(to: clip.directory.appendingPathComponent("history.json"))
        let clock = Clock()
        self.clock = clock
        let store = ClipboardStore(directory: clip.directory, defaults: clip.defaults, now: { clock.time })
        self.store = store
        store.isEnabled = true
        let fixture = try Fixture(apps: [])
        let usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]), catalog: CommandCatalog.all, files: StubFiles(), usage: usage
        )
        let clipboard = self.clipboard
        let settings = PasteSettings(defaults: clip.defaults)
        weak var launcher: LauncherModel?
        model = LauncherModel(root: root, performer: StubPerformer(), usage: usage) { screen, query in
            switch screen {
            case .clipDeletion:
                return ClipDeletionScreenModel.make(store: store, onClose: { launcher?.pop() })
            case .clipboardHistory:
                return ClipboardScreenModel(
                    query: query,
                    store: store,
                    clipboard: clipboard,
                    frontApps: FakeFrontApps(),
                    permission: FakePermission(granted: true),
                    paster: FakePaster(),
                    pasteSettings: settings,
                    open: { _ in },
                    dismiss: {},
                    askForAccess: {},
                    readImageText: { _ in },
                    now: { clock.time }
                )
            default:
                return nil
            }
        }
        launcher = model
    }

    /// Pushes the list and Clear History.
    func open() throws -> ClipDeletionScreenModel {
        model.push(.clipboardHistory, query: "")
        model.push(.clipDeletion, query: "")
        return try #require(model.top as? ClipDeletionScreenModel)
    }

    /// Opens the confirmation of `scope` and waits until Delete works.
    func openConfirmation(_ scope: ClipDeletionScope) throws -> ClipDeletionScreenModel {
        let screen = try open()
        screen.perform(command: ClipDeletionCommand.choosePrefix + scope.rawValue)
        time += ClipDeletionScreenModel.confirmHold
        return screen
    }

    func pressReturn(repeated: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
        ))
        #expect(coordinator.handleNewline(event: event))
    }

    var texts: [String] { store.history.items.map(\.text) }
}

@MainActor
struct ClipDeletionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private nonisolated static let ranges = ClipDeletionScope.allCases.filter { $0.interval != nil }
    private static let clipboardLine =
        "The clipboard may still hold a deleted copy. Cut and Run did not clear it, so Cmd V may still paste it."
    private static let cannotBeUndone = "This cannot be undone."

    private func copied(_ text: String, ago age: TimeInterval, pinned: Bool = false) -> ClipItem {
        ClipItem(kind: .text, text: text, copiedAt: now - age, recordedAt: now - age, pinned: pinned)
    }

    /// Saved by a version that kept no copy time.
    private func undated(_ text: String, ago age: TimeInterval) -> ClipItem {
        ClipItem(kind: .text, text: text, copiedAt: now - age)
    }

    private func titles(_ screen: ClipDeletionScreenModel) -> [String] {
        screen.results.map(\.title)
    }

    private func subtitles(_ screen: ClipDeletionScreenModel) -> [String] {
        screen.results.map(\.subtitle)
    }

    private func commands(_ screen: ClipDeletionScreenModel) -> [ActionEffect] {
        screen.results.flatMap(\.actions).map(\.effect)
    }

    private func choose(_ scope: ClipDeletionScope, on screen: ClipDeletionScreenModel) {
        screen.perform(command: ClipDeletionCommand.choosePrefix + scope.rawValue)
    }

    // MARK: Texts

    @Test func countsAreWords() {
        #expect(ClipDeletionScreenModel.clips(0) == "0 clips" && ClipDeletionScreenModel.clips(1) == "1 clip")
        #expect(ClipDeletionScreenModel.clips(1_234) == "\(1_234.formatted()) clips")
    }

    @Test func choicesShowTheirCounts() throws {
        let screen = try DeletionRig([
            copied("later", ago: -60), copied("pinned", ago: 30, pinned: true), copied("5m", ago: 60),
            undated("undated", ago: 100), copied("15m", ago: 600), copied("1h", ago: 2_400), copied("1d", ago: 7_200),
            copied("week", ago: 604_800),
        ]).open()
        #expect(screen.title == "Clear Clipboard History" && screen.placeholder == "Choose what to delete")
        #expect(screen.headline == "Clear clipboard history")
        #expect(screen.lines == [
            "Choose what to delete. The next step shows the count and asks before anything is deleted.",
        ])
        #expect(titles(screen) == [
            "Copied in the last 5 minutes", "Copied in the last 15 minutes", "Copied in the last hour",
            "Copied in the last day", "All unpinned clips", "Everything, pinned clips too",
        ])
        #expect(subtitles(screen) == ["1 clip", "2 clips", "3 clips", "4 clips", "7 clips", "8 clips, 1 pinned"])
        #expect(screen.results.map(\.id) == ClipDeletionScope.allCases.map { "clip-deletion:\($0.rawValue)" })
        #expect(commands(screen) == ClipDeletionScope.allCases.map { .screenCommand("choose:\($0.rawValue)") })
        #expect(screen.results.allSatisfy { $0.actions.map(\.title) == ["Continue"] })
        #expect(screen.selection == 0 && screen.alternateAction == nil && screen.shortcuts.isEmpty)

        let empty = try DeletionRig().open()
        #expect(subtitles(empty) == Array(repeating: "Nothing to delete", count: 6))
        let unpinned = try DeletionRig([copied("a", ago: 1)]).open()
        #expect(subtitles(unpinned) == Array(repeating: "1 clip", count: 6))
    }

    @Test(arguments: zip(ranges, ["the last 5 minutes", "the last 15 minutes", "the last hour", "the last day"]))
    func rangeConfirmation(scope: ClipDeletionScope, phrase: String) throws {
        let plain = try DeletionRig([copied("a", ago: 1)]).open()
        choose(scope, on: plain)
        #expect(plain.headline == "Delete 1 clip copied in \(phrase)?")
        #expect(plain.lines == ["Pinned clips stay.", Self.cannotBeUndone])
        #expect(titles(plain) == ["Cancel", "Delete 1 clip"])
        #expect(subtitles(plain) == ["Nothing is deleted", "Cannot be undone"])
        #expect(commands(plain) == [.screenCommand("cancel"), .screenCommand("confirm")])
        #expect(plain.results.map(\.actions.first?.title) == ["Cancel", "Delete 1 clip"])
        #expect(plain.selection == 0)

        let leftOut = [undated("b", ago: 5), undated("c", ago: 6), copied("d", ago: -1)]
        let notCounted = [
            "Not counted: 2 clips saved by an earlier version of Cut and Run and copied or pasted in that time. "
                + "The copy time was not kept, so a time range leaves them alone. "
                + "Cmd D in the list deletes one clip.",
            "Not counted: 1 clip dated later than this Mac's clock is now.",
        ]
        let both = try DeletionRig([copied("a", ago: 1), copied("e", ago: 2)] + leftOut).open()
        choose(scope, on: both)
        #expect(both.headline == "Delete 2 clips copied in \(phrase)?")
        #expect(both.lines == ["Pinned clips stay."] + notCounted + [Self.cannotBeUndone])

        let nothing = try DeletionRig(leftOut).open()
        choose(scope, on: nothing)
        #expect(nothing.headline == "Nothing to delete from \(phrase).")
        #expect(nothing.lines == notCounted)
        #expect(titles(nothing) == ["Back"] && subtitles(nothing) == ["Nothing is deleted"])
        #expect(commands(nothing) == [.screenCommand("cancel")])
    }

    @Test func unpinnedAndEverythingConfirmation() throws {
        let clips = [copied("a", ago: 1), undated("b", ago: 2)]
        let pinned = copied("pinned", ago: 3, pinned: true)
        let screen = try DeletionRig(clips + [pinned]).open()
        choose(.unpinned, on: screen)
        #expect(screen.headline == "Delete 2 clips, every clip that is not pinned?")
        #expect(screen.lines == ["Pinned clips stay: 1.", Self.cannotBeUndone])
        #expect(titles(screen) == ["Cancel", "Delete 2 clips"])
        screen.perform(command: ClipDeletionCommand.cancel)
        choose(.everything, on: screen)
        #expect(screen.headline == "Delete 3 clips, the whole clipboard history?")
        #expect(screen.lines == ["Pinned clips are deleted too: 1.", Self.cannotBeUndone])
        #expect(titles(screen) == ["Cancel", "Delete 3 clips"])

        let noPins = try DeletionRig(clips).open()
        for scope in [ClipDeletionScope.unpinned, .everything] {
            choose(scope, on: noPins)
            #expect(noPins.lines == [Self.cannotBeUndone])
        }

        let onlyPins = try DeletionRig([pinned]).open()
        choose(.unpinned, on: onlyPins)
        #expect(onlyPins.headline == "There are no unpinned clips." && onlyPins.lines.isEmpty)
        #expect(titles(onlyPins) == ["Back"])

        let empty = try DeletionRig().open()
        choose(.everything, on: empty)
        #expect(empty.headline == "The clipboard history is empty." && empty.lines.isEmpty)
        #expect(titles(empty) == ["Back"])
    }

    // MARK: Opening and Return

    @Test func clearRowOpensTheChoices() throws {
        for items in [[], [copied("a", ago: 1)]] {
            let rig = try DeletionRig(items)
            rig.model.push(.clipboardHistory, query: "")
            let row = rig.model.top.selectedResult?.actions.first { $0.id == ClipboardCommand.clear }
            #expect(row == ResultAction(
                id: "clear", title: "Clear History…", effect: .pushScreen(.clipDeletion, query: "")
            ))
            rig.model.actionsVisible = true
            rig.model.moveSelection(by: try #require(rig.model.filteredActions.firstIndex { $0.id == "clear" }))
            try rig.pressReturn()
            let screen = try #require(rig.model.top as? ClipDeletionScreenModel)
            #expect(!rig.model.actionsVisible && rig.model.stack.count == 3)
            for _ in 0..<3 { try rig.pressReturn(repeated: true) }
            #expect(rig.model.top === screen && screen.results.count == 6 && screen.selection == 0)
        }
    }

    @Test func freshReturnsGoToCancelAndBack() throws {
        let rig = try DeletionRig([copied("a", ago: 1)])
        let screen = try rig.open()
        try rig.pressReturn()
        #expect(titles(screen) == ["Cancel", "Delete 1 clip"] && screen.selection == 0)
        try rig.pressReturn()
        #expect(screen.results.count == 6 && screen.selection == 0)

        rig.model.moveSelection(by: 2)
        try rig.pressReturn()
        #expect(screen.headline == "Delete 1 clip copied in the last hour?" && screen.selection == 0)
        try rig.pressReturn()
        #expect(screen.results.count == 6 && screen.selection == 2)
        #expect(rig.texts == ["a"])
    }

    @Test func deleteWaitsForTheHold() throws {
        let rig = try DeletionRig([copied("a", ago: 1), copied("old", ago: 90_000)])
        let screen = try rig.open()
        try rig.pressReturn()
        rig.model.moveSelection(by: 1)
        #expect(screen.selection == 1)
        try rig.pressReturn()
        rig.time += ClipDeletionScreenModel.confirmHold - 0.1
        try rig.pressReturn()
        rig.time += 0.1
        for _ in 0..<3 { try rig.pressReturn(repeated: true) }
        #expect(rig.texts == ["a", "old"] && screen.selection == 1)
        #expect(screen.headline == "Delete 1 clip copied in the last 5 minutes?")

        try rig.pressReturn()
        #expect(rig.texts == ["old"])
        #expect(screen.headline == "Deleted 1 clip." && screen.lines == [Self.clipboardLine])
        #expect(titles(screen) == ["Done"] && subtitles(screen) == ["Back to the list"])
        #expect(commands(screen) == [.screenCommand("done")] && screen.selection == 0)
        #expect(rig.clipboard.writes.isEmpty && rig.clipboard.reads == 0)

        try rig.pressReturn()
        #expect(rig.model.top is ClipboardScreenModel)
    }

    @Test func escapeDeletesNothing() throws {
        let rig = try DeletionRig([copied("a", ago: 1)])
        _ = try rig.openConfirmation(.everything)
        rig.model.escape()
        #expect(rig.model.top is ClipboardScreenModel && rig.texts == ["a"])
    }

    @Test func selectionStaysOnTheRows() throws {
        let screen = try DeletionRig().open()
        screen.moveSelection(by: -1)
        #expect(screen.selection == 0)
        screen.moveSelection(by: 10)
        #expect(screen.selection == 5)
        screen.select(6)
        #expect(screen.selection == 5)
        screen.select(3)
        #expect(screen.selectedResult?.title == "Copied in the last day")
        choose(.lastDay, on: screen)
        screen.moveSelection(by: 1)
        #expect(screen.selection == 0)
        screen.perform(command: ClipDeletionCommand.confirm)
        #expect(titles(screen) == ["Back"])
    }

    // MARK: What is deleted

    @Test func laterCopyStaysAndIsNamed() throws {
        let rig = try DeletionRig([copied("a", ago: 1), copied("b", ago: 295)])
        let screen = try rig.openConfirmation(.last5Minutes)
        // "b" is out of the range by now, but it was counted.
        rig.time += 60
        rig.store.record(.text("new"), source: nil, at: rig.time)
        #expect(titles(screen) == ["Cancel", "Delete 2 clips"])
        screen.perform(command: ClipDeletionCommand.confirm)
        #expect(rig.texts == ["new"])
        #expect(screen.headline == "Deleted 2 clips.")
        #expect(screen.lines == [
            "Not counted when you confirmed, so not deleted: 1 clip. Choose again to delete.", Self.clipboardLine,
        ])
    }

    @Test func goneAndPinnedClipsAreNamed() throws {
        let items = [copied("a", ago: 1), copied("b", ago: 2), copied("c", ago: 3)]
        let rig = try DeletionRig(items)
        let screen = try rig.openConfirmation(.lastHour)
        rig.store.remove(id: items[0].id)
        rig.store.setPinned(true, id: items[1].id)
        screen.perform(command: ClipDeletionCommand.confirm)
        #expect(rig.texts == ["b"] && screen.headline == "Deleted 1 clip.")
        #expect(screen.lines == [
            "Counted but not deleted, because gone, pinned or copied again since: 2 clips.", Self.clipboardLine,
        ])
    }

    @Test(arguments: [ClipDeletionScope.lastHour, .everything])
    func aCountedClipCopiedAgainStaysAndIsNamed(scope: ClipDeletionScope) throws {
        let rig = try DeletionRig([copied("a", ago: 1), copied("b", ago: 2)])
        let screen = try rig.openConfirmation(scope)
        rig.time += 1
        rig.store.record(.text("b"), source: nil, at: rig.time)
        screen.perform(command: ClipDeletionCommand.confirm)
        #expect(rig.texts == ["b"] && screen.headline == "Deleted 1 clip.")
        #expect(screen.lines == [
            "Counted but not deleted, because gone, pinned or copied again since: 1 clip.", Self.clipboardLine,
        ])
    }

    @Test func clipboardLineFollowsEveryDeletion() throws {
        let kept = try DeletionRig([copied("pinned", ago: 1, pinned: true), copied("a", ago: 60)])
        let screen = try kept.openConfirmation(.last5Minutes)
        screen.perform(command: ClipDeletionCommand.confirm)
        #expect(kept.texts == ["pinned"] && screen.lines == [Self.clipboardLine])

        let item = copied("a", ago: 1)
        let none = try DeletionRig([item])
        let unchanged = try none.openConfirmation(.last5Minutes)
        none.store.setPinned(true, id: item.id)
        unchanged.perform(command: ClipDeletionCommand.confirm)
        #expect(none.texts == ["a"] && unchanged.headline == "Nothing was deleted.")
        #expect(unchanged.lines == ["Counted but not deleted, because gone, pinned or copied again since: 1 clip."])
    }

    @Test func failedSaveSaysSoAndCanBeTriedAgain() throws {
        let rig = try DeletionRig([copied("a", ago: 1), copied("pinned", ago: 2, pinned: true)])
        let screen = try rig.openConfirmation(.everything)
        let file = rig.clip.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        rig.model.moveSelection(by: 1)
        try rig.pressReturn()
        #expect(rig.texts == ["a", "pinned"] && screen.headline == "Nothing was deleted")
        #expect(screen.lines == [
            "The clipboard history could not be saved, so every clip and its files are unchanged. "
                + "Choose Delete to try again.",
        ])
        #expect(titles(screen) == ["Cancel", "Delete 2 clips"] && screen.selection == 0)

        try FileManager.default.removeItem(at: file)
        rig.time += ClipDeletionScreenModel.confirmHold
        rig.model.moveSelection(by: 1)
        try rig.pressReturn()
        #expect(rig.texts.isEmpty && screen.headline == "Deleted 2 clips.")
    }

    // MARK: Off and typing

    @Test func historyThatIsOffIsNotCleared() throws {
        let rig = try DeletionRig([copied("a", ago: 1)])
        rig.store.isEnabled = false
        #expect(ClipDeletionScreenModel.make(store: rig.store, onClose: {}) == nil)
        rig.model.push(.clipDeletion, query: "")
        #expect(rig.model.topScreenID == nil)
    }

    @Test func typingDoesNothing() throws {
        let rig = try DeletionRig([copied("a", ago: 1)])
        let screen = try rig.open()
        let field = NSTextField(string: "abc")
        rig.coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(screen.query.isEmpty && field.stringValue.isEmpty && screen.results.count == 6)
    }
}
