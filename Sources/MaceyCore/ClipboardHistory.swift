import Foundation

/// How long unpinned clips are kept. The raw value is the days, as saved in the settings: never renumber one.
public enum ClipboardRetention: Int, CaseIterable, Sendable {
    case noAgeLimit = 0
    case oneDay = 1
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90
    /// The longest six calendar months.
    case sixMonths = 184
    /// A leap year.
    case oneYear = 366

    public var label: String {
        switch self {
        case .noAgeLimit: return "No age limit"
        case .oneDay: return "1 day"
        case .sevenDays, .thirtyDays, .ninetyDays: return "\(rawValue) days"
        case .sixMonths: return "6 months"
        case .oneYear: return "1 year"
        }
    }
}

/// How many unpinned clips are kept.
public enum ClipboardLimit: Int, CaseIterable, Sendable {
    case oneThousand = 1_000
    case twentyFiveHundred = 2_500
    case fiveThousand = 5_000

    public static let `default`: ClipboardLimit = .oneThousand
}

/// How many GB of unpinned images are kept.
public enum ClipboardImageLimit: Int, CaseIterable, Sendable {
    case oneGB = 1
    case fiveGB = 5
    case tenGB = 10

    public static let `default`: ClipboardImageLimit = .oneGB

    public var bytes: Int { rawValue * 1_000_000_000 }
}

public enum ClipKind: String, Codable, Hashable, CaseIterable, Sendable {
    case text
    case code
    case link
    case image
    case color
    case file

    public var label: String {
        switch self {
        case .text: return "Text"
        case .code: return "Code"
        case .link: return "Link"
        case .image: return "Image"
        case .color: return "Color"
        case .file: return "File"
        }
    }

    public var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .link: return "link"
        case .image: return "photo"
        case .color: return "paintpalette"
        case .file: return "doc"
        }
    }

    public var tintHex: String {
        switch self {
        case .text: return "#5b6472"
        case .code: return "#4a4a52"
        case .link: return "#2f6fd0"
        case .image: return "#8a3f9c"
        case .color: return "#5b6472"
        case .file: return "#2a7a8c"
        }
    }
}

public enum ClipFilter: String, Hashable, CaseIterable, Sendable {
    case all
    case text
    case emails
    case links
    case images
    case colors
    case files

    public var label: String {
        switch self {
        case .all: return "All"
        case .text: return "Text"
        case .emails: return "Emails"
        case .links: return "Links"
        case .images: return "Images"
        case .colors: return "Colors"
        case .files: return "Files"
        }
    }

    /// Email clips match both `.text` and `.emails`.
    public func matches(_ item: ClipItem) -> Bool {
        switch self {
        case .all: return true
        case .text: return item.kind == .text || item.kind == .code
        case .emails: return item.isEmailAddress
        case .links: return item.kind == .link
        case .images: return item.kind == .image
        case .colors: return item.kind == .color
        case .files: return item.kind == .file
        }
    }
}

/// What one copy put on the pasteboard: text, file paths, or one image as PNG.
public enum ClipPayload: Hashable, Sendable {
    case text(String)
    /// Text with the RTF and/or HTML bytes copied beside it; at least one is non-nil and non-empty.
    case formattedText(String, rtf: Data?, html: Data?)
    case files([String])
    case image(png: Data, width: Int, height: Int)
}

/// One recorded copy. `text` holds the string for text, code, link and colour, the paths joined
/// by newlines for files, and is empty for images; `imageFile` is `<sha256>.png` for images.
/// `rtfFile` and `htmlFile` are `<sha256>.rtf` and `<sha256>.html` for text copied with formatting.
/// `imageText` is the text read in an image: nil when it was not read, empty when there was none.
/// `imageTextFailed` is true when the image could not be read.
/// `imageCodes` is what the QR codes in an image say: nil when they were not read, empty when there was none.
/// `imageCodesFailed` is true when the image could not be checked for them.
/// `name` is what the user called the clip, nil when it has no name.
/// `copiedAt` is when the clip was last copied or pasted. `recordedAt` is when its content was last copied,
/// nil for a clip saved by 0.1.3 or earlier.
public struct ClipItem: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var kind: ClipKind
    public var text: String
    public var imageFile: String?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var rtfFile: String?
    public var htmlFile: String?
    public var imageText: String?
    public var imageTextFailed: Bool?
    public var imageCodes: [ImageCode]?
    public var imageCodesFailed: Bool?
    public var name: String?
    public var sourceApp: String?
    public var copiedAt: Date
    public var recordedAt: Date?
    public var pinned: Bool

    public init(
        id: UUID = UUID(),
        kind: ClipKind,
        text: String,
        imageFile: String? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        rtfFile: String? = nil,
        htmlFile: String? = nil,
        imageText: String? = nil,
        imageTextFailed: Bool? = nil,
        imageCodes: [ImageCode]? = nil,
        imageCodesFailed: Bool? = nil,
        name: String? = nil,
        sourceApp: String? = nil,
        copiedAt: Date,
        recordedAt: Date? = nil,
        pinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imageFile = imageFile
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.rtfFile = rtfFile
        self.htmlFile = htmlFile
        self.imageText = imageText
        self.imageTextFailed = imageTextFailed
        self.imageCodes = imageCodes
        self.imageCodesFailed = imageCodesFailed
        self.name = name
        self.sourceApp = sourceApp
        self.copiedAt = copiedAt
        self.recordedAt = recordedAt
        self.pinned = pinned
    }
}

