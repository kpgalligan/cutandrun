import Foundation
import MaceyCore
import Observation

/// How far the search of the screenshot folder is. No case may be called `none`.
public enum ScreenshotStatus: Equatable, Sendable {
    case off
    /// On, before the first listing of the folder came back.
    case looking
    case ready
    /// macOS refused to let the app read the folder.
    case denied
    case folderMissing
    /// The folder cannot be read for another reason.
    case unreadable
    /// macOS now saves screenshots to another folder, which is read only after the user agrees.
    case moved(to: URL)
    /// On, but `folder` was never listed since the user allowed it: only Settings lists it, where macOS may ask.
    case waitsForSettings
    /// The index file cannot be read, or a newer version wrote it.
    case indexUnreadable
}

/// The unread screenshots that `ScreenshotReader` will read but holds back, and why.
public struct ScreenshotReadWait: Equatable, Sendable {
    /// No case may be called `none`.
    public enum Reason: Sendable {
        case launchDelay
        case battery
        case lowPowerMode
    }

    public var count: Int
    public var reason: Reason
}

/// The setting for searching screenshots, the folder the user allowed and the index of it. The index is a file
/// only while the setting is on.
@MainActor
@Observable
public final class ScreenshotStore {
    public nonisolated static let defaultURL: URL = AppSupport.directory
        .appendingPathComponent("Screenshots", isDirectory: true)
        .appendingPathComponent("index.json")
    public static let enabledKey = "screenshots.enabled"
    public static let folderKey = "screenshots.folder"
    public static let folderListedKey = "screenshots.folderListed"
    /// How long changes are collected before they are written.
    public static let saveDelay: Duration = .seconds(5)

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let write: @Sendable (Data, URL) async throws -> Void

    public private(set) var isEnabled: Bool
    /// The folder the user allowed; nil while off.
    public private(set) var folder: URL?
    /// Whether a listing of `folder` gave its files since it became the folder.
    public private(set) var folderWasListed = false
    public private(set) var index = ScreenshotIndex()
    /// Up by one with every change of `index`.
    public private(set) var revision = 0
    /// True when the file cannot be read or a newer version wrote it. `index` is then empty, and the file keeps
    /// its bytes until the setting is turned off.
    public private(set) var isReadOnly = false
    /// The screenshots beyond `ScreenshotIndex.maxEntries`, as the last look found them.
    public private(set) var leftOut = 0
    /// The images that are only in the cloud, as the last look found them.
    public private(set) var placeholders = 0
    public private(set) var saveFailed = false
    /// The size of the index file as last read or written; nil while there is none.
    public private(set) var savedBytes: Int?
    public internal(set) var status: ScreenshotStatus = .off
    /// Set only by `ScreenshotReader`. nil while a read runs, nothing waits or the store is off.
    public internal(set) var readWait: ScreenshotReadWait?

    /// Raised by every turn-on and turn-off. A write that ends under another epoch is undone.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var isDirty = false
    /// `saveDelay` has passed since the first unsaved change.
    @ObservationIgnored private var isDue = false
    @ObservationIgnored private var delay: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?

    public init(
        fileURL: URL = ScreenshotStore.defaultURL,
        defaults: UserDefaults = .standard,
        sleep: @escaping @Sendable (Duration) async -> Void = ScreenshotStore.wait,
        write: @escaping @Sendable (Data, URL) async throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.sleep = sleep
        self.write = write
        let path = defaults.string(forKey: Self.folderKey)
        isEnabled = defaults.bool(forKey: Self.enabledKey) && path != nil
        if isEnabled {
            folder = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            folderWasListed = defaults.bool(forKey: Self.folderListedKey)
            load()
        } else {
            // Left by a quit before a write that had been outdated was undone.
            removeFile()
        }
    }

    /// The default `sleep` of this class and of `ScreenshotScanner`. A function, because debug builds with Swift 6.3.3
    /// aborted at the end of the wait ("freed pointer was not the last allocation") when each had a closure of its
    /// own as the default argument.
    public nonisolated static func wait(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }

    // MARK: The setting

    func turnOn(folder: URL) {
        guard !isEnabled else { return setFolder(folder) }
        epoch += 1
        isEnabled = true
        self.folder = folder
        defaults.set(true, forKey: Self.enabledKey)
        defaults.set(folder.path, forKey: Self.folderKey)
        setFolderWasListed(false)
        if writer == nil {
            load()
        } else {
            // The turn-off before this removed the file. What the old write leaves is not to be read.
            status = .looking
        }
    }

