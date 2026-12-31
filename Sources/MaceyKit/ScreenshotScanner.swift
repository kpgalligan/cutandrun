import Foundation
import ImageIO
import MaceyCore
import UniformTypeIdentifiers

/// What a look at a folder gave. `placeholders` counts the images that are only in the cloud.
public enum ScreenshotListing: Equatable, Sendable {
    case files([ScreenshotFile], placeholders: Int)
    case denied
    case missing
    case unreadable
}

public enum ScreenshotImageLoad: Equatable, Sendable {
    case image(png: Data, width: Int, height: Int)
    case missing
    case notDownloaded
    case tooLarge
    case unreadable
}

/// What is at a path now.
public enum ScreenshotFileCheck: Equatable, Sendable {
    case file(ScreenshotFile)
    case missing
    /// Only in the cloud.
    case notDownloaded
    /// Not a regular file, or nothing can be found out about it.
    case unreadable
}

/// A decoded picture. A `CGImage` never changes.
public struct ScreenshotPicture: @unchecked Sendable {
    public let image: CGImage

    public init(image: CGImage) {
        self.image = image
    }
}

public protocol ScreenshotWatch: AnyObject, Sendable {
    func cancel()
}

/// Reads the screenshot folder. Nothing here writes, renames, moves or deletes a file.
public protocol ScreenshotFolderAccess: Sendable {
    /// `location` of com.apple.screencapture; nil when it is not set.
    func location() -> String?
    /// The marked image files in `folder`. Blocks while macOS asks the user. Never reads a file's contents.
    func list(_ folder: URL) -> ScreenshotListing
    /// Calls `onChange` when a file in `folder` appears, goes or is renamed, not when its contents change in place.
    /// nil when it cannot watch.
    func watch(_ folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ScreenshotWatch)?
    /// The file as it is now; nil when it is gone, not a regular file or only in the cloud.
    func file(at url: URL) -> ScreenshotFile?
    /// What is at `url` now. Never opens the file.
    func check(_ url: URL) -> ScreenshotFileCheck
    /// The image as PNG, decoded off the main actor.
    func png(at url: URL) async -> ScreenshotImageLoad
    /// The image with its longest side at most `maxPixel`, made off the main actor; nil when it cannot be made or
    /// the image is too large to paste.
    func thumbnail(at url: URL, maxPixel: Int) async -> ScreenshotPicture?
}

public struct SystemScreenshotFolder: ScreenshotFolderAccess {
    public static let maxPasteBytes = 50_000_000

    public init() {}

    public func location() -> String? {
        UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
    }

    public func list(_ folder: URL) -> ScreenshotListing {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            return Self.listing(for: error)
        }
        var files: [ScreenshotFile] = []
        var placeholders = 0
        // macOS first writes a screenshot under a hidden name.
        for name in names where !name.hasPrefix(".") {
            guard ScreenshotFolder.imageExtensions.contains((name as NSString).pathExtension.lowercased()) else { continue }
            let url = folder.appendingPathComponent(name, isDirectory: false)
            switch Self.look(at: url) {
            case .file(let file):
                if getxattr(url.path, ScreenshotFolder.markAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { files.append(file) }
            case .placeholder:
                placeholders += 1
            case .other, .missing:
                break
            }
        }
        return .files(files, placeholders: placeholders)
    }

    /// macOS refuses a folder with EPERM. File permissions give EACCES, which is `.unreadable`.
    static func listing(for error: any Error) -> ScreenshotListing {
        // Foundation reports a missing folder without a POSIX error.
        if case CocoaError.fileReadNoSuchFile = error { return .missing }
        var next: NSError? = error as NSError
        while let error = next {
            if error.domain == NSPOSIXErrorDomain {
                switch Int32(error.code) {
                case EPERM: return .denied
                case ENOENT, ENOTDIR: return .missing
                default: return .unreadable
                }
            }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .unreadable
    }

    public func watch(_ folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ScreenshotWatch)? {
        let descriptor = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        return FolderWatch(descriptor: descriptor, onChange: onChange)
    }

    public func file(at url: URL) -> ScreenshotFile? {
        guard case .file(let file) = Self.look(at: url) else { return nil }
        return file
    }

    public func check(_ url: URL) -> ScreenshotFileCheck {
        switch Self.look(at: url) {
        case .file(let file): return .file(file)
        case .missing: return .missing
        case .placeholder: return .notDownloaded
        case .other: return .unreadable
        }
    }

    public func png(at url: URL) async -> ScreenshotImageLoad {
        await Task.detached(priority: .userInitiated) { Self.load(url) }.value
    }

    public func thumbnail(at url: URL, maxPixel: Int) async -> ScreenshotPicture? {
        await Task.detached(priority: .userInitiated) { Self.makeThumbnail(url, maxPixel: maxPixel) }.value
    }

    // MARK: - Private

    enum Look: Equatable {
        case file(ScreenshotFile)
        /// Only in the cloud: opening it would download it.
        case placeholder
        case other
        case missing
    }

    private static func look(at url: URL) -> Look {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .other }
        return look(at: info, name: url.lastPathComponent)
    }

