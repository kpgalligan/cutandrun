import AppKit
import CryptoKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
final class FakeClipboard: ClipboardAccess {
    var changeCount = 0
    var accessState: ClipboardAccessState = .allowed
    var next: ClipPayload?
    var onRead: (() -> Void)?
    private(set) var reads = 0
    private(set) var writes: [ClipPayload] = []

    func read() -> ClipPayload? {
        reads += 1
        onRead?()
        return next
    }

    func write(_ payload: ClipPayload) {
        writes.append(payload)
    }
}

@MainActor
final class FakeFrontApps: FrontAppProviding {
    var current: FrontApp?

    init(_ current: FrontApp? = nil) {
        self.current = current
    }
}

@MainActor
final class FakePermission: AccessibilityPermission {
    var isGranted: Bool
    private(set) var requests = 0
    private(set) var settingsOpens = 0

    init(granted: Bool) {
        isGranted = granted
    }

    func request() {
        requests += 1
    }

    func openSettings() {
        settingsOpens += 1
    }
}

@MainActor
final class FakePaster: Pasting {
    private(set) var pasted: [FrontApp] = []

    func paste(into app: FrontApp) {
        pasted.append(app)
    }

    func pasteNow(into app: FrontApp) async {
        pasted.append(app)
    }
}

/// A temp clipboard directory and a defaults suite unique to one test.
struct ClipFixture {
    let directory: URL
    let defaults: UserDefaults

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaceyClipTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Clipboard", isDirectory: true)
        defaults = UserDefaults(suiteName: "MaceyClipTests-\(UUID().uuidString)")!
    }

    var imagesDirectory: URL {
        directory.appendingPathComponent("Images", isDirectory: true)
    }

    var formatsDirectory: URL {
        directory.appendingPathComponent("Formats", isDirectory: true)
    }

    /// Where a store on `directory` puts the images it hands to other apps.
    var openedImagesDirectory: URL {
        directory.appendingPathComponent("Opened Images", isDirectory: true)
    }

    /// The names in `Formats/`, sorted; empty when it does not exist.
    var formatFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: formatsDirectory.path)) ?? []).sorted()
    }

    static func png(width: Int = 3, height: Int = 2) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension ClipboardStore {
    @discardableResult
    func deleteUnpinned() -> ClipDeletionOutcome {
        delete(history.deletionPlan(.unpinned, now: now()))
    }
}