    /// Removes the index file and empties the index. Returns false, changing nothing, when the file cannot be
    /// removed.
    func turnOff() -> Bool {
        guard removeFile() else { return false }
        epoch += 1
        delay?.cancel()
        delay = nil
        isDirty = false
        isDue = false
        isEnabled = false
        folder = nil
        defaults.removeObject(forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.folderKey)
        setFolderWasListed(false)
        setIndex(ScreenshotIndex())
        isReadOnly = false
        leftOut = 0
        placeholders = 0
        saveFailed = false
        savedBytes = nil
        readWait = nil
        status = .off
        return true
    }

    /// Keeps the index: the next look decides which entries stay.
    func setFolder(_ folder: URL) {
        guard isEnabled else { return }
        self.folder = folder
        defaults.set(folder.path, forKey: Self.folderKey)
        setFolderWasListed(false)
        if !isReadOnly { status = .looking }
    }

    // MARK: The index

    /// Makes the index that of `files`, which a listing of `folder` gave. Returns the unread entries this added or whose file changed.
    func apply(_ files: [ScreenshotFile], placeholders: Int) -> [UUID] {
        guard isEnabled, !isReadOnly else { return [] }
        if !folderWasListed { setFolderWasListed(true) }
        var candidate = index
        let merge = candidate.merge(files)
        leftOut = merge.leftOut
        self.placeholders = placeholders
        if merge.changed {
            setIndex(candidate)
            markDirty()
        }
        return merge.fresh
    }

    /// Stores what was read in `file`. Returns false when the entry is gone or is another file now, or when
    /// nothing is stored.
    @discardableResult
    func setRead(id: UUID, file: ScreenshotFile, text: String?, payloads: [String]?) -> Bool {
        guard isEnabled, !isReadOnly else { return false }
        var candidate = index
        guard candidate.setRead(id: id, file: file, text: text, payloads: payloads) else { return false }
        setIndex(candidate)
        markDirty()
        return true
    }

    public func url(for entry: ScreenshotEntry) -> URL? {
        folder?.appendingPathComponent(entry.name, isDirectory: false)
    }

    /// Returns when no write is waiting or unfinished.
    public func saved() async {
        while let task = delay ?? writer {
            await task.value
        }
    }

    // MARK: - Private

    private func setFolderWasListed(_ wasListed: Bool) {
        folderWasListed = wasListed
        if wasListed {
            defaults.set(true, forKey: Self.folderListedKey)
        } else {
            defaults.removeObject(forKey: Self.folderListedKey)
        }
    }

    private func setIndex(_ new: ScreenshotIndex) {
        guard new != index else { return }
        index = new
        revision += 1
    }

    private func load() {
        var loaded = ScreenshotIndex()
        savedBytes = nil
        do {
            let data = try Data(contentsOf: fileURL)
            savedBytes = data.count
            let saved = try JSONDecoder().decode(ScreenshotIndex.self, from: data)
            isReadOnly = saved.version > ScreenshotIndex.currentVersion
            if !isReadOnly { loaded = saved }
        } catch CocoaError.fileReadNoSuchFile {
            // A dangling link is an existing entry, even though its target is missing.
            isReadOnly = (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil
        } catch {
            isReadOnly = true
        }
        setIndex(loaded)
        status = isReadOnly ? .indexUnreadable : .looking
    }

    /// Whether there is no index file now.
    @discardableResult
    private func removeFile() -> Bool {
        do {
            try FileManager.default.removeItem(at: fileURL)
            return true
        } catch CocoaError.fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    // MARK: Saving

    private func markDirty() {
        guard !isDirty else { return }
        isDirty = true
        let sleep = self.sleep
        delay = Task { [weak self] in
            await sleep(Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.delay = nil
            self.isDue = true
            self.writeIfDue()
        }
    }

    /// Writes a snapshot of the index, unless a write still runs: its end calls this again.
    private func writeIfDue() {
        guard isDue, writer == nil else { return }
        isDue = false
        isDirty = false
        let snapshot = index, epoch = epoch, fileURL = fileURL, write = write
        // Holds the store until the write was checked.
        writer = Task {
            let bytes: Int? = await Task.detached(priority: .utility) {
                do {
                    try FileManager.default.createDirectory(
                        at: fileURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                    let data = try JSONEncoder().encode(snapshot)
                    try await write(data, fileURL)
                    return data.count
                } catch {
                    return nil
                }
            }.value
            writeEnded(bytes: bytes, epoch: epoch)
        }
    }

    /// `bytes` is nil when the write failed.
    private func writeEnded(bytes: Int?, epoch: Int) {
        writer = nil
        if epoch == self.epoch {
            saveFailed = bytes == nil
            if let bytes { savedBytes = bytes }
        } else {
            // The setting was turned off since: the file holds text that is not to be kept.
            removeFile()
            savedBytes = nil
            if isEnabled { markDirty() }
        }
        writeIfDue()
    }
}
