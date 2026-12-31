import Foundation

/// A change Paste As can make to a text. The case order is the list order.
public enum PasteTransform: String, CaseIterable, Sendable {
    case cleanLink = "link"
    case tidyJSON = "json"
    case upperCase = "upper"
    case lowerCase = "lower"
    case oneLine = "one-line"
    case trimSpaces = "spaces"

    public var title: String {
        switch self {
        case .cleanLink: return "Remove Tracking Codes"
        case .tidyJSON: return "Tidy JSON"
        case .upperCase: return "UPPER CASE"
        case .lowerCase: return "lower case"
        case .oneLine: return "One Line"
        case .trimSpaces: return "Remove Extra Spaces"
        }
    }
}

/// One change that fits a text, and what it gives.
public struct PasteChoice: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Never equal to the input.
        case text(String)
        /// Why the change cannot be done.
        case problem(String)
    }

    public let transform: PasteTransform
    /// One line for the row.
    public let summary: String
    public let outcome: Outcome

    public init(transform: PasteTransform, summary: String, outcome: Outcome) {
        self.transform = transform
        self.summary = summary
        self.outcome = outcome
    }
}

/// Where a text stops being JSON, and why.
public struct JSONProblem: Error, Equatable, Sendable {
    /// 1-based. CR LF, CR and LF each end a line.
    public let line: Int
    /// The Characters of the line up to and including the offending scalar; one more than the line has at the
    /// end of the text.
    public let column: Int
    public let reason: String

    public init(line: Int, column: Int, reason: String) {
        self.line = line
        self.column = column
        self.reason = reason
    }

    public var message: String {
        "Not valid JSON. Line \(line), column \(column): \(reason)."
    }

    /// `message` without the reason, short enough for a row.
    public var summary: String {
        "Not valid JSON at line \(line), column \(column)"
    }
}

/// The start of a text, as much as a preview shows.
public struct PastePreview: Equatable, Sendable {
    /// At most `PasteTransforms.previewLimit` Characters.
    public let text: String
    /// Characters of the whole text when it was cut, else nil.
    public let total: Int?

    public init(text: String, total: Int?) {
        self.text = text
        self.total = total
    }
}

public enum PasteTransforms {
    public static let previewLimit = 10_000
    public static let maxJSONDepth = 512
    public static let immediateLimit = 8_192

    /// Whether `text` has at most `immediateLimit` UTF-8 bytes. Reads at most one byte more than that: text
    /// bridged from the pasteboard does not store its UTF-8 length, so asking for it reads all of it.
    public static func isShort(_ text: String) -> Bool {
        if let stored = text.utf8.withContiguousStorageIfAvailable({ $0.count <= immediateLimit }) { return stored }
        var count = 0
        for _ in text.utf8 {
            count += 1
            if count > immediateLimit { return false }
        }
        return true
    }

    /// The changes that fit `text` and change it. `code` is whether the clip's kind is `.code`, whose
    /// indentation is never removed.
    public static func choices(for text: String, code: Bool) -> [PasteChoice] {
        var text = text
        text.makeContiguousUTF8()
        let link = isLink(text)
        return PasteTransform.allCases.compactMap { transform in
            func choice(_ summary: String, _ result: String) -> PasteChoice? {
                result == text ? nil : PasteChoice(transform: transform, summary: summary, outcome: .text(result))
            }
            switch transform {
            case .cleanLink:
                guard link, let cleaned = cleanLink(text) else { return nil }
                return choice(removalSummary(cleaned.removed), cleaned.text)
            case .tidyJSON:
                guard !link, looksLikeJSON(text) else { return nil }
                switch JSONScanner.tidy(text) {
                case .success(let tidy):
                    return choice("Indented by two spaces, one item per line", tidy)
                case .failure(let failure):
                    // Ordinary text can start with something that is JSON on its own, such as `[1] see ref [2]`.
                    if let trailing = failure.trailing, !Array("{[}],".utf8).contains(trailing) { return nil }
                    let problem = failure.problem(in: text)
                    return PasteChoice(
                        transform: transform, summary: problem.summary, outcome: .problem(problem.message)
                    )
                }
            case .upperCase:
                return link ? nil : choice("Every letter as a capital", upperCase(text))
            case .lowerCase:
                return link ? nil : choice("Every letter as a small letter", lowerCase(text))
            case .oneLine:
                guard text.contains(where: \.isNewline) else { return nil }
                return choice("Line breaks become single spaces", oneLine(text))
            case .trimSpaces:
                return code ? nil : choice("Trims every line and leaves one space between words", trimSpaces(text))
            }
        }
    }

