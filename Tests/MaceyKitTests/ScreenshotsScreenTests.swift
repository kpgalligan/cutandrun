import CoreGraphics
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ScreenshotsScreenTests {
    @MainActor
    final class Calls {
        var looks = 0
        var reads: [UUID] = []
        var opened: [URL] = []
        var revealed: [URL] = []
        var settings = 0
        var dismissals = 0
        var asks = 0
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    let fixture = ScreenshotFixture()
    let access = StubScreenshotFolder()
    let clipboard = FakeClipboard()
    let permission = FakePermission(granted: true)
    let paster = FakePaster()
    let pasteSettings: PasteSettings
    let calls = Calls()
    let store: ScreenshotStore
    let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    let image = ClipPayload.image(png: Data([1, 2, 3]), width: 4, height: 5)

    init() {
        // Saving is not tested here: its delay never ends.
        store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in
            try? await Task.sleep(for: .seconds(600))
        })
        pasteSettings = PasteSettings(defaults: fixture.defaults)
        access.setPNG(.image(png: Data([1, 2, 3]), width: 4, height: 5))
    }

    private func file(_ number: Int, size: Int = 10) -> ScreenshotFile { ScreenshotFixture.file(number, size: size) }

    /// Turns the search on with `count` screenshots, the newest named `<count>.png`.
    private func turnOn(_ count: Int = 3, placeholders: Int = 0) {
        let files = count == 0 ? [] : (1...count).map { file($0) }
        store.turnOn(folder: fixture.folder)
        access.setFiles(files)
        _ = store.apply(files, placeholders: placeholders)
        store.status = .ready
    }

    private func read(_ number: Int, text: String? = "", payloads: [String]? = []) {
        guard let id = store.index.entries.first(where: { $0.name == "\(number).png" })?.id else { return }
        store.setRead(id: id, file: file(number), text: text, payloads: payloads)
    }

    private func makeScreen(query: String = "", hasTarget: Bool = true) -> ScreenshotsScreenModel {
        let calls = self.calls
        return ScreenshotsScreenModel(
            query: query, store: store, access: access, clipboard: clipboard,
            frontApps: FakeFrontApps(hasTarget ? safari : nil), permission: permission, paster: paster,
            pasteSettings: pasteSettings,
            open: { calls.opened.append($0) }, reveal: { calls.revealed.append($0) }, look: { calls.looks += 1 },
            readSelected: { calls.reads.append($0) }, openSettings: { calls.settings += 1 },
            dismiss: { calls.dismissals += 1 }, askForAccess: { calls.asks += 1 }, calendar: Self.calendar,
            now: { Date(timeIntervalSince1970: 1_800_001_000) }
        )
    }

    private func run(_ command: String, on screen: ScreenshotsScreenModel) async {
        screen.perform(command: command)
        await screen.settled()
    }

    private func actionIDs(_ screen: ScreenshotsScreenModel) -> [String] { screen.selectedResult?.actions.map(\.id) ?? [] }

    /// Nothing was written, pasted, opened or shown, and the panel is still there.
    private var nothingHappened: Bool {
        clipboard.writes.isEmpty && paster.pasted.isEmpty && calls.opened.isEmpty && calls.revealed.isEmpty
            && calls.dismissals == 0 && calls.asks == 0
    }

    // MARK: The card

    @Test func offSaysWhatItWouldDoAndTouchesNothing() async {
        let screen = makeScreen()
        let words = ScreenshotStatus.off.words(folder: nil)
        #expect(screen.card == ScreenshotCard(title: words.title, detail: words.detail, hint: "Press Return to open Settings."))
        #expect(screen.selectedResult?.actions == [ResultAction(
            id: "open-settings", title: "Open Screenshot Settings", effect: .dismissingCommand("open-settings")
        )])
        #expect(screen.notice == nil && screen.selectedEntry == nil && screen.alternateAction == nil && screen.shortcuts.isEmpty)
        #expect(!screen.scrollPreview(pages: 1))
        for command in ["paste", "copy", "copy-text", "open", "reveal", "copy-code:0"] { await run(command, on: screen) }
        #expect(nothingHappened && calls.looks == 0 && calls.settings == 0)
        #expect(access.listed.isEmpty && access.checkedNow.isEmpty && access.loaded.isEmpty)
        screen.perform(command: "open-settings")
        #expect(calls.settings == 1)
    }

    @Test func everyFailingStatusShowsItsCard() async {
        turnOn()
        let moved = ScreenshotStatus.moved(to: URL(fileURLWithPath: "/Volumes/Shots", isDirectory: true))
        // This folder was listed before, so the screen may look again.
        for (status, looksAgain) in [
            (ScreenshotStatus.denied, true), (.folderMissing, true), (.unreadable, true), (moved, false),
            (.waitsForSettings, false), (.indexUnreadable, false),
        ] {
            store.status = status
            let looks = calls.looks
            let screen = makeScreen()
            #expect(calls.looks == looks + 1)
            let words = status.words(folder: fixture.folder)
            #expect(screen.card?.title == words.title && screen.card?.detail == words.detail)
            #expect(actionIDs(screen) == (looksAgain ? ["open-settings", "look-again"] : ["open-settings"]))
            #expect(screen.selectedEntry == nil && screen.notice == nil && screen.shortcuts.isEmpty)
            await run("copy", on: screen)
            #expect(nothingHappened && access.checkedNow.isEmpty)
        }
        for status in [ScreenshotStatus.looking, .ready] {
            store.status = status
            let looks = calls.looks
            #expect(makeScreen().card == nil && calls.looks == looks + 1)
        }
    }

    @Test func aFolderNeverListedIsNotLookedAtFromHere() {
        // Outside the home folder, so macOS may ask about it.
        store.turnOn(folder: URL(fileURLWithPath: "/Volumes/Shots", isDirectory: true))
        for status in [ScreenshotStatus.denied, .folderMissing, .unreadable] {
            store.status = status
            #expect(actionIDs(makeScreen()) == ["open-settings"])
        }
        store.setFolder(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Shots", isDirectory: true))
        store.status = .denied
        #expect(actionIDs(makeScreen()) == ["open-settings", "look-again"])
    }

    @Test func openingTheScreenKeepsARefusal() async {
        access.setListing(.denied)
        let scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        )
        scanner.turnOn()
        await scanner.settled()
        let screen = ScreenshotsScreenModel(
            query: "", store: store, access: access, clipboard: clipboard, frontApps: FakeFrontApps(safari),
            permission: permission, paster: paster, pasteSettings: pasteSettings, open: { _ in }, reveal: { _ in },
            look: scanner.look, readSelected: { _ in }, openSettings: {}, dismiss: {}, askForAccess: {}
        )
        await scanner.settled()
        #expect(access.listed.count == 1 && store.status == .denied)
        #expect(screen.card?.title == "macOS does not let Cut and Run read /Users/someone/Desktop")
        #expect(actionIDs(screen) == ["open-settings"])
    }

    // MARK: The list

    @Test func searchAndRowTitles() {
        turnOn()
        read(3, text: "harbour lights")
        read(2, payloads: ["https://example.com/harbour"])
        let screen = makeScreen()
        #expect(screen.sections.map(\.title) == ["Today"])
        #expect(screen.sections.flatMap(\.entries).map(\.name) == ["3.png", "2.png", "1.png"])
        #expect(screen.selectedEntry?.name == "3.png" && screen.selectedEntry.map(screen.rowTitle) == "3.png")
        screen.query = "harbour"
        let entries = screen.sections.flatMap(\.entries)
        #expect(entries.map(\.name) == ["3.png", "2.png"])
        #expect(entries.map(screen.rowTitle) == ["harbour lights", "QR code: https://example.com/harbour"])
        screen.query = "1.png"
        #expect(screen.selectedEntry?.name == "1.png" && screen.selectedEntry.map(screen.rowTitle) == "1.png")
        #expect(screen.selectedEntry.flatMap(screen.url)?.path == "/Users/someone/Shots/1.png")
    }

    @Test func selectionMovesAndStaysWithItsScreenshot() throws {
        turnOn()
        let screen = makeScreen()
        screen.moveSelection(by: -1)
        #expect(screen.selectedEntry?.name == "3.png")
        screen.moveSelection(by: 1)
        #expect(screen.selectedEntry?.name == "2.png")
        // A new one above does not take its place.
        _ = store.apply((1...4).map { file($0) }, placeholders: 0)
        #expect(screen.selectedEntry?.name == "2.png")
        screen.moveSelection(by: 9)
        #expect(screen.selectedEntry?.name == "1.png")
        let newest = try #require(screen.sections.first?.entries.first?.id)
        #expect(!screen.click(id: newest, clickCount: 1) && screen.selectedEntry?.name == "4.png")
        #expect(screen.click(id: newest, clickCount: 2))
        screen.select(id: UUID())
        #expect(screen.selectedEntry?.name == "4.png")
    }

    @Test func theEmptyListSaysWhy() {
        store.turnOn(folder: fixture.folder)
        let screen = makeScreen()
        #expect(screen.emptyMessage == "Looking in /Users/someone/Shots…")
        #expect(actionIDs(screen) == ["look-again", "open-settings"] && screen.notice == nil)
        store.status = .ready
        #expect(screen.emptyMessage == "No screenshots in /Users/someone/Shots yet. New ones show up here.")
        _ = store.apply([], placeholders: 1)
        #expect(screen.emptyMessage == "No screenshots to search in /Users/someone/Shots. "
            + "1 image there is only in the cloud and is left out.")
        _ = store.apply([], placeholders: 1_200)
        #expect(screen.emptyMessage == "No screenshots to search in /Users/someone/Shots. "
            + "1,200 images there are only in the cloud and are left out.")
        _ = store.apply([file(1)], placeholders: 0)
        screen.query = "zebra"
        #expect(screen.sections.isEmpty && screen.emptyMessage == "No screenshots match. Try a different word.")
        // Return copies nothing here, so no notice says it does.
        read(1)
        pasteSettings.copyInstead = true
        #expect(screen.notice == nil)
        let looks = calls.looks
        screen.perform(command: "look-again")
        #expect(calls.looks == looks + 1)
    }

    // MARK: Notices

    @Test func unreadScreenshotsAreCountedDuringASearch() {
        turnOn(2)
        let screen = makeScreen()
        #expect(screen.notice == nil)
        screen.query = "png"
        let several = "2 screenshots are not read yet, so search cannot find their text or QR codes."
        #expect(screen.notice == several)
        for (reason, words) in [
            (ScreenshotReadWait.Reason.battery, " Older ones wait: this Mac is on battery."),
            (.lowPowerMode, " Older ones wait: Low Power Mode is on."),
            (.launchDelay, " Reading starts a minute after launch."),
        ] {
            store.readWait = ScreenshotReadWait(count: 2, reason: reason)
            #expect(screen.notice == several + words)
        }
        // The reason is left over from before this status.
        store.status = .looking
        #expect(screen.notice == nil)
        store.status = .ready
        store.readWait = nil
        read(2)
        #expect(screen.notice == "1 screenshot is not read yet, so search cannot find its text or QR codes.")
        read(1)
        #expect(screen.notice == nil)
    }

    @Test func placeholdersComeAfterWhatIsNotRead() {
        turnOn(1, placeholders: 2)
        let screen = makeScreen(query: "png", hasTarget: false)
        #expect(screen.notice?.hasPrefix("1 screenshot is not read yet") == true)
        read(1)
        #expect(screen.notice == "2 images in this folder are only in the cloud and are not searched.")
        _ = store.apply([file(1)], placeholders: 1)
        #expect(screen.notice == "1 image in this folder is only in the cloud and is not searched.")
        screen.query = ""
        #expect(screen.notice == "No app to paste into, so Return copies.")
    }

    @Test(arguments: [1, 2])
    func whatIsLeftOutOrFoundByNameOnly(count: Int) throws {
        let files = (1...(ScreenshotIndex.maxEntries + count)).map { file($0) }
        var index = ScreenshotIndex()
        _ = index.merge(files)
        // Every entry is read; the oldest `count` are over the limit.
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(index)) as? [String: Any])
        var entries = try #require(saved["entries"] as? [[String: Any]])
        for place in entries.indices {
            if place >= entries.count - count {
                entries[place]["overLimit"] = true
            } else {
                entries[place]["text"] = ""
                entries[place]["codes"] = [Any]()
            }
        }
        saved["entries"] = entries
        try fixture.put(JSONSerialization.data(withJSONObject: saved))
        fixture.setOn()
        let store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults)
        _ = store.apply(files, placeholders: 3)
        store.status = .ready
        let screen = ScreenshotsScreenModel(
            query: "png", store: store, access: access, clipboard: clipboard, frontApps: FakeFrontApps(safari),
            permission: permission, paster: paster, pasteSettings: pasteSettings, open: { _ in }, reveal: { _ in },
            look: {}, readSelected: { _ in }, openSettings: {}, dismiss: {}, askForAccess: {}
        )
        #expect(screen.notice == (count == 1
            ? "1 older screenshot is left out: only the newest 5,000 are listed."
            : "2 older screenshots are left out: only the newest 5,000 are listed."))
        _ = store.apply(Array(files.dropFirst(count)), placeholders: 3)
        #expect(screen.notice == (count == 1
            ? "1 older screenshot is found by name only: the 25 MB limit for its text is reached."
            : "2 older screenshots are found by name only: the 25 MB limit for their text is reached."))
        let oldest = try #require(store.index.entries.last)
        #expect(screen.previewText(for: oldest) == nil)
        #expect(screen.previewNote(for: oldest) == "Found by name only: the 25 MB limit for screenshot text is reached.")
    }

    @Test func aFailedSaveComesBeforeTheSearchNotices() async {
        let store = ScreenshotStore(
            fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in },
            write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        store.turnOn(folder: fixture.folder)
        _ = store.apply([file(1)], placeholders: 0)
        await store.saved()
        store.status = .ready
        access.setFiles([])
        let screen = ScreenshotsScreenModel(
            query: "png", store: store, access: access, clipboard: clipboard, frontApps: FakeFrontApps(safari),
            permission: permission, paster: paster, pasteSettings: pasteSettings, open: { _ in }, reveal: { _ in },
            look: {}, readSelected: { _ in }, openSettings: {}, dismiss: {}, askForAccess: {}
        )
        #expect(screen.notice == "The screenshot index could not be saved. What was read may be read again after a restart.")
        // What the user just did comes first.
        await run("open", on: screen)
        #expect(screen.notice == "The screenshot you chose is no longer in the folder, so nothing was opened.")
    }

    // MARK: Paste and copy

    @Test func pasteWritesTheImageAndPastesOnce() async {
        turnOn()
        let screen = makeScreen()
        #expect(Array(actionIDs(screen).prefix(2)) == ["paste", "copy"])
        #expect(screen.selectedResult?.actions.first?.title == "Paste to Safari")
        #expect(screen.selectedResult?.actions.first?.effect == .screenCommand("paste"))
        #expect(screen.alternateAction == ResultAction(id: "copy", title: "Copy", effect: .screenCommand("copy")))
        access.holdPNGs()
        screen.perform(command: "paste")
        let shown = screen.selectedResult
        await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
        #expect(screen.notice == "Loading the screenshot…" && screen.selectedResult == shown && nothingHappened)
        for command in ["paste", "copy", "open", "look-again"] { screen.perform(command: command) }
        access.releasePNGs()
        await screen.settled()
        #expect(clipboard.writes == [image] && paster.pasted == [safari] && calls.dismissals == 1)
        #expect(access.loaded == ["3.png"] && access.checkedNow == ["3.png", "3.png"] && calls.opened.isEmpty)
        #expect(calls.looks == 1 && screen.notice == nil)
    }

    @Test func copyOnlyCopies() async {
        turnOn()
        await run("copy", on: makeScreen())
        #expect(clipboard.writes == [image] && paster.pasted.isEmpty && calls.dismissals == 1)
    }

    @Test func whatComesAfterTheUserMovedOnIsDropped() async {
        turnOn()
        for moveOn in [
            { (screen: ScreenshotsScreenModel) in screen.moveSelection(by: 1) }, { $0.query = "2.png" }, { $0.teardown() },
            { screen in screen.sections.first.map { screen.select(id: $0.entries[1].id) } },
        ] as [(ScreenshotsScreenModel) -> Void] {
            for load in [ScreenshotImageLoad.image(png: Data([9]), width: 1, height: 1), .unreadable] {
                let screen = makeScreen()
                access.setPNG(load)
                access.holdPNGs()
                screen.perform(command: "paste")
                await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
                moveOn(screen)
                #expect(screen.notice == nil || screen.notice?.contains("Loading") == false)
                access.releasePNGs()
                await screen.settled()
                #expect(nothingHappened && screen.notice?.hasPrefix("Cut and Run could not") != true)
            }
        }
    }

    @Test func aScreenshotThatLeftTheListIsNotPasted() async {
        turnOn()
        let screen = makeScreen()
        access.holdPNGs()
        screen.perform(command: "paste")
        await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
        _ = store.apply([file(1), file(2)], placeholders: 0)
        access.releasePNGs()
        await screen.settled()
        #expect(nothingHappened)
        // The next action is not blocked.
        await run("copy", on: screen)
        #expect(clipboard.writes == [image] && access.loaded.last == "2.png")
    }

    @Test func anActionAfterADroppedOneRuns() async {
        turnOn()
        let screen = makeScreen()
        access.holdPNGs()
        screen.perform(command: "paste")
        await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
        screen.moveSelection(by: 1)
        screen.perform(command: "copy")
        await ScreenshotFixture.wait(until: { access.heldPNGs == 2 })
        access.releasePNGs()
        await screen.settled()
        #expect(clipboard.writes == [image] && paster.pasted.isEmpty && calls.dismissals == 1)
    }

    @Test func copyInsteadSwapsTheKeys() {
        turnOn()
        pasteSettings.copyInstead = true
        let screen = makeScreen()
        #expect(Array(actionIDs(screen).prefix(2)) == ["copy", "paste"])
        #expect(screen.alternateAction?.title == "Paste" && screen.notice == PasteSettings.copyNotice)
    }

    @Test func withoutATargetThereIsOnlyCopy() async {
        turnOn()
        permission.isGranted = false
        let screen = makeScreen(hasTarget: false)
        #expect(actionIDs(screen) == ["copy", "open", "reveal", "open-settings"] && screen.alternateAction == nil)
        #expect(screen.notice == "No app to paste into, so Return copies.")
        await run("paste", on: screen)
        #expect(nothingHappened && access.checkedNow.isEmpty)
    }

    // MARK: The check

    @Test func everyActionSaysWhyItDidNothing() async {
        let changed = ScreenshotFileCheck.file(file(1, size: 11))
        turnOn(1)
        read(1, text: "words", payloads: ["https://example.com/a"])
        for (command, done) in [
            ("paste", "pasted"), ("copy", "copied"), ("copy-text", "copied"), ("copy-code:0", "copied"),
            ("open", "opened"), ("open-code:0", "opened"), ("reveal", "shown"),
        ] {
            for (check, notice, looksAgain) in [
                (ScreenshotFileCheck.missing, "The screenshot you chose is no longer in the folder, so nothing was \(done).", true),
                (.notDownloaded, "This screenshot is now only in the cloud, so nothing was \(done). Download it in Finder first.", false),
                (.unreadable, "Cut and Run could not read this screenshot, so nothing was \(done).", false),
                (changed, "This screenshot changed on disk, so nothing was \(done). Try again in a moment.", true),
            ] {
                let screen = makeScreen()
                let looks = calls.looks
                access.setCheck(check, named: "1.png")
                await run(command, on: screen)
                #expect(screen.notice == notice && nothingHappened && access.loaded.isEmpty)
                #expect(calls.looks == looks + (looksAgain ? 1 : 0))
                screen.query = "1"
                #expect(screen.notice == nil)
            }
        }
    }

    @Test func theFileIsCheckedAgainAfterTheLoad() async {
        turnOn(1)
        for check in [ScreenshotFileCheck.missing, .notDownloaded, .unreadable, .file(file(1, size: 11))] {
            for command in ["paste", "copy"] {
                let screen = makeScreen()
                access.setCheck(nil, named: "1.png")
                access.holdPNGs()
                screen.perform(command: command)
                await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
                access.setCheck(check, named: "1.png")
                access.releasePNGs()
                await screen.settled()
                #expect(nothingHappened && screen.notice?.contains("so nothing was") == true)
            }
        }
    }

    /// The look that follows takes the row away, and the user must still read why nothing was pasted.
    @Test func theReasonOutlastsTheRowOfAMissingScreenshot() async throws {
        turnOn(2)
        let screen = makeScreen()
        let gone = try #require(screen.selectedEntry)
        access.setCheck(.missing, named: gone.name)
        await run("paste", on: screen)
        let reason = "The screenshot you chose is no longer in the folder, so nothing was pasted."
        #expect(screen.notice == reason)
        _ = store.apply([file(gone.name == "1.png" ? 2 : 1)], placeholders: 0)
        #expect(screen.selectedEntry != nil && screen.selectedEntry?.id != gone.id && screen.notice == reason)
        #expect(nothingHappened)
        screen.moveSelection(by: 1)
        #expect(screen.notice == nil)
    }

    @Test func aLoadThatFailsSaysWhy() async {
        turnOn(1)
        for (load, notice, looksAgain) in [
            (ScreenshotImageLoad.missing, "The screenshot you chose is no longer in the folder, so nothing was pasted.", true),
            (.notDownloaded, "This screenshot is now only in the cloud, so nothing was pasted. Download it in Finder first.", false),
            (.unreadable, "Cut and Run could not read this screenshot, so nothing was pasted.", false),
            (.tooLarge, "This screenshot is too large to paste or copy: over 50 MB or 48 megapixels. Cmd O opens it.", false),
        ] {
            // Without Accessibility there is no prompt either.
            for granted in [true, false] {
                permission.isGranted = granted
                access.setPNG(load)
                let screen = makeScreen()
                let looks = calls.looks
                await run("paste", on: screen)
                #expect(screen.notice == notice && nothingHappened && calls.looks == looks + (looksAgain ? 1 : 0))
            }
        }
    }

    // MARK: Without Accessibility

    @Test func thePromptComesAfterTheLoadAndCopiesThatImage() async throws {
        turnOn()
        permission.isGranted = false
        let screen = makeScreen()
        #expect(actionIDs(screen).last == "allow-paste")
        access.holdPNGs()
        screen.perform(command: "paste")
        await ScreenshotFixture.wait(until: { access.heldPNGs == 1 })
        #expect(calls.asks == 0)
        screen.copySelection()
        access.releasePNGs()
        await screen.settled()
        #expect(calls.asks == 1 && clipboard.writes.isEmpty && paster.pasted.isEmpty && calls.dismissals == 0)

        let cancels = LauncherModelTests.Counter()
        func prompt() throws -> PasteAccessScreenModel {
            try #require(PasteAccessScreenModel.make(source: screen, permission: permission, settings: pasteSettings) {
                cancels.count += 1
            })
        }
        try prompt().perform(command: PasteAccessCommand.cancel)
        #expect(cancels.count == 1 && clipboard.writes.isEmpty && !pasteSettings.copyInstead)
        access.setPNG(.unreadable)
        try prompt().perform(command: PasteAccessCommand.useCopy)
        #expect(clipboard.writes == [image] && pasteSettings.copyInstead && access.loaded.count == 1)

        screen.moveSelection(by: 1)
        screen.copySelection()
        #expect(clipboard.writes.count == 1)
        screen.perform(command: "allow-paste")
        #expect(permission.settingsOpens == 1)
    }

    // MARK: Text, codes, Open and Reveal

    @Test func actionsForTextAndCodes() async {
        turnOn(2)
        read(2, text: "two words", payloads: [
            "https://example.com/a", "plain", "WIFI:T:WPA;S:Home;P:secret;;", "https://user@example.com/",
        ])
        read(1, payloads: ["only"])
        let screen = makeScreen()
        #expect(actionIDs(screen) == [
            "paste", "copy", "copy-text", "copy-code:0", "open-code:0", "copy-code:1", "copy-code:3", "open", "reveal",
            "open-settings",
        ])
        #expect(screen.selectedResult?.actions.map(\.title) == [
            "Paste to Safari", "Copy to Clipboard", "Copy Text", "Copy QR Code 1 Text",
            "Open Link to example.com (QR Code 1)", "Copy QR Code 2 Text", "Copy QR Code 4 Text", "Open Screenshot",
            "Reveal in Finder", "Open Screenshot Settings",
        ])
        #expect(screen.selectedResult?.actions.dropLast().allSatisfy { $0.effect == .screenCommand($0.id) } == true)
        #expect(screen.shortcuts.map(\.key) == ["t", "o", "f"] && screen.shortcuts.map(\.showsHint) == [true, false, false])
        #expect(!screen.showsAlternateHint)

        await run("copy-text", on: screen)
        await run("copy-code:1", on: screen)
        #expect(clipboard.writes == [.text("two words"), .text("plain")] && calls.dismissals == 2)
        for command in ["copy-code:2", "open-code:1", "open-code:3", "copy-code:9", "copy-code:x"] {
            await run(command, on: screen)
        }
        #expect(clipboard.writes.count == 2 && calls.opened.isEmpty && calls.dismissals == 2)
        await run("open-code:0", on: screen)
        #expect(calls.opened.map(\.absoluteString) == ["https://example.com/a"] && calls.dismissals == 3)
        #expect(access.loaded.isEmpty)

        screen.moveSelection(by: 1)
        #expect(actionIDs(screen) == ["paste", "copy", "copy-code:0", "open", "reveal", "open-settings"])
        #expect(screen.selectedResult?.actions[2].title == "Copy QR Code Text")
        #expect(screen.shortcuts.map(\.key) == ["o", "f"] && screen.showsAlternateHint)
        await run("copy-text", on: screen)
        #expect(clipboard.writes.count == 2)
    }

    @Test func openAndRevealTakeTheUsersOwnFile() async {
        turnOn(1)
        let screen = makeScreen()
        let url = fixture.folder.appendingPathComponent("1.png")
        await run("open", on: screen)
        #expect(calls.opened.map(\.path) == [url.path] && calls.dismissals == 1)
        await run("reveal", on: screen)
        #expect(calls.revealed.map(\.path) == [url.path] && calls.dismissals == 2)
        #expect(access.loaded.isEmpty && clipboard.writes.isEmpty)
    }

    // MARK: Preview

    @Test func previewTextNotesAndRequests() throws {
        turnOn(2)
        read(1, text: "words", payloads: nil)
        let screen = makeScreen()
        let unread = try #require(screen.selectedEntry)
        #expect(screen.previewText(for: unread) == nil && screen.previewNote(for: unread) == "Reading text and QR codes…")
        screen.requestRead(for: unread)
        screen.moveSelection(by: 1)
        let entry = try #require(screen.selectedEntry)
        #expect(screen.previewText(for: entry) == "words\n\nCut and Run could not check this image for QR codes.")
        screen.requestRead(for: entry)
        #expect(calls.reads == [unread.id])

        var pages: [Int] = []
        screen.onScrollPreview = { pages.append($0) }
        #expect(screen.scrollPreview(pages: 1) && pages == [1])
    }

    @Test func labels() {
        #expect(ScreenshotsScreenModel.rowLabel(title: "a.png", time: "08:00") == "a.png, 08:00")
        #expect(ScreenshotsScreenModel.pictureLabel(name: "a.png", .shown) == "Preview of a.png")
        #expect(ScreenshotsScreenModel.pictureLabel(name: "a.png", .loading) == "Loading the preview of a.png")
        #expect(ScreenshotsScreenModel.pictureLabel(name: "a.png", .unavailable) == "No preview of a.png")
    }

    @Test func theScreenLoadsPicturesThroughItsFolder() async throws {
        turnOn(1)
        let screen = makeScreen()
        let entry = try #require(screen.selectedEntry), url = try #require(screen.url(for: entry))
        #expect(await screen.thumbnails.picture(of: entry, at: url, .row) == nil)
        #expect(await screen.thumbnails.picture(of: entry, at: url, .preview) == nil)
        #expect(access.thumbnails == ["1.png 64", "1.png 1024"])
    }
}