/// What is known about the text in an image clip.
public enum ImageTextState: Hashable, Sendable {
    case notRead
    case found(String)
    case noText
    case unreadable
}

/// What is known about the QR codes in an image clip. No case may be called `none`: `imageCodesState` is optional.
public enum ImageCodesState: Hashable, Sendable {
    case notRead
    case found([ImageCode])
    case noCodes
    case unreadable
}

public struct ClipDetail: Hashable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct ClipSection: Hashable, Sendable {
    public let title: String
    public let items: [ClipItem]

    public init(title: String, items: [ClipItem]) {
        self.title = title
        self.items = items
    }
}

extension ClipItem {
    private static let rowTitleLimit = 120
    /// How many characters of an excerpt come before its first match.
    private static let excerptLead = 12

    public var snippetText: String? {
        guard kind != .image, kind != .file,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    public var hasFormatting: Bool {
        rtfFile != nil || htmlFile != nil
    }

    /// Whether the text can be edited. Images and copied files can only be named.
    public var isEditable: Bool {
        kind != .image && kind != .file
    }

    /// Whether the clip's whole text is one email address. Worked out from the text on each use.
    public var isEmailAddress: Bool {
        (kind == .text || kind == .code) && ClipClassifier.isEmailAddress(text)
    }

    /// The type shown for the clip.
    public var typeLabel: String {
        isEmailAddress ? ClipClassifier.emailLabel : kind.label
    }

    public var typeSymbol: String {
        isEmailAddress ? ClipClassifier.emailSymbol : kind.symbol
    }

    /// `name` on one line, trimmed and at most `ClipboardHistory.maxNameLength` characters; nil when
    /// nothing is left.
    public static func cleanedName(_ name: String?) -> String? {
        guard let name else { return nil }
        let cleaned = collapsedPrefix(name[...], ClipboardHistory.maxNameLength)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Two items with the same key are the same copy.
    public var contentKey: String {
        switch kind {
        case .image:
            return "image:\(imageFile ?? "")"
        case .file:
            return "file:\(text)"
        default:
            return "text:\(text)"
        }
    }

    /// The clip's name, or a short form of its content when it has none.
    public var rowTitle: String {
        if let name { return name }
        switch kind {
        case .image:
            return "Image \(pixelWidth ?? 0) x \(pixelHeight ?? 0)"
        case .file:
            let paths = filePaths
            guard let first = paths.first else { return "" }
            let abbreviated = (first as NSString).abbreviatingWithTildeInPath
            return paths.count > 1 ? "\(abbreviated) and \(paths.count - 1) more" : abbreviated
        default:
            return Self.collapsedPrefix(text[...], Self.rowTitleLimit)
        }
    }

    /// The first `limit` characters of `text` with each whitespace run as one space and none leading or
    /// trailing. Reads no further than it needs to.
    private static func collapsedPrefix(_ text: Substring, _ limit: Int) -> String {
        var collapsed = ""
        var appended = 0
        var spacePending = false
        for character in text {
            if character.isWhitespace {
                spacePending = !collapsed.isEmpty
                continue
            }
            if spacePending {
                collapsed.append(" ")
                appended += 1
                spacePending = false
            }
            collapsed.append(character)
            appended += 1
            // A combining mark joins the space before it, so the string can be shorter than `appended`.
            if appended > limit, collapsed.count > limit { break }
        }
        return String(collapsed.prefix(limit))
    }

    /// nil for clips that are not images.
    public var imageTextState: ImageTextState? {
        guard kind == .image else { return nil }
        if let imageText, !imageText.isEmpty { return .found(imageText) }
        if imageTextFailed == true { return .unreadable }
        return imageText == nil ? .notRead : .noText
    }

    /// nil for clips that are not images.
    public var imageCodesState: ImageCodesState? {
        guard kind == .image else { return nil }
        if let imageCodes, !imageCodes.isEmpty { return .found(imageCodes) }
        if imageCodesFailed == true { return .unreadable }
        return imageCodes == nil ? .notRead : .noCodes
    }

    /// The part of an image's text around the first match of `query`, on one line of at most
    /// `rowTitleLimit` characters, starting at a word where it can. Without a match there, the start of the
    /// first QR code that contains `query`. nil when neither does.
    public func imageTextExcerpt(matching query: String) -> String? {
        Self.imageExcerpt(text: imageTextState, codes: imageCodesState, matching: query)
    }

    /// `imageTextExcerpt` for an image in these states.
    static func imageExcerpt(text state: ImageTextState?, codes: ImageCodesState?, matching query: String) -> String? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        guard case .found(let text) = state,
              let match = text.range(of: needle, options: .caseInsensitive) else {
            return codeExcerpt(codes, matching: needle)
        }
        var start = text.index(match.lowerBound, offsetBy: -excerptLead, limitedBy: text.startIndex)
            ?? text.startIndex
        guard start > text.startIndex else { return collapsedPrefix(text[...], rowTitleLimit) }
        // The lead begins inside a word: begin at the next word instead, when the lead has one.
        if !text[text.index(before: start)].isWhitespace,
           let gap = text[start..<match.lowerBound].firstIndex(where: \.isWhitespace) {
            start = gap
        }
        return "…" + collapsedPrefix(text[start...], rowTitleLimit - 1)
    }

    private static func codeExcerpt(_ state: ImageCodesState?, matching needle: String) -> String? {
        guard case .found(let codes) = state,
              let code = codes.first(where: { $0.text.range(of: needle, options: .caseInsensitive) != nil })
        else { return nil }
        let prefix = "QR code: "
        return prefix + collapsedPrefix(code.displayText[...], rowTitleLimit - prefix.count)
    }

    /// UTF-8 bytes of text this clip counts against the text budget.
    fileprivate var textBytes: Int {
        text.utf8.count + (imageText?.utf8.count ?? 0) + (imageCodes?.reduce(0) { $0 + $1.text.utf8.count } ?? 0)
    }

    public var filePaths: [String] {
        guard kind == .file else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    /// The http or https URL of a link clip, checked again because `kind` is read from disk.
    public var webURL: URL? {
        guard kind == .link else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClipClassifier.isLink(trimmed) ? URLComponents(string: trimmed)?.url : nil
    }

    public var colorHex: String? {
        guard kind == .color else { return nil }
        return ClipClassifier.colorHex(text)
    }

    public var rgbLabel: String? {
        guard let hex = colorHex, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return "rgb(\((value >> 16) & 0xff), \((value >> 8) & 0xff), \(value & 0xff))"
    }

    public func timeLabel(calendar: Calendar) -> String {
        Self.timeLabel(of: copiedAt, calendar: calendar)
    }

    static func timeLabel(of date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    public func details(now: Date, calendar: Calendar) -> [ClipDetail] {
        var details = [
            ClipDetail(label: "Source app", value: sourceApp ?? "Unknown"),
            ClipDetail(label: "Copied at", value: Self.dateLabel(of: recordedAt ?? copiedAt, now: now, calendar: calendar)),
        ]
        if let recordedAt, recordedAt != copiedAt {
            details.append(ClipDetail(
                label: "Pasted at", value: Self.dateLabel(of: copiedAt, now: now, calendar: calendar)
            ))
        }
        details.append(ClipDetail(label: "Type", value: typeLabel))
        switch kind {
        case .image:
            details.append(ClipDetail(label: "Dimensions", value: "\(pixelWidth ?? 0) x \(pixelHeight ?? 0)"))
        case .file:
            details.append(ClipDetail(label: "Items", value: String(filePaths.count)))
        default:
            details.append(ClipDetail(label: "Characters", value: String(text.count)))
        }
        if hasFormatting {
            let formats = [rtfFile.map { _ in "Rich text" }, htmlFile.map { _ in "HTML" }].compactMap { $0 }
            details.append(ClipDetail(label: "Formatting", value: formats.joined(separator: ", ")))
        }
        if let name {
            details.insert(ClipDetail(label: "Name", value: name), at: 0)
        }
        return details
    }

    static func dateLabel(of date: Date, now: Date, calendar: Calendar) -> String {
        let time = timeLabel(of: date, calendar: calendar)
        switch ClipDay(of: date, now: now, calendar: calendar) {
        case .today:
            return "Today, \(time)"
        case .yesterday:
            return "Yesterday, \(time)"
        case .earlier:
            let parts = calendar.dateComponents([.day, .month, .year], from: date)
            let months = calendar.shortMonthSymbols
            let monthIndex = (parts.month ?? 1) - 1
            let month = months.indices.contains(monthIndex) ? months[monthIndex] : ""
            return "\(parts.day ?? 0) \(month) \(parts.year ?? 0), \(time)"
        }
    }
}

enum ClipDay {
    case today
    case yesterday
    case earlier

    init(of date: Date, now: Date, calendar: Calendar) {
        if calendar.isDate(date, inSameDayAs: now) {
            self = .today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            self = .yesterday
        } else {
            self = .earlier
        }
    }
}

/// Sorts many dates into days, reading the calendar only once.
struct ClipDays {
    private let now: Date
    private let calendar: Calendar
    private let intervals: (today: DateInterval, yesterday: DateInterval)?

    init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
        if let today = calendar.dateInterval(of: .day, for: now),
           let dayBefore = calendar.date(byAdding: .day, value: -1, to: now),
           let yesterday = calendar.dateInterval(of: .day, for: dayBefore) {
            intervals = (today, yesterday)
        } else {
            intervals = nil
        }
    }

    func day(of date: Date) -> ClipDay {
        guard let intervals else { return ClipDay(of: date, now: now, calendar: calendar) }
        // `DateInterval.contains` includes the end, which is the next day's midnight.
        if date >= intervals.today.start, date < intervals.today.end { return .today }
        if date >= intervals.yesterday.start, date < intervals.yesterday.end { return .yesterday }
        return .earlier
    }
}

public enum ClipClassifier {
    public static let codeBundleIDs: Set<String> = [
        "com.apple.dt.Xcode",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.microsoft.VSCode",
        "dev.zed.Zed",
        "com.sublimetext.4",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
    ]

    private static let codeEndings: Set<Character> = ["{", "}", ";", "(", ")"]

    public static func kind(of text: String, sourceBundleID: String?) -> ClipKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if colorHex(trimmed) != nil {
            return .color
        }
        if isLink(trimmed) {
            return .link
        }
        if let bundleID = sourceBundleID,
           codeBundleIDs.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") {
            return .code
        }
        if looksLikeCode(trimmed) {
            return .code
        }
        return .text
    }