    /// The Unicode default mapping, with no locale.
    public static func upperCase(_ text: String) -> String {
        text.uppercased()
    }

    /// The Unicode default mapping, with no locale.
    public static func lowerCase(_ text: String) -> String {
        text.lowercased()
    }

    /// The lines of `text`, trimmed and joined with one space. Empty ones go; white space inside a line stays.
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map(trimmed)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// `text` without white space at both ends of every line, without blank lines at its start and end, and
    /// with one space for every inner run of white space and one empty line for every run of them. A single
    /// tab or no-break space between words and the kept line breaks stay as they are.
    public static func trimSpaces(_ text: String) -> String {
        var result = ""
        // The line breaks since the last line with words: how many, the first and the latest.
        var breaks: (count: Int, first: Character, last: Character)?
        var start = text.startIndex
        while true {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = trimmed(text[start..<end])
            if !line.isEmpty {
                if let breaks, !result.isEmpty {
                    result.append(breaks.first)
                    // CR and then LF would become one break, and the empty line would be lost.
                    let joins = breaks.first == "\r" && breaks.last == "\n"
                    if breaks.count > 1 { result.append(joins ? breaks.first : breaks.last) }
                }
                breaks = nil
                appendCollapsed(line, to: &result)
            }
            guard end < text.endIndex else { return result }
            let lineBreak = text[end]
            breaks = ((breaks?.count ?? 0) + 1, breaks?.first ?? lineBreak, lineBreak)
            start = text.index(after: end)
        }
    }

    public static func preview(of text: String) -> PastePreview {
        guard let end = text.index(text.startIndex, offsetBy: previewLimit, limitedBy: text.endIndex),
              end < text.endIndex else { return PastePreview(text: text, total: nil) }
        return PastePreview(text: String(text[..<end]), total: previewLimit + text[end...].count)
    }

    private static func trimmed(_ line: Substring) -> Substring {
        guard let first = line.firstIndex(where: { !$0.isWhitespace }),
              let last = line.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return line[first...last]
    }

    /// Appends `line` with every run of two or more white-space Characters as one space.
    private static func appendCollapsed(_ line: Substring, to result: inout String) {
        var space: Character?
        for character in line {
            if character.isWhitespace {
                space = space == nil ? character : " "
            } else {
                if let space { result.append(space) }
                space = nil
                result.append(character)
            }
        }
    }
}

// MARK: - Links

extension PasteTransforms {
    private static let trackingPrefix = "utm_"