@MainActor
struct ClipboardStoreTests {
    let fixture = ClipFixture()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)

    private func makeStore() -> ClipboardStore {
        ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { now })
    }

    // MARK: Store

    @Test func offByDefaultIgnoresRecord() {
        let store = makeStore()
        #expect(!store.isEnabled)
        store.record(.text("hello"), source: safari, at: now)
        #expect(store.history.items.isEmpty)
    }

    @Test func recordedTextReloads() {
        let store = makeStore()
        store.isEnabled = true
        store.record(.text("hello"), source: safari, at: now)

        let reloaded = makeStore()
        #expect(reloaded.isEnabled)
        #expect(reloaded.history.items.map(\.text) == ["hello"])
        #expect(reloaded.history.items.first?.sourceApp == "Safari")
        #expect(reloaded.history.items.first?.copiedAt == now)
    }

    @Test func imageFileIsSharedAndDeleted() throws {
        let store = makeStore()
        store.isEnabled = true
        let png = ClipFixture.png()
        let file = fixture.imagesDirectory.appendingPathComponent(ClipFixture.sha(png) + ".png")

        store.record(.image(png: png, width: 3, height: 2), source: nil, at: now)
        store.record(.image(png: png, width: 3, height: 2), source: nil, at: now + 1)

        #expect(store.history.items.count == 1)
        let item = try #require(store.history.items.first)
        #expect(item.imageFile == file.lastPathComponent)
        #expect(store.imageURL(for: item) == file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.imagesDirectory.path).count == 1)
        #expect(store.payload(for: item) == .image(png: png, width: 3, height: 2))

        store.remove(id: item.id)
        #expect(store.history.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func unwritableImageIsNotInserted() throws {
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: fixture.imagesDirectory)
        let store = makeStore()
        store.isEnabled = true

        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now)

        #expect(store.history.items.isEmpty)
    }

    @Test func blankAndOverlongTextIgnored() {
        let store = makeStore()
        store.isEnabled = true
        store.record(.text(" \n\t "), source: nil, at: now)
        store.record(.text(String(repeating: "x", count: ClipboardHistory.maxTextLength + 1)), source: nil, at: now)
        store.record(.files([]), source: nil, at: now)
        #expect(store.history.items.isEmpty)
    }

    @Test func clearUnpinnedKeepsPinned() throws {
        let store = makeStore()
        store.isEnabled = true
        store.record(.text("keep"), source: nil, at: now)
        store.record(.text("drop"), source: nil, at: now + 1)
        let keep = try #require(store.history.items.first { $0.text == "keep" })
        store.setPinned(true, id: keep.id)

        store.deleteUnpinned()

        #expect(store.history.items.map(\.text) == ["keep"])
        #expect(makeStore().history.items.map(\.text) == ["keep"])
    }

    // MARK: Limits

    /// PNGs of nearly the same size with different bytes.
    private static let pngs = (3...8).map { ClipFixture.png(width: $0) }

    /// A store that is on and whose image limits hold two and ten of `pngs`.
    private func smallImageStore() -> ClipboardStore {
        let unit = 2 * (Self.pngs.map(\.count).max() ?? 0)
        let store = ClipboardStore(
            directory: fixture.directory, defaults: fixture.defaults, now: { now }, imageBytes: { $0.rawValue * unit }
        )
        store.isEnabled = true
        return store
    }

    private func imageName(_ index: Int) -> String {
        ClipFixture.sha(Self.pngs[index]) + ".png"
    }

    private var imageFiles: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: fixture.imagesDirectory.path)) ?? [])
    }

    private func recordImage(_ index: Int, in store: ClipboardStore) {
        store.record(.image(png: Self.pngs[index], width: index + 3, height: 2), source: nil, at: now)
    }

    @Test func limitsDefaultAndPersist() {
        let store = makeStore()
        #expect(store.limit == .oneThousand && store.imageLimit == .oneGB)
        store.setLimit(.fiveThousand)
        store.setImageLimit(.tenGB)
        #expect(fixture.defaults.integer(forKey: "clipboard.unpinnedLimit") == 5_000)
        #expect(fixture.defaults.integer(forKey: "clipboard.imageLimitGB") == 10)
        #expect(makeStore().limit == .fiveThousand && makeStore().imageLimit == .tenGB)
        fixture.defaults.set(200, forKey: "clipboard.unpinnedLimit")
        fixture.defaults.set(2, forKey: "clipboard.imageLimitGB")
        #expect(makeStore().limit == .oneThousand && makeStore().imageLimit == .oneGB)
    }

    @Test func fullOldHistoryGrows() throws {
        let clips = (0..<200).map { index in
            let id = "00000000-0000-0000-0000-" + String(format: "%012d", index)
            return #"{"id":"\#(id)","kind":"text","text":"clip \#(index)","copiedAt":\#(821_692_800 - index),"pinned":false}"#
        }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data(#"{"items":[\#(clips.joined(separator: ","))]}"#.utf8)
            .write(to: fixture.directory.appendingPathComponent("history.json"))
        let store = enabledStore()
        #expect(store.history.items.count == 200)
        store.record(.text("new"), source: nil, at: now)
        #expect(store.history.items.count == 201)
        #expect(store.history.items.last?.text == "clip 199")
    }

    @Test func smallerLimitDeletesTheOldestWithTheirFiles() throws {
        let files = FileManager.default
        let png = Self.pngs[0]
        // Newest first: 1,000 that fit, then a pin and the three oldest unpinned clips.
        var items = (0..<1_000).map { ClipItem(kind: .text, text: "clip \($0)", copiedAt: now) }
        items.append(ClipItem(kind: .text, text: "pin", copiedAt: now, pinned: true))
        items.append(ClipItem(kind: .image, text: "", imageFile: imageName(0), copiedAt: now))
        items.append(ClipItem(kind: .text, text: "formatted", rtfFile: rtfName, htmlFile: htmlName, copiedAt: now))
        items.append(ClipItem(kind: .text, text: "oldest", copiedAt: now))
        for folder in [fixture.imagesDirectory, fixture.formatsDirectory] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try png.write(to: fixture.imagesDirectory.appendingPathComponent(imageName(0)))
        try rtf.write(to: fixture.formatsDirectory.appendingPathComponent(rtfName))
        try html.write(to: fixture.formatsDirectory.appendingPathComponent(htmlName))
        try JSONEncoder().encode(["items": items]).write(to: fixture.directory.appendingPathComponent("history.json"))
        fixture.defaults.set(2_500, forKey: "clipboard.unpinnedLimit")

        let store = makeStore()
        store.setLimit(.fiveThousand)
        #expect(store.history.items == items)
        #expect(store.overflow(for: .oneThousand) == 3 && store.overflow(for: .twentyFiveHundred) == 0)
        #expect(store.history.items == items && store.revision == 0)
        #expect(imageFiles.count == 1 && fixture.formatFiles.count == 2)

        store.setLimit(.oneThousand)
        #expect(store.history.items == Array(items.prefix(1_001)))
        #expect(imageFiles.isEmpty && fixture.formatFiles.isEmpty)
        #expect(makeStore().history == store.history)
    }

    @Test func newImageRemovesTheOldestUnpinnedImage() throws {
        let store = smallImageStore()
        recordImage(0, in: store)
        store.setPinned(true, id: try #require(store.history.items.first?.id))
        for index in 1...2 { recordImage(index, in: store) }
        #expect(imageFiles == Set((0...2).map(imageName)))

        recordImage(3, in: store)
        #expect(store.history.items.map(\.imageFile) == [3, 2, 0].map(imageName))
        #expect(imageFiles == Set([0, 2, 3].map(imageName)))
        #expect(makeStore().history == store.history)
    }

    @Test func imageLimitChangesRemoveOnlyWhatIsOver() throws {
        let store = smallImageStore()
        store.setImageLimit(.fiveGB)
        store.record(.text("old"), source: nil, at: now)
        for index in 0...3 { recordImage(index, in: store) }
        #expect(store.imageOverflow(for: .oneGB) == 2 && store.imageOverflow(for: .tenGB) == 0)
        #expect(store.history.items.count == 5 && imageFiles.count == 4)

        store.setImageLimit(.tenGB)
        #expect(store.history.items.count == 5)

        // Over the limit in force: a text copy leaves the images alone.
        fixture.defaults.set(1, forKey: "clipboard.imageLimitGB")
        let reopened = smallImageStore()
        #expect(reopened.imageLimit == .oneGB && reopened.history.items.count == 5)
        reopened.record(.text("new"), source: nil, at: now)
        #expect(imageFiles.count == 4)

        store.setImageLimit(.oneGB)
        #expect(store.history.items.map(\.imageFile) == [imageName(3), imageName(2), nil])
        #expect(imageFiles == Set([2, 3].map(imageName)))
    }

    @Test func failedLimitChangeKeepsTheClipsAndTheChoice() throws {
        let store = smallImageStore()
        store.setImageLimit(.fiveGB)
        for index in 0...2 { recordImage(index, in: store) }
        let before = store.history
        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setImageLimit(.oneGB)
        #expect(store.history == before && store.imageLimit == .oneGB && imageFiles.count == 3)

        try FileManager.default.removeItem(at: file)
        recordImage(3, in: store)
        #expect(store.history.items.map(\.imageFile) == [3, 2].map(imageName))
    }

    @Test func revisionCountsSavedChanges() throws {
        let store = enabledStore()
        #expect(store.revision == 0)
        store.record(.text("a"), source: nil, at: now)
        #expect(store.revision == 1)
        let id = try #require(store.history.items.first?.id)
        store.setPinned(true, id: id)
        #expect(store.revision == 2)

        store.setPinned(true, id: id)
        store.remove(id: UUID())
        store.deleteUnpinned()
        store.setLimit(.fiveThousand)
        store.record(.text(" "), source: nil, at: now)
        #expect(store.revision == 2)

        store.remove(id: id)
        #expect(store.revision == 3)

        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.record(.text("b"), source: nil, at: now)
        #expect(store.revision == 3 && store.history.items.isEmpty)
    }

    @Test func severalClipsMoveWithOneSave() throws {
        let store = enabledStore()
        for (index, text) in ["c", "b", "a"].enumerated() {
            store.record(.text(text), source: nil, at: now + Double(index))
        }
        let ids = store.history.items.map(\.id)
        let revision = store.revision
        let copies = store.copiesRecorded

        store.moveToTop(ids: [ids[2], ids[1]], at: now + 9)
        #expect(store.revision == revision + 1 && store.copiesRecorded == copies)
        #expect(store.history.items.map(\.text) == ["c", "b", "a"])
        #expect(makeStore().history.items.map(\.text) == ["c", "b", "a"])

        store.moveToTop(ids: [UUID()], at: now + 10)
        store.moveToTop(ids: [], at: now + 10)
        #expect(store.revision == revision + 1)
    }

    @Test func copiesRecordedCountsOnlySavedCopies() throws {
        let store = enabledStore()
        #expect(store.copiesRecorded == 0)
        store.record(.text("a"), source: nil, at: now)
        store.record(.text("b"), source: nil, at: now + 1)
        // Merged with the clip that is there.
        store.record(.text("a"), source: nil, at: now + 2)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now + 3)
        #expect(store.copiesRecorded == 4 && store.history.items.count == 3)

        let image = try #require(store.history.items.first)
        store.record(.text(" "), source: nil, at: now + 4)
        store.moveToTop(id: try #require(store.history.items.last?.id), at: now + 5)
        store.setPinned(true, id: image.id)
        store.setImageText("words", forImageFile: try #require(image.imageFile))
        store.remove(id: image.id)
        store.deleteUnpinned()
        #expect(store.copiesRecorded == 4)

        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.record(.text("c"), source: nil, at: now + 6)
        store.isEnabled = false
        store.record(.text("d"), source: nil, at: now + 7)
        #expect(store.copiesRecorded == 4)
    }

    @Test func usageAddsUpRegularFiles() async throws {
        let files = FileManager.default
        #expect(ClipboardStore.usage(of: fixture.directory) == ClipboardUsage(totalBytes: 0, imageBytes: 0))
        let store = smallImageStore()
        for index in 0...1 { recordImage(index, in: store) }
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        let history = try Data(contentsOf: fixture.directory.appendingPathComponent("history.json")).count
        let images = Self.pngs[0].count + Self.pngs[1].count
        let expected = ClipboardUsage(totalBytes: history + images + rtf.count + html.count, imageBytes: images)
        #expect(ClipboardStore.usage(of: fixture.directory) == expected)

        let outside = fixture.directory.deletingLastPathComponent().appendingPathComponent("outside")
        try Data(repeating: 1, count: 5_000).write(to: outside)
        for folder in [fixture.directory, fixture.imagesDirectory, fixture.formatsDirectory] {
            try files.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
            let nested = folder.appendingPathComponent("nested")
            try files.createDirectory(at: nested, withIntermediateDirectories: false)
            try Data(repeating: 1, count: 5_000).write(to: nested.appendingPathComponent("file"))
        }
        #expect(ClipboardStore.usage(of: fixture.directory) == expected)
        #expect(await store.measureUsage() == expected)

        let moved = fixture.directory.deletingLastPathComponent().appendingPathComponent("moved")
        try files.moveItem(at: fixture.imagesDirectory, to: moved)
        try files.createSymbolicLink(at: fixture.imagesDirectory, withDestinationURL: moved)
        #expect(ClipboardStore.usage(of: fixture.directory).imageBytes == 0)
    }

    // MARK: Opened images

    private var openedFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: fixture.openedImagesDirectory.path)) ?? []).sorted()
    }

    private func copyName(_ png: Data, _ number: Int = 1) -> String {
        "Clipboard Image \(ClipFixture.sha(png).prefix(12))\(number == 1 ? "" : " \(number)").png"
    }

    private func recordImage(_ png: Data, in store: ClipboardStore, at date: Date) throws -> ClipItem {
        store.isEnabled = true
        store.record(.image(png: png, width: 3, height: 2), source: nil, at: date)
        return try #require(store.history.items.first { $0.imageFile == ClipFixture.sha(png) + ".png" })
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func setDate(_ date: Date, of url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func openedImagesAreKeptInTheTemporaryFolder() {
        let folder = ClipboardStore.defaultOpenedImagesDirectory.path
        #expect(folder.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(!folder.hasPrefix(ClipboardStore.defaultDirectory.path))
    }

    @Test func imageCopyIsPrivateAndReused() throws {
        let store = makeStore()
        let png = ClipFixture.png()
        let item = try recordImage(png, in: store, at: now)
        let copy = try #require(store.temporaryImageCopy(for: item))
        #expect(copy == fixture.openedImagesDirectory.appendingPathComponent(copyName(png)))
        #expect(try Data(contentsOf: copy) == png)
        #expect(try mode(copy) == 0o600 && mode(fixture.openedImagesDirectory) == 0o700)

        try setDate(now - 3_600, of: copy)
        #expect(store.temporaryImageCopy(for: item) == copy)
        #expect(openedFiles == [copyName(png)])
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.modificationDate] as? Date == now)
    }

    @Test func changedCopyIsNeverOverwritten() throws {
        let store = makeStore()
        let png = ClipFixture.png()
        let item = try recordImage(png, in: store, at: now)
        let first = try #require(store.temporaryImageCopy(for: item))
        let edited = Data("edited".utf8)
        try edited.write(to: first)
        try setDate(now, of: first)
        let second = try #require(store.temporaryImageCopy(for: item))
        #expect(second.lastPathComponent == copyName(png, 2))
        #expect(try Data(contentsOf: first) == edited && Data(contentsOf: second) == png)

        for number in 1...ClipboardStore.openedImageNameLimit {
            let url = fixture.openedImagesDirectory.appendingPathComponent(copyName(png, number))
            try edited.write(to: url)
            try setDate(now, of: url)
        }
        #expect(store.temporaryImageCopy(for: item) == nil)
        #expect(openedFiles.count == ClipboardStore.openedImageNameLimit)
    }

    @Test func noCopyThroughASymlinkOrWithoutTheImage() throws {
        let files = FileManager.default
        let store = makeStore()
        let item = try recordImage(ClipFixture.png(), in: store, at: now)
        let outside = fixture.directory.appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: fixture.openedImagesDirectory, withDestinationURL: outside)
        #expect(store.temporaryImageCopy(for: item) == nil)
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)

        try files.removeItem(at: fixture.openedImagesDirectory)
        try files.removeItem(at: try #require(store.imageURL(for: item)))
        #expect(store.temporaryImageCopy(for: item) == nil)
    }

    @Test func deleteRemovesOnlyUnchangedCopies() throws {
        let store = makeStore()
        let png = ClipFixture.png()
        let item = try recordImage(png, in: store, at: now)
        let first = try #require(store.temporaryImageCopy(for: item))
        try Data("edited".utf8).write(to: first)
        try setDate(now, of: first)
        _ = store.temporaryImageCopy(for: item)
        #expect(openedFiles.count == 2)
        store.remove(id: item.id)
        #expect(store.history.items.isEmpty)
        #expect(openedFiles == [copyName(png)])
    }

    @Test func clearRemovesTheCopiesOfClearedImages() throws {
        let store = makeStore()
        let kept = ClipFixture.png()
        let cleared = ClipFixture.png(width: 5)
        let changed = ClipFixture.png(width: 7)
        let pinned = try recordImage(kept, in: store, at: now)
        store.setPinned(true, id: pinned.id)
        for png in [kept, cleared, changed] {
            let item = try recordImage(png, in: store, at: now)
            let copy = try #require(store.temporaryImageCopy(for: item))
            if png == changed {
                try Data("edited".utf8).write(to: copy)
                try setDate(now, of: copy)
            }
        }
        #expect(openedFiles.count == 3)
        store.deleteUnpinned()
        #expect(store.history.items.map(\.id) == [pinned.id])
        #expect(openedFiles == [copyName(kept), copyName(changed)].sorted())
    }

    @Test func deleteWorksWithoutACopiesFolder() throws {
        let store = makeStore()
        let item = try recordImage(ClipFixture.png(), in: store, at: now)
        try Data("not a folder".utf8).write(to: fixture.openedImagesDirectory)
        store.remove(id: item.id)
        #expect(store.history.items.isEmpty)
        _ = try recordImage(ClipFixture.png(), in: store, at: now)
        store.deleteUnpinned()
        #expect(store.history.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.openedImagesDirectory.path))
    }

    @Test func limitsKeepTheCopies() throws {
        let store = ClipboardStore(
            directory: fixture.directory, defaults: fixture.defaults, now: { now },
            imageBytes: { $0 == .oneGB ? 0 : $0.bytes }
        )
        store.setLimit(.twentyFiveHundred)
        store.setImageLimit(.fiveGB)
        let first = ClipFixture.png()
        _ = store.temporaryImageCopy(for: try recordImage(first, in: store, at: now - 10_000))
        for index in 0..<ClipboardLimit.oneThousand.rawValue {
            store.record(.text("item \(index)"), source: nil, at: now - 9_000 + Double(index))
        }
        store.setLimit(.oneThousand)
        #expect(!store.history.items.contains { $0.kind == .image })
        #expect(openedFiles == [copyName(first)])

        let second = ClipFixture.png(width: 5)
        let removed = try recordImage(second, in: store, at: now)
        _ = store.temporaryImageCopy(for: removed)
        // The newest image always stays.
        _ = try recordImage(ClipFixture.png(width: 7), in: store, at: now + 1)
        store.setImageLimit(.oneGB)
        #expect(!store.history.items.contains { $0.id == removed.id })
        #expect(openedFiles == [copyName(first), copyName(second)].sorted())
    }

    @Test func sweepRemovesOnlyOldCopies() throws {
        let files = FileManager.default
        let folder = fixture.openedImagesDirectory
        let store = makeStore()
        let old = try recordImage(ClipFixture.png(), in: store, at: now)
        let reopened = try recordImage(ClipFixture.png(width: 5), in: store, at: now)
        let edited = try recordImage(ClipFixture.png(width: 7), in: store, at: now)
        store.sweepOpenedImages()
        #expect(!files.fileExists(atPath: folder.path))
        let oldCopy = try #require(store.temporaryImageCopy(for: old))
        let reopenedCopy = try #require(store.temporaryImageCopy(for: reopened))
        let editedCopy = try #require(store.temporaryImageCopy(for: edited))
        let other = folder.appendingPathComponent("notes.png")
        try Data("other".utf8).write(to: other)
        let subfolder = folder.appendingPathComponent("Clipboard Image folder.png")
        try files.createDirectory(at: subfolder, withIntermediateDirectories: false)
        let link = folder.appendingPathComponent("Clipboard Image link.png")
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        for url in [other, subfolder] {
            try setDate(now - 1_000_000, of: url)
        }

        let middle = ClipboardStore(
            directory: fixture.directory, defaults: fixture.defaults, now: { now + 43_200 }
        )
        #expect(middle.temporaryImageCopy(for: reopened) == reopenedCopy)
        try Data("edited".utf8).write(to: editedCopy)
        try setDate(now + 43_200, of: editedCopy)

        let lifetime = ClipboardStore.openedImageLifetime
        let atLimit = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { now + lifetime })
        atLimit.sweepOpenedImages()
        #expect(files.fileExists(atPath: oldCopy.path))

        let later = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { now + lifetime + 60 })
        later.sweepOpenedImages()
        #expect(!files.fileExists(atPath: oldCopy.path))
        #expect(openedFiles == [
            reopenedCopy, editedCopy, other, subfolder, link,
        ].map(\.lastPathComponent).sorted())
    }

    // MARK: Watcher

    @Test func pollWhileOffNeverReads() {
        let store = makeStore()
        let clipboard = FakeClipboard()
        let watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: FakeFrontApps(safari))
        clipboard.changeCount = 1
        clipboard.next = .text("secret")
        watcher.poll()
        #expect(clipboard.reads == 0)
        #expect(store.history.items.isEmpty)
    }

    @Test func copyBeforeTurningOnIsNotRecorded() {
        let store = makeStore()
        let clipboard = FakeClipboard()
        clipboard.changeCount = 5
        clipboard.next = .text("before")
        let watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: FakeFrontApps(safari))
        clipboard.changeCount = 6
        watcher.poll()

        store.isEnabled = true
        watcher.poll()

        #expect(clipboard.reads == 0)
        #expect(store.history.items.isEmpty)
    }

    @Test func oneChangeGivesOneItem() {
        let store = makeStore()
        store.isEnabled = true
        let clipboard = FakeClipboard()
        let watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: FakeFrontApps(safari))
        clipboard.changeCount = 1
        clipboard.next = .text("hello")

        watcher.poll()
        watcher.poll()

        #expect(clipboard.reads == 1)
        #expect(store.history.items.map(\.text) == ["hello"])
        #expect(store.history.items.first?.sourceApp == "Safari")
    }

    @Test func deniedIsNotRead() {
        let store = makeStore()
        store.isEnabled = true
        let clipboard = FakeClipboard()
        clipboard.accessState = .denied
        let watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: FakeFrontApps(safari))
        clipboard.changeCount = 1
        clipboard.next = .text("hello")

        watcher.poll()

        #expect(clipboard.reads == 0)
        #expect(store.history.items.isEmpty)
    }

    @Test func exclusionsAndSourceTransitions() {
        let store = makeStore()
        let board = FakeClipboard()
        let tracker = FrontAppTracker(ownPID: 1)
        let watcher = PasteboardWatcher(clipboard: board, store: store, frontApps: tracker)
        tracker.onWillChange = { watcher.sourceWillChange(from: $0, to: $1) }
        store.onCapturePolicyChange = { watcher.discardPendingChange() }
        store.isEnabled = true
        store.setExcluded(true, bundleID: "  COM.EXAMPLE.Private ")
        let blocked = FrontApp(name: "Private", bundleID: "com.example.private", pid: 2)
        tracker.didActivate(pid: safari.pid) { safari }
        tracker.didActivate(pid: 1) { blocked }
        #expect(tracker.current == safari)
        board.next = .text("test")
        board.changeCount += 1
        tracker.didActivate(pid: blocked.pid) { blocked }
        watcher.poll()
        board.changeCount += 1
        tracker.didActivate(pid: safari.pid) { safari }
        watcher.poll()
        board.changeCount += 1
        tracker.didActivate(pid: 3) { nil }
        #expect(tracker.current == nil)
        watcher.poll()
        board.changeCount += 1
        tracker.didActivate(pid: safari.pid) { safari }
        watcher.poll()
        tracker.didActivate(pid: nil) { safari }
        #expect(tracker.current == nil)
        let blank = FrontApp(name: "Unknown", bundleID: " ", pid: 4)
        tracker.didActivate(pid: blank.pid) { blank }
        board.changeCount += 1
        watcher.poll()
        let running = FakeFrontApps(safari)
        tracker.didActivate(pid: safari.pid) { running.current }
        running.current = nil
        #expect(tracker.current == nil)
        board.changeCount += 1
        watcher.poll()
        tracker.didActivate(pid: safari.pid) { safari }
        board.changeCount += 1
        store.setExcluded(true, bundleID: "com.apple.safari")
        store.setExcluded(false, bundleID: "com.apple.safari")
        watcher.poll()
        store.isEnabled = false
        board.changeCount += 1
        store.isEnabled = true
        watcher.poll()
        #expect(board.reads == 0)
        #expect(store.history.items.isEmpty)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: blocked, at: now)
        #expect(!FileManager.default.fileExists(atPath: fixture.imagesDirectory.path))
        board.changeCount += 1
        board.onRead = { board.changeCount += 1 }
        watcher.poll()
        #expect(store.history.items.isEmpty)
        board.onRead = nil
        watcher.poll()
        #expect(board.reads == 2)
        #expect(store.history.items.first?.copiedAt == now)
        #expect(store.history.items.first?.sourceApp == safari.name)
    }

    @Test func expiryOnIdleReloadAndUnpin() throws {
        var clock = now
        let store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { clock })
        store.isEnabled = true
        store.retention = .oneDay
        store.record(.text("pin"), source: nil, at: now)
        let pin = try #require(store.history.items.first)
        store.setPinned(true, id: pin.id)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now)
        let image = try #require(store.history.items.first.flatMap { store.imageURL(for: $0) })
        store.record(.text("later"), source: nil, at: now + 1)
        store.isEnabled = false
        clock += 86_400
        let board = FakeClipboard()
        PasteboardWatcher(clipboard: board, store: store, frontApps: FakeFrontApps()).poll()
        #expect(board.reads == 0)
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(store.history.items.map(\.text) == ["later", "pin"])
        clock += 1
        let reloaded = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { clock })
        #expect(reloaded.history.items.map(\.text) == ["pin"])
        reloaded.setPinned(false, id: pin.id)
        #expect(reloaded.history.items.isEmpty)
        #expect(makeStore().history.items.isEmpty)
    }

    @Test func expirySkipsUnsafeImageNames() throws {
        let files = FileManager.default
        let store = makeStore()
        store.isEnabled = true
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now - 86_400)
        let pin = try #require(store.history.items.first)
        let pinnedFile = try #require(store.imageURL(for: pin))
        store.setPinned(true, id: pin.id)
        let name = String(repeating: "a", count: 64) + ".png"
        let sentinel = fixture.directory.appendingPathComponent(name)
        let bytes = Data("keep".utf8)
        try bytes.write(to: sentinel)
        let link = fixture.imagesDirectory.appendingPathComponent(name)
        try files.createSymbolicLink(at: link, withDestinationURL: sentinel)
        let folder = fixture.imagesDirectory.appendingPathComponent(String(repeating: "b", count: 64) + ".png")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        var history = store.history
        for malformed in ["", "../" + name, name, folder.lastPathComponent, "bad.png"] {
            history.insert(ClipItem(kind: .image, text: "", imageFile: malformed, copiedAt: now - 86_400))
        }
        try JSONEncoder().encode(history).write(to: fixture.directory.appendingPathComponent("history.json"))
        let reloaded = makeStore()
        reloaded.retention = .oneDay
        #expect(reloaded.history == store.history)
        #expect(files.fileExists(atPath: pinnedFile.path))
        #expect(files.fileExists(atPath: link.path))
        #expect(files.fileExists(atPath: folder.path))
        #expect(try Data(contentsOf: sentinel) == bytes)
    }

    @Test func failedHistoryCommitRollsBackOnlyNewUnreferencedImages() throws {
        let files = FileManager.default
        let store = makeStore()
        store.isEnabled = true
        let png = ClipFixture.png()
        let original = ClipPayload.image(png: png, width: 3, height: 2)
        store.record(original, source: nil, at: now - 86_400)
        let before = store.history
        let pinnedFile = try #require(before.items.first.flatMap { store.imageURL(for: $0) })
        let file = fixture.directory.appendingPathComponent("history.json")
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: false)
        store.retention = .oneDay
        #expect(files.fileExists(atPath: pinnedFile.path))
        try files.removeItem(at: pinnedFile)
        store.record(original, source: nil, at: now)
        #expect(try Data(contentsOf: pinnedFile) == png)
        let fresh = ClipFixture.png(width: 5)
        let payload = ClipPayload.image(png: fresh, width: 5, height: 2)
        let freshFile = fixture.imagesDirectory.appendingPathComponent(ClipFixture.sha(fresh) + ".png")
        store.record(payload, source: nil, at: now)
        #expect(!files.fileExists(atPath: freshFile.path))
        try fresh.write(to: freshFile)
        store.record(payload, source: nil, at: now)
        #expect(try Data(contentsOf: freshFile) == fresh)
        #expect(store.history == before)
        try files.removeItem(at: file)
        store.record(payload, source: nil, at: now)
        #expect(store.history.items.map(\.imageFile) == [freshFile.lastPathComponent])
        #expect(!files.fileExists(atPath: pinnedFile.path))
        #expect(makeStore().history == store.history)
    }

    @Test func refusesSymlinkedImagesDirectoryAndTarget() throws {
        let files = FileManager.default
        let store = makeStore()
        store.isEnabled = true
        let png = ClipFixture.png()
        let payload = ClipPayload.image(png: png, width: 3, height: 2)
        let name = ClipFixture.sha(png) + ".png"
        let outside = fixture.directory.appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: fixture.imagesDirectory, withDestinationURL: outside)
        store.record(payload, source: nil, at: now)
        let target = outside.appendingPathComponent(name)
        #expect(!files.fileExists(atPath: target.path))
        try files.removeItem(at: fixture.imagesDirectory)
        try files.createDirectory(at: fixture.imagesDirectory, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: fixture.imagesDirectory.appendingPathComponent(name), withDestinationURL: target)
        store.record(payload, source: nil, at: now)
        #expect(!files.fileExists(atPath: target.path))
        #expect(store.history.items.isEmpty)
    }

    // MARK: Age limits

    @Test func aLongerAgeLimitRemovesNothing() {
        var clock = now
        let store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { clock })
        store.isEnabled = true
        store.retention = .ninetyDays
        store.record(.text("old"), source: nil, at: now - 60 * 86_400)
        store.record(.text("new"), source: nil, at: now)
        // The first clip is now past the old limit, and nothing has looked since.
        clock += 40 * 86_400
        let revision = store.revision
        store.retention = .sixMonths
        #expect(store.history.items.map(\.text) == ["new", "old"] && store.revision == revision)
        store.retention = .oneYear
        store.retention = .noAgeLimit
        #expect(store.history.items.count == 2 && store.revision == revision)

        store.retention = .sixMonths
        #expect(store.history.items.count == 2)
        store.retention = .thirtyDays
        #expect(store.history.items.isEmpty)
    }

    @Test func savedLongAgeLimitsLoad() {
        for (days, retention) in [(184, ClipboardRetention.sixMonths), (366, .oneYear), (185, .noAgeLimit)] {
            fixture.defaults.set(days, forKey: "clipboard.retentionDays")
            #expect(makeStore().retention == retention)
        }
        let store = makeStore()
        store.retention = .sixMonths
        #expect(fixture.defaults.integer(forKey: "clipboard.retentionDays") == 184)
    }

    // MARK: Text in images

    private var historyJSON: String {
        (try? String(contentsOf: fixture.directory.appendingPathComponent("history.json"), encoding: .utf8)) ?? ""
    }

    /// Records `pngs[index]` and stores `text` for it.
    private func recordRead(_ index: Int, text: String, in store: ClipboardStore, at date: Date? = nil) throws -> ClipItem {
        store.record(.image(png: Self.pngs[index], width: index + 3, height: 2), source: nil, at: date ?? now)
        #expect(store.setImageText(text, forImageFile: imageName(index)))
        return try #require(store.history.items.first)
    }

    @Test func todaysFileLoadsWithTheImageUnread() throws {
        let image = String(repeating: "a", count: 64) + ".png"
        let json = #"""
        {"items":[
            {"id":"00000000-0000-0000-0000-000000000001","kind":"text","text":"hello","rtfFile":"\#(rtfName)","htmlFile":"\#(htmlName)","copiedAt":821692800,"pinned":false},
            {"id":"00000000-0000-0000-0000-000000000002","kind":"image","text":"","imageFile":"\#(image)","pixelWidth":3,"pixelHeight":2,"copiedAt":821692799,"pinned":true}
        ]}
        """#
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fixture.directory.appendingPathComponent("history.json"))
        let store = enabledStore()
        #expect(store.history.items.map(\.imageTextState) == [nil, .notRead])
        #expect(store.history.items[0].hasFormatting)
        #expect(store.unreadImageFiles == [image])

        #expect(store.setImageText("words", forImageFile: image))
        #expect(store.revision == 1 && store.unreadImageFiles == [image])
        #expect(store.unreadImageCounts == (0, 0, 1))
        #expect(store.setImageCodes([], forImageFile: image))
        #expect(store.revision == 2 && store.unreadImageFiles.isEmpty)
        let reloaded = makeStore()
        #expect(reloaded.history == store.history)
        #expect(reloaded.history.items[1].imageTextState == .found("words"))
    }

    @Test func imageTextGoesWithItsClip() throws {
        var clock = now
        let store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { clock })
        store.isEnabled = true
        let removed = try recordRead(0, text: "zanzibar", in: store)
        #expect(historyJSON.contains("zanzibar"))
        store.remove(id: removed.id)
        #expect(!historyJSON.isEmpty && !historyJSON.contains("zanzibar"))

        _ = try recordRead(0, text: "zanzibar", in: store)
        store.deleteUnpinned()
        #expect(!historyJSON.contains("zanzibar"))

        _ = try recordRead(0, text: "zanzibar", in: store)
        clock += 86_400
        store.retention = .oneDay
        #expect(store.history.items.isEmpty && !historyJSON.contains("zanzibar"))
    }

    @Test func smallerLimitRemovesTheTextOfItsImages() throws {
        fixture.defaults.set(2_500, forKey: "clipboard.unpinnedLimit")
        var items = (0..<1_000).map { ClipItem(kind: .text, text: "clip \($0)", copiedAt: now) }
        items.append(ClipItem(kind: .image, text: "", imageFile: imageName(0), imageText: "zanzibar", copiedAt: now))
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(["items": items]).write(to: fixture.directory.appendingPathComponent("history.json"))
        let store = makeStore()
        #expect(store.history.items.last?.imageTextState == .found("zanzibar"))
        store.setLimit(.oneThousand)
        #expect(store.history.items.count == 1_000 && !historyJSON.contains("zanzibar"))
    }

    @Test func droppedImageTextChangesNothing() throws {
        let store = enabledStore()
        recordImage(0, in: store)
        let file = imageName(0)

        store.isEnabled = false
        #expect(store.unreadImageFiles.isEmpty && !store.setImageText("words", forImageFile: file))
        #expect(store.unreadImageCounts == (0, 0, 0) && !store.setImageCodes(["a"], forImageFile: file))
        store.isEnabled = true
        store.readsImageText = false
        #expect(store.unreadImageFiles.isEmpty && !store.setImageText("words", forImageFile: file))
        #expect(store.unreadImageCounts == (0, 0, 0) && !store.setImageCodes(["a"], forImageFile: file))
        store.readsImageText = true
        #expect(store.revision == 1 && store.unreadImageFiles == [file] && store.unreadImageCounts == (1, 0, 0))

        store.remove(id: try #require(store.history.items.first?.id))
        #expect(!store.setImageText("words", forImageFile: file) && !store.setImageCodes(["a"], forImageFile: file))
        #expect(store.revision == 2 && store.history.items.isEmpty)
    }

    @Test func turningImageTextOffRemovesIt() throws {
        let store = enabledStore()
        #expect(store.readsImageText)
        _ = try recordRead(0, text: "zanzibar", in: store)
        _ = try recordRead(1, text: "", in: store)
        let revision = store.revision

        store.readsImageText = false
        #expect(store.revision == revision + 1)
        #expect(store.history.items.map(\.imageTextState) == [.notRead, .notRead])
        #expect(!historyJSON.contains("zanzibar"))
        #expect(fixture.defaults.bool(forKey: ClipboardStore.imageTextOffKey))
        #expect(!makeStore().readsImageText)

        store.readsImageText = true
        #expect(makeStore().readsImageText)
        #expect(store.revision == revision + 1 && store.unreadImageFiles == [imageName(1), imageName(0)])
    }

    /// Records `pngs[index]` with `payloads` as its codes and no text read.
    private func recordCodes(_ index: Int, _ payloads: [String], in store: ClipboardStore) throws -> ClipItem {
        recordImage(index, in: store)
        #expect(store.setImageCodes(payloads, forImageFile: imageName(index)))
        return try #require(store.history.items.first)
    }

    @Test func codesGoWithTheirClipAndTheSetting() throws {
        let store = enabledStore()
        let removed = try recordCodes(0, ["zanzibar"], in: store)
        #expect(historyJSON.contains("zanzibar"))
        #expect(makeStore().history.items.first?.imageCodesState == .found([ImageCode(text: "zanzibar")]))
        store.remove(id: removed.id)
        #expect(!historyJSON.isEmpty && !historyJSON.contains("zanzibar"))

        _ = try recordCodes(0, ["zanzibar"], in: store)
        #expect(store.delete(store.history.deletionPlan(.everything, now: now)) == .deleted(count: 1))
        #expect(!historyJSON.contains("zanzibar"))

        _ = try recordCodes(0, ["zanzibar"], in: store)
        let revision = store.revision
        store.readsImageText = false
        #expect(store.revision == revision + 1 && !historyJSON.contains("zanzibar"))
        #expect(store.history.items.map(\.imageCodesState) == [.notRead])
    }

    @Test func secretsInCodesAreNeverSaved() throws {
        let store = enabledStore()
        _ = try recordCodes(0, [
            "WIFI:S:Harbour;P:hunter22;;", "OTPAUTH://totp/Example:me?secret=JBSWY3DPEHPK3PXP",
        ], in: store)
        #expect(historyJSON.contains("Harbour") && historyJSON.contains("Example:me"))
        #expect(!historyJSON.contains("hunter22") && !historyJSON.contains("JBSWY3DPEHPK3PXP"))
    }

    @Test func imageTextStaysOnWhenItsTextCannotBeRemoved() throws {
        let store = enabledStore()
        _ = try recordRead(0, text: "zanzibar", in: store)
        let before = store.history
        let revision = store.revision
        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        store.readsImageText = false
        #expect(store.readsImageText && !fixture.defaults.bool(forKey: ClipboardStore.imageTextOffKey))
        #expect(store.history == before && store.revision == revision)

        try FileManager.default.removeItem(at: file)
        store.readsImageText = false
        #expect(!store.readsImageText && fixture.defaults.bool(forKey: ClipboardStore.imageTextOffKey))
        #expect(store.history.items.map(\.imageTextState) == [.notRead] && !historyJSON.contains("zanzibar"))
    }

    @Test func imageTextTurnsOffWithoutASaveWhenNoneWasRead() throws {
        let store = enabledStore()
        recordImage(0, in: store)
        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.readsImageText = false
        #expect(!store.readsImageText && fixture.defaults.bool(forKey: ClipboardStore.imageTextOffKey))
    }

    @Test func unreadImagesAreReported() throws {
        let store = makeStore()
        var reported: [String?] = []
        store.onUnreadImages = { reported.append($0) }
        store.isEnabled = true
        #expect(reported == [nil])

        store.record(.text("hello"), source: nil, at: now)
        recordImage(0, in: store)
        #expect(reported == [nil, imageName(0)])
        store.setImageText("words", forImageFile: imageName(0))
        recordImage(0, in: store)
        #expect(store.history.items.first?.imageTextState == .found("words"))
        // Its codes are not read.
        #expect(reported == [nil, imageName(0), imageName(0)])
        store.setImageCodes(["a"], forImageFile: imageName(0))
        recordImage(0, in: store)
        #expect(store.history.items.first?.imageCodesState == .found([ImageCode(text: "a")]))
        #expect(reported.count == 3)

        store.readsImageText = false
        recordImage(1, in: store)
        store.isEnabled = false
        recordImage(2, in: store)
        #expect(reported.count == 3)
        store.isEnabled = true
        store.readsImageText = true
        #expect(reported == [nil, imageName(0), imageName(0), nil, nil])
    }

    @Test func plainPayloadOfAnImageIsItsText() throws {
        let store = enabledStore()
        let image = ClipPayload.image(png: Self.pngs[0], width: 3, height: 2)
        recordImage(0, in: store)
        func payload(plainText: Bool) throws -> ClipPayload? {
            store.payload(for: try #require(store.history.items.first), plainText: plainText)
        }
        #expect(try payload(plainText: true) == image)
        for (text, expected) in [("words", ClipPayload.text("words")), ("", image), (nil, image)] {
            store.setImageText(text, forImageFile: imageName(0))
            #expect(try payload(plainText: true) == expected)
            #expect(try payload(plainText: false) == image)
        }
    }

    // MARK: Formatting

    private let rtf = Data(#"{\rtf1\ansi {\b hello}}"#.utf8)
    private let html = Data("<b>hello</b>".utf8)

    private var rtfName: String { ClipFixture.sha(rtf) + ".rtf" }
    private var htmlName: String { ClipFixture.sha(html) + ".html" }

    private func enabledStore() -> ClipboardStore {
        let store = makeStore()
        store.isEnabled = true
        return store
    }

    /// A history file as written before formatting was kept.
    private static let oldFile = #"""
    {"items":[
        {"id":"00000000-0000-0000-0000-000000000001","kind":"text","text":"pinned note","sourceApp":"Notes","copiedAt":821692800,"pinned":true},
        {"id":"00000000-0000-0000-0000-000000000002","kind":"text","text":"hello","sourceApp":"Safari","copiedAt":821692799.5,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000003","kind":"code","text":"let x = 1;\nlet y = 2;","sourceApp":"Xcode","copiedAt":821692798,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000004","kind":"link","text":"https:\/\/a.example","copiedAt":821692797,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000005","kind":"color","text":"#E8A33D","copiedAt":821692796,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000006","kind":"file","text":"\/tmp\/a\n\/tmp\/b","sourceApp":"Finder","copiedAt":821692795,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000007","kind":"image","text":"","imageFile":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png","pixelWidth":3,"pixelHeight":2,"copiedAt":821692794,"pinned":false}
    ]}
    """#

    @Test func oldFileLoadsAndSurvivesARewrite() throws {
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data(Self.oldFile.utf8).write(to: fixture.directory.appendingPathComponent("history.json"))
        let store = enabledStore()
        let old = store.history.items
        #expect(old.map(\.kind) == [.text, .text, .code, .link, .color, .file, .image])
        #expect(old.first?.pinned == true)
        #expect(store.payload(for: old[1]) == .text("hello"))

        store.record(.formattedText("new", rtf: rtf, html: html), source: safari, at: now + 1)

        let reloaded = makeStore()
        #expect(reloaded.history == store.history)
        #expect(Array(reloaded.history.items.dropFirst()) == old)
        #expect(reloaded.history.items.first?.hasFormatting == true)
    }

    @Test func formattedTextReloadsWithItsBytes() throws {
        let store = enabledStore()
        let payload = ClipPayload.formattedText("hello", rtf: rtf, html: html)
        store.record(payload, source: safari, at: now)

        let reloaded = makeStore()
        let item = try #require(reloaded.history.items.first)
        #expect(item.kind == .text && item.text == "hello" && item.sourceApp == "Safari")
        #expect(item.rtfFile == rtfName && item.htmlFile == htmlName)
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted())
        #expect(reloaded.payload(for: item) == payload)
        #expect(reloaded.payload(for: item, plainText: true) == .text("hello"))

        try FileManager.default.removeItem(at: fixture.formatsDirectory.appendingPathComponent(rtfName))
        #expect(reloaded.payload(for: item) == .formattedText("hello", rtf: nil, html: html))
        try FileManager.default.removeItem(at: fixture.formatsDirectory.appendingPathComponent(htmlName))
        #expect(reloaded.payload(for: item) == .text("hello"))
    }

    @Test func formattedTextKeepsTheTextGuards() {
        let store = makeStore()
        store.record(.formattedText("off", rtf: rtf, html: html), source: safari, at: now)
        store.isEnabled = true
        store.setExcluded(true, bundleID: "com.apple.Safari")
        store.record(.formattedText("excluded", rtf: rtf, html: html), source: safari, at: now)
        let long = String(repeating: "x", count: ClipboardHistory.maxTextLength + 1)
        for text in [" \n\t ", long] {
            store.record(.formattedText(text, rtf: rtf, html: html), source: nil, at: now)
        }
        #expect(store.history.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.formatsDirectory.path))
    }

    @Test func unusableFormatsAreDroppedOnTheirOwn() throws {
        let store = enabledStore()
        let largest = Data(repeating: 65, count: ClipboardStore.maxFormatBytes)
        let oversized = largest + Data([65])
        store.record(.formattedText("one", rtf: oversized, html: html), source: nil, at: now)
        #expect(store.history.items.first?.rtfFile == nil)
        #expect(store.history.items.first?.htmlFile == htmlName)
        store.record(.formattedText("two", rtf: largest, html: Data()), source: nil, at: now)
        #expect(store.history.items.first?.rtfFile == ClipFixture.sha(largest) + ".rtf")
        #expect(store.history.items.first?.htmlFile == nil)
        store.record(.formattedText("three", rtf: oversized, html: oversized), source: nil, at: now)
        let plain = try #require(store.history.items.first)
        #expect(plain.text == "three" && !plain.hasFormatting)
        #expect(store.payload(for: plain) == .text("three"))
    }

    @Test func unwritableFormatsKeepTheText() throws {
        let files = FileManager.default
        try files.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: fixture.formatsDirectory)
        let store = enabledStore()
        store.record(.formattedText("one", rtf: rtf, html: html), source: nil, at: now)
        #expect(store.history.items.map(\.text) == ["one"])
        #expect(store.history.items.first?.hasFormatting == false)

        try files.removeItem(at: fixture.formatsDirectory)
        let blocked = fixture.formatsDirectory.appendingPathComponent(rtfName)
        try files.createDirectory(at: blocked, withIntermediateDirectories: true)
        store.record(.formattedText("two", rtf: rtf, html: html), source: nil, at: now)
        let item = try #require(store.history.items.first)
        #expect(item.text == "two" && item.rtfFile == nil && item.htmlFile == htmlName)
        #expect(files.fileExists(atPath: blocked.path))
    }

    @Test func refusesSymlinkedFormatsDirectoryAndTarget() throws {
        let files = FileManager.default
        let store = enabledStore()
        let outside = fixture.directory.appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: fixture.formatsDirectory, withDestinationURL: outside)
        store.record(.formattedText("hello", rtf: rtf, html: nil), source: nil, at: now)
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(store.history.items.first?.hasFormatting == false)

        let target = outside.appendingPathComponent(rtfName)
        let linked = ClipItem(kind: .text, text: "hello", rtfFile: rtfName, copiedAt: now)
        try rtf.write(to: target)
        #expect(store.payload(for: linked) == .text("hello"))
        _ = makeStore()
        #expect(files.fileExists(atPath: target.path))

        try files.removeItem(at: fixture.formatsDirectory)
        try files.createDirectory(at: fixture.formatsDirectory, withIntermediateDirectories: false)
        let link = fixture.formatsDirectory.appendingPathComponent(rtfName)
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        store.record(.formattedText("hello", rtf: rtf, html: nil), source: nil, at: now)
        #expect(store.history.items.first?.hasFormatting == false)
        #expect(store.payload(for: linked) == .text("hello"))
        #expect(try Data(contentsOf: target) == rtf)
    }

    @Test func unsafeFormatNamesAreNotRead() throws {
        let store = enabledStore()
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        try rtf.write(to: fixture.directory.appendingPathComponent(rtfName))
        try rtf.write(to: fixture.formatsDirectory.appendingPathComponent("bad.rtf"))
        for name in ["", "bad.rtf", "../" + rtfName, htmlName, rtfName.uppercased()] {
            let item = ClipItem(kind: .text, text: "hello", rtfFile: name, copiedAt: now)
            #expect(store.payload(for: item) == .text("hello"))
        }
        let swapped = ClipItem(kind: .text, text: "hello", htmlFile: rtfName, copiedAt: now)
        #expect(store.payload(for: swapped) == .text("hello"))
    }

    @Test func formatFilesGoWithTheirLastClip() throws {
        let store = enabledStore()
        store.record(.formattedText("one", rtf: rtf, html: html), source: nil, at: now)
        store.record(.formattedText("two", rtf: rtf, html: nil), source: nil, at: now)
        let two = try #require(store.history.items.first)
        let one = try #require(store.history.items.last)
        store.remove(id: one.id)
        #expect(fixture.formatFiles == [rtfName])
        store.remove(id: two.id)
        #expect(fixture.formatFiles.isEmpty)

        store.record(.formattedText("one", rtf: rtf, html: html), source: nil, at: now)
        store.deleteUnpinned()
        #expect(fixture.formatFiles.isEmpty)
    }

    @Test func expiryAndEvictionDeleteFormatFiles() {
        let store = enabledStore()
        store.record(.formattedText("old", rtf: rtf, html: html), source: nil, at: now - 86_400)
        #expect(fixture.formatFiles.count == 2)
        store.retention = .oneDay
        #expect(store.history.items.isEmpty)
        #expect(fixture.formatFiles.isEmpty)

        store.record(.formattedText("first", rtf: rtf, html: html), source: nil, at: now)
        for index in 1..<ClipboardHistory.unpinnedLimit {
            store.record(.text("item \(index)"), source: nil, at: now)
        }
        #expect(fixture.formatFiles.count == 2)
        store.record(.text("last"), source: nil, at: now)
        #expect(!store.history.items.contains { $0.text == "first" })
        #expect(fixture.formatFiles.isEmpty)
    }

    @Test func mergeDeletesTheFormatsItReplaces() throws {
        let store = enabledStore()
        let formatted = ClipPayload.formattedText("hello", rtf: rtf, html: html)
        let other = Data("<i>hello</i>".utf8)
        store.record(formatted, source: nil, at: now)
        store.record(.formattedText("hello", rtf: nil, html: other), source: nil, at: now + 1)
        #expect(fixture.formatFiles == [ClipFixture.sha(other) + ".html"])

        store.record(formatted, source: nil, at: now + 2)
        store.record(.text("hello"), source: nil, at: now + 3)
        #expect(fixture.formatFiles.isEmpty)
        #expect(store.payload(for: try #require(store.history.items.first)) == .text("hello"))

        store.record(formatted, source: nil, at: now + 4)
        let oversized = Data(repeating: 65, count: ClipboardStore.maxFormatBytes + 1)
        store.record(.formattedText("hello", rtf: nil, html: oversized), source: nil, at: now + 5)
        #expect(fixture.formatFiles.isEmpty)
        #expect(store.history.items.count == 1)
        #expect(store.history.items.first?.hasFormatting == false)
    }

    @Test func failedCommitRollsBackOnlyNewFormats() throws {
        let files = FileManager.default
        let store = enabledStore()
        store.record(.formattedText("one", rtf: rtf, html: nil), source: nil, at: now)
        let before = store.history
        let file = fixture.directory.appendingPathComponent("history.json")
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: false)

        store.record(.formattedText("two", rtf: rtf, html: html), source: nil, at: now)
        #expect(store.history == before)
        #expect(fixture.formatFiles == [rtfName])

        store.remove(id: try #require(before.items.first?.id))
        #expect(store.history == before)
        #expect(fixture.formatFiles == [rtfName])

        // A file that was already there is not this change's to delete.
        try html.write(to: fixture.formatsDirectory.appendingPathComponent(htmlName))
        store.record(.formattedText("two", rtf: nil, html: html), source: nil, at: now)
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted())
    }

    @Test func launchSweepDeletesOnlyUnusedFormatFiles() throws {
        let files = FileManager.default
        let store = enabledStore()
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        let unused = String(repeating: "a", count: 64)
        let folder = String(repeating: "b", count: 64) + ".rtf"
        let link = String(repeating: "c", count: 64) + ".html"
        for name in [unused + ".rtf", unused + ".html", unused + ".png", "notes.rtf"] {
            try rtf.write(to: fixture.formatsDirectory.appendingPathComponent(name))
        }
        try files.createDirectory(
            at: fixture.formatsDirectory.appendingPathComponent(folder), withIntermediateDirectories: false
        )
        try files.createSymbolicLink(
            at: fixture.formatsDirectory.appendingPathComponent(link),
            withDestinationURL: fixture.formatsDirectory.appendingPathComponent(rtfName)
        )

        let reloaded = makeStore()

        #expect(fixture.formatFiles == [rtfName, htmlName, unused + ".png", "notes.rtf", folder, link].sorted())
        #expect(reloaded.history == store.history)
    }

    @Test func launchSweepWaitsForAHistoryThatLoads() throws {
        let files = FileManager.default
        let store = enabledStore()
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        let historyURL = fixture.directory.appendingPathComponent("history.json")
        let saved = try Data(contentsOf: historyURL)
        let kept = [rtfName, htmlName].sorted()

        try Data("not json".utf8).write(to: historyURL)
        #expect(makeStore().history.items.isEmpty)
        #expect(fixture.formatFiles == kept)

        try saved.write(to: historyURL)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: historyURL.path)
        #expect(makeStore().history.items.isEmpty)
        #expect(fixture.formatFiles == kept)

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)
        #expect(makeStore().history == store.history)
        #expect(fixture.formatFiles == kept)

        try files.removeItem(at: historyURL)
        #expect(makeStore().history.items.isEmpty)
        #expect(fixture.formatFiles.isEmpty)
    }

    // MARK: Edit and rename

    /// Makes every save fail until `history.json` is removed.
    private func breakSaving() throws {
        let file = fixture.directory.appendingPathComponent("history.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    }

    private func id(of text: String, in store: ClipboardStore) throws -> UUID {
        try #require(store.history.items.first { $0.text == text }?.id)
    }

    private let draft = ClipEditDraft(name: "Name", text: "draft")

    @Test func editIsSavedOnceAndReloads() throws {
        let store = enabledStore()
        store.record(.text("hello"), source: safari, at: now)
        let id = try id(of: "hello", in: store)
        store.setEditDraft(draft, id: id)
        let (revision, copies) = (store.revision, store.copiesRecorded)
        #expect(store.update(id: id, name: "Greeting", text: "edited") == nil)
        #expect(store.revision == revision + 1 && store.copiesRecorded == copies)
        #expect(store.editDrafts.isEmpty)
        let reloaded = makeStore().history
        #expect(reloaded == store.history)
        #expect(reloaded.items.map(\.text) == ["edited"] && reloaded.items.map(\.name) == ["Greeting"])
    }

    @Test func editRemovesFormatFilesNoOtherClipUses() throws {
        let store = enabledStore()
        store.record(.formattedText("one", rtf: rtf, html: html), source: nil, at: now)
        store.record(.formattedText("two", rtf: rtf, html: nil), source: nil, at: now)
        #expect(store.update(id: try id(of: "one", in: store), name: "Named", text: "one") == nil)
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted())
        #expect(store.update(id: try id(of: "one", in: store), name: "Named", text: "edited") == nil)
        #expect(fixture.formatFiles == [rtfName])
        #expect(store.update(id: try id(of: "two", in: store), name: nil, text: "edited too") == nil)
        #expect(fixture.formatFiles.isEmpty)
    }

    @Test func failedEditChangesNothing() throws {
        let store = enabledStore()
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        let id = try id(of: "hello", in: store)
        store.setEditDraft(draft, id: id)
        let (before, revision) = (store.history, store.revision)
        try breakSaving()
        #expect(store.update(id: id, name: "Name", text: "draft") == .notSaved)
        #expect(store.update(id: id, name: "Name", text: " ") == .empty)
        #expect(store.history == before && store.revision == revision)
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted())
        #expect(store.editDrafts == [id: draft])

        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("history.json"))
        #expect(store.update(id: id, name: "Name", text: "draft") == nil)
        #expect(fixture.formatFiles.isEmpty && store.editDrafts.isEmpty)
    }

    @Test func updateWithoutAChangeOnlyRemovesTheDraft() throws {
        let store = enabledStore()
        store.record(.text("hello"), source: nil, at: now)
        let id = try id(of: "hello", in: store)
        store.setEditDraft(draft, id: id)
        let revision = store.revision
        #expect(store.update(id: id, name: " ", text: "hello") == nil)
        #expect(store.revision == revision && store.editDrafts.isEmpty)
    }

    @Test func draftsGoWithTheirClips() throws {
        let store = enabledStore()
        for text in ["pinned", "a", "b"] { store.record(.text(text), source: nil, at: now) }
        let pinned = try id(of: "pinned", in: store)
        store.setPinned(true, id: pinned)
        for item in store.history.items { store.setEditDraft(draft, id: item.id) }
        #expect(store.editDrafts.count == 3)
        store.remove(id: try id(of: "a", in: store))
        #expect(Set(store.editDrafts.keys) == [pinned, try id(of: "b", in: store)])
        store.deleteUnpinned()
        #expect(store.editDrafts == [pinned: draft])

        store.record(.text("oldest"), source: nil, at: now)
        store.setEditDraft(draft, id: try id(of: "oldest", in: store))
        for index in 1..<ClipboardHistory.unpinnedLimit {
            store.record(.text("item \(index)"), source: nil, at: now)
        }
        #expect(store.editDrafts.count == 2)
        store.record(.text("last"), source: nil, at: now)
        #expect(store.editDrafts == [pinned: draft])
    }

    @Test func noDraftForAClipThatIsNotThere() throws {
        let store = enabledStore()
        store.record(.text("hello"), source: nil, at: now)
        store.setEditDraft(draft, id: UUID())
        #expect(store.editDrafts.isEmpty)
        let id = try id(of: "hello", in: store)
        store.setEditDraft(draft, id: id)
        store.setEditDraft(nil, id: id)
        #expect(store.editDrafts.isEmpty)
    }

    // MARK: Delete a time range or everything

    @Test func recordKeepsTheCopyTime() throws {
        let store = enabledStore()
        store.record(.text("text"), source: nil, at: now - 4)
        store.record(.formattedText("formatted", rtf: rtf, html: nil), source: nil, at: now - 3)
        store.record(.files(["/tmp/a"]), source: nil, at: now - 2)
        store.record(.image(png: ClipFixture.png(), width: 3, height: 2), source: nil, at: now - 1)
        store.moveToTop(id: try id(of: "text", in: store), at: now)
        #expect(store.history.items.map(\.recordedAt) == [now - 4, now - 1, now - 2, now - 3])
        #expect(store.history.items.map(\.copiedAt) == [now, now - 1, now - 2, now - 3])
        #expect(makeStore().history == store.history)

        store.record(.text("text"), source: nil, at: now + 1)
        #expect(store.history.items.first?.recordedAt == now + 1 && store.history.items.count == 4)
    }

    @Test func deleteRemovesEverythingOfItsClips() throws {
        let store = enabledStore()
        let gone = ClipFixture.png()
        let kept = ClipFixture.png(width: 5)
        store.record(.formattedText("kept", rtf: rtf, html: nil), source: nil, at: now - 1_000)
        let keptImage = try recordImage(kept, in: store, at: now - 1_000)
        store.record(.formattedText("gone", rtf: rtf, html: html), source: nil, at: now - 10)
        let goneImage = try recordImage(gone, in: store, at: now - 5)
        store.setImageText("zanzibar", forImageFile: try #require(goneImage.imageFile))
        for item in [keptImage, goneImage] { #expect(store.temporaryImageCopy(for: item) != nil) }
        for item in store.history.items { store.setEditDraft(draft, id: item.id) }
        let historyURL = fixture.directory.appendingPathComponent("history.json")
        #expect(try String(contentsOf: historyURL, encoding: .utf8).contains("zanzibar"))
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted() && imageFiles.count == 2)
        let (revision, copies) = (store.revision, store.copiesRecorded)

        #expect(store.delete(store.history.deletionPlan(.last5Minutes, now: now)) == .deleted(count: 2))
        let keptText = try id(of: "kept", in: store)
        #expect(store.history.items.map(\.id) == [keptImage.id, keptText])
        #expect(imageFiles == [ClipFixture.sha(kept) + ".png"])
        #expect(fixture.formatFiles == [rtfName])
        #expect(openedFiles == [copyName(kept)])
        #expect(Set(store.editDrafts.keys) == [keptImage.id, keptText])
        #expect(store.revision == revision + 1 && store.copiesRecorded == copies)
        #expect(try !String(contentsOf: historyURL, encoding: .utf8).contains("zanzibar"))
        #expect(makeStore().history == store.history)
    }

    @Test func deleteRemovesOnlyWhatWasPlanned() throws {
        let store = enabledStore()
        for text in ["a", "b", "c"] { store.record(.text(text), source: nil, at: now - 10) }
        let range = store.history.deletionPlan(.lastHour, now: now)
        store.record(.text("later"), source: nil, at: now)
        store.setPinned(true, id: try id(of: "b", in: store))
        #expect(store.delete(range) == .deleted(count: 2))
        #expect(store.history.items.map(\.text) == ["later", "b"])

        let everything = store.history.deletionPlan(.everything, now: now)
        store.setPinned(true, id: try id(of: "later", in: store))
        store.record(.text("last"), source: nil, at: now)
        #expect(store.delete(everything) == .deleted(count: 2))
        #expect(store.history.items.map(\.text) == ["last"])

        let revision = store.revision
        #expect(store.delete(everything) == .deleted(count: 0))
        #expect(store.revision == revision)
    }

    @Test func failedDeleteChangesNothing() throws {
        let store = enabledStore()
        store.record(.formattedText("hello", rtf: rtf, html: html), source: nil, at: now)
        let image = try recordImage(ClipFixture.png(), in: store, at: now)
        #expect(store.temporaryImageCopy(for: image) != nil)
        store.setEditDraft(draft, id: image.id)
        let (before, revision) = (store.history, store.revision)
        try breakSaving()
        #expect(store.delete(before.deletionPlan(.everything, now: now)) == .notSaved)
        #expect(store.history == before && store.revision == revision)
        #expect(fixture.formatFiles == [rtfName, htmlName].sorted() && imageFiles.count == 1)
        #expect(openedFiles.count == 1 && store.editDrafts == [image.id: draft])
    }

    @Test func deletedCopyOnTheClipboardIsNotRecordedAgain() {
        let store = enabledStore()
        let clipboard = FakeClipboard()
        let watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: FakeFrontApps(safari))
        clipboard.changeCount = 1
        clipboard.next = .text("hello")
        watcher.poll()
        #expect(store.history.items.count == 1)
        #expect(store.delete(store.history.deletionPlan(.everything, now: now)) == .deleted(count: 1))
        watcher.poll()
        #expect(store.history.items.isEmpty && clipboard.reads == 1 && clipboard.writes.isEmpty)
    }

    // MARK: SystemClipboard

    @Test func formattedTextIsRead() {
        withPasteboard { pasteboard in
            let clipboard = SystemClipboard(pasteboard: pasteboard)
            @MainActor func read(_ types: [(NSPasteboard.PasteboardType, Data)]) -> ClipPayload? {
                let item = NSPasteboardItem()
                for (type, data) in types {
                    item.setData(data, forType: type)
                }
                pasteboard.clearContents()
                pasteboard.writeObjects([item])
                return clipboard.read()
            }
            let string = (NSPasteboard.PasteboardType.string, Data("hello".utf8))
            #expect(read([(.rtf, rtf), (.html, html), string]) == .formattedText("hello", rtf: rtf, html: html))
            #expect(read([(.html, html), string]) == .formattedText("hello", rtf: nil, html: html))
            #expect(read([(.rtf, rtf), (.html, Data()), string]) == .formattedText("hello", rtf: rtf, html: nil))
            #expect(read([(.rtf, Data()), string]) == .text("hello"))
            #expect(read([(.png, ClipFixture.png()), (.html, html), string])
                == .formattedText("hello", rtf: nil, html: html))
            let file = (NSPasteboard.PasteboardType.fileURL, Data("file:///tmp/a.txt".utf8))
            #expect(read([file, (.html, html), string]) == .files(["/tmp/a.txt"]))
            let concealed = (NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), Data())
            #expect(read([(.rtf, rtf), (.html, html), string, concealed]) == nil)
        }
    }

    @Test func severalItemsReadAsPlainText() {
        withPasteboard { pasteboard in
            let items = ["one", "two"].map { text in
                let item = NSPasteboardItem()
                item.setString(text, forType: .string)
                item.setData(rtf, forType: .rtf)
                item.setData(html, forType: .html)
                return item
            }
            pasteboard.clearContents()
            pasteboard.writeObjects(items)
            #expect(SystemClipboard(pasteboard: pasteboard).read() == .text("one\ntwo"))
        }
    }

    @Test func formattedTextIsWritten() {
        withPasteboard { pasteboard in
            let clipboard = SystemClipboard(pasteboard: pasteboard)
            clipboard.write(.formattedText("hello", rtf: rtf, html: html))
            #expect(pasteboard.pasteboardItems?.count == 1)
            let written: Set<NSPasteboard.PasteboardType> = [.rtf, .html, .string, SystemClipboard.ownWriteType]
            #expect(written.isSubset(of: pasteboard.pasteboardItems?.first?.types ?? []))
            #expect(pasteboard.data(forType: .rtf) == rtf)
            #expect(pasteboard.data(forType: .html) == html)
            #expect(pasteboard.string(forType: .string) == "hello")
            #expect(clipboard.read() == nil)

            clipboard.write(.formattedText("hello", rtf: nil, html: html))
            #expect(pasteboard.data(forType: .rtf) == nil)
            #expect(pasteboard.data(forType: .html) == html)
            #expect(pasteboard.types?.contains(SystemClipboard.ownWriteType) == true)
        }
    }

    @Test func currentTextDefaultReadsFormattedText() {
        let clipboard = FakeClipboard()
        clipboard.next = .formattedText("hello", rtf: rtf, html: nil)
        #expect(clipboard.currentText() == "hello")
    }

    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try body(pasteboard)
    }

    @Test func ownWriteReadsBackNil() {
        withPasteboard { pasteboard in
            let clipboard = SystemClipboard(pasteboard: pasteboard)
            clipboard.write(.text("mine"))
            #expect(pasteboard.string(forType: .string) == "mine")
            #expect(clipboard.read() == nil)
        }
    }

    @Test func plainStringReadsAsText() {
        withPasteboard { pasteboard in
            pasteboard.clearContents()
            pasteboard.setString("hello", forType: .string)
            #expect(SystemClipboard(pasteboard: pasteboard).read() == .text("hello"))
        }
    }

    @Test func concealedStringIsSkipped() {
        withPasteboard { pasteboard in
            pasteboard.clearContents()
            pasteboard.setString("hunter2", forType: .string)
            pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            #expect(SystemClipboard(pasteboard: pasteboard).read() == nil)
        }
    }

    @Test func fileURLPlusStringReadsAsFiles() {
        withPasteboard { pasteboard in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: "/tmp/a.txt").absoluteString, forType: .fileURL)
            item.setString("a.txt", forType: .string)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            #expect(SystemClipboard(pasteboard: pasteboard).read() == .files(["/tmp/a.txt"]))
        }
    }

    @Test func pngOnlyReadsAsImage() {
        withPasteboard { pasteboard in
            pasteboard.clearContents()
            pasteboard.setData(ClipFixture.png(width: 5, height: 4), forType: .png)
            guard case .image(let png, let width, let height)? = SystemClipboard(pasteboard: pasteboard).read() else {
                Issue.record("expected an image")
                return
            }
            #expect(width == 5)
            #expect(height == 4)
            #expect(NSBitmapImageRep(data: png)?.pixelsWide == 5)
        }
    }

    @Test func performerCopyIsMarkedOwnWrite() {
        withPasteboard { pasteboard in
            SystemActionPerformer(pasteboard: pasteboard).perform(.copyText("42"))
            #expect(pasteboard.string(forType: .string) == "42")
            #expect(SystemClipboard(pasteboard: pasteboard).read() == nil)
        }
    }
}