    /// The uppercase `#RRGGBB` form of `#rgb` or `#rrggbb`, else nil.
    public static func colorHex(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = trimmed.dropFirst()
        guard digits.count == 3 || digits.count == 6,
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return nil }
        let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
        return "#" + expanded.uppercased()
    }

    fileprivate static func isLink(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }),
              let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { return false }
        return true
    }

    private static func looksLikeCode(_ text: String) -> Bool {
        let lines = text
            .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            .filter { !$0.allSatisfy(\.isWhitespace) }
        guard lines.count >= 2 else { return false }
        let matching = lines.filter { line in
            if line.hasPrefix("\t") || line.hasPrefix("  ") { return true }
            let end = line.reversed().first { !$0.isWhitespace }
            return end.map { codeEndings.contains($0) } ?? false
        }.count
        return matching >= 2 && matching * 2 >= lines.count
    }
}

extension ClipClassifier {
    public static let emailLabel = "Email"
    public static let emailSymbol = "envelope"
    public static let maxEmailClipBytes = 1_024

    /// Last labels of file names and systemd units, lowercase. None is a top-level domain (IANA list, 28 December 2026).
    public static let nonAddressLastLabels: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "pdf", "avif",
        "service", "socket", "timer",
    ]

    private static let localPunctuation: Set<Character> = [".", "_", "%", "+", "-", "'"]

    /// Whether `text` is one email address and nothing else but white space around it, `mailto:` before it
    /// or the form `Name <address>`.
    public static func isEmailAddress(_ text: String) -> Bool {
        guard isShortWithAtSign(text) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return unwrappedAddress(trimmed).map(isAddress) ?? false
    }

    /// Whether `text` has an `@` and at most `maxEmailClipBytes` bytes. Reads at most one byte more than that:
    /// text bridged from the pasteboard does not store its UTF-8 length, so asking for it reads all of it.
    private static func isShortWithAtSign(_ text: String) -> Bool {
        let at = UInt8(ascii: "@")
        let stored = text.utf8.withContiguousStorageIfAvailable { bytes in
            bytes.count <= maxEmailClipBytes && bytes.contains(at)
        }
        if let stored { return stored }
        var count = 0
        var found = false
        for byte in text.utf8 {
            count += 1
            if count > maxEmailClipBytes { return false }
            if byte == at { found = true }
        }
        return found
    }

    /// `text` without `mailto:`, or the part in angle brackets of `Name <address>`. nil when the name
    /// cannot be one.
    private static func unwrappedAddress(_ text: String) -> Substring? {
        let scheme = "mailto:"
        if text.utf8.count >= scheme.utf8.count,
           zip(text.utf8, scheme.utf8).allSatisfy({ $0 == $1 || ($0 >= 0x41 && $0 <= 0x5A && $0 + 0x20 == $1) }) {
            return text[text.utf8.index(text.startIndex, offsetBy: scheme.utf8.count)...]
        }
        guard text.utf8.last == UInt8(ascii: ">"),
              let open = text.utf8.firstIndex(of: UInt8(ascii: "<")) else { return text[...] }
        let name = text[..<open]
        guard !name.utf8.contains(UInt8(ascii: "@")), !name.utf8.contains(UInt8(ascii: ">")),
              !name.contains(where: \.isNewline) else { return nil }
        return text[text.utf8.index(after: open)..<text.utf8.index(before: text.endIndex)]
    }

    private static func isAddress(_ text: Substring) -> Bool {
        guard text.utf8.count <= 254, let at = text.utf8.firstIndex(of: UInt8(ascii: "@")) else { return false }
        let local = text[..<at]
        let domain = text[text.utf8.index(after: at)...]
        guard !domain.utf8.contains(UInt8(ascii: "@")) else { return false }

        guard (1...64).contains(local.utf8.count),
              local.allSatisfy({ isLetter($0) || localPunctuation.contains($0) }),
              local.first != ".", local.last != ".", !local.contains("..") else { return false }

        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard domain.utf8.count <= 253, labels.count >= 2, let last = labels.last,
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                      && label.allSatisfy { isLetter($0) || $0 == "-" }
              }) else { return false }

        let ending = last.lowercased()
        let hasDigit = ending.utf8.contains { $0 >= 0x30 && $0 <= 0x39 }
        return last.count >= 2 && (!hasDigit || ending.hasPrefix("xn--")) && !nonAddressLastLabels.contains(ending)
    }

    /// An ASCII letter or digit, or a letter or number of another script.
    private static func isLetter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// A search query, matched as `range(of:options: .caseInsensitive)` matches it but faster on ASCII text.
