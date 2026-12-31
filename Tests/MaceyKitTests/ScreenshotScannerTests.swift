import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

/// A folder that is not there: gives what the test sets and counts what it is asked.
final class StubScreenshotFolder: ScreenshotFolderAccess, @unchecked Sendable {
    final class Watch: ScreenshotWatch, @unchecked Sendable {
        let folder: URL
        let onChange: @Sendable () -> Void
        private let lock = NSLock()
        private var cancelled = false

        init(folder: URL, onChange: @escaping @Sendable () -> Void) {
            self.folder = folder
            self.onChange = onChange
        }

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private struct State {
        var location: String?
        var listing = ScreenshotListing.files([], placeholders: 0)
        var files: [String: ScreenshotFile] = [:]
        var listed: [String] = []
        var checked: [String] = []
        var watches: [Watch] = []
        var hold: DispatchSemaphore?
        var checks: [String: ScreenshotFileCheck] = [:]
        var checkedNow: [String] = []
        var png = ScreenshotImageLoad.image(png: Data([1]), width: 1, height: 1)
        var loaded: [String] = []
        var holdsPNG = false
        var heldPNGs: [CheckedContinuation<Void, Never>] = []
        var thumbnail: ScreenshotPicture?
        var thumbnails: [String] = []
    }

    private let lock = NSLock()
    private var state = State()

    private func with<T>(_ body: (inout State) -> T) -> T {
        lock.withLock { body(&state) }
    }

    /// The paths listed so far.
    var listed: [String] { with { $0.listed } }
    /// The names `file(at:)` was asked for.
    var checked: [String] { with { $0.checked } }
    var watches: [Watch] { with { $0.watches } }
    var activeWatches: [Watch] { watches.filter { !$0.isCancelled } }

    func setLocation(_ location: String?) { with { $0.location = location } }
    func setListing(_ listing: ScreenshotListing) { with { $0.listing = listing } }
    /// What `file(at:)` gives for the file's name; nil when it is gone.
    func setFile(_ file: ScreenshotFile?, named name: String) { with { $0.files[name] = file } }

    /// Both what a listing gives and what `file(at:)` gives.
    func setFiles(_ files: [ScreenshotFile]) {
        with {
            $0.listing = .files(files, placeholders: 0)
            $0.files = Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0) })
        }
    }

    /// Makes listings wait for `signal()` on the result. What they give is fixed when they begin.
    func holdListings() -> DispatchSemaphore {
        let hold = DispatchSemaphore(value: 0)
        with { $0.hold = hold }
        return hold
    }

    func stopHolding() { with { $0.hold = nil } }

    func location() -> String? { with { $0.location } }

    func list(_ folder: URL) -> ScreenshotListing {
        let (listing, hold) = with { state in
            state.listed.append(folder.path)
            return (state.listing, state.hold)
        }
        hold?.wait()
        return listing
    }

    func watch(_ folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ScreenshotWatch)? {
        let watch = Watch(folder: folder, onChange: onChange)
        with { $0.watches.append(watch) }
        return watch
    }

    func file(at url: URL) -> ScreenshotFile? {
        with {
            $0.checked.append(url.lastPathComponent)
            return $0.files[url.lastPathComponent]
        }
    }

    /// The names `check` was asked for.
    var checkedNow: [String] { with { $0.checkedNow } }
    /// The names `png(at:)` was asked for.
    var loaded: [String] { with { $0.loaded } }
    /// How many `png(at:)` calls wait for `releasePNGs()`.
    var heldPNGs: Int { with { $0.heldPNGs.count } }
    /// The names and sizes `thumbnail(at:maxPixel:)` was asked for.
    var thumbnails: [String] { with { $0.thumbnails } }

    /// What `check` gives for the file's name instead of the file `file(at:)` gives; nil for that one again.
    func setCheck(_ check: ScreenshotFileCheck?, named name: String) { with { $0.checks[name] = check } }
    func setPNG(_ load: ScreenshotImageLoad) { with { $0.png = load } }
    func setThumbnail(_ picture: ScreenshotPicture?) { with { $0.thumbnail = picture } }
    /// Makes `png(at:)` wait for `releasePNGs()`. What it gives is fixed when it ends.
    func holdPNGs() { with { $0.holdsPNG = true } }

    func releasePNGs() {
        let held = with { state in
            defer { state.heldPNGs = [] }
            state.holdsPNG = false
            return state.heldPNGs
        }
        held.forEach { $0.resume() }
    }

    func check(_ url: URL) -> ScreenshotFileCheck {
        with {
            let name = url.lastPathComponent
            $0.checkedNow.append(name)
            return $0.checks[name] ?? $0.files[name].map(ScreenshotFileCheck.file) ?? .missing
        }
    }

    func png(at url: URL) async -> ScreenshotImageLoad {
        with { $0.loaded.append(url.lastPathComponent) }
        await withCheckedContinuation { continuation in
            let goesOn = with { state in
                if state.holdsPNG { state.heldPNGs.append(continuation) }
                return !state.holdsPNG
            }
            if goesOn { continuation.resume() }
        }
        return with { $0.png }
    }

    func thumbnail(at url: URL, maxPixel: Int) async -> ScreenshotPicture? {
        with {
            $0.thumbnails.append("\(url.lastPathComponent) \(maxPixel)")
            return $0.thumbnail
        }
    }
}

