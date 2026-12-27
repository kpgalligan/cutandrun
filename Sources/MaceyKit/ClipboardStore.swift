import CryptoKit
import Darwin
import Foundation
import MaceyCore
import Observation

/// Bytes the clipboard folder takes on disk: everything in it, and the images alone.
public struct ClipboardUsage: Equatable, Sendable {
    public let totalBytes: Int
    public let imageBytes: Int
}

/// Persists `ClipboardHistory` as JSON, written atomically after every change, with images as
/// PNG files and copied RTF and HTML beside it. Records nothing while clipboard history is off.
@MainActor
@Observable
public final class ClipboardStore {
    public nonisolated static let defaultDirectory: URL = AppSupport.directory
        .appendingPathComponent("Clipboard", isDirectory: true)
    public static let enabledDefaultsKey = "clipboard.enabled"
    public static let maxImageBytes = 10_000_000
    /// The limit for one RTF or HTML format.
    public static let maxFormatBytes = 2_000_000

    private static let retentionKey = "clipboard.retentionDays"
    private static let limitKey = "clipboard.unpinnedLimit"
    private static let imageLimitKey = "clipboard.imageLimitGB"
    private static let exclusionsKey = "clipboard.excludedBundleIDs"

    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored var onCapturePolicyChange: (@MainActor () -> Void)?
    @ObservationIgnored private let imageBytes: @MainActor (ClipboardImageLimit) -> Int
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults

    public private(set) var history: ClipboardHistory
    /// Goes up by one with every saved change to `history`.
    public private(set) var revision = 0
    public private(set) var limit: ClipboardLimit
    public private(set) var imageLimit: ClipboardImageLimit
    private var storedEnabled: Bool

    public private(set) var excludedBundleIDs: Set<String>
    public var retention: ClipboardRetention {
        didSet {
            guard retention != oldValue else { return }
            defaults.set(retention.rawValue, forKey: Self.retentionKey)
            pruneExpired()
        }
    }