struct ClipNeedle: Sendable {
    private let text: String
    /// The query's bytes with A-Z as a-z; nil when every field must go to `range(of:)`.
    private let folded: [UInt8]?

    /// `text` must not be empty.
    init(_ text: String) {
        self.text = text
        let bytes = Array(text.utf8)
        folded = bytes.allSatisfy { $0 < 0x80 && $0 != 0x0A && $0 != 0x0D } ? bytes.map(Self.fold) : nil
    }

    func matches(_ field: String) -> Bool {
        guard let folded else { return found(in: field) }
        var field = field
        return field.withUTF8 { bytes in
            var hasNonASCII = false
            return Self.asciiMatch(folded, in: bytes, hasNonASCII: &hasNonASCII)
                || (hasNonASCII && matchesNearNonASCII(bytes, folded: folded))
        }
    }

    /// `keep(i)` for every i in 0..<count, decided on several cores, because a query that is not ASCII sends
    /// every field to `range(of:options:)`, which is slow. Nothing faster finds the same.
    static func keeps(count: Int, _ keep: @Sendable (Int) -> Bool) -> [Bool] {
        let chunk = 16
        return [Bool](unsafeUninitializedCapacity: count) { buffer, initialized in
            buffer.initialize(repeating: false)
            // Each iteration writes only its own elements.
            nonisolated(unsafe) let results = buffer
            DispatchQueue.concurrentPerform(iterations: (count + chunk - 1) / chunk) { index in
                for index in index * chunk..<min(count, (index + 1) * chunk) {
                    results[index] = keep(index)
                }
            }
            initialized = count
        }
    }

