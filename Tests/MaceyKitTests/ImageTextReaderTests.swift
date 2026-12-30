import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct ImageTextReaderTests {
    /// Records the files it is asked to read. Gives `texts[file]`, or "read" when there is none, and
    /// `payloads[file]`, or no code.
    @MainActor
    final class StubRecognizer: TextRecognizing {
        private(set) var files: [String] = []
        private(set) var codeFiles: [String] = []
        var texts: [String: String] = [:]
        var payloads: [String: [String]] = [:]
        var failing: Set<String> = []
        /// Called with each file before its codes are given.
        var onCodes: ((String) -> Void)?
        /// While true every call waits for `release()`.
        var holds = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func text(inImageAt url: URL) async throws -> String {
            let file = url.lastPathComponent
            files.append(file)
            if holds { await withCheckedContinuation { held.append($0) } }
            if failing.contains(file) { throw CocoaError(.fileReadCorruptFile) }
            return texts[file] ?? "read"
        }

        func codes(inImageAt url: URL) async throws -> [String] {
            let file = url.lastPathComponent
            codeFiles.append(file)
            onCodes?(file)
            if failing.contains(file) { throw CocoaError(.fileReadCorruptFile) }
            return payloads[file] ?? []
        }

        func release() {
            holds = false
            let waiting = held
            held = []
            waiting.forEach { $0.resume() }
        }
    }

    /// Records every wait. The pause passes at once unless `holdsPause`; the launch and retry delays wait for
    /// `release()`.
    @MainActor
    final class StubSleep {
        private(set) var durations: [Duration] = []
        var holdsPause = false
        private var held: [CheckedContinuation<Void, Never>] = []
        var waiting: Int { held.count }

        func sleep(_ duration: Duration) async {
            durations.append(duration)
            guard holdsPause || duration != ImageTextReader.pause else { return }
            await withCheckedContinuation { held.append($0) }
        }

        /// Ends the wait that began first.
        func release() {
            held.removeFirst().resume()
        }
    }

    @MainActor
    final class Power {
        var isOn = false
    }

    private static let pngs = (3...8).map { ClipFixture.png(width: $0) }

    let fixture = ClipFixture()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let store: ClipboardStore
    let recognizer = StubRecognizer()
    let sleep = StubSleep()
    let power = Power()
    let reader: ImageTextReader

    init() {
        store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults)
        store.isEnabled = true
        let sleep = self.sleep
        let power = self.power
        reader = ImageTextReader(
            store: store, recognizer: recognizer, onPower: { power.isOn }, sleep: { await sleep.sleep($0) }
        )
    }

    private func connect() {
        store.onUnreadImages = { [reader] in reader.read(newCopy: $0) }
    }

    private func name(_ index: Int) -> String {
        ClipFixture.sha(Self.pngs[index]) + ".png"
    }

    private func record(_ index: Int) {
        store.record(.image(png: Self.pngs[index], width: index + 3, height: 2), source: nil, at: now)
    }

    private func state(_ index: Int) -> ImageTextState? {
        store.history.items.first { $0.imageFile == name(index) }?.imageTextState
    }

    private func codes(_ index: Int) -> ImageCodesState? {
        store.history.items.first { $0.imageFile == name(index) }?.imageCodesState
    }

    /// Lets other tasks run until `condition` holds.
    private func wait(until condition: () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
        let deadline = Date() + 60
        while !condition() {
            guard Date() < deadline else {
                Issue.record("nothing happened", sourceLocation: location)
                return
            }
            await Task.yield()
        }
    }

    /// Starts the reader and lets `launchDelay` pass.
    private func openBacklog() async {
        reader.start()
        await wait(until: { sleep.waiting == 1 })
        #expect(sleep.durations == [ImageTextReader.launchDelay])
        sleep.release()
    }

    private func breakSaving() throws {
        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    }

    // MARK: New copies

    @Test func newCopyIsReadOnBattery() async {
        connect()
        recognizer.texts[name(0)] = " zanzibar\nharbour "
        record(0)
        await reader.settled()
        #expect(recognizer.files == [name(0)])
        #expect(state(0) == .found("zanzibar\nharbour"))
        #expect(sleep.durations.isEmpty)
    }

    @Test func copiesAreReadOneAtATimeNewestFirst() async {
        connect()
        recognizer.holds = true
        record(0)
        await wait(until: { recognizer.files.count == 1 })
        record(1)
        record(2)
        for _ in 0..<20 { await Task.yield() }
        #expect(recognizer.files == [name(0)])
        recognizer.release()
        await reader.settled()
        #expect(recognizer.files == [0, 2, 1].map(name))
        #expect(store.unreadImageFiles.isEmpty)
    }

    @Test func emptyFailedAndMissingImagesAreReadOnce() async throws {
        connect()
        recognizer.texts[name(0)] = ""
        recognizer.failing = [name(1)]
        for index in 0...2 { record(index) }
        try FileManager.default.removeItem(at: fixture.imagesDirectory.appendingPathComponent(name(2)))
        await reader.settled()
        #expect((0...2).map(state) == [.noText, .unreadable, .unreadable])
        #expect((0...2).map(codes) == [.noCodes, .unreadable, .unreadable])
        #expect(recognizer.files == [1, 0].map(name) && recognizer.codeFiles == recognizer.files)

        for index in 0...2 {
            reader.read(selected: name(index))
            await reader.settled()
            reader.read(newCopy: name(index))
            await reader.settled()
        }
        #expect(recognizer.files.count == 2 && recognizer.codeFiles.count == 2)
    }

    // MARK: Codes

    @Test func newCopyGetsItsCodesAndItsText() async {
        connect()
        recognizer.payloads[name(0)] = ["https://example.com", "WIFI:S:Harbour;P:hunter22;;"]
        record(0)
        let revision = store.revision
        await reader.settled()
        #expect(recognizer.codeFiles == [name(0)] && recognizer.files == [name(0)])
        #expect(codes(0) == .found([
            ImageCode(text: "https://example.com"),
            ImageCode(text: "Wi-Fi network: Harbour (password not kept)", withheld: true),
        ]))
        #expect(state(0) == .found("read") && store.revision == revision + 2)
    }

    @Test func anImageIsReadOnlyForWhatItLacks() async {
        for index in 0...1 { record(index) }
        store.setImageText("earlier", forImageFile: name(0))
        store.setImageCodes(["earlier"], forImageFile: name(1))
        for index in 0...1 {
            reader.read(selected: name(index))
            await reader.settled()
        }
        #expect(recognizer.codeFiles == [name(0)] && recognizer.files == [name(1)])
        #expect(state(0) == .found("earlier") && codes(0) == .noCodes)
        #expect(state(1) == .found("read") && codes(1) == .found([ImageCode(text: "earlier")]))
        #expect(store.unreadImageFiles.isEmpty)
    }

    @Test func olderImagesWithTheirTextGetTheirCodes() async {
        for index in 0...1 {
            record(index)
            store.setImageText("earlier", forImageFile: name(index))
        }
        power.isOn = true
        await openBacklog()
        await wait(until: { store.unreadImageFiles.isEmpty })
        await reader.settled()
        #expect(recognizer.codeFiles == [1, 0].map(name) && recognizer.files.isEmpty)
    }

    @Test(arguments: [false, true])
    func textIsNotReadWhenReadingStopsDuringTheCodes(deleted: Bool) async throws {
        connect()
        record(0)
        let id = try #require(store.history.items.first?.id)
        recognizer.onCodes = { [store] _ in
            if deleted { store.remove(id: id) } else { store.readsImageText = false }
        }
        await reader.settled()
        #expect(recognizer.codeFiles == [name(0)] && recognizer.files.isEmpty)
        #expect(codes(0) == (deleted ? nil : .notRead) && state(0) == (deleted ? nil : .notRead))
    }

    /// Only a file edited by hand holds two clips with one image. The reader must not come back to it for ever.
    @Test func anImageWhoseFirstClipIsReadIsLeft() async throws {
        let clips = [true, false].map { read in
            ClipItem(
                kind: .image, text: "", imageFile: name(0), imageText: read ? "a" : nil, imageCodes: read ? [] : nil,
                copiedAt: now
            )
        }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(["items": clips]).write(to: fixture.directory.appendingPathComponent("history.json"))
        let store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults)
        store.isEnabled = true
        let reader = ImageTextReader(store: store, recognizer: recognizer, onPower: { true }, sleep: { _ in })
        #expect(store.unreadImageFiles == [name(0)])
        reader.start()
        for _ in 0..<50 { await Task.yield() }
        await reader.settled()
        #expect(recognizer.files.isEmpty && recognizer.codeFiles.isEmpty)
    }

    /// The text read before the clip was deleted is kept for the new copy, whose codes must still be read.
    @Test func imageCopiedAgainWhileItsTextIsReadGetsItsCodes() async throws {
        connect()
        recognizer.holds = true
        record(0)
        await wait(until: { recognizer.files.count == 1 })
        store.remove(id: try #require(store.history.items.first?.id))
        record(0)
        #expect(codes(0) == .notRead)
        recognizer.release()
        await reader.settled()
        #expect(recognizer.codeFiles == [0, 0].map(name) && recognizer.files == [name(0)])
        #expect(codes(0) == .noCodes && state(0) == .found("read"))
    }

    // MARK: Older images

    @Test func olderImagesWaitForLaunchAndPower() async throws {
        for index in 0...2 { record(index) }
        store.setPinned(true, id: try #require(store.history.items.last?.id))
        power.isOn = true
        reader.read(newCopy: nil)
        await reader.settled()
        #expect(recognizer.files.isEmpty)
        // Images are left over, so it looks again later; that is before the backlog opens too.
        await wait(until: { sleep.waiting == 1 })
        #expect(sleep.durations == [ImageTextReader.retryDelay])
        sleep.release()
        await wait(until: { sleep.durations.count == 2 })
        #expect(recognizer.files.isEmpty)
    }

    @Test func olderImagesAreReadNewestFirstWithAPause() async throws {
        for index in 0...2 { record(index) }
        store.setPinned(true, id: try #require(store.history.items.last?.id))
        await openBacklog()
        await wait(until: { sleep.waiting == 1 })
        #expect(recognizer.files.isEmpty)
        #expect(sleep.durations == [ImageTextReader.launchDelay, ImageTextReader.retryDelay])

        power.isOn = true
        sleep.release()
        await wait(until: { store.unreadImageFiles.isEmpty })
        await reader.settled()
        #expect(recognizer.files == [2, 1, 0].map(name))
        #expect(Array(sleep.durations.dropFirst(2)) == Array(repeating: ImageTextReader.pause, count: 3))
        #expect(sleep.waiting == 0)
    }

    /// During the pause after an older image a request is read at once, and the next older image waits for a
    /// whole new pause.
    @Test(arguments: [false, true])
    func requestEndsThePause(selected: Bool) async {
        for index in 0...2 { record(index) }
        connect()
        power.isOn = true
        sleep.holdsPause = true
        await openBacklog()
        await wait(until: { sleep.waiting == 1 })
        #expect(recognizer.files == [name(2)])
        reader.read(newCopy: nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(recognizer.files == [name(2)])

        let requested = selected ? 0 : 3
        if selected { reader.read(selected: name(0)) } else { record(3) }
        await wait(until: { sleep.waiting == 2 })
        #expect(recognizer.files == [2, requested].map(name))
        #expect(state(requested) == .found("read"))
        #expect(sleep.durations.dropFirst() == [ImageTextReader.pause, ImageTextReader.pause])

        // The end of the pause that was cut short lets nothing through.
        sleep.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(recognizer.files.count == 2)
        sleep.holdsPause = false
        sleep.release()
        await reader.settled()
        #expect(recognizer.files == ([2, requested, 1] + (selected ? [] : [0])).map(name))
        #expect(store.unreadImageFiles.isEmpty && sleep.waiting == 0)
    }

    // MARK: The selected image

    @Test func selectedImageIsReadOnBattery() async {
        for index in 0...1 { record(index) }
        reader.read(selected: name(0))
        await reader.settled()
        #expect(recognizer.files == [name(0)])
        #expect(state(0) == .found("read") && state(1) == .notRead)
    }

    @Test func onlyTheLastSelectedImageIsRead() async {
        for index in 0...3 { record(index) }
        recognizer.holds = true
        reader.read(selected: name(3))
        await wait(until: { recognizer.files.count == 1 })
        for index in 0...2 { reader.read(selected: name(index)) }
        recognizer.release()
        await reader.settled()
        #expect(recognizer.files == [3, 2].map(name))
        #expect(state(0) == .notRead && state(1) == .notRead)
    }

    @Test func selectedImageGoesBeforeWaitingCopies() async {
        record(0)
        connect()
        recognizer.holds = true
        record(1)
        await wait(until: { recognizer.files.count == 1 })
        record(2)
        record(3)
        reader.read(selected: name(0))
        recognizer.release()
        await reader.settled()
        #expect(recognizer.files == [1, 0, 3, 2].map(name))
        #expect(store.unreadImageFiles.isEmpty)
    }

    // MARK: Dropped and repeated reads

    @Test func resultIsDroppedWhenHistoryGoesOffOrTheClipGoes() async throws {
        connect()
        recognizer.holds = true
        record(0)
        await wait(until: { recognizer.files.count == 1 })
        store.isEnabled = false
        recognizer.release()
        await reader.settled()
        #expect(state(0) == .notRead)

        store.isEnabled = true
        recognizer.holds = true
        record(1)
        await wait(until: { recognizer.files.count == 2 })
        store.remove(id: try #require(store.history.items.first?.id))
        let revision = store.revision
        recognizer.release()
        await reader.settled()
        #expect(store.revision == revision && state(1) == nil)
        #expect(recognizer.files == [0, 1].map(name))
    }

    @Test func resultIsDroppedWhenItsClipIsCleared() async {
        connect()
        recognizer.holds = true
        record(0)
        await wait(until: { recognizer.files.count == 1 })
        #expect(store.delete(store.history.deletionPlan(.everything, now: now)) == .deleted(count: 1))
        let revision = store.revision
        recognizer.release()
        await reader.settled()
        #expect(store.revision == revision && store.history.items.isEmpty)
        #expect(recognizer.files == [name(0)])
    }

    @Test(arguments: [false, true])
    func nothingIsReadWhileOff(historyOff: Bool) async {
        connect()
        store.readsImageText = false
        record(0)
        if historyOff {
            store.isEnabled = false
            store.readsImageText = true
        }
        power.isOn = true
        await openBacklog()
        reader.read(selected: name(0))
        reader.read(newCopy: name(0))
        for _ in 0..<20 { await Task.yield() }
        await reader.settled()
        #expect(recognizer.files.isEmpty && recognizer.codeFiles.isEmpty && sleep.waiting == 0)
        #expect(state(0) == .notRead && codes(0) == .notRead)
    }

    @Test func imagesAreReadAgainAfterTheSettingComesBack() async {
        connect()
        power.isOn = true
        await openBacklog()
        for index in 0...1 { record(index) }
        await wait(until: { store.unreadImageFiles.isEmpty })
        await reader.settled()
        #expect(recognizer.files.count == 2)
        store.readsImageText = false
        #expect(state(0) == .notRead && state(1) == .notRead)
        store.readsImageText = true
        await reader.settled()
        #expect(recognizer.files.suffix(2) == [1, 0].map(name) && recognizer.files.count == 4)
        #expect(store.unreadImageFiles.isEmpty)
    }

    @Test func deletedImageCopiedAgainIsReadAgain() async throws {
        connect()
        record(0)
        await reader.settled()
        store.remove(id: try #require(store.history.items.first?.id))
        record(0)
        #expect(state(0) == .notRead)
        await reader.settled()
        #expect(recognizer.files == [0, 0].map(name) && state(0) == .found("read"))
    }

    @Test func imageDroppedWhileHistoryWasOffIsReadAgain() async {
        connect()
        power.isOn = true
        await openBacklog()
        recognizer.holds = true
        record(0)
        await wait(until: { recognizer.files.count == 1 })
        store.isEnabled = false
        recognizer.release()
        await reader.settled()
        store.isEnabled = true
        #expect(state(0) == .notRead)
        await reader.settled()
        #expect(recognizer.files == [0, 0].map(name) && state(0) == .found("read"))
    }

    @Test func failedSaveIsNotReadAgain() async throws {
        connect()
        power.isOn = true
        await openBacklog()
        record(0)
        try breakSaving()
        await reader.settled()
        #expect(recognizer.files == [name(0)] && state(0) == .notRead)

        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("history.json"))
        reader.read(newCopy: nil)
        await reader.settled()
        reader.read(selected: name(0))
        await reader.settled()
        record(1)
        await reader.settled()
        #expect(recognizer.files == [0, 1].map(name) && recognizer.codeFiles == recognizer.files)
        #expect(state(0) == .notRead && state(1) == .found("read"))
        #expect(codes(0) == .notRead && codes(1) == .noCodes)
        #expect(sleep.waiting == 0)
    }

    // MARK: Power

    @Test func powerSources() {
        for (source, expected) in [("AC Power", true), (nil, true), ("Battery Power", false), ("UPS Power", false)] {
            #expect(ImageTextReader.onPower(source: source, lowPowerMode: false) == expected)
            #expect(!ImageTextReader.onPower(source: source, lowPowerMode: true))
        }
        let first = ImageTextReader.systemOnPower()
        #expect(ImageTextReader.systemOnPower() == first)
    }

    @Test func powerKinds() {
        for (source, normal, lowPower) in [
            ("AC Power", ImageReadingPower.power, ImageReadingPower.lowPowerMode), (nil, .power, .lowPowerMode),
            ("Battery Power", .battery, .battery), ("UPS Power", .battery, .battery),
        ] {
            for (mode, expected) in [(false, normal), (true, lowPower)] {
                #expect(ImageTextReader.power(source: source, lowPowerMode: mode) == expected)
                #expect(ImageTextReader.onPower(source: source, lowPowerMode: mode) == (expected == .power))
            }
        }
    }
}

/// The suites that run Apple's Vision, one test at a time. Each read keeps several cores busy, and the CI runner
/// has three: side by side they starve the tests that wait for something.
@Suite(.serialized) enum VisionTests {}

extension VisionTests {
    /// Runs Apple's Vision on images made here.
    struct TextRecognitionTests {
        private func file(_ data: Data) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("MaceyText-\(UUID().uuidString).png")
            try data.write(to: url)
            return url
        }

        /// A white 480 x 320 PNG with `text` in 24 pt black.
        private func png(_ text: String) throws -> Data {
            try png(width: 480, height: 320, background: .white, color: .black, lines: [(text, NSPoint(x: 40, y: 150))])
        }

        /// A PNG with each line in the 24 pt system font, its lower left corner at the point (origin at the bottom
        /// left).
        private func png(
            width: Int, height: Int, background: NSColor, color: NSColor, lines: [(text: String, at: NSPoint)]
        ) throws -> Data {
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            background.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            for line in lines {
                (line.text as NSString).draw(
                    at: line.at, withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: color]
                )
            }
            context.flushGraphics()
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        @Test func readsTextInAnImage() async throws {
            let recognizer = VisionTextRecognizer()
            let words = try file(try png("zanzibar harbour meeting"))
            let blank = try file(try png(""))
            let garbage = try file(Data((0..<4_096).map { _ in UInt8.random(in: 0...255) }))
            defer { [words, blank, garbage].forEach { try? FileManager.default.removeItem(at: $0) } }
            #expect(try await recognizer.text(inImageAt: words).contains("zanzibar harbour meeting"))
            #expect(try await recognizer.text(inImageAt: blank) == "")
            await #expect(throws: (any Error).self) { try await recognizer.text(inImageAt: garbage) }
        }

        private struct TileFailed: Error {}

        /// The text of a 2000 x 900 image, tiles at x 0, 603 and 1205, whose tiles show one line each.
        /// `lines` and `failing` are by the tile's x; the read at 1/8 size gives `reduced`.
        private func text(
            _ lines: [CGFloat: String], height: CGFloat = 20, failing: Set<CGFloat> = [],
            reduced: () throws -> [ImageTextFragment] = { [] }
        ) throws -> String {
            try VisionTextRecognizer.text(width: 2000, height: 900) { tile, width, _ in
                guard width == 2000 else { return try reduced() }
                if failing.contains(tile.minX) { throw TileFailed() }
                return lines[tile.minX].map {
                    [ImageTextFragment(text: $0, box: CGRect(x: tile.minX + 250, y: 100, width: 200, height: height), tile: tile)]
                } ?? []
            }
        }

        @Test func aTileThatFailsLosesOnlyItsOwnText() throws {
            let lines: [CGFloat: String] = [0: "left", 603: "middle", 1205: "right"]
            #expect(try text(lines) == "left\nmiddle\nright")
            #expect(try text(lines, failing: [603]) == "left\nright")
            #expect(try text(lines, failing: [0, 603]) == "right")
        }

        @Test func noTextMeansThatEveryTileWasRead() throws {
            #expect(try text([:]) == "")
            #expect(throws: TileFailed.self) { try text([:], failing: [1205]) }
            #expect(throws: TileFailed.self) { try text([0: "left"], failing: [0, 603, 1205]) }
        }

        @Test func aFailedReducedReadLosesOnlyTheLargeText() throws {
            let tall = ImageTextFragment(
                text: "Harbour", box: CGRect(x: 31, y: 12, width: 26, height: 20), tile: CGRect(x: 0, y: 0, width: 250, height: 112)
            )
            #expect(try text([0: "Harbo"], height: 160, reduced: { [tall] }) == "Harbour")
            #expect(try text([0: "Harbo"], height: 160, reduced: { throw TileFailed() }) == "Harbo")
        }

        /// Vision finds nothing in this image when it gets it whole. Every line crosses a tile edge.
        @Test func readsAnOrdinaryRetinaScreenshot() async throws {
            let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
            let lines = numbers.map {
                "Harbour report \($0) mentions lighthouse paint and silver anchors near the village station on market day"
            }
            let lineHeight = ("H" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 24)]).height
            let image = try file(try png(
                width: 3456, height: 2234, background: NSColor(white: 0.1, alpha: 1), color: .white,
                lines: lines.enumerated().map { index, line in
                    (line, NSPoint(x: 30, y: 2234 - 60 - 36 * CGFloat(index) - lineHeight))
                }
            ))
            defer { try? FileManager.default.removeItem(at: image) }
            let text = try await VisionTextRecognizer().text(inImageAt: image)
            #expect(text.split(separator: "\n").map(String.init) == lines)
        }
    }
}