    public init(
        directory: URL = ClipboardStore.defaultDirectory,
        defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() },
        imageBytes: @escaping @MainActor (ClipboardImageLimit) -> Int = { $0.bytes }
    ) {
        self.now = now
        self.imageBytes = imageBytes
        limit = ClipboardLimit(rawValue: defaults.integer(forKey: Self.limitKey)) ?? .default
        imageLimit = ClipboardImageLimit(rawValue: defaults.integer(forKey: Self.imageLimitKey)) ?? .default
        retention = ClipboardRetention(rawValue: defaults.integer(forKey: Self.retentionKey)) ?? .noAgeLimit
        let ids = defaults.stringArray(forKey: Self.exclusionsKey) ?? []
        excludedBundleIDs = Set(ids.map(Self.normalizedID).filter { !$0.isEmpty })
        self.directory = directory
        self.defaults = defaults
        self.storedEnabled = defaults.bool(forKey: Self.enabledDefaultsKey)
        let fileURL = directory.appendingPathComponent("history.json")
        let saved = (try? Data(contentsOf: fileURL)).flatMap {
            try? JSONDecoder().decode(ClipboardHistory.self, from: $0)
        }
        history = saved ?? ClipboardHistory()
        // A history that exists but did not load may still use the format files.
        if saved != nil || fileType(fileURL) == nil { sweepFormats() }
        pruneExpired()
    }

    /// Off by default; the history is kept when it is turned off.
    public var isEnabled: Bool {
        get { storedEnabled }
        set {
            guard newValue != storedEnabled else { return }
            storedEnabled = newValue
            defaults.set(newValue, forKey: Self.enabledDefaultsKey)
            onCapturePolicyChange?()
        }
    }

    private static func normalizedID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func setExcluded(_ excluded: Bool, bundleID: String) {
        let id = Self.normalizedID(bundleID)
        guard !id.isEmpty, excludedBundleIDs.contains(id) != excluded else { return }
        if excluded {
            excludedBundleIDs.insert(id)
        } else {
            excludedBundleIDs.remove(id)
        }
        defaults.set(excludedBundleIDs.sorted(), forKey: Self.exclusionsKey)
        onCapturePolicyChange?()
    }

    public func isExcluded(_ source: FrontApp?) -> Bool {
        guard !excludedBundleIDs.isEmpty else { return false }
        let id = Self.normalizedID(source?.bundleID ?? "")
        return id.isEmpty || excludedBundleIDs.contains(id)
    }

    public func pruneExpired() {
        guard retention != .noAgeLimit else { return }
        var candidate = history
        let removed = candidate.removeExpired(retention: retention, now: now())
        if !removed.isEmpty { commit(candidate) }
    }

    // MARK: Limits

    /// The number of clips `setLimit(limit)` would remove now.
    public func overflow(for limit: ClipboardLimit) -> Int {
        var candidate = history
        return candidate.trim(unpinnedLimit: limit.rawValue, textBudget: .max).count
    }

    /// The number of images `setImageLimit(limit)` would remove now.
    public func imageOverflow(for limit: ClipboardImageLimit) -> Int {
        var candidate = history
        return removeImages(from: &candidate, over: limit).count
    }

    /// Removes the oldest unpinned clips beyond `limit` at once.
    public func setLimit(_ limit: ClipboardLimit) {
        self.limit = limit
        defaults.set(limit.rawValue, forKey: Self.limitKey)
        var candidate = history
        let removed = candidate.trim(unpinnedLimit: limit.rawValue, textBudget: .max)
        if !removed.isEmpty { commit(candidate) }
    }

    /// Removes the oldest unpinned images beyond `limit` at once.
    public func setImageLimit(_ limit: ClipboardImageLimit) {
        imageLimit = limit
        defaults.set(limit.rawValue, forKey: Self.imageLimitKey)
        var candidate = history
        let removed = removeImages(from: &candidate, over: limit)
        if !removed.isEmpty { commit(candidate) }
    }

    private func removeImages(from candidate: inout ClipboardHistory, over limit: ClipboardImageLimit) -> [ClipItem] {
        candidate.removeImages(overBudget: imageBytes(limit)) { item in
            imageURL(for: item).flatMap { Self.entry($0) }.map { Int($0.st_size) } ?? 0
        }
    }

    // MARK: Space used

    public func measureUsage() async -> ClipboardUsage {
        let directory = directory
        return await Task.detached { Self.usage(of: directory) }.value
    }

    /// Adds up the regular files in the clipboard folder, `Images/` and `Formats/`.
    public nonisolated static func usage(of directory: URL) -> ClipboardUsage {
        func bytes(in folder: URL) -> Int {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.reduce(0) { total, name in
                guard let info = entry(folder.appendingPathComponent(name)), info.st_mode & S_IFMT == S_IFREG
                else { return total }
                return total + Int(info.st_size)
            }
        }
        func subfolderBytes(_ name: String) -> Int {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard let info = entry(folder), info.st_mode & S_IFMT == S_IFDIR else { return 0 }
            return bytes(in: folder)
        }
        let images = subfolderBytes("Images")
        return ClipboardUsage(
            totalBytes: bytes(in: directory) + images + subfolderBytes("Formats"),
            imageBytes: images
        )
    }

    private var historyURL: URL {
        directory.appendingPathComponent("history.json")
    }

    private var imagesDirectory: URL {
        directory.appendingPathComponent("Images", isDirectory: true)
    }

    private var formatsDirectory: URL {
        directory.appendingPathComponent("Formats", isDirectory: true)
    }

    public func record(_ payload: ClipPayload, source: FrontApp?, at date: Date) {
        guard isEnabled, !isExcluded(source) else { return }
        var created: Set<String> = []
        let item: ClipItem
        switch payload {
        case .text(let text):
            guard let clip = textItem(text, source: source, at: date) else { return }
            item = clip
        case .formattedText(let text, let rtf, let html):
            guard var clip = textItem(text, source: source, at: date) else { return }
            clip.rtfFile = saveFormat(rtf, fileExtension: "rtf", created: &created)
            clip.htmlFile = saveFormat(html, fileExtension: "html", created: &created)
            item = clip
        case .files(let paths):
            guard !paths.isEmpty else { return }
            item = ClipItem(kind: .file, text: paths.joined(separator: "\n"), sourceApp: source?.name, copiedAt: date)
        case .image(let png, let width, let height):
            guard png.count <= Self.maxImageBytes else { return }
            let name = Self.fileName(for: png, fileExtension: "png")
            do {
                if try writeIfAbsent(png, name: name, in: imagesDirectory) { created.insert(name) }
            } catch {
                NSLog("Cut and Run: could not save clipboard image")
                return
            }
            item = ClipItem(
                kind: .image,
                text: "",
                imageFile: name,
                pixelWidth: width,
                pixelHeight: height,
                sourceApp: source?.name,
                copiedAt: date
            )
        }
        var candidate = history
        candidate.insert(item, unpinnedLimit: limit.rawValue)
        if item.kind == .image { _ = removeImages(from: &candidate, over: imageLimit) }
        _ = candidate.removeExpired(retention: retention, now: now())
        commit(candidate, created: created)
    }

    /// What pasting `item` puts on the pasteboard; nil when its image file is missing or unreadable.
    /// Text comes with the formats that can be read, or with none for `plainText`.
    public func payload(for item: ClipItem, plainText: Bool = false) -> ClipPayload? {
        switch item.kind {
        case .image:
            guard let url = imageURL(for: item), let data = try? Data(contentsOf: url) else { return nil }
            return .image(png: data, width: item.pixelWidth ?? 0, height: item.pixelHeight ?? 0)
        case .file:
            return .files(item.filePaths)
        default:
            guard !plainText else { return .text(item.text) }
            let rtf = savedFormat(item.rtfFile, fileExtension: "rtf")
            let html = savedFormat(item.htmlFile, fileExtension: "html")
            guard rtf != nil || html != nil else { return .text(item.text) }
            return .formattedText(item.text, rtf: rtf, html: html)
        }
    }

    public func imageURL(for item: ClipItem) -> URL? {
        guard let name = item.imageFile else { return nil }
        return regularFile(named: name, fileExtension: "png", in: imagesDirectory)
    }

    public func setPinned(_ pinned: Bool, id: UUID) {
        guard let item = history.items.first(where: { $0.id == id }), item.pinned != pinned else { return }
        var candidate = history
        candidate.setPinned(pinned, id: id)
        _ = candidate.removeExpired(retention: retention, now: now())
        commit(candidate)
    }

    /// Moves a pasted item to the top of the list.
    public func moveToTop(id: UUID, at date: Date) {
        var candidate = history
        guard candidate.moveToTop(id: id, at: date) else { return }
        commit(candidate)
    }

    public func remove(id: UUID) {
        var candidate = history
        guard candidate.remove(id: id) != nil else { return }
        commit(candidate)
    }

    public func clearUnpinned() {
        var candidate = history
        let removed = candidate.removeUnpinned()
        if !removed.isEmpty { commit(candidate) }
    }

    // MARK: - Private

    /// nil when `text` is blank or too long to record.
    private func textItem(_ text: String, source: FrontApp?, at date: Date) -> ClipItem? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= ClipboardHistory.maxTextLength
        else { return nil }
        return ClipItem(
            kind: ClipClassifier.kind(of: text, sourceBundleID: source?.bundleID),
            text: text,
            sourceApp: source?.name,
            copiedAt: date
        )
    }

    /// The saved file's name; nil when there is no such format or it cannot be kept.
    private func saveFormat(_ data: Data?, fileExtension: String, created: inout Set<String>) -> String? {
        guard let data else { return nil }
        guard !data.isEmpty, data.count <= Self.maxFormatBytes else {
            NSLog("Cut and Run: did not keep clipboard \(fileExtension) of \(data.count) bytes")
            return nil
        }
        let name = Self.fileName(for: data, fileExtension: fileExtension)
        do {
            if try writeIfAbsent(data, name: name, in: formatsDirectory) { created.insert(name) }
        } catch {
            NSLog("Cut and Run: could not save clipboard \(fileExtension)")
            return nil
        }
        return name
    }

    private func savedFormat(_ name: String?, fileExtension: String) -> Data? {
        guard let name, let url = regularFile(named: name, fileExtension: fileExtension, in: formatsDirectory),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    private static func fileName(for data: Data, fileExtension: String) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "." + fileExtension
    }

    private func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// Inspect the directory entry itself, including dangling symlinks.
    private nonisolated static func entry(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    private func fileType(_ url: URL) -> mode_t? {
        Self.entry(url).map { $0.st_mode & S_IFMT }
    }

    private func regularFile(named name: String, fileExtension: String, in folder: URL) -> URL? {
        guard name.utf8.count == 65 + fileExtension.utf8.count, name.hasSuffix("." + fileExtension),
              name.utf8.prefix(64).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              fileType(folder) == S_IFDIR else { return nil }
        let url = folder.appendingPathComponent(name)
        return fileType(url) == S_IFREG ? url : nil
    }

    private func writeIfAbsent(_ data: Data, name: String, in folder: URL) throws -> Bool {
        if fileType(folder) == nil { try createDirectory(folder) }
        guard fileType(folder) == S_IFDIR else { throw CocoaError(.fileWriteUnknown) }
        let url = folder.appendingPathComponent(name)
        if let type = fileType(url) {
            guard type == S_IFREG else { throw CocoaError(.fileWriteUnknown) }
            return false
        }
        try data.write(to: url, options: .withoutOverwriting)
        return true
    }

    /// Saves `candidate`, then deletes the files only the previous history used. `created` names the
    /// files written for this change, which are deleted when it fails.
    @discardableResult
    private func commit(_ candidate: ClipboardHistory, created: Set<String> = []) -> Bool {
        do {
            try createDirectory(directory)
            try JSONEncoder().encode(candidate).write(to: historyURL, options: .atomic)
        } catch {
            deleteUnreferencedFiles(created)
            NSLog("Cut and Run: could not save clipboard history")
            return false
        }
        let previous = Self.referencedFiles(history)
        history = candidate
        revision += 1
        deleteUnreferencedFiles(previous.union(created))
        return true
    }

    private static func referencedFiles(_ history: ClipboardHistory) -> Set<String> {
        Set(history.items.flatMap { [$0.imageFile, $0.rtfFile, $0.htmlFile].compactMap { $0 } })
    }

    private func deleteUnreferencedFiles(_ names: Set<String>) {
        guard !names.isEmpty else { return }
        for name in names.subtracting(Self.referencedFiles(history)) {
            let url = regularFile(named: name, fileExtension: "png", in: imagesDirectory) ?? regularFormat(named: name)
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func regularFormat(named name: String) -> URL? {
        regularFile(named: name, fileExtension: "rtf", in: formatsDirectory)
            ?? regularFile(named: name, fileExtension: "html", in: formatsDirectory)
    }

    /// Deletes format files no item uses, such as those left behind by a build that does not know them.
    private func sweepFormats() {
        guard fileType(formatsDirectory) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: formatsDirectory.path)
        else { return }
        for name in Set(names).subtracting(Self.referencedFiles(history)) {
            if let url = regularFormat(named: name) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