    private func found(in field: String) -> Bool {
        field.range(of: text, options: .caseInsensitive) != nil
    }

    private static func fold(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte
    }

    /// Whether `needle` occurs between ASCII neighbours or the field's edges. `hasNonASCII` is complete
    /// only when the result is false.
    private static func asciiMatch(
        _ needle: [UInt8], in bytes: UnsafeBufferPointer<UInt8>, hasNonASCII: inout Bool
    ) -> Bool {
        let first = needle[0]
        for index in bytes.indices {
            let byte = bytes[index]
            if byte >= 0x80 {
                hasNonASCII = true
                continue
            }
            let end = index + needle.count
            guard fold(byte) == first, end <= bytes.count else { continue }
            var matched = 1
            while matched < needle.count, fold(bytes[index + matched]) == needle[matched] {
                matched += 1
            }
            if matched == needle.count,
               index == 0 || bytes[index - 1] < 0x80,
               end == bytes.count || bytes[end] < 0x80 {
                return true
            }
        }
        return false
    }

    /// Hands every non-ASCII run to `range(of:)` with `reach` bytes either side, enough to hold any match
    /// that touches it. Case folding, ligatures and combining marks are judged there, never here.
    ///
    /// A match that touches a run lies inside it or takes in an ASCII byte next to it, which must then be
    /// in the needle. A run with neither is skipped, which is most of them.
    private func matchesNearNonASCII(_ bytes: UnsafeBufferPointer<UInt8>, folded: [UInt8]) -> Bool {
        let reach = folded.count + 1
        var index = 0
        while index < bytes.count {
            guard bytes[index] >= 0x80 else {
                index += 1
                continue
            }
            var runEnd = index + 1
            while runEnd < bytes.count, bytes[runEnd] >= 0x80 { runEnd += 1 }
            let run = UnsafeBufferPointer(rebasing: bytes[index..<runEnd])
            guard (index > 0 && folded.contains(Self.fold(bytes[index - 1])))
                || (runEnd < bytes.count && folded.contains(Self.fold(bytes[runEnd])))
                || found(in: String(decoding: run, as: UTF8.self))
            else {
                index = runEnd
                continue
            }
            var start = max(0, index - reach)
            // Never begin inside an earlier run that was skipped.
            while start > 0, bytes[start] >= 0x80 { start -= 1 }
            var last = index
            // Runs whose windows overlap share one.
            while index < bytes.count, index <= last + 2 * reach {
                if bytes[index] >= 0x80 { last = index }
                index += 1
            }
            var end = min(bytes.count, last + 1 + reach)
            // CR LF is one character, so neither edge may split it.
            if start > 0, bytes[start - 1] == 0x0D, bytes[start] == 0x0A { start -= 1 }
            if end < bytes.count, bytes[end - 1] == 0x0D, bytes[end] == 0x0A { end += 1 }
            let window = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
            if found(in: window) { return true }
            index = end
        }
        return false
    }
}

/// Why an edit of a clip was not made.
public enum ClipEditProblem: Equatable, Sendable {
    case missing
    case notEditable
    case empty
    case tooLong
    case duplicate
    case notSaved
}

