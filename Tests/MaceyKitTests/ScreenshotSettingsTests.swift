import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ScreenshotSettingsTests {
    let fixture = ScreenshotFixture()
    let access = StubScreenshotFolder()
    let opens = LauncherModelTests.Counter()
    let store: ScreenshotStore
    let scanner: ScreenshotScanner
    let model: ScreenshotSettingsModel

    init() {
        // Saving is not tested here: its delay never ends.
        store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in
            try? await Task.sleep(for: .seconds(600))
        })
        scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        )
        let opens = self.opens
        model = ScreenshotSettingsModel(scanner: scanner, openFilesAndFolders: { opens.count += 1 })
    }

    private func file(_ number: Int) -> ScreenshotFile { ScreenshotFixture.file(number) }

    private func turnOn(_ listing: ScreenshotListing = .files([], placeholders: 0)) async {
        access.setListing(listing)
        model.setEnabled(true)
        await scanner.settled()
    }

    /// Returns when the model knows that its look ended.
    private func looked() async {
        await ScreenshotFixture.wait(until: { !model.isLooking })
    }

    private func value(_ label: String) -> String? { model.details.first { $0.label == label }?.value }

    // MARK: The switch

    @Test func offByDefault() async {
        #expect(!model.isEnabled && model.words == nil && model.remedies.isEmpty && model.details.isEmpty)
        #expect(model.notice == nil && !model.isLooking)
        model.reload()
        model.setEnabled(false)
        await scanner.settled()
        #expect(access.listed.isEmpty && model.notice == nil && !model.isLooking)
    }

    @Test func whileMacOSAsksTheWordsSaySo() async {
        access.setListing(.denied)
        let hold = access.holdListings()
        model.setEnabled(true)
        await ScreenshotFixture.wait(until: { access.listed.count == 1 })
        #expect(model.isEnabled && store.status == .looking && model.remedies.isEmpty)
        #expect(model.words == ScreenshotStatus.looking.words(folder: store.folder))
        #expect(model.words?.title == "Looking in /Users/someone/Desktop…")
        hold.signal()
        await scanner.settled()
        #expect(model.isEnabled && model.words == ScreenshotStatus.denied.words(folder: store.folder))
        #expect(model.remedies == [.openFilesAndFolders, .lookAgain])
        model.perform(.openFilesAndFolders)
        #expect(opens.count == 1 && access.listed.count == 1)

        // Allowed in System Settings meanwhile.
        access.setFiles([file(1)])
        access.stopHolding()
        model.perform(.lookAgain)
        #expect(model.isLooking && model.words == ScreenshotStatus.looking.words(folder: store.folder))
        await looked()
        #expect(store.status == .ready && model.remedies == [.lookAgain])
        #expect(model.words == ScreenshotStateWords(title: "Searching /Users/someone/Desktop", detail: ""))
        // Nothing is asked in this state, so the words stay.
        model.perform(.lookAgain)
        #expect(model.isLooking && model.words?.title == "Searching /Users/someone/Desktop")
        await looked()
        #expect(access.listed.count == 3)
    }

    @Test func turningOffDeletesAndSaysSo() async throws {
        await turnOn()
        try fixture.put(Data("index".utf8))
        let parent = fixture.fileURL.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent)
        model.setEnabled(false)
        #expect(model.isEnabled && fixture.hasFile)
        #expect(model.notice == "The index could not be deleted, so searching stays on. "
            + "Check the Cut and Run folder in Application Support, then try again.")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent)
        model.setEnabled(false)
        #expect(!model.isEnabled && !fixture.hasFile && model.words == nil)
        #expect(model.notice == "Searching is off and the index was deleted.")
        model.setEnabled(true)
        #expect(model.notice == nil)
        model.setEnabled(false)
        model.reload()
        #expect(model.notice == nil)
    }

    // MARK: Coming back to the window

    @Test(arguments: [ScreenshotListing.denied, .missing, .unreadable])
    func comingBackLooksAgain(failure: ScreenshotListing) async {
        await turnOn(failure)
        #expect(store.status != .ready)
        access.setFiles([file(1)])
        model.reload()
        #expect(model.isLooking && model.words == ScreenshotStatus.looking.words(folder: store.folder))
        await looked()
        #expect(store.status == .ready && access.listed.count == 2)
        model.reload()
        #expect(!model.isLooking)
        await scanner.settled()
        #expect(access.listed.count == 2)
    }

    @Test func comingBackReadsAFolderForTheFirstTime() async {
        await turnOn(.missing)
        access.setFiles([file(1)])
        scanner.look()
        await scanner.settled()
        #expect(store.status == .waitsForSettings && model.remedies == [.lookAgain])
        model.reload()
        #expect(model.words == ScreenshotStatus.looking.words(folder: store.folder))
        await looked()
        #expect(store.status == .ready)
    }

    @Test func aMovedFolderIsFollowedOnlyOnAClick() async {
        await turnOn()
        access.setLocation("/Volumes/Shots")
        scanner.look()
        await scanner.settled()
        let folder = URL(fileURLWithPath: "/Volumes/Shots", isDirectory: true)
        #expect(store.status == .moved(to: folder) && model.remedies == [.follow(folder)])
        #expect(model.title(of: .follow(folder)) == "Search /Volumes/Shots")
        model.reload()
        await looked()
        #expect(store.status == .moved(to: folder) && access.listed.count == 1)
        model.perform(.follow(folder))
        await scanner.settled()
        #expect(store.status == .ready && access.listed.last == "/Volumes/Shots")
    }

    @Test func aFolderSetBackNeedsNoClick() async {
        await turnOn()
        access.setLocation("/Volumes/Shots")
        scanner.look()
        await scanner.settled()
        access.setLocation(nil)
        model.reload()
        #expect(model.isLooking)
        await looked()
        #expect(store.status == .ready && store.folder?.path == "/Users/someone/Desktop")
    }

    // MARK: Details

    @Test func countsAreShownWhenThereIsSomethingToCount() async throws {
        await turnOn(.files([file(1), file(2)], placeholders: 0))
        #expect(model.details.map(\.label) == ["Folder", "Screenshots found", "Read", "Waiting to be read", "Space used"])
        #expect(value("Folder") == "/Users/someone/Desktop" && value("Screenshots found") == "2" && value("Read") == "0")
        #expect(value("Waiting to be read") == "2" && value("Space used") == "Nothing saved yet")
        for (reason, words) in [
            (ScreenshotReadWait.Reason.launchDelay, "2, from a minute after launch"),
            (.battery, "2, older ones wait: this Mac is on battery"),
            (.lowPowerMode, "2, older ones wait: Low Power Mode is on"),
        ] {
            store.readWait = ScreenshotReadWait(count: 2, reason: reason)
            #expect(value("Waiting to be read") == words)
        }

        // Nothing about reading when the folder cannot be read, though the reason is still there.
        access.setListing(.unreadable)
        scanner.look()
        await scanner.settled()
        #expect(store.readWait != nil && model.details.map(\.label) == ["Folder", "Space used"])
    }

    @Test func readLeavesOutWhatFailedAndWhatIsOverTheLimit() throws {
        let files = (1...120).map { ScreenshotFixture.file($0) }
        var index = ScreenshotIndex()
        _ = index.merge(files)
        for file in files {
            let id = try #require(index.entries.first { $0.name == file.name }?.id)
            _ = index.setRead(id: id, file: file, text: file.inode > 117 ? nil : "a", payloads: [])
        }
        // No test fills 25 MB: the mark is set in the saved form.
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(index)) as? [String: Any])
        var entries = try #require(saved["entries"] as? [[String: Any]])
        for place in entries.indices.suffix(40) {
            entries[place]["text"] = nil
            entries[place]["codes"] = nil
            entries[place]["overLimit"] = true
        }
        saved["entries"] = entries
        let data = try JSONSerialization.data(withJSONObject: saved)
        try fixture.put(data)
        fixture.setOn()
        let store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults)
        let model = ScreenshotSettingsModel(scanner: ScreenshotScanner(store: store, access: access))
        #expect(model.details.map(\.label) == ["Folder", "Space used"])
        store.status = .ready
        func value(_ label: String) -> String? { model.details.first { $0.label == label }?.value }
        #expect(value("Screenshots found") == "120" && value("Read") == "77" && value("Waiting to be read") == nil)
        #expect(value("Text or codes could not be read") == "3" && value("Found by name only") == "40")
        #expect(value("Space used") == ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
    }

    @Test func whatIsLeftOutIsCounted() async {
        await turnOn(.files((1...5_001).map(file), placeholders: 1))
        #expect(value("Screenshots found") == "5,000" && value("Left out") == "1 older than the newest 5,000")
        #expect(value("Only in the cloud") == "1 image, left out")
        access.setListing(.files([], placeholders: 1_200))
        model.perform(.lookAgain)
        await looked()
        #expect(value("Only in the cloud") == "1,200 images, left out" && value("Left out") == nil)
    }

    @Test func aFailedSaveIsShown() async {
        let store = ScreenshotStore(
            fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in },
            write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        store.turnOn(folder: fixture.folder)
        let model = ScreenshotSettingsModel(scanner: ScreenshotScanner(store: store, access: access))
        #expect(!model.details.contains { $0.label == "Not saved" })
        _ = store.apply([file(1)], placeholders: 0)
        await store.saved()
        #expect(model.details.last == ClipDetail(
            label: "Not saved", value: "The index could not be saved. It is tried again at the next change."
        ))
    }

    // MARK: Words

    @Test func everyStatusHasItsWords() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = home.appendingPathComponent("Desktop", isDirectory: true)
        let new = home.appendingPathComponent("Shots", isDirectory: true)
        func words(_ status: ScreenshotStatus) -> ScreenshotStateWords { status.words(folder: folder) }
        for (status, title, part) in [
            (ScreenshotStatus.off, "Searching screenshots is off", "where macOS may ask for access to the folder."),
            (.looking, "Looking in ~/Desktop…", "choose Allow."),
            (.ready, "Searching ~/Desktop", ""),
            (.denied, "macOS does not let Cut and Run read ~/Desktop", "it looks again on its own."),
            (.folderMissing, "Cut and Run cannot find the folder ~/Desktop", "macOS may be blocking Cut and Run"),
            (.unreadable, "Cut and Run cannot read ~/Desktop", "choose Look Again."),
            (.moved(to: new), "macOS now saves screenshots to ~/Shots", "Choose Search ~/Shots in Settings > Screenshots"),
            (.waitsForSettings, "Cut and Run has not read ~/Desktop yet", "only from Settings > Screenshots"),
            (.indexUnreadable, "The screenshot index cannot be read", "Turn searching off to delete it"),
        ] {
            #expect(words(status).title == title)
            #expect(part.isEmpty ? words(status).detail.isEmpty : words(status).detail.contains(part), "\(status)")
        }
        #expect(words(.moved(to: new)).detail.contains("allowed to search ~/Desktop"))
    }

    @Test func remediesFitTheStatus() {
        store.turnOn(folder: fixture.folder)
        let new = URL(fileURLWithPath: "/Volumes/Shots", isDirectory: true)
        for (status, remedies) in [
            (ScreenshotStatus.off, []), (.looking, []), (.indexUnreadable, []), (.ready, [.lookAgain]),
            (.unreadable, [.lookAgain]), (.waitsForSettings, [.lookAgain]), (.denied, [.openFilesAndFolders, .lookAgain]),
            (.folderMissing, [.openFilesAndFolders, .lookAgain]), (.moved(to: new), [.follow(new)]),
        ] as [(ScreenshotStatus, [ScreenshotRemedy])] {
            store.status = status
            #expect(model.remedies == remedies)
        }
        #expect(model.title(of: .lookAgain) == "Look Again" && model.title(of: .openFilesAndFolders) == "Open Files & Folders")
        #expect(ScreenshotSettingsModel.filesAndFoldersURL.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    }
}