    static func look(at info: stat, name: String) -> Look {
        guard info.st_mode & S_IFMT == S_IFREG else { return .other }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return .placeholder }
        return .file(ScreenshotFile(
            name: name, inode: info.st_ino, size: Int(info.st_size),
            created: date(info.st_birthtimespec), modified: date(info.st_mtimespec)
        ))
    }

    private static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func load(_ url: URL) -> ScreenshotImageLoad {
        switch look(at: url) {
        case .missing: return .missing
        case .placeholder: return .notDownloaded
        case .other: return .unreadable
        case .file(let file):
            guard file.size <= maxPasteBytes else { return .tooLarge }
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let (width, height) = pixelSize(of: source) else { return .unreadable }
        guard width <= VisionTextRecognizer.maxPixels / height else { return .tooLarge }
        let png = UTType.png.identifier as CFString
        if CGImageSourceGetType(source) == png { return .image(png: data, width: width, height: height) }
        let encoded = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(encoded, png, 1, nil) else { return .unreadable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return .unreadable }
        return .image(png: encoded as Data, width: image.width, height: image.height)
    }

    /// Read from the properties: nothing is decoded.
    private static func pixelSize(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private static func makeThumbnail(_ url: URL, maxPixel: Int) -> ScreenshotPicture? {
        guard case .file(let file) = look(at: url), file.size <= maxPasteBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let (width, height) = pixelSize(of: source), width <= VisionTextRecognizer.maxPixels / height else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            // Decoded here, not when it is first drawn on the main thread.
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(ScreenshotPicture.init)
    }
}

/// Watches one folder until it is cancelled or released.
private final class FolderWatch: ScreenshotWatch {
    private let source: any DispatchSourceFileSystemObject

    /// Closes `descriptor` when it ends.
    init(descriptor: Int32, onChange: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .revoke], queue: .global(qos: .utility)
        )
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.activate()
    }

    deinit { source.cancel() }

    func cancel() { source.cancel() }
}

/// One look whose listing was applied. `fresh` are the unread entries it added or whose file changed. `areNew` is
/// true when they appeared while the app was running, and `forStaleOnly` when only `lookForStale` asked for the look.
public struct ScreenshotLook: Equatable, Sendable {
    public var fresh: [UUID]
    public var areNew: Bool
    public var forStaleOnly: Bool
}

/// Keeps the store's index in step with the folder macOS saves screenshots to. One look runs at a time, and none
/// while the store is off or read-only.
@MainActor
public final class ScreenshotScanner {
    /// The wait after a change in the folder. Further changes during it add no look.
    public static let settle: Duration = .seconds(1)

    public let store: ScreenshotStore
    /// Called after every look whose listing was applied.
    var onLook: (@MainActor (ScreenshotLook) -> Void)?

    private let access: any ScreenshotFolderAccess
    private let home: URL
    private let sleep: @Sendable (Duration) async -> Void

    private struct Request {
        /// Only `lookForStale` asked for the look.
        var forStaleOnly: Bool
        /// The Settings window asked for it, so macOS may ask the user about the folder.
        var fromSettings = false
        /// `turnOn` asked for it: the folder this look resolves is the one the user just asked for.
        var takesFolder = false
    }

    /// Raised by whatever makes a listing that has begun worthless.
    private var generation = 0
    /// The look waiting to run, for everyone who asked for it.
    private var asked: Request?
    private var loop: Task<Void, Never>?
    private var watch: (any ScreenshotWatch)?
    private var settling: Task<Void, Never>?
    /// Whether a look of this folder was applied before, so that what is fresh in the next one is new.
    private var hasLooked = false