/// The clips one choice of Clear History deletes.
public enum ClipDeletionScope: String, CaseIterable, Sendable {
    case last5Minutes = "5m"
    case last15Minutes = "15m"
    case lastHour = "1h"
    case lastDay = "1d"
    case unpinned
    case everything

    /// The length of a time range in seconds; nil for `unpinned` and `everything`.
    public var interval: TimeInterval? {
        switch self {
        case .last5Minutes: return 300
        case .last15Minutes: return 900
        case .lastHour: return 3_600
        case .lastDay: return 86_400
        case .unpinned, .everything: return nil
        }
    }
}

/// The clips a deletion was worked out to remove, and those it leaves.
public struct ClipDeletionPlan: Equatable, Sendable {
    public let scope: ClipDeletionScope
    /// The clips to delete, in history order.
    public let clips: [Clip]
    /// Pinned clips in the history: all in `ids` for `.everything`, none otherwise.
    public let pinned: Int
    /// For a time range, the unpinned clips without a copy time that were copied or pasted in it.
    public let undated: Int
    /// For a time range, the unpinned clips dated after now.
    public let later: Int

    /// A clip as it was when the plan was made. Copying its content again keeps the id and changes `recordedAt`.
    public struct Clip: Equatable, Sendable {
        public let id: UUID
        public let recordedAt: Date?

        init(_ item: ClipItem) {
            id = item.id
            recordedAt = item.recordedAt
        }
    }

    public var ids: [UUID] {
        clips.map(\.id)
    }
}

/// Recorded copies, newest first. `insert` keeps the unpinned items within a count and a text budget.
public struct ClipboardHistory: Codable, Equatable, Sendable {
    public static let unpinnedLimit = ClipboardLimit.default.rawValue
    /// UTF-8 bytes of unpinned `text`, `imageText` and `imageCodes`.
    public static let textBudgetBytes = 25_000_000
    public static let maxTextLength = 100_000
    /// Characters kept of the text in one image.
    public static let maxImageTextLength = 30_000
    /// QR codes kept of one image.
    public static let maxImageCodes = 8
    /// Characters kept of a clip's name.
    public static let maxNameLength = 120

    public private(set) var items: [ClipItem]

    public init() {
        items = []
    }

    /// Puts `item` first, merging it with an earlier copy of the same content. The merged item keeps
    /// only the earlier id, name, pin and what was read in the image, so formatting the new copy lacks is gone.
    /// Returns the unpinned items dropped to stay within the limits.
    @discardableResult
    public mutating func insert(
        _ item: ClipItem,
        unpinnedLimit: Int = ClipboardHistory.unpinnedLimit,
        textBudget: Int = ClipboardHistory.textBudgetBytes
    ) -> [ClipItem] {
        var item = item
        if let index = items.firstIndex(where: { $0.contentKey == item.contentKey }) {
            let existing = items.remove(at: index)
            item = ClipItem(
                id: existing.id,
                kind: item.kind,
                text: item.text,
                imageFile: item.imageFile,
                pixelWidth: item.pixelWidth,
                pixelHeight: item.pixelHeight,
                rtfFile: item.rtfFile,
                htmlFile: item.htmlFile,
                imageText: existing.imageText,
                imageTextFailed: existing.imageTextFailed,
                imageCodes: existing.imageCodes,
                imageCodesFailed: existing.imageCodesFailed,
                name: existing.name,
                sourceApp: item.sourceApp,
                copiedAt: item.copiedAt,
                recordedAt: item.recordedAt,
                pinned: existing.pinned
            )
        }
        items.insert(item, at: 0)

        return trim(unpinnedLimit: unpinnedLimit, textBudget: textBudget)
    }

    /// Removes the oldest unpinned items beyond `unpinnedLimit`, then the oldest with text until unpinned
    /// text is within `textBudget` bytes. The newest unpinned item always stays. Returns what it removed.
    @discardableResult
    public mutating func trim(unpinnedLimit: Int, textBudget: Int) -> [ClipItem] {
        guard let newest = items.firstIndex(where: { !$0.pinned }) else { return [] }
        var removed: [ClipItem] = []

        var excess = overflow(unpinnedLimit: unpinnedLimit)
        var index = items.count - 1
        while excess > 0, index > newest {
            if !items[index].pinned {
                removed.append(items.remove(at: index))
                excess -= 1
            }
            index -= 1
        }

        var textBytes = items.reduce(0) { $1.pinned ? $0 : $0 + $1.textBytes }
        index = items.count - 1
        while textBytes > textBudget, index > newest {
            if !items[index].pinned, items[index].textBytes > 0 {
                let item = items.remove(at: index)
                textBytes -= item.textBytes
                removed.append(item)
            }
            index -= 1
        }
        return removed
    }

    /// The number of unpinned items beyond `unpinnedLimit`.
    public func overflow(unpinnedLimit: Int) -> Int {
        max(0, items.reduce(0) { $1.pinned ? $0 : $0 + 1 } - unpinnedLimit)
    }