    /// Removed on any host. Names are compared exactly, and one that may mean something else is not listed.
    private static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "twclid", "ttclid", "yclid", "igshid",
        "li_fat_id", "mc_cid", "mc_eid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "oly_enc_id",
        "oly_anon_id", "vero_id", "srsltid", "_ga", "_gl",
    ]

    /// Removed only on these hosts and their subdomains, because the names are ordinary ones elsewhere.
    private static let hostTrackingNames: [(hosts: [String], names: Set<String>)] = [
        (["youtube.com", "youtu.be", "spotify.com"], ["si"]),
        (["twitter.com", "x.com"], ["s", "t", "ref_src", "ref_url"]),
        (["instagram.com"], ["igsh"]),
        (["tiktok.com"], ["_t", "_r"]),
        (["linkedin.com"], ["trk", "trackingId"]),
        (["reddit.com"], ["share_id"]),
        (["facebook.com"], ["mibextid"]),
    ]

    public static func isLink(_ text: String) -> Bool {
        ClipClassifier.kind(of: text, sourceBundleID: nil) == .link
    }

    /// `text` without the tracking codes in its query, and their names, each once and in order. Everything
    /// else stays byte for byte. nil unless `text` is a link.
    public static func cleanLink(_ text: String) -> (text: String, removed: [String])? {
        guard isLink(text) else { return nil }
        let scalars = text.unicodeScalars
        let space = CharacterSet.whitespacesAndNewlines
        guard let first = scalars.firstIndex(where: { !space.contains($0) }),
              let last = scalars.lastIndex(where: { !space.contains($0) }) else { return nil }
        let end = scalars.index(after: last)
        let link = text[first..<end].utf8
        guard let host = URLComponents(string: String(text[first..<end]))?.host?.lowercased() else { return nil }

        let address = link[..<(link.firstIndex(of: UInt8(ascii: "#")) ?? link.endIndex)]
        guard let mark = address.firstIndex(of: UInt8(ascii: "?")) else { return (text, []) }
        let names = hostTrackingNames
            .filter { $0.hosts.contains { host == $0 || host.hasSuffix("." + $0) } }
            .reduce(into: trackingNames) { $0.formUnion($1.names) }

        var removed: [String] = []
        var kept: [Substring.UTF8View] = []
        let query = address[address.index(after: mark)...]
        for part in query.split(separator: UInt8(ascii: "&"), omittingEmptySubsequences: false) {
            let name = String(decoding: part.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self)
            if name.hasPrefix(trackingPrefix) || names.contains(name) {
                if !removed.contains(name) { removed.append(name) }
            } else {
                kept.append(part)
            }
        }
        guard !removed.isEmpty else { return (text, []) }

        var result = Array(text.utf8[..<mark])
        for (index, part) in kept.enumerated() {
            result.append(UInt8(ascii: index == 0 ? "?" : "&"))
            result += part
        }
        result += text.utf8[address.endIndex...]
        return (String(decoding: result, as: UTF8.self), removed)
    }

    /// Names three codes at most.
    private static func removalSummary(_ names: [String]) -> String {
        var parts = Array(names.prefix(3))
        if names.count > parts.count { parts.append("\(names.count - parts.count) more") }
        guard let last = parts.popLast(), !parts.isEmpty else { return "Removes " + names.joined() }
        return "Removes " + parts.joined(separator: ", ") + " and " + last
    }
}

// MARK: - JSON

extension PasteTransforms {
    /// Whether `text` starts as a JSON object or array does, or as one with the usual quoting mistakes. True
    /// for every valid object and array.
    public static func looksLikeJSON(_ text: String) -> Bool {
        var scanner = JSONScanner(text)
        return scanner.startsLikeJSON()
    }

    /// `text` with two spaces a level and one member or element a line. Strings, numbers and literals are
    /// copied exactly, which `JSONSerialization` does not do.
    public static func tidyJSON(_ text: String) -> Result<String, JSONProblem> {
        JSONScanner.tidy(text).mapError { $0.problem(in: text) }
    }
}

/// Strict RFC 8259. It reads UTF-8 bytes and never Characters: a quote followed by a combining mark is one
/// Character, but still a quote.
private struct JSONScanner {
    struct Failure: Error {
        /// Where the offending scalar starts; the end of the text when it ends too early.
        let offset: Int
        let reason: String
        /// The first byte of the text after a complete value, nil for every other failure.
        var trailing: UInt8?