@MainActor
struct ScreenshotScannerTests {
    let fixture = ScreenshotFixture()
    let access = StubScreenshotFolder()
    let sleep = ImageTextReaderTests.StubSleep()
    let store: ScreenshotStore
    let scanner: ScreenshotScanner
    let looks: Looks

    @MainActor
    final class Looks {
        var all: [ScreenshotLook] = []
    }

    init() {
        // Saving is not tested here: its delay never ends.
        store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults, sleep: { _ in
            try? await Task.sleep(for: .seconds(600))
        })
        let sleep = self.sleep
        scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true),
            sleep: { await sleep.sleep($0) }
        )
        let looks = Looks()
        self.looks = looks
        scanner.onLook = { looks.all.append($0) }
    }

    private func file(_ number: Int, size: Int = 10) -> ScreenshotFile { ScreenshotFixture.file(number, size: size) }

    private func ids(_ numbers: Int...) -> [UUID] {
        numbers.compactMap { number in store.index.entries.first { $0.name == "\(number).png" }?.id }
    }

    private func turnOn(_ files: [ScreenshotFile] = []) async {
        access.setFiles(files)
        scanner.turnOn()
        await scanner.settled()
    }

    // MARK: Looks

    @Test func nothingIsListedOrWatchedWhileOff() async {
        scanner.start()
        scanner.look()
        scanner.lookForStale()
        scanner.follow()
        await scanner.settled()
        #expect(access.listed.isEmpty && access.watches.isEmpty && looks.all.isEmpty && store.status == .off)
    }

    @Test func turningOnListsAndWatchesTheDesktop() async {
        access.setFiles([file(1), file(2)])
        scanner.turnOn()
        #expect(store.isEnabled && store.status == .looking && store.folder?.path == "/Users/someone/Desktop")
        await scanner.settled()
        #expect(access.listed == ["/Users/someone/Desktop"] && store.status == .ready)
        #expect(looks.all == [ScreenshotLook(fresh: ids(2, 1), areNew: false, forStaleOnly: false)])
        #expect(access.activeWatches.map(\.folder.path) == ["/Users/someone/Desktop"])
    }

    @Test func launchReadsTheAllowedFolder() async {
        fixture.defaults.set(true, forKey: ScreenshotStore.enabledKey)
        fixture.defaults.set("/Users/someone/Desktop", forKey: ScreenshotStore.folderKey)
        fixture.defaults.set(true, forKey: ScreenshotStore.folderListedKey)
        let store = ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults)
        let scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        )
        scanner.start()
        await scanner.settled()
        #expect(access.listed == ["/Users/someone/Desktop"] && store.status == .ready)
    }

    @Test func aReadOnlyStoreIsLeftAlone() async throws {
        fixture.setOn()
        try fixture.put(Data("garbage".utf8))
        let scanner = ScreenshotScanner(store: ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults), access: access)
        scanner.start()
        await scanner.settled()
        #expect(access.listed.isEmpty && scanner.store.status == .indexUnreadable)
    }

    @Test func aChangeInTheFolderIsOneLookAfterSettling() async throws {
        await turnOn([file(1)])
        access.setFiles([file(1), file(2), file(3)])
        let watch = try #require(access.activeWatches.first)
        for _ in 0..<3 { watch.onChange() }
        await ScreenshotFixture.wait(until: { sleep.waiting == 1 })
        for _ in 0..<50 { await Task.yield() }
        #expect(sleep.durations == [ScreenshotScanner.settle] && access.listed.count == 1)
        sleep.release()
        await scanner.settled()
        #expect(access.listed.count == 2)
        #expect(looks.all.last == ScreenshotLook(fresh: ids(3, 2), areNew: true, forStaleOnly: false))
        #expect(access.activeWatches.count == 1)
    }

    /// The real `settle`: the default wait once aborted the app when it ended.
    @Test func theDefaultWaitEndsInALook() async throws {
        let scanner = ScreenshotScanner(
            store: store, access: access, home: URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        )
        scanner.turnOn()
        await scanner.settled()
        try #require(access.activeWatches.first).onChange()
        await ScreenshotFixture.wait(until: { access.listed.count == 2 })
    }

    @Test func looksAskedMeanwhileRunOnceAfterwards() async {
        await turnOn()
        let hold = access.holdListings()
        scanner.look()
        await ScreenshotFixture.wait(until: { access.listed.count == 2 })
        scanner.look()
        scanner.lookForStale()
        scanner.look()
        access.stopHolding()
        hold.signal()
        await scanner.settled()
        #expect(access.listed.count == 3 && looks.all.map(\.forStaleOnly) == [false, false, false])
    }

    @Test func onlyStaleCallsMakeALookForStaleOnly() async {
        await turnOn()
        for (stale, other, expected) in [(2, 0, true), (1, 1, false), (0, 1, false)] {
            for _ in 0..<stale { scanner.lookForStale() }
            for _ in 0..<other { scanner.look() }
            if stale > 0 { scanner.lookForStale() }
            await scanner.settled()
            #expect(looks.all.last?.forStaleOnly == expected)
        }
        #expect(looks.all.count == 4)
    }

    // MARK: Failures

    @Test func aFolderThatCannotBeReadKeepsTheIndex() async {
        await turnOn([file(1)])
        let index = store.index
        for (listing, status) in [
            (ScreenshotListing.denied, ScreenshotStatus.denied), (.missing, .folderMissing), (.unreadable, .unreadable),
        ] {
            let count = looks.all.count
            access.setListing(listing)
            scanner.look()
            await scanner.settled()
            #expect(store.status == status && store.isEnabled && store.index == index)
            #expect(looks.all.count == count && access.activeWatches.isEmpty)

            // What appeared meanwhile is not new.
            access.setFiles([file(1), file(2)])
            scanner.look()
            await scanner.settled()
            #expect(store.status == .ready && access.activeWatches.count == 1)
            #expect(looks.all.last == ScreenshotLook(fresh: ids(2), areNew: false, forStaleOnly: false))
            access.setFiles([file(1)])
            scanner.look()
            await scanner.settled()
        }
    }

    // MARK: Another folder

    @Test func aFolderMacOSMayAskAboutWaitsForConsent() async {
        await turnOn([file(1)])
        let index = store.index
        access.setLocation("~/Documents/Shots")
        scanner.look()
        await scanner.settled()
        let folder = URL(fileURLWithPath: "/Users/someone/Documents/Shots", isDirectory: true)
        #expect(store.status == .moved(to: folder) && store.folder?.path == "/Users/someone/Desktop")
        #expect(access.listed.count == 1 && access.activeWatches.isEmpty && store.index == index && looks.all.count == 1)

        access.setFiles([file(1), file(2)])
        scanner.follow()
        #expect(store.status == .looking && store.folder == folder)
        await scanner.settled()
        #expect(access.listed.last == folder.path && store.status == .ready)
        #expect(looks.all.last == ScreenshotLook(fresh: ids(2), areNew: false, forStaleOnly: false))
        #expect(access.activeWatches.map(\.folder) == [folder])
    }

    @Test func followingTakesTheFolderTheUserSaw() async {
        await turnOn()
        access.setLocation("/Volumes/One")
        scanner.look()
        await scanner.settled()
        access.setLocation("/Volumes/Two")
        scanner.follow()
        await scanner.settled()
        #expect(store.folder?.path == "/Volumes/One" && access.listed.count == 1)
        #expect(store.status == .moved(to: URL(fileURLWithPath: "/Volumes/Two", isDirectory: true)))
    }

    @Test func aFolderMacOSNeverAsksAboutIsFollowed() async {
        await turnOn([file(1)])
        access.setLocation("~/Shots")
        access.setFiles([file(1), file(2)])
        scanner.look()
        await scanner.settled()
        #expect(access.listed == ["/Users/someone/Desktop", "/Users/someone/Shots"])
        #expect(store.folder?.path == "/Users/someone/Shots" && store.status == .ready)
        #expect(looks.all.last == ScreenshotLook(fresh: ids(2), areNew: false, forStaleOnly: false))
        #expect(access.activeWatches.map(\.folder.path) == ["/Users/someone/Shots"])
    }

    // MARK: Who may list a folder for the first time

    /// A new store and scanner on the settings of this test, as after a relaunch.
    private func relaunched() -> ScreenshotScanner {
        ScreenshotScanner(
            store: ScreenshotStore(fileURL: fixture.fileURL, defaults: fixture.defaults), access: access,
            home: URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        )
    }

    @Test func onlySettingsListsAFolderThatWasNeverListed() async {
        access.setListing(.missing)
        scanner.turnOn()
        await scanner.settled()
        #expect(store.status == .folderMissing && !store.folderWasListed && access.listed.count == 1)

        access.setFiles([file(1)])
        for ask in [scanner.start, scanner.look, scanner.lookForStale] {
            ask()
            await scanner.settled()
            #expect(store.status == .waitsForSettings && store.isEnabled)
        }
        #expect(access.listed.count == 1 && access.watches.isEmpty && looks.all.isEmpty)

        scanner.lookFromSettings()
        await scanner.settled()
        #expect(store.status == .ready && store.folderWasListed && access.listed.count == 2)
        scanner.look()
        await scanner.settled()
        #expect(store.status == .ready && access.listed.count == 3)
    }

    @Test func aRefusalGoesOnSayingWhy() async {
        access.setListing(.denied)
        scanner.turnOn()
        await scanner.settled()
        scanner.look()
        await scanner.settled()
        #expect(store.status == .denied && access.listed.count == 1)
        // It is not kept over a relaunch.
        let next = relaunched()
        next.start()
        await next.settled()
        #expect(next.store.status == .waitsForSettings && access.listed.count == 1)
    }

    @Test func launchListsOnlyAFolderThatWasListed() async {
        await turnOn([file(1)])
        let next = relaunched()
        next.start()
        await next.settled()
        #expect(next.store.status == .ready && access.listed.count == 2)

        // Listed before, then moved away: that it was allowed is remembered.
        access.setListing(.missing)
        next.look()
        await next.settled()
        #expect(next.store.status == .folderMissing && next.store.folderWasListed)
    }

    @Test func aNewFolderIsToBeListedFromSettingsFirst() async {
        await turnOn([file(1)])
        access.setLocation("/Volumes/One")
        scanner.look()
        await scanner.settled()
        #expect(store.folderWasListed)
        access.setListing(.missing)
        scanner.follow()
        #expect(!store.folderWasListed)
        await scanner.settled()
        #expect(store.status == .folderMissing && access.listed.last == "/Volumes/One")
        let count = access.listed.count
        scanner.look()
        await scanner.settled()
        #expect(store.status == .waitsForSettings && access.listed.count == count)

        access.setFiles([])
        scanner.lookFromSettings()
        await scanner.settled()
        #expect(store.folderWasListed)
        #expect(scanner.turnOff())
        #expect(!store.folderWasListed && fixture.defaults.object(forKey: ScreenshotStore.folderListedKey) == nil)
    }

    @Test func aLookFromSettingsThatWaitsStillLists() async {
        access.setListing(.missing)
        let hold = access.holdListings()
        scanner.turnOn()
        await ScreenshotFixture.wait(until: { access.listed.count == 1 })
        scanner.look()
        scanner.lookFromSettings()
        scanner.look()
        access.setFiles([file(1)])
        access.stopHolding()
        hold.signal()
        await scanner.settled()
        #expect(access.listed.count == 2 && store.status == .ready)
    }

    @Test func aFolderThatNeedsNoConsentIsListedAtLaunch() async {
        fixture.setOn()
        let next = relaunched()
        #expect(!next.store.folderWasListed)
        access.setLocation(fixture.folder.path)
        next.start()
        await next.settled()
        #expect(access.listed == [fixture.folder.path] && next.store.status == .ready)
    }

    @Test func turningOnFollowsALinkedFolder() async throws {
        let folder = try makeFolder(), link = fixture.directory.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        access.setLocation(link.path)
        access.setFiles([file(1)])
        scanner.turnOn()
        // Not resolved yet: that touches the disk.
        #expect(store.folder?.lastPathComponent == "Link")
        await scanner.settled()
        let resolved = URL(fileURLWithPath: folder.resolvingSymlinksInPath().path, isDirectory: true).path
        #expect(store.status == .ready && store.folder?.path == resolved && access.listed == [resolved])

        // No later look takes another folder on its own.
        let other = fixture.directory.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        scanner.lookFromSettings()
        await scanner.settled()
        guard case .moved = store.status else {
            Issue.record("not moved")
            return
        }
        #expect(access.listed.count == 1)
    }

    // MARK: Turning off

    @Test func aListingThatComesAfterTurningOffIsDropped() async {
        access.setFiles([file(1)])
        let hold = access.holdListings()
        scanner.turnOn()
        await ScreenshotFixture.wait(until: { access.listed.count == 1 })
        #expect(scanner.turnOff())
        hold.signal()
        await scanner.settled()
        #expect(store.status == .off && store.index.entries.isEmpty && looks.all.isEmpty && access.watches.isEmpty)
    }

    @Test func aListingFromBeforeOffAndOnIsDropped() async {
        access.setFiles([file(1)])
        let hold = access.holdListings()
        scanner.turnOn()
        await ScreenshotFixture.wait(until: { access.listed.count == 1 })
        #expect(scanner.turnOff())
        access.setFiles([file(2)])
        access.stopHolding()
        scanner.turnOn()
        hold.signal()
        await scanner.settled()
        #expect(access.listed.count == 2 && store.index.entries.map(\.name) == ["2.png"])
        #expect(looks.all == [ScreenshotLook(fresh: ids(2), areNew: false, forStaleOnly: false)])
    }

    @Test func turningOffEndsTheWatchAndItsLook() async throws {
        await turnOn([file(1)])
        let watch = try #require(access.activeWatches.first)
        watch.onChange()
        await ScreenshotFixture.wait(until: { sleep.waiting == 1 })
        #expect(scanner.turnOff())
        #expect(access.activeWatches.isEmpty)
        sleep.release()
        watch.onChange()
        for _ in 0..<50 { await Task.yield() }
        await scanner.settled()
        #expect(access.listed.count == 1 && sleep.durations.count == 1)
    }

    @Test func whenTheIndexCannotBeRemovedEverythingGoesOn() async throws {
        await turnOn([file(1)])
        try fixture.put(Data("index".utf8))
        let parent = fixture.fileURL.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent) }
        #expect(!scanner.turnOff())
        #expect(store.isEnabled && store.status == .ready && access.activeWatches.count == 1)
    }

    // MARK: The real folder access

    private func makeFolder() throws -> URL {
        let folder = fixture.directory.appendingPathComponent("Shots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult
    private func put(_ data: Data, _ name: String, in folder: URL, marked: Bool = true) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        if marked { try #require(setxattr(url.path, ScreenshotFolder.markAttribute, "x", 1, 0, 0) == 0) }
        return url
    }

    @Test func onlyMarkedImagesOfTheFolderAreListed() throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let shot = try put(Data(count: 7), "shot.png", in: folder)
        try put(Data(count: 1), "SECOND.HEIC", in: folder)
        try put(Data(count: 1), "plain.png", in: folder, marked: false)
        try put(Data(count: 1), "movie.mov", in: folder)
        try put(Data(count: 1), ".Screenshot.png", in: folder)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: shot)
        let sub = folder.appendingPathComponent("folder.png", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try put(Data(count: 1), "inside.png", in: sub)

        guard case .files(let files, placeholders: 0) = system.list(folder) else {
            Issue.record("not listed")
            return
        }
        #expect(Set(files.map(\.name)) == ["shot.png", "SECOND.HEIC"])
        let listed = try #require(files.first { $0.name == "shot.png" })
        #expect(listed.size == 7 && listed == system.file(at: shot))
        let attributes = try FileManager.default.attributesOfItem(atPath: shot.path)
        #expect((attributes[.systemFileNumber] as? NSNumber)?.uint64Value == listed.inode)
        let modified = try #require(attributes[.modificationDate] as? Date)
        #expect(abs(modified.timeIntervalSince(listed.modified)) < 0.001)

        #expect(system.file(at: sub) == nil && system.file(at: folder.appendingPathComponent("gone.png")) == nil)
        #expect(system.list(folder.appendingPathComponent("gone")) == .missing)
        #expect(system.list(shot) == .missing)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sub.path)
        #expect(system.list(sub) == .unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sub.path)
    }

    @Test func onlyEPERMIsDenied() {
        func wrapped(_ code: Int32) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(code)),
            ])
        }
        for (code, listing) in [
            (EPERM, ScreenshotListing.denied), (EACCES, .unreadable), (ENOENT, .missing), (ENOTDIR, .missing), (EIO, .unreadable),
        ] {
            #expect(SystemScreenshotFolder.listing(for: wrapped(code)) == listing)
        }
        #expect(SystemScreenshotFolder.listing(for: CocoaError(.fileReadNoPermission)) == .unreadable)
    }

    @Test func aFileInTheCloudIsAPlaceholder() {
        var info = stat()
        info.st_mode = S_IFREG | 0o600
        info.st_ino = 5
        #expect(SystemScreenshotFolder.look(at: info, name: "a.png") == .file(ScreenshotFile(
            name: "a.png", inode: 5, size: 0, created: Date(timeIntervalSince1970: 0), modified: Date(timeIntervalSince1970: 0)
        )))
        info.st_flags = UInt32(SF_DATALESS)
        #expect(SystemScreenshotFolder.look(at: info, name: "a.png") == .placeholder)
        info.st_mode = S_IFDIR | 0o700
        #expect(SystemScreenshotFolder.look(at: info, name: "a.png") == .other)
    }

    @Test func imagesAreGivenAsPNG() async throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let png = ClipFixture.png(width: 5, height: 4)
        #expect(await system.png(at: try put(png, "a.png", in: folder)) == .image(png: png, width: 5, height: 4))

        let jpeg = try #require(NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [:]))
        guard case .image(let encoded, 5, 4) = await system.png(at: try put(jpeg, "a.jpg", in: folder)) else {
            Issue.record("not encoded")
            return
        }
        let rep = try #require(NSBitmapImageRep(data: encoded))
        #expect(encoded.starts(with: [0x89, 0x50, 0x4E, 0x47]) && rep.pixelsWide == 5 && rep.pixelsHigh == 4)

        #expect(await system.png(at: folder.appendingPathComponent("gone.png")) == .missing)
        #expect(await system.png(at: folder) == .unreadable)
        #expect(await system.png(at: try put(Data("garbage".utf8), "b.png", in: folder)) == .unreadable)
    }

    @Test func anImageTooLargeToPasteIsNotRead() async throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let heavy = try put(Data(), "heavy.png", in: folder)
        // A sparse file: it takes no space.
        try #require(truncate(heavy.path, off_t(SystemScreenshotFolder.maxPasteBytes + 1)) == 0)
        #expect(await system.png(at: heavy) == .tooLarge)

        let width = 8_001, height = VisionTextRecognizer.maxPixels / 8_000
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let wide = try put(data, "wide.png", in: folder)
        #expect(await system.png(at: wide) == .tooLarge)
        #expect(await system.thumbnail(at: wide, maxPixel: 64) == nil)
    }

    @Test func aCheckSaysWhatIsThere() throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let shot = try put(Data(count: 7), "shot.png", in: folder)
        #expect(system.check(shot) == system.file(at: shot).map(ScreenshotFileCheck.file))
        #expect(system.check(folder.appendingPathComponent("gone.png")) == .missing)
        #expect(system.check(folder) == .unreadable)
        let link = folder.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: shot)
        #expect(system.check(link) == .unreadable)
    }

    @Test func thumbnailsFitTheSizeAskedFor() async throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let shot = try put(ClipFixture.png(width: 200, height: 100), "shot.png", in: folder)
        let small = try #require(await system.thumbnail(at: shot, maxPixel: 64)).image
        #expect(small.width == 64 && small.height == 32)
        let whole = try #require(await system.thumbnail(at: shot, maxPixel: 1_024)).image
        #expect(whole.width == 200 && whole.height == 100)

        #expect(await system.thumbnail(at: folder.appendingPathComponent("gone.png"), maxPixel: 64) == nil)
        #expect(await system.thumbnail(at: folder, maxPixel: 64) == nil)
        #expect(await system.thumbnail(at: try put(Data("garbage".utf8), "b.png", in: folder), maxPixel: 64) == nil)
        // Data after the end of the image makes the file too large, not the image.
        let heavy = try put(ClipFixture.png(), "heavy.png", in: folder)
        #expect(await system.thumbnail(at: heavy, maxPixel: 64) != nil)
        try #require(truncate(heavy.path, off_t(SystemScreenshotFolder.maxPasteBytes + 1)) == 0)
        #expect(await system.thumbnail(at: heavy, maxPixel: 64) == nil)
    }

    @Test func theWatchSeesFilesComeAndGo() async throws {
        let folder = try makeFolder(), system = SystemScreenshotFolder()
        let changes = Changes()
        let watch = try #require(system.watch(folder) { changes.add() })
        let url = try put(Data(count: 1), "a.png", in: folder)
        await ScreenshotFixture.wait(until: { changes.count > 0 })
        let count = changes.count
        try FileManager.default.removeItem(at: url)
        await ScreenshotFixture.wait(until: { changes.count > count })
        watch.cancel()
        #expect(system.watch(folder.appendingPathComponent("gone")) {} == nil)
    }

    private final class Changes: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }
}
