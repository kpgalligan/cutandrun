import Foundation

/// Where macOS saves screenshots, and how it marks them.
public enum ScreenshotFolder {
    /// The extended attribute macOS gives a file it saved as a screenshot.
    public static let markAttribute = "com.apple.metadata:kMDItemIsScreenCapture"
    /// The files looked at. Compared in lower case.
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif"]

    private static let guardedFolders: Set<String> = ["desktop", "documents", "downloads", "library"]

    /// The folder that `location` of com.apple.screencapture names, with "~" expanded; the Desktop in `home` when
    /// it is nil, empty or not absolute.
    public static func resolve(location: String?, home: URL) -> URL {
        var path = location ?? ""
        if path == "~" || path.hasPrefix("~/") { path = home.path + path.dropFirst() }
        guard path.hasPrefix("/") else { return home.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    /// Whether macOS may ask the user before `folder` can be read. False only inside `home` and outside its
    /// Desktop, Documents, Downloads and Library.
    public static func needsConsent(_ folder: URL, home: URL) -> Bool {
        let parts = folder.standardizedFileURL.pathComponents, homeParts = home.standardizedFileURL.pathComponents
        guard parts.count > homeParts.count, parts.starts(with: homeParts) else { return true }
        // Most disks take "desktop" for "Desktop".
        return guardedFolders.contains(parts[homeParts.count].lowercased())
    }
}

/// One marked image file as a look at the folder found it.
public struct ScreenshotFile: Hashable, Sendable {
    public var name: String
    public var inode: UInt64
    public var size: Int
    public var created: Date
    public var modified: Date

    public init(name: String, inode: UInt64, size: Int, created: Date, modified: Date) {
        self.name = name
        self.inode = inode
        self.size = size
        self.created = created
        self.modified = modified
    }
}

/// One screenshot in the index. May only gain optional fields.
/// `text` and `codes` are nil when they were not read; `textFailed` and `codesFailed` are true when they could not
/// be. `overLimit` is true for a screenshot that was read and then left out by the text budget: its text and codes
/// are nil and no failed flag is set.
public struct ScreenshotEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var inode: UInt64
    public var size: Int
    public var created: Date
    public var modified: Date
    public var text: String?
    public var textFailed: Bool?
    public var codes: [ImageCode]?
    public var codesFailed: Bool?
    public var overLimit: Bool?

    /// `.notRead` for an entry over the limit: ask `overLimit` first.
    public var textState: ImageTextState {
        if let text, !text.isEmpty { return .found(text) }
        if textFailed == true { return .unreadable }
        return text == nil ? .notRead : .noText
    }

    /// `.notRead` for an entry over the limit: ask `overLimit` first.
    public var codesState: ImageCodesState {
        if let codes, !codes.isEmpty { return .found(codes) }
        if codesFailed == true { return .unreadable }
        return codes == nil ? .notRead : .noCodes
    }

    /// Whether there is nothing left to read, also when reading failed or the text budget left the result out.
    public var isRead: Bool {
        overLimit == true || (textState != .notRead && codesState != .notRead)
    }

    /// Whether `file` is the file this entry was made from, with the same contents.
    public func isFile(_ file: ScreenshotFile) -> Bool {
        inode == file.inode && size == file.size && modified == file.modified
    }

    /// The part of the text around the first match of `query`, or else the first QR code that contains it.
    public func excerpt(matching query: String) -> String? {
        ClipItem.imageExcerpt(text: textState, codes: codesState, matching: query)
    }

    public func timeLabel(calendar: Calendar) -> String {
        ClipItem.timeLabel(of: created, calendar: calendar)
    }

    public func details(now: Date, calendar: Calendar) -> [ClipDetail] {
        [
            ClipDetail(label: "Name", value: name),
            ClipDetail(label: "Taken", value: ClipItem.dateLabel(of: created, now: now, calendar: calendar)),
            ClipDetail(label: "File size", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)),
        ]
    }

    /// UTF-8 bytes this entry counts against the text budget.
    fileprivate var textBytes: Int {
        (text?.utf8.count ?? 0) + (codes?.reduce(0) { $0 + $1.text.utf8.count } ?? 0)
    }
}

public struct ScreenshotSection: Hashable, Sendable {
    public let title: String
    public let entries: [ScreenshotEntry]

    public init(title: String, entries: [ScreenshotEntry]) {
        self.title = title
        self.entries = entries
    }
}

/// What a merge did. `fresh` are the unread entries it added or gave another inode, size or modification date,
/// newest first. `leftOut` counts the files beyond `ScreenshotIndex.maxEntries`.
public struct ScreenshotMerge: Equatable, Sendable {
    public var fresh: [UUID]
    public var leftOut: Int
    public var changed: Bool
}