    /// Removes the oldest unpinned images until the rest take at most `budget` bytes by `size`. The newest
    /// unpinned image always stays. Returns what it removed.
    @discardableResult
    public mutating func removeImages(overBudget budget: Int, size: (ClipItem) -> Int) -> [ClipItem] {
        let images = items.filter { !$0.pinned && $0.kind == .image }
        let sizes = images.map(size)
        var total = sizes.reduce(0, +)
        var removed: [ClipItem] = []
        for index in images.indices.dropFirst().reversed() where total > budget {
            total -= sizes[index]
            removed.append(images[index])
        }
        if !removed.isEmpty {
            let ids = Set(removed.map(\.id))
            items.removeAll { ids.contains($0.id) }
        }
        return removed
    }

    /// Names the clip `id`, an empty name removing the one it has, and replaces its text. A nil `text`,
    /// or the text it already has, leaves the text and its formatting alone; new text drops the formatting.
    /// Returns nil on success. On a problem the history is unchanged. Never returns `.notSaved`.
    public mutating func update(id: UUID, name: String?, text: String?) -> ClipEditProblem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return .missing }
        var item = items[index]
        item.name = ClipItem.cleanedName(name)
        if let text, text != item.text {
            guard item.isEditable else { return .notEditable }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
            guard text.count <= Self.maxTextLength else { return .tooLong }
            item.text = text
            guard !items.contains(where: { $0.id != id && $0.contentKey == item.contentKey }) else { return .duplicate }
            item.rtfFile = nil
            item.htmlFile = nil
            let kind = ClipClassifier.kind(of: text, sourceBundleID: nil)
            if kind != .text || item.kind != .code { item.kind = kind }
        }
        items[index] = item
        return nil
    }

    // MARK: Text and codes in images

    /// The files of the images whose text or QR codes were not read yet, newest first, each once.
    public var unreadImageFiles: [String] {
        var seen: Set<String> = []
        return items.compactMap { item in
            guard item.imageTextState == .notRead || item.imageCodesState == .notRead,
                  let file = item.imageFile, seen.insert(file).inserted else { return nil }
            return file
        }
    }

    /// Image files not read in full, each once: `unread` lacks its text and its QR codes, `textOnly` only its
    /// text, `codesOnly` only its codes.
    public var unreadImageCounts: (unread: Int, textOnly: Int, codesOnly: Int) {
        var text: Set<String> = []
        var codes: Set<String> = []
        for item in items {
            guard let file = item.imageFile else { continue }
            if item.imageTextState == .notRead { text.insert(file) }
            if item.imageCodesState == .notRead { codes.insert(file) }
        }
        let unread = text.intersection(codes).count
        return (unread, text.count - unread, codes.count - unread)
    }

    /// Stores the text read in the image `file` with every clip that uses it; nil when it could not be
    /// read. Returns whether a clip changed.
    @discardableResult
    public mutating func setImageText(_ text: String?, forImageFile file: String) -> Bool {
        let kept = text.map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxImageTextLength))
        }
        let failed: Bool? = kept == nil ? true : nil
        var changed = false
        for index in items.indices where items[index].kind == .image && items[index].imageFile == file {
            guard items[index].imageText != kept || items[index].imageTextFailed != failed else { continue }
            items[index].imageText = kept
            items[index].imageTextFailed = failed
            changed = true
        }
        return changed
    }

    /// Stores what the QR codes in the image `file` say with every clip that uses it. `payloads` are the raw
    /// contents, of which `ImageCode` leaves the secrets out; nil when the image could not be checked. Returns
    /// whether a clip changed.
    @discardableResult
    public mutating func setImageCodes(_ payloads: [String]?, forImageFile file: String) -> Bool {
        let kept = payloads.map { payloads in
            var codes: [ImageCode] = []
            for payload in payloads where codes.count < Self.maxImageCodes {
                guard let code = ImageCode(payload: payload), !codes.contains(code) else { continue }
                codes.append(code)
            }
            return codes
        }
        let failed: Bool? = kept == nil ? true : nil
        var changed = false
        for index in items.indices where items[index].kind == .image && items[index].imageFile == file {
            guard items[index].imageCodes != kept || items[index].imageCodesFailed != failed else { continue }
            items[index].imageCodes = kept
            items[index].imageCodesFailed = failed
            changed = true
        }
        return changed
    }

    /// Makes every image unread again, its text and its QR codes. Returns whether a clip changed.
    @discardableResult
    public mutating func removeImageText() -> Bool {
        var changed = false
        for index in items.indices {
            let item = items[index]
            guard item.imageText != nil || item.imageTextFailed != nil || item.imageCodes != nil
                || item.imageCodesFailed != nil else { continue }
            items[index].imageText = nil
            items[index].imageTextFailed = nil
            items[index].imageCodes = nil
            items[index].imageCodesFailed = nil
            changed = true
        }
        return changed
    }

    @discardableResult
    public mutating func remove(id: UUID) -> ClipItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    /// Moves a pasted item to the top of its list, pinned or unpinned, dated `date` so it is listed
    /// under that day. Returns false when it is missing or already on top.
    public mutating func moveToTop(id: UUID, at date: Date) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items.firstIndex(where: { $0.pinned == items[index].pinned }) != index
        else { return false }
        var item = items.remove(at: index)
        item.copiedAt = date
        items.insert(item, at: 0)
        return true
    }

    /// Moves the clips `ids` to the top of their lists, pinned or unpinned, in the order of `ids`, dated
    /// `date`. An id counts once, and one that is missing is skipped. Returns false when none exists.
    public mutating func moveToTop(ids: [UUID], at date: Date) -> Bool {
        let wanted = Set(ids)
        var found: [UUID: ClipItem] = [:]
        for item in items where wanted.contains(item.id) { found[item.id] = item }
        guard !found.isEmpty else { return false }
        items.removeAll { wanted.contains($0.id) }
        let moved = ids.compactMap { id -> ClipItem? in
            var item = found.removeValue(forKey: id)
            item?.copiedAt = date
            return item
        }
        items.insert(contentsOf: moved, at: 0)
        return true
    }

    public mutating func setPinned(_ pinned: Bool, id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].pinned = pinned
    }

    /// What deleting `scope` at `now` would remove. A time range goes by `recordedAt`, both ends included.
    public func deletionPlan(_ scope: ClipDeletionScope, now: Date) -> ClipDeletionPlan {
        let pinned = items.reduce(0) { $1.pinned ? $0 + 1 : $0 }
        guard let interval = scope.interval else {
            let kept = scope == .everything ? items : items.filter { !$0.pinned }
            return ClipDeletionPlan(scope: scope, clips: kept.map(ClipDeletionPlan.Clip.init), pinned: pinned, undated: 0, later: 0)
        }
        let cutoff = now - interval
        var clips: [ClipDeletionPlan.Clip] = []
        var undated = 0
        var later = 0
        for item in items where !item.pinned {
            if let recordedAt = item.recordedAt {
                if recordedAt > now {
                    later += 1
                } else if recordedAt >= cutoff {
                    clips.append(ClipDeletionPlan.Clip(item))
                }
            } else if item.copiedAt >= cutoff {
                undated += 1
            }
        }
        return ClipDeletionPlan(scope: scope, clips: clips, pinned: pinned, undated: undated, later: later)
    }

    /// Removes the clips `plan` lists and returns them. One that was copied again since the plan was made
    /// stays, and so does one that was pinned since, unless the plan is for everything.
    @discardableResult
    public mutating func remove(_ plan: ClipDeletionPlan) -> [ClipItem] {
        let planned = Dictionary(plan.clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func goes(_ item: ClipItem) -> Bool {
            planned[item.id] == ClipDeletionPlan.Clip(item) && (plan.scope == .everything || !item.pinned)
        }
        let removed = items.filter(goes)
        if !removed.isEmpty { items.removeAll(where: goes) }
        return removed
    }

    public mutating func removeExpired(retention: ClipboardRetention, now: Date) -> [ClipItem] {
        guard retention != .noAgeLimit else { return [] }
        let seconds = TimeInterval(retention.rawValue) * 86_400
        func isExpired(_ item: ClipItem) -> Bool {
            !item.pinned && now.timeIntervalSince(item.copiedAt) >= seconds
        }
        let expired = items.filter(isExpired)
        if !expired.isEmpty { items.removeAll(where: isExpired) }
        return expired
    }

    /// `Pinned`, then the unpinned items by day: `Today`, `Yesterday`, `Earlier`. Empty sections are left out.
    public func sections(query: String, filter: ClipFilter, now: Date, calendar: Calendar) -> [ClipSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = trimmed.isEmpty ? nil : ClipNeedle(trimmed)
        let kept = needle.map { matching($0, filter: filter) } ?? items.filter(filter.matches)
        let days = ClipDays(now: now, calendar: calendar)

        var pinned: [ClipItem] = []
        var today: [ClipItem] = []
        var yesterday: [ClipItem] = []
        var earlier: [ClipItem] = []
        for item in kept {
            if item.pinned {
                pinned.append(item)
                continue
            }
            switch days.day(of: item.copiedAt) {
            case .today: today.append(item)
            case .yesterday: yesterday.append(item)
            case .earlier: earlier.append(item)
            }
        }
        return [
            ClipSection(title: "Pinned", items: pinned),
            ClipSection(title: "Today", items: today),
            ClipSection(title: "Yesterday", items: yesterday),
            ClipSection(title: "Earlier", items: earlier),
        ].filter { !$0.items.isEmpty }
    }

    /// The items `filter` and `needle` keep, in their order.
    private func matching(_ needle: ClipNeedle, filter: ClipFilter) -> [ClipItem] {
        let items = items
        let emailLabelMatches = needle.matches(ClipClassifier.emailLabel)
        let keeps = ClipNeedle.keeps(count: items.count) { index in
            let item = items[index]
            return filter.matches(item) && (
                needle.matches(item.text)
                    || item.name.map(needle.matches) == true
                    || item.imageText.map(needle.matches) == true
                    || item.imageCodes?.contains { needle.matches($0.text) } == true
                    || item.sourceApp.map(needle.matches) == true
                    || needle.matches(item.kind.label)
                    || (emailLabelMatches && item.isEmailAddress)
            )
        }
        return zip(items, keeps).compactMap { $1 ? $0 : nil }
    }
}
