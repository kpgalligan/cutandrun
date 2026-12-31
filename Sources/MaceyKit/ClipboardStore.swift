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

/// The fields of a clip edit that is not saved yet.
public struct ClipEditDraft: Equatable, Sendable {
    public var name: String
    public var text: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

/// What `ClipboardStore.delete(_:)` did.
public enum ClipDeletionOutcome: Equatable, Sendable {
    case deleted(count: Int)
    case notSaved
}

/// Persists `ClipboardHistory` as JSON, written atomically after every change, with images as
/// PNG files and copied RTF and HTML beside it. Records nothing while clipboard history is off.
@MainActor
@Observable
public final class ClipboardStore {
    public nonisolated static let defaultDirectory: URL = AppSupport.directory
        .appendingPathComponent("Clipboard", isDirectory: true)
    /// Where Open puts the copies of images it hands to other apps, in the user's own temporary folder.
    public nonisolated static let defaultOpenedImagesDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("Cut and Run Opened Images", isDirectory: true)
    /// How long a copy is kept after it was last opened or changed.
    public static let openedImageLifetime: TimeInterval = 86_400
    /// How many copies of one image there can be.
    public static let openedImageNameLimit = 9
    public static let enabledDefaultsKey = "clipboard.enabled"
    public static let imageTextOffKey = "clipboard.imageTextOff"
    public static let maxImageBytes = 10_000_000
    /// The limit for one RTF or HTML format.
    public static let maxFormatBytes = 2_000_000

    private static let retentionKey = "clipboard.retentionDays"
    private static let limitKey = "clipboard.unpinnedLimit"
    private static let imageLimitKey = "clipboard.imageLimitGB"
    private static let exclusionsKey = "clipboard.excludedBundleIDs"
    private static let openedImagePrefix = "Clipboard Image "

    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored var onCapturePolicyChange: (@MainActor () -> Void)?
    /// Called with the file of a new image that is not read in full, and with nil when reading was turned on.
    @ObservationIgnored var onUnreadImages: (@MainActor (String?) -> Void)?
    @ObservationIgnored private let imageBytes: @MainActor (ClipboardImageLimit) -> Int
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let openedImages: URL
    @ObservationIgnored private let defaults: UserDefaults

    public private(set) var history: ClipboardHistory
    /// Goes up by one with every saved change to `history`.
    public private(set) var revision = 0
    /// Goes up by one each time `record` saves a copy, new or merged. Nothing else changes it.
    @ObservationIgnored public private(set) var copiesRecorded = 0
    /// Unsaved clip edits, in memory only. Every key is the id of a clip in `history`.
    @ObservationIgnored private(set) var editDrafts: [UUID: ClipEditDraft] = [:]
    public private(set) var limit: ClipboardLimit
    public private(set) var imageLimit: ClipboardImageLimit
    private var storedEnabled: Bool
    private var storedReadsImageText: Bool

    public private(set) var excludedBundleIDs: Set<String>
    public var retention: ClipboardRetention {
        didSet {
            guard retention != oldValue else { return }
            defaults.set(retention.rawValue, forKey: Self.retentionKey)
            // A longer limit removes nothing.
            if oldValue == .noAgeLimit || retention.rawValue < oldValue.rawValue { pruneExpired() }
        }
    }

