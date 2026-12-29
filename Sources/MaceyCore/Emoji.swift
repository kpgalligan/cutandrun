import Foundation

public enum EmojiSkinTone: String, Codable, CaseIterable, Sendable {
    case light
    case mediumLight = "medium-light"
    case medium
    case mediumDark = "medium-dark"
    case dark

    public var title: String {
        switch self {
        case .light: return "Light"
        case .mediumLight: return "Medium-Light"
        case .medium: return "Medium"
        case .mediumDark: return "Medium-Dark"
        case .dark: return "Dark"
        }
    }

    public var scalar: Unicode.Scalar {
        switch self {
        case .light: return "\u{1F3FB}"
        case .mediumLight: return "\u{1F3FC}"
        case .medium: return "\u{1F3FD}"
        case .mediumDark: return "\u{1F3FE}"
        case .dark: return "\u{1F3FF}"
        }
    }
}

/// One emoji or text symbol of the picker.
public struct EmojiEntry: Hashable, Sendable, Identifiable {
    /// The untoned, fully-qualified string. Pins and recents store it.
    public let id: String
    public let name: String
    public let keywords: [String]
    public let group: String
    /// The string in the light tone, nil when the entry takes none.
    let lightToned: String?

    public var isSymbol: Bool {
        group == EmojiCatalog.symbolGroup
    }

    public var takesSkinTone: Bool {
        lightToned != nil
    }

    /// `id` when `tone` is nil or the entry takes none.
    public func string(tone: EmojiSkinTone?) -> String {
        guard let tone, let lightToned else { return id }
        var scalars = String.UnicodeScalarView()
        for scalar in lightToned.unicodeScalars {
            scalars.append(scalar == EmojiSkinTone.light.scalar ? tone.scalar : scalar)
        }
        return String(scalars)
    }
}

public struct EmojiSection: Hashable, Sendable {
    public let title: String
    public let entries: [EmojiEntry]
}

/// The saved pins, recent picks and skin tone.
public struct EmojiPreferences: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let recentLimit = 32

    public var version: Int
    /// nil is the default, yellow one.
    public var skinTone: EmojiSkinTone?
    /// Entry ids in pin order.
    public private(set) var pinned: [String]
    /// Entry ids, newest first, at most `recentLimit`.
    public private(set) var recent: [String]

    public init() {
        version = Self.currentVersion
        skinTone = nil
        pinned = []
        recent = []
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        skinTone = try container.decodeIfPresent(EmojiSkinTone.self, forKey: .skinTone)
        pinned = try container.decodeIfPresent([String].self, forKey: .pinned) ?? []
        let saved = try container.decodeIfPresent([String].self, forKey: .recent) ?? []
        recent = Array(saved.prefix(Self.recentLimit))
    }

    public mutating func setPinned(_ pinned: Bool, id: String) {
        if !pinned {
            self.pinned.removeAll { $0 == id }
        } else if !self.pinned.contains(id) {
            self.pinned.append(id)
        }
    }

    public mutating func clearRecent() {
        recent = []
    }

    /// Moves `id` to the front of the recent picks.
    public mutating func recordUse(id: String) {
        recent = Array(([id] + recent.filter { $0 != id }).prefix(Self.recentLimit))
    }
}

/// The entries of `EmojiData` this Mac can draw, and the search over them.
public struct EmojiCatalog: Sendable {
    public static let symbolGroup = "Text Symbols"
    public static let pinnedTitle = "Pinned"
    public static let recentTitle = "Recently Used"
    public static let resultsTitle = "Results"

    /// In data order; only those `isAvailable` accepted.
    public let entries: [EmojiEntry]

    /// The folded name and words of the entry at the same index.
    private struct SearchText: Sendable {
        let name: String
        /// Of the name and the keywords. A keyword counts as much as a word of the name.
        let words: Set<String>
        /// The last word of the name, and what follows its last hyphen or other mark.
        let lastWords: [String]
    }

    private let searchTexts: [SearchText]
    private let indices: [String: Int]
    private let groups: [EmojiSection]
    /// Folded query to the id of the entry listed first for it.
    private let firstAnswers: [String: String]