        func problem(in text: String) -> JSONProblem {
            let bytes = Array(text.utf8)
            var line = 1
            var start = 0
            for index in 0..<offset {
                let endsLine = bytes[index] == UInt8(ascii: "\n")
                    || (bytes[index] == UInt8(ascii: "\r")
                        && !(index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "\n")))
                if endsLine {
                    line += 1
                    start = index + 1
                }
            }
            func characters(upTo end: Int) -> Int {
                String(decoding: bytes[start..<end], as: UTF8.self).count
            }
            guard offset < bytes.count else {
                return JSONProblem(line: line, column: characters(upTo: offset) + 1, reason: reason)
            }
            var end = offset + 1
            while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
            return JSONProblem(line: line, column: characters(upTo: end), reason: reason)
        }
    }

    private let bytes: [UInt8]
    private var index = 0
    private var output: [UInt8] = []
    /// The bracket that closes each open object or array, outermost first.
    private var closers: [UInt8] = []
    /// Whether the innermost object or array has nothing in it yet.
    private var justOpened = false

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    static func tidy(_ text: String) -> Result<String, Failure> {
        var scanner = JSONScanner(text)
        do {
            try scanner.scan()
            return .success(String(decoding: scanner.output, as: UTF8.self))
        } catch {
            return .failure(error)
        }
    }

    // MARK: The start test

    mutating func startsLikeJSON() -> Bool {
        skipSpace()
        var opened = false
        while current == UInt8(ascii: "[") {
            opened = true
            index += 1
            skipSpace()
        }
        guard let byte = current else { return false }
        if byte == UInt8(ascii: "{") {
            index += 1
            skipSpace()
            if let next = current, Array("\"}'".utf8).contains(next) { return true }
            guard !word().isEmpty else { return false }
            skipSpace()
            return current == UInt8(ascii: ":")
        }
        guard opened else { return false }
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "]"):
            return true
        case UInt8(ascii: "'"):
            index += 1
            while let next = current, !Array("'\n\r".utf8).contains(next) { index += 1 }
            guard current == UInt8(ascii: "'") else { return false }
            index += 1
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            guard let end = numberEnd() else { return false }
            index = end
        default:
            guard Self.literals.contains(String(decoding: word(), as: UTF8.self)) else { return false }
        }
        skipSpace()
        return current == UInt8(ascii: ",") || current == UInt8(ascii: "]")
    }

    // MARK: The scan

    private mutating func scan() throws(Failure) {
        skipSpace()
        try value()
        while let closer = closers.last {
            skipSpace()
            guard let byte = current else { throw ended }
            if byte == closer {
                closers.removeLast()
                if !justOpened { newLine() }
                justOpened = false
                output.append(closer)
                index += 1
            } else if isCloser(byte) {
                throw failure("this \(character(byte)) should be \(character(closer))")
            } else if justOpened {
                justOpened = false
                try item(in: closer)
            } else if byte == UInt8(ascii: ",") {
                let comma = index
                output.append(byte)
                index += 1
                skipSpace()
                if let next = current, isCloser(next) {
                    throw Failure(offset: comma, reason: "this comma has nothing after it")
                }
                try item(in: closer)
            } else {
                throw commentFailure ?? failure("a comma is missing before this")
            }
        }
        skipSpace()
        if let byte = current {
            throw Failure(offset: index, reason: "there is more text after the JSON ends", trailing: byte)
        }
    }

    /// One element, or one member with its name, on a line of its own.
    private mutating func item(in closer: UInt8) throws(Failure) {
        newLine()
        if closer == UInt8(ascii: "}") {
            guard let byte = current else { throw ended }
            if byte == UInt8(ascii: "'") { throw singleQuotes }
            guard byte == UInt8(ascii: "\"") else {
                throw commentFailure ?? failure("a name in double quotes is expected here")
            }
            try string()
            skipSpace()
            guard let next = current else { throw ended }
            guard next == UInt8(ascii: ":") else {
                throw commentFailure ?? failure("a colon is missing after the name")
            }
            index += 1
            output += Array(": ".utf8)
            skipSpace()
        }
        try value()
    }

    /// A string, number or literal, or the start of an object or array.
    private mutating func value() throws(Failure) {
        let expected = "a value is expected here"
        guard let byte = current else { throw closers.isEmpty ? failure(expected) : ended }
        switch byte {
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            guard closers.count < PasteTransforms.maxJSONDepth else {
                throw failure("it is nested more than \(PasteTransforms.maxJSONDepth) levels deep")
            }
            closers.append(byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]"))
            justOpened = true
            output.append(byte)
            index += 1
        case UInt8(ascii: "\""):
            try string()
        case UInt8(ascii: "'"):
            throw singleQuotes
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            guard let end = numberEnd(), end == bytes.count || !continuesNumber(bytes[end]) else { throw badNumber }
            output += bytes[index..<end]
            index = end
        case UInt8(ascii: "+"), UInt8(ascii: "."):
            guard index + 1 < bytes.count, isDigit(bytes[index + 1]) || bytes[index + 1] == UInt8(ascii: ".") else {
                throw failure(expected)
            }
            throw badNumber
        default:
            let start = index
            let word = word()
            guard !word.isEmpty else { throw commentFailure ?? failure(expected) }
            guard Self.literals.contains(String(decoding: word, as: UTF8.self)) else {
                throw Failure(offset: start, reason: "only true, false and null may be written without quotes")
            }
            output += word
        }
    }

    private mutating func string() throws(Failure) {
        let start = index
        let unclosed = Failure(offset: start, reason: "this text has no closing double quote")
        index += 1
        while true {
            guard let byte = current else { throw unclosed }
            switch byte {
            case UInt8(ascii: "\""):
                index += 1
                output += bytes[start..<index]
                return
            case UInt8(ascii: "\\"):
                guard index + 1 < bytes.count else { throw unclosed }
                let escape = bytes[index + 1]
                var length = 2
                if escape == UInt8(ascii: "u") {
                    let digits = bytes[(index + 2)...].prefix(4)
                    guard digits.allSatisfy(isHexDigit) else { throw badEscape }
                    guard digits.count == 4 else { throw unclosed }
                    length = 6
                } else if !Array("\"\\/bfnrt".utf8).contains(escape) {
                    throw badEscape
                }
                index += length
            case 0..<0x20:
                throw failure("text may not contain a raw line break, tab or other control character")
            default:
                index += 1
            }
        }
    }

    // MARK: Bytes

    private static let literals: Set<String> = ["true", "false", "null"]

    private var current: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private mutating func skipSpace() {
        while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { index += 1 }
    }

    /// Reads ASCII letters, digits, `_` and `$`.
    private mutating func word() -> ArraySlice<UInt8> {
        let start = index
        while let byte = current, isWordByte(byte) { index += 1 }
        return bytes[start..<index]
    }

    /// Where the JSON number at `index` ends, nil when there is none.
    private func numberEnd() -> Int? {
        var end = index
        func digits() -> Int { bytes[end...].prefix(while: isDigit).count }
        if end < bytes.count, bytes[end] == UInt8(ascii: "-") { end += 1 }
        let whole = digits()
        guard whole > 0 else { return nil }
        end += bytes[end] == UInt8(ascii: "0") ? 1 : whole
        if end < bytes.count, bytes[end] == UInt8(ascii: ".") {
            end += 1
            let fraction = digits()
            guard fraction > 0 else { return nil }
            end += fraction
        }
        if end < bytes.count, bytes[end] | 0x20 == UInt8(ascii: "e") {
            end += 1
            if end < bytes.count, bytes[end] == UInt8(ascii: "+") || bytes[end] == UInt8(ascii: "-") { end += 1 }
            let exponent = digits()
            guard exponent > 0 else { return nil }
            end += exponent
        }
        return end
    }

    private func isDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x66)
    }

    private func isWordByte(_ byte: UInt8) -> Bool {
        isDigit(byte) || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x7A)
            || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "$")
    }

    private func continuesNumber(_ byte: UInt8) -> Bool {
        isWordByte(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-")
    }

    private func isCloser(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")
    }

    private func character(_ byte: UInt8) -> Character {
        Character(UnicodeScalar(byte))
    }

    private mutating func newLine() {
        output.append(UInt8(ascii: "\n"))
        output.append(contentsOf: repeatElement(0x20, count: 2 * closers.count))
    }

    // MARK: Failures

    private func failure(_ reason: String) -> Failure {
        Failure(offset: index, reason: reason)
    }

    private var ended: Failure {
        Failure(offset: bytes.count, reason: "the text ends before the JSON is closed")
    }

    private var badNumber: Failure {
        failure("this number is not written the JSON way")
    }

    private var badEscape: Failure {
        failure("the backslash here does not start a JSON escape")
    }

    private var singleQuotes: Failure {
        failure("text must be in double quotes, not single quotes")
    }

    /// nil unless a comment starts here.
    private var commentFailure: Failure? {
        guard current == UInt8(ascii: "/"), index + 1 < bytes.count,
              bytes[index + 1] == UInt8(ascii: "/") || bytes[index + 1] == UInt8(ascii: "*") else { return nil }
        return failure("comments are not allowed in JSON")
    }
}