    public init(
        store: ScreenshotStore,
        access: any ScreenshotFolderAccess = SystemScreenshotFolder(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        sleep: @escaping @Sendable (Duration) async -> Void = ScreenshotStore.wait
    ) {
        self.store = store
        self.access = access
        self.home = home.resolvingSymlinksInPath()
        self.sleep = sleep
    }

    /// Call once at launch.
    public func start() {
        look()
    }

    /// Call only from the Settings window: macOS may ask for access to the folder.
    public func turnOn() {
        begin()
        // The look resolves the links in it, which touches the disk.
        store.turnOn(folder: ScreenshotFolder.resolve(location: access.location(), home: home))
        ask(Request(forStaleOnly: false, fromSettings: true, takesFolder: true))
    }

    /// Returns false, changing nothing, when the index file cannot be removed.
    @discardableResult
    public func turnOff() -> Bool {
        guard store.turnOff() else { return false }
        begin()
        asked = nil
        return true
    }

    /// Goes on with the folder that `.moved(to:)` names. Call only from the Settings window, when the user agreed to
    /// it: macOS may ask.
    public func follow() {
        guard case .moved(let folder) = store.status else { return }
        begin()
        store.setFolder(folder)
        lookFromSettings()
    }

    /// Lists the folder again, for any reason but a stale file. A folder macOS may ask about is listed only when it
    /// was listed before, since the user allowed it.
    public func look() {
        ask(Request(forStaleOnly: false))
    }

    /// As `look()`, and may list a folder that was never listed: macOS may ask. Only for `ScreenshotSettingsModel`.
    public func lookFromSettings() {
        ask(Request(forStaleOnly: false, fromSettings: true))
    }

    /// Lists the folder again because a file was not what the index says. Only for `ScreenshotReader.onStale`.
    func lookForStale() {
        ask(Request(forStaleOnly: true))
    }

    /// Returns when no look is running or waiting.
    func settled() async {
        while let task = loop ?? settling {
            await task.value
        }
    }

    // MARK: - Private

    private var canLook: Bool { store.isEnabled && !store.isReadOnly }

    /// Touches the disk to resolve links, which can take long on a network volume.
    private nonisolated static func folder(access: any ScreenshotFolderAccess, home: URL) -> URL {
        let folder = ScreenshotFolder.resolve(location: access.location(), home: home).resolvingSymlinksInPath()
        return URL(fileURLWithPath: folder.path, isDirectory: true)
    }

    /// Forgets the folder looked at so far.
    private func begin() {
        generation += 1
        forgetFolder()
        settling?.cancel()
        settling = nil
    }

    private func forgetFolder() {
        hasLooked = false
        watch?.cancel()
        watch = nil
    }

    private func ask(_ request: Request) {
        guard canLook else { return }
        var request = request
        if let asked {
            request.forStaleOnly = asked.forStaleOnly && request.forStaleOnly
            request.fromSettings = asked.fromSettings || request.fromSettings
            request.takesFolder = asked.takesFolder || request.takesFolder
        }
        asked = request
        guard loop == nil else { return }
        loop = Task {
            while let request = asked {
                asked = nil
                await runLook(request)
            }
            loop = nil
        }
    }

    private func runLook(_ request: Request) async {
        guard canLook else { return }
        let access = self.access
        let home = self.home
        let before = generation
        let folder = await Task.detached(priority: .utility) { Self.folder(access: access, home: home) }.value
        guard before == generation, canLook else { return }
        if folder.path != store.folder?.path {
            guard request.takesFolder || !ScreenshotFolder.needsConsent(folder, home: home) else {
                forgetFolder()
                store.status = .moved(to: folder)
                return
            }
            begin()
            store.setFolder(folder)
        }
        guard request.fromSettings || store.folderWasListed || !ScreenshotFolder.needsConsent(folder, home: home) else {
            forgetFolder()
            // After a refusal the app knows why it cannot read the folder, and goes on saying so.
            if store.status != .denied { store.status = .waitsForSettings }
            return
        }
        let started = generation
        let listing = await Task.detached(priority: .utility) { access.list(folder) }.value
        guard started == generation, canLook else { return }
        switch listing {
        case .files(let files, let placeholders):
            let look = ScreenshotLook(
                fresh: store.apply(files, placeholders: placeholders), areNew: hasLooked,
                forStaleOnly: request.forStaleOnly
            )
            hasLooked = true
            store.status = .ready
            startWatch(folder)
            onLook?(look)
        case .denied:
            fail(.denied)
        case .missing:
            fail(.folderMissing)
        case .unreadable:
            fail(.unreadable)
        }
    }

    private func fail(_ status: ScreenshotStatus) {
        forgetFolder()
        store.status = status
    }

    /// Replaces the watch at every look: the folder at this path can be another one than before. The new watch
    /// begins before the old one ends, so no change is missed between them.
    private func startWatch(_ folder: URL) {
        let old = watch
        let generation = generation
        watch = access.watch(folder) { [weak self] in
            Task { @MainActor in self?.folderChanged(generation) }
        }
        old?.cancel()
    }

    private func folderChanged(_ generation: Int) {
        guard generation == self.generation, settling == nil else { return }
        let sleep = self.sleep
        settling = Task { [weak self] in
            await sleep(Self.settle)
            guard !Task.isCancelled, let self else { return }
            self.settling = nil
            self.look()
        }
    }
}
