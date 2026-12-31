import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

/// A temp folder for the index file and the settings of one test.
struct ScreenshotFixture {
    let directory: URL
    let fileURL: URL
    let defaults: UserDefaults
    let folder = URL(fileURLWithPath: "/Users/someone/Shots", isDirectory: true)

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaceyShots-\(UUID().uuidString)", isDirectory: true)
        fileURL = directory.appendingPathComponent("Screenshots/index.json")
        defaults = UserDefaults(suiteName: "MaceyShots-\(UUID().uuidString)")!
    }

    var hasFile: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    func put(_ data: Data) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL)
    }

    func savedIndex() throws -> ScreenshotIndex {
        try JSONDecoder().decode(ScreenshotIndex.self, from: Data(contentsOf: fileURL))
    }

    /// Makes the next store come up on.
    @MainActor
    func setOn() {
        defaults.set(true, forKey: ScreenshotStore.enabledKey)
        defaults.set(folder.path, forKey: ScreenshotStore.folderKey)
    }

    /// The higher the number, the newer the file.
    static func file(_ number: Int, size: Int = 10) -> ScreenshotFile {
        let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(number))
        return ScreenshotFile(name: "\(number).png", inode: UInt64(number), size: size, created: date, modified: date)
    }

    /// Lets other tasks run until `condition` holds.
    @MainActor
    static func wait(until condition: () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
        let deadline = Date() + 60
        while !condition() {
            guard Date() < deadline else {
                Issue.record("nothing happened", sourceLocation: location)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
struct ScreenshotStoreTests {
    /// Writes to disk, after `release()` while `holds` is true.
    @MainActor
    final class StubWrite {
        private(set) var calls = 0
        private(set) var running = 0
        private(set) var mostRunning = 0
        var holds = false
        var fails = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func write(_ data: Data, _ url: URL) async throws {
            calls += 1
            running += 1
            mostRunning = max(mostRunning, running)
            defer { running -= 1 }
            if holds { await withCheckedContinuation { held.append($0) } }
            if fails { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }

        /// Ends the held writes. `holds` stays as it is.
        func release() {
            let waiting = held
            held = []
            waiting.forEach { $0.resume() }
        }
    }

    let fixture = ScreenshotFixture()
    let sleep = ImageTextReaderTests.StubSleep()
    let write = StubWrite()

    private func makeStore() -> ScreenshotStore {
        ScreenshotStore(
            fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { [sleep] in await sleep.sleep($0) },
            write: { [write] in try await write.write($0, $1) }
        )
    }

    private func file(_ number: Int, size: Int = 10) -> ScreenshotFile { ScreenshotFixture.file(number, size: size) }

    /// Lets the oldest running `saveDelay` pass.
    private func passDelay(waiting: Int = 1) async {
        await ScreenshotFixture.wait(until: { sleep.waiting == waiting })
        sleep.release()
    }

    // MARK: The setting

    @Test func offByDefault() async throws {
        let store = makeStore()
        #expect(!store.isEnabled && store.folder == nil && store.status == .off && store.index.entries.isEmpty)
        #expect(store.apply([file(1)], placeholders: 1).isEmpty)
        #expect(!store.setRead(id: UUID(), file: file(1), text: "a", payloads: []))
        store.setFolder(fixture.folder)
        await store.saved()
        #expect(store.index.entries.isEmpty && store.folder == nil && store.status == .off && store.revision == 0)
        #expect(!fixture.hasFile && write.calls == 0 && sleep.durations.isEmpty)
    }

    @Test func aFileLeftBehindIsRemovedWithoutReadingWhileOff() throws {
        for data in [Data("garbage".utf8), try JSONEncoder().encode(ScreenshotIndex())] {
            try fixture.put(data)
            let store = makeStore()
            #expect(!fixture.hasFile && !store.isReadOnly && store.status == .off && store.revision == 0)
        }
    }

    @Test func turnedOnItComesBackAfterARelaunch() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        #expect(store.isEnabled && store.folder == fixture.folder && store.status == .looking)
        let fresh = store.apply([file(1), file(2)], placeholders: 3)
        #expect(fresh == store.index.entries.map(\.id) && store.placeholders == 3 && store.leftOut == 0)
        #expect(store.setRead(id: fresh[0], file: file(2), text: "harbour", payloads: []))
        #expect(store.revision == 2)
        #expect(store.url(for: store.index.entries[0])?.path == "/Users/someone/Shots/2.png")
        await passDelay()
        await store.saved()
        #expect(sleep.durations == [ScreenshotStore.saveDelay])

        let next = makeStore()
        #expect(next.isEnabled && next.folder?.path == fixture.folder.path && next.status == .looking)
        #expect(next.index == store.index && next.index.entries[0].text == "harbour")
        #expect(next.apply([file(1), file(2)], placeholders: 0).isEmpty)
        #expect(sleep.durations.count == 1)
    }

    @Test func aNewFolderKeepsTheIndex() {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        _ = store.apply([file(1)], placeholders: 0)
        store.status = .ready
        let index = store.index
        let other = URL(fileURLWithPath: "/Users/someone/Other", isDirectory: true)
        store.setFolder(other)
        #expect(store.index == index && store.folder == other && store.status == .looking)
        #expect(fixture.defaults.string(forKey: ScreenshotStore.folderKey) == other.path)
    }

    // MARK: Read-only

    @Test func anIndexThatCannotBeUsedKeepsItsBytes() async throws {
        fixture.setOn()
        var newer = ScreenshotIndex()
        newer.version = ScreenshotIndex.currentVersion + 1
        for data in [Data("garbage".utf8), try JSONEncoder().encode(newer)] {
            try fixture.put(data)
            let store = makeStore()
            #expect(store.isEnabled && store.isReadOnly && store.status == .indexUnreadable && store.index.entries.isEmpty)
            #expect(store.apply([file(1)], placeholders: 0).isEmpty && store.index.entries.isEmpty)
            store.setFolder(fixture.folder)
            #expect(store.status == .indexUnreadable)
            await store.saved()
            #expect(try Data(contentsOf: fixture.fileURL) == data && write.calls == 0)

            #expect(store.turnOff())
            #expect(!fixture.hasFile && !store.isReadOnly && store.status == .off)
            fixture.setOn()
        }
    }

    @Test func aDanglingLinkIsReadOnly() throws {
        fixture.setOn()
        try fixture.put(Data())
        try FileManager.default.removeItem(at: fixture.fileURL)
        try FileManager.default.createSymbolicLink(at: fixture.fileURL, withDestinationURL: fixture.directory.appendingPathComponent("gone"))
        #expect(makeStore().status == .indexUnreadable)
    }

    // MARK: Saving

    @Test func manyChangesAreOneWrite() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        for count in 1...5 { _ = store.apply((1...count).map { file($0) }, placeholders: 0) }
        #expect(store.revision == 5 && write.calls == 0)
        await passDelay()
        await store.saved()
        #expect(write.calls == 1 && sleep.durations == [ScreenshotStore.saveDelay])
        #expect(try fixture.savedIndex() == store.index)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.fileURL.deletingLastPathComponent().path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
    }

    @Test func aWriteWaitsForTheOneBefore() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        write.holds = true
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await ScreenshotFixture.wait(until: { write.calls == 1 })
        _ = store.apply([file(1), file(2)], placeholders: 0)
        await passDelay()
        for _ in 0..<50 { await Task.yield() }
        #expect(write.calls == 1)
        write.release()
        await ScreenshotFixture.wait(until: { write.calls == 2 })
        write.holds = false
        write.release()
        await store.saved()
        #expect(write.mostRunning == 1 && write.calls == 2)
        #expect(try fixture.savedIndex() == store.index)
    }

    @Test func aFailedWriteIsTriedAgainAfterTheNextChange() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        write.fails = true
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await store.saved()
        #expect(store.saveFailed && !fixture.hasFile && sleep.waiting == 0)
        write.fails = false
        _ = store.apply([file(1), file(2)], placeholders: 0)
        await passDelay()
        await store.saved()
        #expect(!store.saveFailed && write.calls == 2)
        #expect(try fixture.savedIndex() == store.index)
    }

    /// The real `saveDelay`: the default wait once aborted the app when it ended.
    @Test func theDefaultDelaySaves() async throws {
        let store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults)
        store.turnOn(folder: fixture.folder)
        _ = store.apply([file(1)], placeholders: 0)
        await store.saved()
        #expect(try fixture.savedIndex() == store.index)
    }

    @Test func theSizeIsThatOfTheFile() async throws {
        func size() throws -> Int { try Data(contentsOf: fixture.fileURL).count }
        let store = makeStore()
        #expect(store.savedBytes == nil)
        store.turnOn(folder: fixture.folder)
        #expect(store.savedBytes == nil)
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await store.saved()
        let first = try size()
        #expect(store.savedBytes == first && makeStore().savedBytes == first)

        // A failed write leaves the file as it was.
        write.fails = true
        _ = store.apply([file(1), file(2)], placeholders: 0)
        await passDelay()
        await store.saved()
        #expect(store.saveFailed && store.savedBytes == first)
        #expect(store.turnOff() && store.savedBytes == nil)

        try fixture.put(Data("garbage".utf8))
        fixture.setOn()
        #expect(makeStore().savedBytes == 7)
    }

    @Test func anOutdatedWriteHasNoSize() async {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        write.holds = true
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await ScreenshotFixture.wait(until: { write.calls == 1 })
        #expect(store.turnOff())
        store.turnOn(folder: fixture.folder)
        write.release()
        await ScreenshotFixture.wait(until: { sleep.waiting == 1 })
        #expect(store.savedBytes == nil && !fixture.hasFile)
    }

    // MARK: Whether the folder was listed

    @Test func aListingIsRememberedWithTheFolder() {
        func saved() -> Bool { fixture.defaults.bool(forKey: ScreenshotStore.folderListedKey) }
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        #expect(!store.folderWasListed && !saved())
        // An empty folder was listed too.
        _ = store.apply([], placeholders: 0)
        #expect(store.folderWasListed && saved() && makeStore().folderWasListed)

        store.setFolder(URL(fileURLWithPath: "/Users/someone/Other", isDirectory: true))
        #expect(!store.folderWasListed && !saved() && !makeStore().folderWasListed)
        _ = store.apply([], placeholders: 0)
        store.turnOn(folder: fixture.folder)
        #expect(!store.folderWasListed && !saved())
        _ = store.apply([], placeholders: 0)
        #expect(store.turnOff() && !store.folderWasListed && !saved())

        // Not read while off.
        fixture.defaults.set(true, forKey: ScreenshotStore.folderListedKey)
        let off = makeStore()
        #expect(!off.folderWasListed)
        off.turnOn(folder: fixture.folder)
        #expect(!off.folderWasListed && !saved())
    }

    // MARK: Turning off

    @Test func turningOffForgetsEverything() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        _ = store.apply([file(1)], placeholders: 2)
        store.readWait = ScreenshotReadWait(count: 1, reason: .battery)
        await passDelay()
        await store.saved()
        #expect(fixture.hasFile)
        // A change that is not written yet.
        _ = store.apply([file(1), file(2)], placeholders: 2)
        await ScreenshotFixture.wait(until: { sleep.waiting == 1 })
        #expect(store.turnOff())
        #expect(!store.isEnabled && store.folder == nil && store.status == .off && store.readWait == nil)
        #expect(store.index.entries.isEmpty && store.placeholders == 0)
        #expect(fixture.defaults.object(forKey: ScreenshotStore.enabledKey) == nil)
        #expect(fixture.defaults.object(forKey: ScreenshotStore.folderKey) == nil)
        sleep.release()
        for _ in 0..<50 { await Task.yield() }
        await store.saved()
        #expect(!fixture.hasFile && write.calls == 1)
    }

    @Test func turningOffWorksWithoutAFile() {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        #expect(!fixture.hasFile)
        #expect(store.turnOff())
        #expect(!store.isEnabled)
    }

    @Test func nothingChangesWhenTheFileCannotBeRemoved() async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await store.saved()
        let index = store.index
        let parent = fixture.fileURL.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent)
        #expect(!store.turnOff())
        #expect(store.isEnabled && store.folder == fixture.folder && store.index == index && store.status == .looking)
        #expect(fixture.defaults.bool(forKey: ScreenshotStore.enabledKey))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent)
        #expect(store.turnOff())
        #expect(!fixture.hasFile)
    }

    @Test func offDuringAWriteLeavesNoFile() async {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        write.holds = true
        _ = store.apply([file(1)], placeholders: 0)
        await passDelay()
        await ScreenshotFixture.wait(until: { write.calls == 1 })
        #expect(store.turnOff())
        write.release()
        await store.saved()
        #expect(write.running == 0 && !fixture.hasFile && store.status == .off && sleep.waiting == 0)
    }

    @Test(arguments: [false, true])
    func offAndOnDuringAWriteEndsWithTheNewIndex(changedBefore: Bool) async throws {
        let store = makeStore()
        store.turnOn(folder: fixture.folder)
        let id = try #require(store.apply([file(1)], placeholders: 0).first)
        store.setRead(id: id, file: file(1), text: "old text", payloads: [])
        write.holds = true
        await passDelay()
        await ScreenshotFixture.wait(until: { write.calls == 1 })

        #expect(store.turnOff())
        store.turnOn(folder: fixture.folder)
        #expect(store.index.entries.isEmpty && store.status == .looking && !store.isReadOnly)
        // A change of the new index before or after the old write ends.
        if changedBefore {
            _ = store.apply([file(2)], placeholders: 0)
            await passDelay()
            for _ in 0..<50 { await Task.yield() }
            #expect(write.calls == 1 && !fixture.hasFile)
        }
        write.holds = false
        write.release()
        if !changedBefore {
            await ScreenshotFixture.wait(until: { sleep.waiting == 1 })
            #expect(!fixture.hasFile)
            _ = store.apply([file(2)], placeholders: 0)
        } else {
            await ScreenshotFixture.wait(until: { write.calls == 2 })
        }
        while sleep.waiting > 0 { sleep.release() }
        await store.saved()
        #expect(store.index.entries.map(\.name) == ["2.png"] && write.mostRunning == 1)
        #expect(try fixture.savedIndex() == store.index)
        #expect(!String(decoding: try Data(contentsOf: fixture.fileURL), as: UTF8.self).contains("old text"))
    }
}
