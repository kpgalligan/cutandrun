import Foundation

/// Scores a query against a candidate. For one query the tiers rank
/// exact > prefix > word-start or acronym > contiguous substring > scattered subsequence.
public enum FuzzyMatcher {
    /// The raw value is the lowest score in the tier.
    public enum Tier: Int, Comparable, Sendable {
        case scattered = 200
        case substring = 400
        case wordStart = 600
        case prefix = 800
        case exact = 1000

        public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public static func score(query: String, candidate: String) -> Int? {
        guard !normalize(query.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty else { return 0 }
        guard let (tier, lengthBonus) = match(query: query, candidate: candidate) else { return nil }
        switch tier {
        case .exact: return tier.rawValue
        case .prefix, .wordStart, .substring: return tier.rawValue + lengthBonus
        case .scattered: return tier.rawValue + lengthBonus / 2
        }
    }

    /// How well `query` matches; nil when it does not or is empty.
    public static func tier(query: String, candidate: String) -> Tier? {
        match(query: query, candidate: candidate)?.tier
    }

    private static func match(query: String, candidate: String) -> (tier: Tier, lengthBonus: Int)? {
        let q = Array(normalize(query.trimmingCharacters(in: .whitespacesAndNewlines)))
        let c = Array(normalize(candidate))
        guard !q.isEmpty else { return nil }
        guard isSubsequence(q, of: c) else { return nil }

        // Within a tier, shorter candidates rank higher. The bonus stays below the gap between tiers.
        let lengthBonus = max(0, 99 - (c.count - q.count))

        if q == c { return (.exact, lengthBonus) }
        if c.starts(with: q) { return (.prefix, lengthBonus) }

        let words = splitWords(candidate).map { Array(normalize($0)) }.filter { !$0.isEmpty }
        let initials = words.compactMap(\.first)
        if words.dropFirst().contains(where: { $0.starts(with: q) })
            || (q.count > 1 && isSubsequence(q, of: initials)) {
            return (.wordStart, lengthBonus)
        }

        if containsContiguous(q, in: c) { return (.substring, lengthBonus) }

        return (.scattered, lengthBonus)
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    private static func isSubsequence(_ query: [Character], of candidate: [Character]) -> Bool {
        var qi = 0
        for char in candidate where qi < query.count {
            if char == query[qi] { qi += 1 }
        }
        return qi == query.count
    }

    private static func containsContiguous(_ query: [Character], in candidate: [Character]) -> Bool {
        guard query.count <= candidate.count else { return false }
        for start in 0...(candidate.count - query.count)
        where candidate[start..<(start + query.count)].elementsEqual(query) {
            return true
        }
        return false
    }

    /// Splits on non-alphanumerics and on lower-to-upper camel case boundaries.
    private static func splitWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for char in text {
            if !(char.isLetter || char.isNumber) {
                if !current.isEmpty { words.append(current) }
                current = ""
                previous = nil
                continue
            }
            if let previous, previous.isLowercase, char.isUppercase, !current.isEmpty {
                words.append(current)
                current = ""
            }
            current.append(char)
            previous = char
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