    /// Without `openedImages`, a store in another folder than the default keeps its image copies there too.
    public init(
        directory: URL = ClipboardStore.defaultDirectory,
        defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() },
        imageBytes: @escaping @MainActor (ClipboardImageLimit) -> Int = { $0.bytes },
        openedImages: URL? = nil
    ) {
        self.now = now
        self.imageBytes = imageBytes
        limit = ClipboardLimit(rawValue: defaults.integer(forKey: Self.limitKey)) ?? .default
        imageLimit = ClipboardImageLimit(rawValue: defaults.integer(forKey: Self.imageLimitKey)) ?? .default
        retention = ClipboardRetention(rawValue: defaults.integer(forKey: Self.retentionKey)) ?? .noAgeLimit
        let ids = defaults.stringArray(forKey: Self.exclusionsKey) ?? []
        excludedBundleIDs = Set(ids.map(Self.normalizedID).filter { !$0.isEmpty })
        self.directory = directory
        self.openedImages = openedImages ?? (
            directory == Self.defaultDirectory
                ? Self.defaultOpenedImagesDirectory
                : directory.appendingPathComponent("Opened Images", isDirectory: true)
        )
        self.defaults = defaults
        self.storedEnabled = defaults.bool(forKey: Self.enabledDefaultsKey)
        self.storedReadsImageText = !defaults.bool(forKey: Self.imageTextOffKey)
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
            if newValue { onUnreadImages?(nil) }
        }
    }

    /// Whether text and QR codes in images are read. On by default. Turning it off removes what was read; when
    /// that cannot be saved it stays on.
    public var readsImageText: Bool {
        get { storedReadsImageText }
        set {
            guard newValue != storedReadsImageText else { return }
            if !newValue {
                var candidate = history
                if candidate.removeImageText(), !commit(candidate) { return }
            }
            storedReadsImageText = newValue
            defaults.set(!newValue, forKey: Self.imageTextOffKey)
            if newValue { onUnreadImages?(nil) }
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
            item = ClipItem(
                kind: .file,
                text: paths.joined(separator: "\n"),
                sourceApp: source?.name,
                copiedAt: date,
                recordedAt: date
            )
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
                copiedAt: date,
                recordedAt: date
            )
        }
        var candidate = history
        candidate.insert(item, unpinnedLimit: limit.rawValue)
        if item.kind == .image { _ = removeImages(from: &candidate, over: imageLimit) }
        _ = candidate.removeExpired(retention: retention, now: now())
        guard commit(candidate, created: created) else { return }
        copiesRecorded += 1
        guard item.kind == .image, let file = item.imageFile, unreadImageFiles.contains(file) else { return }
        onUnreadImages?(file)
    }

    /// The files of the images whose text or QR codes are still to be read, newest first. Empty while nothing
    /// is read.
    public var unreadImageFiles: [String] {
        isEnabled && readsImageText ? history.unreadImageFiles : []
    }

    /// The images still to be read, by what they lack. All 0 while nothing is read.
    public var unreadImageCounts: (unread: Int, textOnly: Int, codesOnly: Int) {
        isEnabled && readsImageText ? history.unreadImageCounts : (0, 0, 0)
    }

    /// Stores the text read in the image `file`, nil when it could not be read. Returns false when the
    /// result was dropped, because reading is off or the clip is gone, or changed nothing.
    @discardableResult
    public func setImageText(_ text: String?, forImageFile file: String) -> Bool {
        guard isEnabled, readsImageText else { return false }
        var candidate = history
        guard candidate.setImageText(text, forImageFile: file) else { return false }
        return commit(candidate)
    }

    /// Stores what the QR codes in the image `file` say, nil when it could not be checked. Returns false when
    /// the result was dropped, because reading is off or the clip is gone, or changed nothing.
    @discardableResult
    public func setImageCodes(_ payloads: [String]?, forImageFile file: String) -> Bool {
        guard isEnabled, readsImageText else { return false }
        var candidate = history
        guard candidate.setImageCodes(payloads, forImageFile: file) else { return false }
        return commit(candidate)
    }

    /// What pasting `item` puts on the pasteboard; nil when its image file is missing or unreadable.
    /// Text comes with the formats that can be read, or with none for `plainText`, which also gives the
    /// text read in an image instead of the image.
    public func payload(for item: ClipItem, plainText: Bool = false) -> ClipPayload? {
        switch item.kind {
        case .image:
            if plainText, case .found(let text) = item.imageTextState { return .text(text) }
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

    /// Keeps the unsaved edit of the clip `id`; nil removes it. Nothing is kept for a clip that is gone.
    func setEditDraft(_ draft: ClipEditDraft?, id: UUID) {
        guard draft == nil || history.items.contains(where: { $0.id == id }) else { return }
        editDrafts[id] = draft
    }

    /// Names the clip `id` and, unless `text` is nil, replaces its text. Returns nil on success, which
    /// also removes the clip's draft. On a problem the history and the draft are unchanged.
    @discardableResult
    public func update(id: UUID, name: String?, text: String?) -> ClipEditProblem? {
        var candidate = history
        if let problem = candidate.update(id: id, name: name, text: text) { return problem }
        if candidate != history, !commit(candidate) { return .notSaved }
        editDrafts[id] = nil
        return nil
    }

    /// Moves a pasted item to the top of the list.
    public func moveToTop(id: UUID, at date: Date) {
        var candidate = history
        guard candidate.moveToTop(id: id, at: date) else { return }
        commit(candidate)
    }

    /// Moves clips pasted together to the top of the list, in the order of `ids`, with one save.
    public func moveToTop(ids: [UUID], at date: Date) {
        var candidate = history
        guard candidate.moveToTop(ids: ids, at: date) else { return }
        commit(candidate)
    }

    public func remove(id: UUID) {
        var candidate = history
        guard let removed = candidate.remove(id: id) else { return }
        if commit(candidate) { removeUnchangedCopies(of: [removed]) }
    }

    /// Deletes the clips `plan` lists, with their files. One that is gone, was copied again since, or was
    /// pinned since unless the plan is for everything, is skipped. `.notSaved` leaves the history and every
    /// file unchanged.
    @discardableResult
    public func delete(_ plan: ClipDeletionPlan) -> ClipDeletionOutcome {
        var candidate = history
        let removed = candidate.remove(plan)
        guard !removed.isEmpty else { return .deleted(count: 0) }
        guard commit(candidate) else { return .notSaved }
        removeUnchangedCopies(of: removed)
        return .deleted(count: removed.count)
    }

    // MARK: Opened images

    /// A copy of the image for another app to open, so that app never gets the stored file. A copy that
    /// was changed is left alone and the next name is used. nil when no copy could be made.
    public func temporaryImageCopy(for item: ClipItem) -> URL? {
        sweepOpenedImages()
        guard let file = item.imageFile, let stored = imageURL(for: item), let data = try? Data(contentsOf: stored)
        else { return nil }
        if fileType(openedImages) == nil { try? createDirectory(openedImages) }
        guard fileType(openedImages) == S_IFDIR else { return nil }
        for name in Self.openedImageNames(for: file) {
            let url = openedImages.appendingPathComponent(name)
            if let info = Self.entry(url) {
                guard info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) == data.count,
                      (try? Data(contentsOf: url)) == data else { continue }
            } else {
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                } catch {
                    NSLog("Cut and Run: could not copy a clipboard image to open")
                    return nil
                }
            }
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600, .modificationDate: now()], ofItemAtPath: url.path
            )
            return url
        }
        return nil
    }

    /// Deletes the copies last opened or changed more than `openedImageLifetime` ago.
    public func sweepOpenedImages() {
        guard fileType(openedImages) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: openedImages.path)
        else { return }
        let cutoff = now().timeIntervalSince1970 - Self.openedImageLifetime
        for name in names where name.hasPrefix(Self.openedImagePrefix) && name.hasSuffix(".png") {
            let url = openedImages.appendingPathComponent(name)
            guard let info = Self.entry(url), info.st_mode & S_IFMT == S_IFREG,
                  TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9 < cutoff
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Private

    private static func openedImageNames(for imageFile: String) -> [String] {
        let base = openedImagePrefix + imageFile.prefix(12)
        return (1...openedImageNameLimit).map { $0 == 1 ? "\(base).png" : "\(base) \($0).png" }
    }

    /// Deletes the copies of deleted images that no clip uses any more. A copy another app changed stays
    /// until the sweep.
    private func removeUnchangedCopies(of removed: [ClipItem]) {
        let files = Set(removed.compactMap(\.imageFile)).subtracting(Self.referencedFiles(history))
        guard !files.isEmpty, fileType(openedImages) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: openedImages.path)
        else { return }
        let listed = Set(names)
        for file in files {
            for name in Self.openedImageNames(for: file) where listed.contains(name) {
                let url = openedImages.appendingPathComponent(name)
                guard fileType(url) == S_IFREG, let data = try? Data(contentsOf: url),
                      Self.fileName(for: data, fileExtension: "png") == file else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// nil when `text` is blank or too long to record.
    private func textItem(_ text: String, source: FrontApp?, at date: Date) -> ClipItem? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= ClipboardHistory.maxTextLength
        else { return nil }
        return ClipItem(
            kind: ClipClassifier.kind(of: text, sourceBundleID: source?.bundleID),
            text: text,
            sourceApp: source?.name,
            copiedAt: date,
            recordedAt: date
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

    /// Saves `candidate`, then deletes the files only the previous history used and the edit drafts of
    /// clips that are gone. `created` names the files written for this change, which are deleted when it fails.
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
        if !editDrafts.isEmpty {
            let ids = Set(history.items.map(\.id))
            editDrafts = editDrafts.filter { ids.contains($0.key) }
        }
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
