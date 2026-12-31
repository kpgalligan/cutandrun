import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ScreenshotReaderTests {
    @MainActor
    final class Power {
        var now = ImageReadingPower.battery
    }

    @MainActor
    final class Calls {
        var stale = 0
    }

    let fixture = ScreenshotFixture()
    let access = StubScreenshotFolder()
    let recognizer = ImageTextReaderTests.StubRecognizer()
    let sleep = ImageTextReaderTests.StubSleep()
    let power = Power()
    let calls = Calls()
    let gate = ImageReadGate()
    let store: ScreenshotStore
    let reader: ScreenshotReader

    init() {
        // Saving is not tested here: its delay never ends.
        store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in
            try? await Task.sleep(for: .seconds(600))
        })
        let sleep = self.sleep, power = self.power, calls = self.calls
        reader = ScreenshotReader(
            store: store, recognizer: recognizer, gate: gate, access: access, power: { power.now },
            sleep: { await sleep.sleep($0) }
        )
        reader.onStale = { calls.stale += 1 }
        store.turnOn(folder: fixture.folder)
    }

    private func file(_ number: Int, size: Int = 10) -> ScreenshotFile { ScreenshotFixture.file(number, size: size) }

    private func name(_ number: Int) -> String { "\(number).png" }

    private func entry(_ number: Int) -> ScreenshotEntry? {
        store.index.entries.first { $0.name == name(number) }
    }

    /// What the scanner does when a look finds `files`.
    private func look(_ files: [ScreenshotFile], areNew: Bool = false, forStaleOnly: Bool = false) {
        access.setFiles(files)
        merge(files, areNew: areNew, forStaleOnly: forStaleOnly)
    }

    /// A look whose files `file(at:)` does not give.
    private func merge(_ files: [ScreenshotFile], areNew: Bool = false, forStaleOnly: Bool = false) {
        let fresh = store.apply(files, placeholders: 0)
        store.status = .ready
        reader.looked(ScreenshotLook(fresh: fresh, areNew: areNew, forStaleOnly: forStaleOnly))
    }

    private func wait(until condition: () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
        await ScreenshotFixture.wait(until: condition, location)
    }

    /// Starts the reader and lets `launchDelay` pass.
    private func openBacklog() async {
        await reader.settled()
        // Screenshots that wait have asked for a retry, which is a second wait of the same length.
        let waits = store.readWait == nil ? 1 : 2
        reader.start()
        await wait(until: { sleep.waiting == waits })
        for _ in 0..<waits { sleep.release() }
        await wait(until: { reader.backlogOpen })
        await reader.settled()
    }

    // MARK: Order and power

    @Test func newScreenshotsAreReadOnBatteryNewestFirst() async {
        look([file(1)])
        await reader.settled()
        #expect(recognizer.files.isEmpty)
        recognizer.texts[name(3)] = " harbour "
        recognizer.payloads[name(3)] = ["code"]
        look([file(1), file(2), file(3)], areNew: true)
        await reader.settled()
        #expect(recognizer.files == [3, 2].map(name) && recognizer.codeFiles == recognizer.files)
        #expect(entry(3)?.textState == .found("harbour") && entry(3)?.codesState == .found([ImageCode(text: "code")]))
        #expect(entry(2)?.textState == .found("read") && entry(2)?.codesState == .noCodes && entry(1)?.isRead == false)
        // Once before and once after each read.
        #expect(access.checked == [3, 3, 2, 2].map(name) && calls.stale == 0)
    }

    @Test func theSelectedScreenshotGoesFirst() async throws {
        look([file(1), file(2)])
        recognizer.holds = true
        look([file(1), file(2), file(3), file(4)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        reader.read(selected: try #require(entry(2)?.id))
        reader.read(selected: try #require(entry(1)?.id))
        recognizer.release()
        await reader.settled()
        #expect(recognizer.files == [4, 1, 3].map(name) && entry(2)?.isRead == false)
        // Read or gone: nothing to do.
        reader.read(selected: try #require(entry(1)?.id))
        await reader.settled()
        reader.read(selected: UUID())
        await reader.settled()
        #expect(recognizer.files.count == 3 && calls.stale == 0)
    }

    @Test func olderScreenshotsAreReadOnPowerWithAPause() async {
        look([file(1), file(2), file(3)])
        power.now = .power
        await openBacklog()
        await wait(until: { store.index.unread.isEmpty })
        await reader.settled()
        #expect(recognizer.files == [3, 2, 1].map(name) && store.readWait == nil)
        #expect(sleep.durations.filter { $0 == ImageTextReader.pause }.count == 3)
    }

    @Test func aNewScreenshotEndsThePause() async {
        look([file(1), file(2)])
        power.now = .power
        sleep.holdsPause = true
        reader.start()
        await wait(until: { sleep.durations.contains(ImageTextReader.launchDelay) && sleep.durations.contains(ImageTextReader.retryDelay) })
        await wait(until: {
            if sleep.waiting > 0, !sleep.durations.contains(ImageTextReader.pause) { sleep.release() }
            return sleep.durations.contains(ImageTextReader.pause)
        })
        #expect(recognizer.files == [name(2)])
        look([file(1), file(2), file(3)], areNew: true)
        await wait(until: { sleep.durations.filter { $0 == ImageTextReader.pause }.count == 2 })
        #expect(recognizer.files == [2, 3].map(name))
    }

    // MARK: What waits

    @Test func whatWaitsIsCountedWithItsReason() async throws {
        look([file(1), file(2), file(3)])
        await reader.settled()
        #expect(store.readWait == ScreenshotReadWait(count: 3, reason: .launchDelay))
        reader.read(selected: try #require(entry(2)?.id))
        await reader.settled()
        #expect(store.readWait == ScreenshotReadWait(count: 2, reason: .launchDelay))

        // Both waits that began: the retry and the launch delay.
        reader.start()
        await wait(until: { sleep.waiting == 2 })
        sleep.release()
        sleep.release()
        await wait(until: { store.readWait?.reason == .battery })
        #expect(store.readWait?.count == 2)

        power.now = .lowPowerMode
        look([file(1), file(2)])
        await reader.settled()
        #expect(store.readWait == ScreenshotReadWait(count: 1, reason: .lowPowerMode))

        // On power again: the retry finds out.
        power.now = .power
        await wait(until: { sleep.waiting == 1 })
        #expect(sleep.durations.last == ImageTextReader.retryDelay)
        sleep.release()
        await wait(until: { store.index.unread.isEmpty })
        await reader.settled()
        #expect(store.readWait == nil)
    }

    @Test func nothingWaitsDuringARead() async throws {
        look([file(1), file(2)])
        await reader.settled()
        recognizer.holds = true
        reader.read(selected: try #require(entry(1)?.id))
        await wait(until: { recognizer.files.count == 1 })
        #expect(store.readWait == nil)
        recognizer.release()
        await reader.settled()
        #expect(store.readWait?.count == 1)
    }

    @Test func nothingIsReadUnlessTheStoreIsReady() async throws {
        look([file(1)])
        await reader.settled()
        let id = try #require(entry(1)?.id)
        power.now = .power
        for status in [ScreenshotStatus.looking, .denied, .folderMissing, .moved(to: fixture.folder)] {
            store.status = status
            reader.read(selected: id)
            await reader.settled()
            #expect(store.readWait == nil)
        }
        #expect(recognizer.codeFiles.isEmpty && access.checked.isEmpty)
        // The selection waited for the folder.
        power.now = .battery
        look([file(1)])
        await reader.settled()
        #expect(recognizer.files == [name(1)])
    }

    // MARK: Results that are dropped

    @Test func nothingIsStoredAfterTurningOff() async {
        recognizer.holds = true
        look([file(1), file(2)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        #expect(store.turnOff())
        recognizer.release()
        await reader.settled()
        #expect(store.index.entries.isEmpty && store.readWait == nil && calls.stale == 0)
        #expect(recognizer.files == [name(2)] && recognizer.codeFiles == [name(2)])
    }

    @Test func theTextIsNotReadWhenTheStoreGoesOffDuringTheCodes() async {
        recognizer.onCodes = { [store] _ in _ = store.turnOff() }
        look([file(1)], areNew: true)
        await reader.settled()
        #expect(recognizer.codeFiles == [name(1)] && recognizer.files.isEmpty)
    }

    @Test func aFileThatChangesDuringTheReadIsReadAgainAfterALook() async {
        recognizer.holds = true
        recognizer.texts[name(1)] = "old"
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        access.setFile(file(1, size: 11), named: name(1))
        recognizer.release()
        await reader.settled()
        #expect(calls.stale == 1 && entry(1)?.isRead == false && store.readWait == nil)

        recognizer.texts[name(1)] = "new"
        look([file(1, size: 11)], areNew: true, forStaleOnly: true)
        await reader.settled()
        #expect(calls.stale == 1 && entry(1)?.textState == .found("new") && recognizer.files.count == 2)
    }

    @Test func aFileThatGoesDuringTheReadIsDropped() async {
        recognizer.holds = true
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        access.setFile(nil, named: name(1))
        recognizer.release()
        await reader.settled()
        #expect(calls.stale == 1 && entry(1)?.isRead == false)
        look([], forStaleOnly: true)
        await reader.settled()
        #expect(store.index.entries.isEmpty && recognizer.files.count == 1)
    }

    @Test func anEntryThatGoesDuringTheReadIsDropped() async {
        recognizer.holds = true
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        look([], areNew: true)
        recognizer.release()
        await reader.settled()
        #expect(store.index.entries.isEmpty && calls.stale == 0)
    }

    /// The file was saved over and a look has seen it: the text of the old contents must not go to the new ones.
    @Test func aLookDuringTheReadMakesItStartAgain() async {
        recognizer.holds = true
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        look([file(1, size: 11)], areNew: true)
        recognizer.release()
        await reader.settled()
        #expect(recognizer.files.count == 2 && entry(1)?.isRead == true && calls.stale == 0)
    }

    @Test func aRenameDuringTheReadIsNotAFailure() async {
        recognizer.holds = true
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        recognizer.failing = [name(1)]
        var renamed = file(1)
        renamed.name = "renamed.png"
        look([renamed], areNew: true)
        recognizer.release()
        await reader.settled()
        #expect(store.index.entries.map(\.textState) == [.found("read")] && calls.stale == 0)
        #expect(recognizer.files == [name(1), "renamed.png"])
    }

    // MARK: Files that differ, and reads not repeated

    @Test func aFileThatKeepsDifferingCostsOneLook() async throws {
        access.setListing(.files([file(1), file(2)], placeholders: 0))
        access.setFile(file(1, size: 11), named: name(1))
        access.setFile(file(2), named: name(2))
        let scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true), sleep: { _ in }
        )
        access.setLocation(fixture.folder.path)
        let calls = self.calls, reader = self.reader
        scanner.onLook = { reader.looked($0) }
        reader.onStale = {
            calls.stale += 1
            scanner.lookForStale()
        }
        power.now = .power
        await openBacklog()
        scanner.start()
        await wait(until: { entry(2)?.isRead == true && calls.stale == 1 })
        await scanner.settled()
        await reader.settled()
        #expect(access.listed.count == 2 && calls.stale == 1 && store.readWait == nil)
        #expect(recognizer.codeFiles == [name(2)] && access.checked.filter { $0 == name(1) }.count == 1)

        // Selected or not, it waits for a look with another cause.
        reader.read(selected: try #require(entry(1)?.id))
        await reader.settled()
        #expect(calls.stale == 1)
        scanner.look()
        await wait(until: { calls.stale == 2 })
        await scanner.settled()
        await reader.settled()
        #expect(access.listed.count == 4 && calls.stale == 2)

        access.setFile(file(1), named: name(1))
        scanner.look()
        await wait(until: { entry(1)?.isRead == true })
        #expect(calls.stale == 2)
    }

    @Test func parkedScreenshotsAreNotCountedAsWaiting() async {
        access.setFile(file(1), named: name(1))
        merge([file(1), file(2)], areNew: true)
        await reader.settled()
        look([file(1), file(2), file(3)], forStaleOnly: true)
        await reader.settled()
        #expect(entry(1)?.isRead == true && entry(2)?.isRead == false && calls.stale == 1)
        #expect(store.readWait == ScreenshotReadWait(count: 1, reason: .launchDelay))
    }

    @Test func failedAndOverLimitScreenshotsAreNotReadTwice() async throws {
        recognizer.failing = [name(3)]
        let half = String(repeating: "x", count: ScreenshotIndex.textBudgetBytes / 2 + 1)
        recognizer.payloads = [name(1): [half], name(2): [half]]
        let files = [file(1), file(2), file(3)]
        look(files, areNew: true)
        await reader.settled()
        #expect(entry(3)?.textState == .unreadable && entry(3)?.codesState == .unreadable)
        #expect(entry(1)?.overLimit == true && entry(2)?.overLimit == nil)
        #expect(recognizer.codeFiles == [3, 2, 1].map(name) && recognizer.files == recognizer.codeFiles)

        power.now = .power
        await openBacklog()
        look(files)
        await reader.settled()
        for number in 1...3 {
            reader.read(selected: try #require(entry(number)?.id))
            await reader.settled()
        }
        #expect(recognizer.codeFiles.count == 3 && store.readWait == nil)
    }

    // MARK: The gate

    @Test func bothReadersShareOneTurn() async throws {
        let clips = ClipFixture()
        let clipStore = ClipboardStore(directory: clips.directory, defaults: clips.defaults)
        clipStore.isEnabled = true
        let clipReader = ImageTextReader(
            store: clipStore, recognizer: recognizer, gate: gate, onPower: { false }, sleep: { _ in }
        )
        clipStore.onUnreadImages = { clipReader.read(newCopy: $0) }
        recognizer.holds = true
        look([file(1), file(2)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        let png = ClipFixture.png()
        let clip = ClipFixture.sha(png) + ".png"
        clipStore.record(.image(png: png, width: 3, height: 2), source: nil, at: Date())
        for _ in 0..<50 { await Task.yield() }
        #expect(recognizer.files == [name(2)] && recognizer.codeFiles == [name(2)])
        recognizer.release()
        await clipReader.settled()
        await reader.settled()
        #expect(recognizer.codeFiles.sorted() == [name(1), name(2), clip].sorted())
        #expect(clipStore.unreadImageFiles.isEmpty && store.index.unread.isEmpty)
    }

    @Test func aClipThatGoesWhileItWaitsForItsTurnIsNotRead() async throws {
        let clips = ClipFixture()
        let clipStore = ClipboardStore(directory: clips.directory, defaults: clips.defaults)
        clipStore.isEnabled = true
        let clipReader = ImageTextReader(
            store: clipStore, recognizer: recognizer, gate: gate, onPower: { false }, sleep: { _ in }
        )
        clipStore.onUnreadImages = { clipReader.read(newCopy: $0) }
        recognizer.holds = true
        look([file(1)], areNew: true)
        await wait(until: { recognizer.files.count == 1 })
        clipStore.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: Date())
        for _ in 0..<50 { await Task.yield() }
        clipStore.isEnabled = false
        recognizer.release()
        await clipReader.settled()
        await reader.settled()
        #expect(recognizer.codeFiles == [name(1)] && recognizer.files == [name(1)])
    }

    @Test func theGateGoesByPriorityAndThenByOrder() async {
        let gate = ImageReadGate()
        let log = Log()
        let first = Task {
            await gate.run(.older) {
                await withCheckedContinuation { log.hold = $0 }
                log.names.append("first")
            }
        }
        await wait(until: { log.hold != nil })
        var tasks: [Task<Int, Never>] = []
        for (number, (name, priority)) in [
            ("older 1", ImageReadPriority.older), ("new 1", .new), ("selected", .selected), ("older 2", .older), ("new 2", .new),
        ].enumerated() {
            tasks.append(Task {
                log.asked += 1
                return await gate.run(priority) {
                    log.running += 1
                    #expect(log.running == 1)
                    await Task.yield()
                    log.names.append(name)
                    log.running -= 1
                    return number
                }
            })
            await wait(until: { log.asked == number + 1 })
        }
        log.hold?.resume()
        await first.value
        for (number, task) in tasks.enumerated() { #expect(await task.value == number) }
        #expect(log.names == ["first", "selected", "new 1", "new 2", "older 1", "older 2"])
        #expect(await gate.run(.older) { true })
    }

    @MainActor
    private final class Log {
        var names: [String] = []
        var asked = 0
        var running = 0
        var hold: CheckedContinuation<Void, Never>?
    }
}
