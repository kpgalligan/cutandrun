import Foundation
import MaceyCore
import Testing

struct EmojiTests {
    private static let full = EmojiCatalog()

    private func results(_ query: String, in catalog: EmojiCatalog = full) -> [EmojiEntry] {
        catalog.sections(query: query, preferences: EmojiPreferences()).flatMap(\.entries)
    }

    // MARK: Data

    @Test func dataHoldsEveryEntryOnce() throws {
        let entries = Self.full.entries
        #expect(entries.filter { !$0.isSymbol }.count == 1_923)
        #expect(entries.filter(\.isSymbol).count == 415)
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(entries.filter(\.takesSkinTone).count == 332)
        #expect(entries.allSatisfy { !$0.name.isEmpty && !$0.group.isEmpty })
        #expect(!entries.contains { $0.id.unicodeScalars.allSatisfy(\.isASCII) })
        #expect(!entries.contains { entry in
            entry.id.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) }
        })
        let flag = try #require(Self.full.entry(id: "🇬🇧"))
        #expect(flag.keywords.contains("uk") && flag.keywords.contains("gb"))
        #expect(Self.full.entry(id: "👋🏻") == nil)
    }

    @Test func groupsAreInUnicodeOrderWithSymbolsLast() {
        let sections = Self.full.sections(query: " ", preferences: EmojiPreferences())
        #expect(sections.map(\.title) == [
            "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Travel & Places",
            "Activities", "Objects", "Symbols", "Flags", "Text Symbols",
        ])
        #expect(sections.flatMap(\.entries) == Self.full.entries)
        #expect(sections.last?.entries.first?.id == "⌘")
        #expect(sections.last?.entries.first?.keywords == ["cmd", "key", "keyboard", "mac"])
    }

    @Test func skinTones() throws {
        let thumb = try #require(Self.full.entry(id: "👍"))
        #expect(thumb.takesSkinTone)
        #expect(thumb.string(tone: nil) == "👍")
        #expect(EmojiSkinTone.allCases.map(thumb.string(tone:)) == ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        let pair = try #require(Self.full.entry(id: "🧑‍🤝‍🧑"))
        #expect(pair.string(tone: .medium) == "🧑🏽‍🤝‍🧑🏽")
        #expect(pair.string(tone: nil) == "🧑‍🤝‍🧑")
        let face = try #require(Self.full.entry(id: "😀"))
        #expect(!face.takesSkinTone && face.string(tone: .dark) == "😀")
        #expect(EmojiSkinTone.allCases.map(\.title) == ["Light", "Medium-Light", "Medium", "Medium-Dark", "Dark"])
    }

    // MARK: Search

    /// Every `=` line of the data. A new first answer needs a row here.
    private static let firstAnswers = [
        ("heart", "❤️"), ("love", "❤️"), ("arrow", "➡️"), ("left", "⬅️"), ("down", "⬇️"), ("smile", "😀"),
        ("lol", "😂"), ("laugh", "😂"), ("sad", "😢"), ("cry", "😭"), ("kiss", "😘"), ("cool", "😎"),
        ("think", "🤔"), ("sleep", "😴"), ("yes", "👍"), ("no", "❌"), ("hi", "👋"), ("hello", "👋"),
        ("wave", "👋"), ("pray", "🙏"), ("congrats", "🎉"), ("idea", "💡"), ("question", "❓"), ("money", "💰"),
        ("car", "🚗"),
    ]

    @Test(arguments: firstAnswers)
    func firstAnswer(query: String, expected: String) {
        #expect(results(query).first?.id == expected)
    }

    @Test func everyFirstAnswerHasATest() {
        let lines = EmojiData.text.split(separator: "\n").filter { $0.hasPrefix("=") }.map(String.init)
        #expect(lines == Self.firstAnswers.map { "=\($0.0)|\($0.1)" })
    }

    @Test(arguments: [
        ("happy", "😀"), ("fire", "🔥"), ("ok", "👌"), ("check", "✅"), ("right arrow", "➡️"), ("thumbs up", "👍"),
        ("euro", "€"), ("command", "⌘"), ("shift", "⇧"), ("party", "🎉"), ("us", "🇺🇸"), ("uk", "🇬🇧"),
        ("  Thumbs   UP ", "👍"), ("LOL", "😂"),
    ])
    func firstResult(query: String, expected: String) {
        #expect(results(query).first?.id == expected)
    }

    @Test func wholeWordsComeBeforePrefixes() {
        #expect(results("uk").prefix(2).map(\.id) == ["🇬🇧", "🇺🇦"])
    }

    @Test func aFirstAnswerThatIsNotAvailableIsNotReplaced() {
        let catalog = EmojiCatalog(isAvailable: { $0.id != "❤️" })
        #expect(catalog.entry(id: "❤️") == nil)
        #expect(results("heart", in: catalog).first?.id == "💘")
    }

    @Test func noMatchListsNothing() {
        #expect(Self.full.sections(query: "zzqx", preferences: EmojiPreferences()).isEmpty)
        // Letters that are merely scattered through a name do not match.
        #expect(results("grnfce").isEmpty)
    }

    @Test func ranksThenDataOrder() {
        let catalog = EmojiCatalog(data: """
        =sun|9
        @One
        1|moonsunset glow|
        2|sunny day|
        3|bright star|sun
        4|sun hat|
        5|sun|
        6|big sun|
        7|sun-dried food|
        8|bright rock|sun
        9|other|
        @Two
        10|red sun|
        """)
        // First answer, exact name, name at a word boundary, last word of the name, whole word, prefix.
        #expect(results("sun", in: catalog).map(\.id) == ["9", "5", "4", "7", "6", "10", "3", "8", "2"])
        // Four characters or more may also be inside the name.
        #expect(results("suns", in: catalog).map(\.id) == ["1"])
        #expect(results("dried", in: catalog).map(\.id) == ["7"])
        #expect(results("sun bright", in: catalog).map(\.id) == ["3", "8"])
        #expect(results("Bríght", in: catalog).map(\.id) == ["3", "8"])
        #expect(catalog.sections(query: "sun", preferences: EmojiPreferences()).map(\.title) == ["Results"])
    }

    // MARK: Sections and preferences

    private let small = EmojiCatalog(data: """
    @Faces
    a|face a|
    b|face b|
    c|face c|
    @Text Symbols
    d|sign d|
    """)

    @Test func blankQueryListsPinsThenRecentsThenGroups() {
        var preferences = EmojiPreferences()
        #expect(small.sections(query: "", preferences: preferences).map(\.title) == ["Faces", "Text Symbols"])
        for id in ["d", "gone", "a"] { preferences.setPinned(true, id: id) }
        for id in ["b", "gone", "a", "c"] { preferences.recordUse(id: id) }
        let sections = small.sections(query: "", preferences: preferences)
        #expect(sections.map(\.title) == ["Pinned", "Recently Used", "Faces", "Text Symbols"])
        #expect(sections.map { $0.entries.map(\.id) } == [["d", "a"], ["c", "b"], ["a", "b", "c"], ["d"]])

        var unavailable = EmojiPreferences()
        unavailable.setPinned(true, id: "gone")
        #expect(small.sections(query: "", preferences: unavailable).map(\.title) == ["Faces", "Text Symbols"])
    }

    @Test func preferencesKeepOrderAndLimit() {
        var preferences = EmojiPreferences()
        #expect(preferences.version == 1 && preferences.skinTone == nil)
        preferences.setPinned(true, id: "a")
        preferences.setPinned(true, id: "b")
        preferences.setPinned(true, id: "a")
        #expect(preferences.pinned == ["a", "b"])
        preferences.setPinned(false, id: "a")
        #expect(preferences.pinned == ["b"])

        for number in 0..<40 { preferences.recordUse(id: "\(number)") }
        #expect(preferences.recent.count == 32)
        #expect(preferences.recent.first == "39" && preferences.recent.last == "8")
        preferences.recordUse(id: "20")
        #expect(preferences.recent.count == 32 && preferences.recent.prefix(2) == ["20", "39"])
        preferences.clearRecent()
        #expect(preferences.recent.isEmpty && preferences.pinned == ["b"])
    }

    // MARK: Grid

    @Test func gridRowsStartEverySectionOnANewRow() {
        let sections = small.sections(query: "", preferences: EmojiPreferences())
        let rows = EmojiGrid.rows(sections, columns: 2)
        #expect(rows.map(\.id) == [0, 1, 2, 3, 4])
        #expect(rows.map(\.title) == ["Faces", nil, nil, "Text Symbols", nil])
        #expect(rows.map(\.start) == [0, 0, 2, 3, 3])
        #expect(rows.map { $0.entries.map(\.id) } == [[], ["a", "b"], ["c"], [], ["d"]])
        #expect(EmojiGrid.rows([]).isEmpty)
    }

    @Test func movesAtSectionEdges() {
        // Rows of cells: 0-3, 4-5 | 6-9, 10 | 11-12
        let counts = [6, 5, 2]
        func rows(_ index: Int, _ delta: Int) -> Int {
            EmojiGrid.index(from: index, movingRows: delta, sectionCounts: counts, columns: 4)
        }
        #expect(rows(1, 1) == 5 && rows(5, 1) == 7)
        #expect(rows(3, 1) == 5 && rows(9, 1) == 10)
        #expect(rows(10, 1) == 11 && rows(11, -1) == 10)
        #expect(rows(12, -1) == 10 && rows(7, -1) == 5 && rows(9, -1) == 5)
        #expect(rows(2, -1) == 2 && rows(12, 1) == 12)

        func cells(_ index: Int, _ delta: Int) -> Int {
            EmojiGrid.index(from: index, movingCells: delta, count: 13)
        }
        #expect(cells(5, 1) == 6 && cells(6, -1) == 5)
        #expect(cells(0, -1) == 0 && cells(12, 1) == 12)
    }

    // MARK: Command

    @Test(arguments: ["emoji", "symbol", "em"])
    func rootSearchFindsTheCommand(query: String) throws {
        let search = RootSearch(apps: [], commands: CommandCatalog.all, usage: UsageHistory())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        guard case .sections(let sections) = search.content(for: query, files: [], now: now) else {
            Issue.record("expected sections")
            return
        }
        let first = try #require(sections.first?.results.first)
        #expect(first.id == "macey.emoji")
        #expect(first.actions.first?.effect == .pushScreen(.emojiPicker, query: ""))
    }
}