    public init(data: String = EmojiData.text, isAvailable: (EmojiEntry) -> Bool = { _ in true }) {
        var entries: [EmojiEntry] = []
        var searchTexts: [SearchText] = []
        var firstAnswers: [String: String] = [:]
        var groups: [EmojiSection] = []
        var group = ""
        var groupStart = 0
        func closeGroup() {
            guard entries.count > groupStart else { return }
            groups.append(EmojiSection(title: group, entries: Array(entries[groupStart...])))
            groupStart = entries.count
        }
        // Bytes, not characters: a separator next to a combining mark would not be a character of its own.
        for line in data.utf8.split(separator: UInt8(ascii: "\n")) {
            let fields = line.split(separator: UInt8(ascii: "|"), omittingEmptySubsequences: false)
                .map { String(Substring($0)) }
            if line.first == UInt8(ascii: "@") {
                closeGroup()
                group = String(Substring(line.dropFirst()))
            } else if line.first == UInt8(ascii: "=") {
                guard fields.count == 2 else { continue }
                firstAnswers[Self.fold(String(fields[0].dropFirst()))] = fields[1]
            } else if fields.count >= 3 {
                let entry = EmojiEntry(
                    id: fields[0],
                    name: fields[1],
                    keywords: fields[2].split(separator: ",").map(String.init),
                    group: group,
                    lightToned: fields.count > 3 ? fields[3] : nil
                )
                guard isAvailable(entry) else { continue }
                entries.append(entry)
                searchTexts.append(Self.searchText(name: entry.name, keywords: fields[2]))
            }
        }
        closeGroup()
        self.entries = entries
        self.searchTexts = searchTexts
        self.firstAnswers = firstAnswers
        self.groups = groups
        indices = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func entry(id: String) -> EmojiEntry? {
        indices[id].map { entries[$0] }
    }

    /// Pins, recent picks and every group for a blank query, otherwise the matches as one section.
    public func sections(query: String, preferences: EmojiPreferences) -> [EmojiSection] {
        let tokens = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.isEmpty else {
            let matches = matches(tokens)
            return matches.isEmpty ? [] : [EmojiSection(title: Self.resultsTitle, entries: matches)]
        }
        let pinned = preferences.pinned.compactMap(entry(id:))
        let recent = preferences.recent.filter { !preferences.pinned.contains($0) }.compactMap(entry(id:))
        let own = [
            EmojiSection(title: Self.pinnedTitle, entries: pinned),
            EmojiSection(title: Self.recentTitle, entries: recent),
        ]
        return own.filter { !$0.entries.isEmpty } + groups
    }

    /// By rank, then in data order. Nothing else breaks a tie.
    private func matches(_ tokens: [String]) -> [EmojiEntry] {
        let query = tokens.joined(separator: " ")
        let first = firstAnswers[query].flatMap { indices[$0] }
        var ranked: [[EmojiEntry]] = Array(repeating: [], count: 7)
        for (index, text) in searchTexts.enumerated() {
            if index == first {
                ranked[0].append(entries[index])
            } else if let rank = Self.rank(text, query: query, tokens: tokens) {
                ranked[rank].append(entries[index])
            }
        }
        return ranked.flatMap { $0 }
    }

    /// 1 to 6, nil when the entry does not match. Rank 0 is the first answer.
    private static func rank(_ text: SearchText, query: String, tokens: [String]) -> Int? {
        var areWords = true
        var arePrefixes = true
        for token in tokens where !text.words.contains(token) {
            areWords = false
            if text.words.contains(where: { $0.hasPrefix(token) }) { continue }
            arePrefixes = false
            guard token.count >= 4, text.name.contains(token) else { return nil }
        }
        if text.name == query { return 1 }
        if text.name.hasPrefix(query), let next = text.name.dropFirst(query.count).first, !isWordCharacter(next) {
            return 2
        }
        if areWords { return tokens.last.map(text.lastWords.contains) == true ? 3 : 4 }
        return arePrefixes ? 5 : 6
    }

    private static func searchText(name: String, keywords: String) -> SearchText {
        let name = fold(name)
        let pieces = name.split(whereSeparator: \.isWhitespace)
        var words = Set(pieces.flatMap(words(in:)))
        for keyword in fold(keywords).split(separator: ",") {
            for piece in keyword.split(whereSeparator: \.isWhitespace) {
                words.formUnion(Self.words(in: piece))
            }
        }
        let last = pieces.last.map(Self.words(in:)) ?? []
        return SearchText(name: name, words: words, lastWords: last.isEmpty ? [] : [last[0], last[last.count - 1]])
    }

    /// The piece itself, then every run of letters and digits in it when it has other characters.
    private static func words(in piece: Substring) -> [String] {
        let runs = piece.split { !isWordCharacter($0) }
        return [String(piece)] + runs.filter { $0 != piece }.map(String.init)
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Case and diacritics, as `FuzzyMatcher` folds them.
    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// `title` non-nil is a section header, with no entries.
public struct EmojiGridRow: Hashable, Sendable, Identifiable {
    /// The row's position.
    public let id: Int
    public let title: String?
    /// The flat index of `entries[0]`; for a header, of the first entry below it.
    public let start: Int
    public let entries: [EmojiEntry]
}

public enum EmojiGrid {
    public static let columns = 16

    /// Per section one header, then rows of `columns` entries.
    public static func rows(_ sections: [EmojiSection], columns: Int = columns) -> [EmojiGridRow] {
        var rows: [EmojiGridRow] = []
        var start = 0
        for section in sections {
            rows.append(EmojiGridRow(id: rows.count, title: section.title, start: start, entries: []))
            for offset in stride(from: 0, to: section.entries.count, by: columns) {
                let entries = Array(section.entries[offset..<min(offset + columns, section.entries.count)])
                rows.append(EmojiGridRow(id: rows.count, title: nil, start: start + offset, entries: entries))
            }
            start += section.entries.count
        }
        return rows
    }

    /// The same column `delta` rows of cells away, or that row's last cell when it is shorter. Stops at the
    /// first and last row.
    public static func index(
        from index: Int, movingRows delta: Int, sectionCounts: [Int], columns: Int = columns
    ) -> Int {
        var rows: [Range<Int>] = []
        var start = 0
        for count in sectionCounts {
            for offset in stride(from: 0, to: count, by: columns) {
                rows.append(start + offset..<start + min(offset + columns, count))
            }
            start += count
        }
        guard let current = rows.firstIndex(where: { $0.contains(index) }) else { return index }
        let target = rows[min(max(current + delta, 0), rows.count - 1)]
        return min(target.lowerBound + index - rows[current].lowerBound, target.upperBound - 1)
    }

    /// The cell `delta` further on, across rows and sections. Stops at the first and last cell.
    public static func index(from index: Int, movingCells delta: Int, count: Int) -> Int {
        min(max(index + delta, 0), max(count - 1, 0))
    }
}