/// The screenshots in the folder and what was read in them.
public struct ScreenshotIndex: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxEntries = 5_000
    /// UTF-8 bytes of the text and codes of all entries.
    public static let textBudgetBytes = ClipboardHistory.textBudgetBytes

    public var version: Int
    /// Newest `created` first, then by name.
    public private(set) var entries: [ScreenshotEntry]

    public init() {
        version = Self.currentVersion
        entries = []
    }

    /// Makes the entries those of `files`, all the marked files in the folder. A file is paired with the entry of
    /// its inode, or else with a still unpaired entry of its name, and the entry takes everything from the file.
    /// What was read stays only when size and modification date are unchanged.
    public mutating func merge(_ files: [ScreenshotFile], makeID: () -> UUID = { UUID() }) -> ScreenshotMerge {
        var unpaired = Set(entries.indices)
        let byInode = Dictionary(grouping: entries.indices) { entries[$0].inode }
        let byName = Dictionary(grouping: entries.indices) { entries[$0].name }
        var pairs = [Int?](repeating: nil, count: files.count)
        for (position, file) in files.enumerated() {
            let candidates = (byInode[file.inode] ?? []).filter(unpaired.contains)
            // Hard links share an inode.
            guard let match = candidates.first(where: { entries[$0].name == file.name }) ?? candidates.first else { continue }
            pairs[position] = match
            unpaired.remove(match)
        }
        for (position, file) in files.enumerated() where pairs[position] == nil {
            guard let match = byName[file.name]?.first(where: unpaired.contains) else { continue }
            pairs[position] = match
            unpaired.remove(match)
        }

        var touched: Set<UUID> = []
        var merged: [ScreenshotEntry] = []
        merged.reserveCapacity(files.count)
        for (file, pair) in zip(files, pairs) {
            let old = pair.map { entries[$0] }
            var entry = ScreenshotEntry(
                id: old?.id ?? makeID(), name: file.name, inode: file.inode, size: file.size,
                created: file.created, modified: file.modified
            )
            if let old, old.size == file.size, old.modified == file.modified {
                entry.text = old.text
                entry.textFailed = old.textFailed
                entry.codes = old.codes
                entry.codesFailed = old.codesFailed
                entry.overLimit = old.overLimit
            }
            if old?.isFile(file) != true { touched.insert(entry.id) }
            merged.append(entry)
        }
        merged.sort { $0.created == $1.created ? $0.name < $1.name : $0.created > $1.created }
        let leftOut = max(0, merged.count - Self.maxEntries)
        merged.removeLast(leftOut)

        let changed = merged != entries
        entries = merged
        return ScreenshotMerge(fresh: unread.filter(touched.contains), leftOut: leftOut, changed: changed)
    }

    /// Stores what was read in `file` with the entry `id`: nil for what could not be read. `payloads` are the raw
    /// contents of the QR codes, of which `ImageCode` leaves the secrets out. Returns false, changing nothing, when
    /// the entry is gone or is not `file` any more.
    public mutating func setRead(id: UUID, file: ScreenshotFile, text: String?, payloads: [String]?) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].isFile(file) else { return false }
        entries[index].text = text.map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ClipboardHistory.maxImageTextLength))
        }
        entries[index].textFailed = text == nil ? true : nil
        entries[index].codes = payloads.map { payloads in
            var codes: [ImageCode] = []
            for payload in payloads where codes.count < ClipboardHistory.maxImageCodes {
                guard let code = ImageCode(payload: payload), !codes.contains(code) else { continue }
                codes.append(code)
            }
            return codes
        }
        entries[index].codesFailed = payloads == nil ? true : nil
        entries[index].overLimit = nil
        trimText()
        return true
    }

    /// Takes the text and codes from the oldest entries until the rest is within the budget.
    private mutating func trimText() {
        var total = entries.reduce(0) { $0 + $1.textBytes }
        for index in entries.indices.reversed() {
            guard total > Self.textBudgetBytes else { return }
            let bytes = entries[index].textBytes
            guard bytes > 0 else { continue }
            entries[index].text = nil
            entries[index].textFailed = nil
            entries[index].codes = nil
            entries[index].codesFailed = nil
            entries[index].overLimit = true
            total -= bytes
        }
    }

    /// The entries still to be read, newest first.
    public var unread: [UUID] {
        entries.filter { !$0.isRead }.map(\.id)
    }

    /// `read` counts every entry with nothing left to read, `unreadable` and `overLimit` included.
    public var counts: (found: Int, read: Int, waiting: Int, unreadable: Int, overLimit: Int) {
        var read = 0, unreadable = 0, overLimit = 0
        for entry in entries {
            if entry.isRead { read += 1 }
            if entry.textFailed == true || entry.codesFailed == true { unreadable += 1 }
            if entry.overLimit == true { overLimit += 1 }
        }
        return (entries.count, read, entries.count - read, unreadable, overLimit)
    }

    /// The entries whose name, text or QR codes contain `query`, by day: `Today`, `Yesterday`, `Earlier`. Empty
    /// sections are left out.
    public func sections(query: String, now: Date, calendar: Calendar) -> [ScreenshotSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let days = ClipDays(now: now, calendar: calendar)
        var today: [ScreenshotEntry] = []
        var yesterday: [ScreenshotEntry] = []
        var earlier: [ScreenshotEntry] = []
        for entry in trimmed.isEmpty ? entries : matching(ClipNeedle(trimmed)) {
            switch days.day(of: entry.created) {
            case .today: today.append(entry)
            case .yesterday: yesterday.append(entry)
            case .earlier: earlier.append(entry)
            }
        }
        return [
            ScreenshotSection(title: "Today", entries: today),
            ScreenshotSection(title: "Yesterday", entries: yesterday),
            ScreenshotSection(title: "Earlier", entries: earlier),
        ].filter { !$0.entries.isEmpty }
    }

    private func matching(_ needle: ClipNeedle) -> [ScreenshotEntry] {
        let entries = entries
        let keeps = ClipNeedle.keeps(count: entries.count) { index in
            let entry = entries[index]
            return needle.matches(entry.name)
                || entry.text.map(needle.matches) == true
                || entry.codes?.contains { needle.matches($0.text) } == true
        }
        return zip(entries, keeps).compactMap { $1 ? $0 : nil }
    }
}