@MainActor
struct ScreenshotThumbnailsTests {
    /// Gives a picture for every name but "bad.png", after `release()` while it holds.
    final class StubLoad: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        private var holds = false
        private var held: [CheckedContinuation<Void, Never>] = []

        var calls: [String] { lock.withLock { names } }
        func hold() { lock.withLock { holds = true } }

        func release() {
            let waiting = lock.withLock {
                defer { held = [] }
                holds = false
                return held
            }
            waiting.forEach { $0.resume() }
        }

        func load(_ url: URL, _ maxPixel: Int) async -> ScreenshotPicture? {
            lock.withLock { names.append("\(url.lastPathComponent) \(maxPixel)") }
            await withCheckedContinuation { continuation in
                let goesOn = lock.withLock {
                    if holds { held.append(continuation) }
                    return !holds
                }
                if goesOn { continuation.resume() }
            }
            guard url.lastPathComponent != "bad.png" else { return nil }
            let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            return context?.makeImage().map(ScreenshotPicture.init)
        }
    }

    let load = StubLoad()
    let thumbnails: ScreenshotThumbnails

    init() {
        let load = self.load
        thumbnails = ScreenshotThumbnails { await load.load($0, $1) }
    }

    private func entry(_ name: String, size: Int = 10) -> ScreenshotEntry {
        var index = ScreenshotIndex()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        _ = index.merge([ScreenshotFile(name: name, inode: 1, size: size, created: date, modified: date)])
        return index.entries[0]
    }

    private func picture(_ entry: ScreenshotEntry, _ size: ScreenshotThumbnails.Size = .row) async -> ScreenshotPicture? {
        await thumbnails.picture(of: entry, at: URL(fileURLWithPath: "/Shots/\(entry.name)"), size)
    }

    /// A request in a task of its own, waiting when this returns.
    private func ask(_ entry: ScreenshotEntry, _ size: ScreenshotThumbnails.Size = .row) async -> Task<Bool, Never> {
        let started = LauncherModelTests.Counter()
        let task = Task {
            started.count += 1
            return await picture(entry, size) != nil
        }
        await ScreenshotFixture.wait(until: { started.count == 1 })
        return task
    }

    @Test func eachPictureIsLoadedOnce() async {
        let a = entry("a.png"), bad = entry("bad.png")
        #expect(await picture(a) != nil)
        #expect(await picture(a) != nil)
        #expect(await picture(a, .preview) != nil)
        #expect(await picture(bad) == nil)
        #expect(await picture(bad) == nil)
        #expect(load.calls == ["a.png 64", "a.png 1024", "bad.png 64"])

        // The same screenshot with another file.
        var changed = a
        changed.size += 1
        #expect(await picture(changed) != nil)
        changed.inode += 1
        #expect(await picture(changed) != nil)
        changed.modified += 1
        #expect(await picture(changed) != nil)
        #expect(load.calls.count == 6)
    }

    @Test func theLeastRecentlyUsedPictureGoes() async {
        let entries = (0...ScreenshotThumbnails.previewLimit).map { entry("\($0).png") }
        for entry in entries.dropLast() { _ = await picture(entry, .preview) }
        _ = await picture(entries[0], .preview)
        _ = await picture(entries[entries.count - 1], .preview)
        let count = load.calls.count
        #expect(count == entries.count)
        _ = await picture(entries[0], .preview)
        #expect(load.calls.count == count)
        _ = await picture(entries[1], .preview)
        #expect(load.calls.count == count + 1)

        let rows = (0...ScreenshotThumbnails.rowLimit).map { entry("row\($0).png") }
        for entry in rows { _ = await picture(entry) }
        _ = await picture(rows[1])
        #expect(load.calls.count == count + 1 + rows.count)
        _ = await picture(rows[0])
        #expect(load.calls.count == count + 2 + rows.count)
    }

    @Test func aPreviewGoesFirstThenTheNewestRow() async {
        load.hold()
        let first = await ask(entry("first.png"))
        await ScreenshotFixture.wait(until: { load.calls.count == 1 })
        let twice = entry("c.png")
        let others = [
            await ask(entry("a.png")), await ask(entry("p.png"), .preview), await ask(twice), await ask(twice),
        ]
        let cancelled = await ask(entry("b.png"))
        #expect(load.calls.count == 1)
        cancelled.cancel()
        load.release()
        #expect(await first.value)
        for task in others { #expect(await task.value) }
        #expect(await cancelled.value == false)
        #expect(load.calls == ["first.png 64", "p.png 1024", "c.png 64", "a.png 64"])
    }

    @Test func droppingForgetsEverything() async {
        let a = entry("a.png"), b = entry("b.png")
        load.hold()
        let running = await ask(a), waiting = await ask(b)
        await ScreenshotFixture.wait(until: { load.calls.count == 1 })
        thumbnails.drop()
        #expect(await waiting.value == false)
        load.release()
        #expect(await running.value == false)
        #expect(load.calls == ["a.png 64"])
        // Not kept.
        #expect(await picture(a) != nil)
        thumbnails.drop()
        #expect(await picture(a) != nil)
        #expect(load.calls.count == 3)
    }
}
