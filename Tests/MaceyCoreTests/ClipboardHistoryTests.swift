import Foundation
import MaceyCore
import Testing

struct ClipboardHistoryTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    let calendar = ClipboardHistoryTests.calendar
    /// 15 Jan 2027 08:00 UTC.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    private func text(_ text: String, at date: Date, app: String? = nil, kind: ClipKind = .text, pinned: Bool = false) -> ClipItem {
        ClipItem(kind: kind, text: text, sourceApp: app, copiedAt: date, pinned: pinned)
    }

    @Test func elapsedRetention() {
        var history = ClipboardHistory()
        let pinned = text("pinned", at: now - day * 100, pinned: true)
        let exact = text("exact", at: now - day)
        let future = text("future", at: now + 1)
        let recent = text("recent", at: now - day + 0.5)
        for item in [pinned, exact, recent, future] { history.insert(item) }
        #expect(history.removeExpired(retention: .noAgeLimit, now: now).isEmpty)
        #expect(history.removeExpired(retention: .oneDay, now: now) == [exact])
        #expect(history.items == [future, recent, pinned])
        for kind in ClipKind.allCases {
            let item = text("  body  ", at: now, kind: kind)
            #expect(item.snippetText == (kind == .file || kind == .image ? nil : item.text))
        }
        #expect(text(" \n", at: now).snippetText == nil)
    }

    @Test func longRetention() {
        #expect(ClipboardRetention.allCases.map(\.rawValue) == [0, 1, 7, 30, 90, 184, 366])
        #expect(ClipboardRetention.allCases.map(\.label) == [
            "No age limit", "1 day", "7 days", "30 days", "90 days", "6 months", "1 year",
        ])
        for (retention, days) in [(ClipboardRetention.sixMonths, 184.0), (.oneYear, 366.0)] {
            let exact = text("exact", at: now - day * days)
            let recent = text("recent", at: now - day * days + 0.5)
            var history = history([exact, recent])
            #expect(history.removeExpired(retention: retention, now: now) == [exact])
            #expect(history.items == [recent])
        }
    }

    @Test func moveToTopStaysWithinPinnedOrUnpinned() {
        var history = ClipboardHistory()
        let pinnedB = text("pinned b", at: now - day * 3, pinned: true)
        let pinnedA = text("pinned a", at: now - day * 2, pinned: true)
        let older = text("older", at: now - day)
        let newer = text("newer", at: now - 60)
        for item in [pinnedB, older, newer, pinnedA] { history.insert(item) }
        let before = history

        // Each is already the top of its own list; an unknown id does nothing.
        for id in [pinnedA.id, newer.id, UUID()] {
            let moved = history.moveToTop(id: id, at: now)
            #expect(!moved)
        }
        #expect(history == before)

        let movedPinned = history.moveToTop(id: pinnedB.id, at: now)
        let movedOlder = history.moveToTop(id: older.id, at: now)
        #expect(movedPinned && movedOlder)
        let sections = history.sections(query: "", filter: .all, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Pinned", "Today"])
        #expect(sections.map { $0.items.map(\.text) } == [["pinned b", "pinned a"], ["older", "newer"]])
        #expect(sections[0].items[0].pinned)
    }

    @Test func severalClipsMoveToTheTopInTheGivenOrder() {
        let pinnedB = text("pinned b", at: now - day * 3, pinned: true)
        let pinnedA = text("pinned a", at: now - day * 2, pinned: true)
        let c = text("c", at: now - day)
        let b = text("b", at: now - 120)
        let a = text("a", at: now - 60)
        var history = history([a, b, pinnedA, c, pinnedB])
        let before = history

        for ids in [[], [UUID()]] {
            let moved = history.moveToTop(ids: ids, at: now)
            #expect(!moved && history == before)
        }

        // A repeated id counts once, at its first place; a missing one is skipped.
        let moved = history.moveToTop(ids: [c.id, UUID(), pinnedB.id, b.id, c.id], at: now)
        #expect(moved)
        let sections = history.sections(query: "", filter: .all, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Pinned", "Today"])
        #expect(sections.map { $0.items.map(\.text) } == [["pinned b", "pinned a"], ["c", "b", "a"]])
        #expect(history.items.count == 5 && Set(history.items.map(\.id)) == Set(before.items.map(\.id)))
        #expect(history.items.filter { $0.copiedAt == now }.map(\.text) == ["c", "pinned b", "b"])

        // Clips already on top are dated too.
        let again = history.moveToTop(ids: [c.id], at: now + 1)
        #expect(again && history.items.first?.copiedAt == now + 1)
    }

    // MARK: Classifier

    @Test func classifierCases() {
        #expect(ClipClassifier.kind(of: "#E8A33D", sourceBundleID: nil) == .color)
        #expect(ClipClassifier.kind(of: "#fff", sourceBundleID: nil) == .color)
        #expect(ClipClassifier.colorHex("#fff") == "#FFFFFF")
        #expect(ClipClassifier.kind(of: "E8A33D", sourceBundleID: nil) == .text)
        #expect(ClipClassifier.kind(of: "https://developer.apple.com/documentation/appkit/nspanel", sourceBundleID: nil) == .link)
        #expect(ClipClassifier.kind(of: "see https://a.b", sourceBundleID: nil) == .text)

        let snippet = "let panel = NSPanel(\n  contentRect: frame,\n  styleMask: [.nonactivatingPanel],\n  backing: .buffered,\n  defer: false\n)"
        #expect(ClipClassifier.kind(of: snippet, sourceBundleID: nil) == .code)

        let rebase = "git rebase --onto main a b"
        #expect(ClipClassifier.kind(of: rebase, sourceBundleID: "com.apple.Terminal") == .code)
        #expect(ClipClassifier.kind(of: rebase, sourceBundleID: nil) == .text)

        let mail = "Thanks for the update. I will review the draft and reply by Friday.\n\nBest,\nSam"
        #expect(ClipClassifier.kind(of: mail, sourceBundleID: "com.apple.mail") == .text)
    }

    // MARK: Insert

    @Test func insertPutsNewestFirst() {
        var history = ClipboardHistory()
        history.insert(text("a", at: now))
        history.insert(text("b", at: now))
        #expect(history.items.map(\.text) == ["b", "a"])
    }

    @Test func duplicateKeepsIDAndPin() {
        var history = ClipboardHistory()
        let first = text("a", at: now - 100)
        history.insert(first)
        history.insert(text("b", at: now - 50))
        history.setPinned(true, id: first.id)

        let again = text("a", at: now)
        history.insert(again)

        #expect(history.items.count == 2)
        #expect(history.items[0].id == first.id)
        #expect(history.items[0].pinned)
        #expect(history.items[0].copiedAt == now)
    }

    @Test func evictsOldestUnpinnedBeyondLimit() {
        var history = ClipboardHistory()
        let pinned = text("pinned", at: now - 10_000, pinned: true)
        history.insert(pinned)
        var evicted: [ClipItem] = []
        for index in 0...ClipboardHistory.unpinnedLimit {
            evicted += history.insert(text("item \(index)", at: now + Double(index)))
        }
        #expect(evicted.map(\.text) == ["item 0"])
        #expect(history.items.count == ClipboardHistory.unpinnedLimit + 1)
        #expect(history.items.contains { $0.id == pinned.id })
        #expect(history.items.filter { !$0.pinned }.count == ClipboardHistory.unpinnedLimit)
    }

    // MARK: Limits

    @Test func limitChoices() {
        #expect(ClipboardLimit.allCases.map(\.rawValue) == [1_000, 2_500, 5_000])
        #expect(ClipboardLimit.default == .oneThousand)
        #expect(ClipboardHistory.unpinnedLimit == ClipboardLimit.default.rawValue)
        #expect(ClipboardImageLimit.allCases.map(\.rawValue) == [1, 5, 10])
        #expect(ClipboardImageLimit.default == .oneGB)
        #expect(ClipboardImageLimit.allCases.map(\.bytes) == [1_000_000_000, 5_000_000_000, 10_000_000_000])
    }

    private func image(_ name: String, at date: Date, pinned: Bool = false) -> ClipItem {
        ClipItem(kind: .image, text: "", imageFile: name, copiedAt: date, pinned: pinned)
    }

    /// Inserts `items` oldest first, without limits.
    private func history(_ items: [ClipItem]) -> ClipboardHistory {
        var history = ClipboardHistory()
        for item in items { history.insert(item, unpinnedLimit: .max, textBudget: .max) }
        return history
    }

    @Test func insertKeepsToASmallLimit() {
        var history = history([text("pinned", at: now, pinned: true), text("a", at: now), text("b", at: now)])
        #expect(history.insert(text("c", at: now), unpinnedLimit: 2).map(\.text) == ["a"])
        #expect(history.insert(text("d", at: now), unpinnedLimit: 1).map(\.text) == ["b", "c"])
        #expect(history.items.map(\.text) == ["d", "pinned"])
    }

    @Test func textBudgetRemovesTheOldestUnpinnedText() {
        var history = history([
            text(String(repeating: "p", count: 100), at: now, pinned: true),
            image("old.png", at: now),
            text("aaaa", at: now),
            text("bbbb", at: now),
        ])
        // Four bytes in two characters: the budget counts UTF-8 bytes.
        #expect(history.insert(text("éé", at: now), textBudget: 12).isEmpty)
        #expect(history.insert(text("c", at: now), textBudget: 12).map(\.text) == ["aaaa"])
        #expect(history.items.contains { $0.imageFile == "old.png" })
        #expect(history.items.contains { $0.pinned })

        // The newest stays even when it is over the budget on its own.
        #expect(history.insert(text("too long", at: now), textBudget: 3).map(\.text) == ["bbbb", "éé", "c"])
        #expect(history.items.map(\.kind) == [.text, .image, .text])
        #expect(history.items.first?.text == "too long")
    }

    @Test func trimCountsFirstThenText() {
        let items = [
            text("one", at: now), image("a.png", at: now), text("pin", at: now, pinned: true),
            text("two", at: now), image("b.png", at: now), text("three", at: now), text("four", at: now),
        ]
        var history = history(items)
        let before = history
        #expect(history.overflow(unpinnedLimit: 4) == 2)
        #expect(history.overflow(unpinnedLimit: 6) == 0)
        #expect(history.overflow(unpinnedLimit: 100) == 0)
        #expect(history.trim(unpinnedLimit: 6, textBudget: .max).isEmpty)
        #expect(history == before)

        #expect(history.trim(unpinnedLimit: 4, textBudget: 9) == [items[0], items[1], items[3]])
        #expect(history.items == [items[6], items[5], items[4], items[2]])
        #expect(history.trim(unpinnedLimit: 0, textBudget: 0) == [items[4], items[5]])
        #expect(history.items == [items[6], items[2]])
    }

    @Test func removeImagesTakesTheOldestUnpinned() {
        let items = [
            image("pin.png", at: now, pinned: true), text("old", at: now), image("a.png", at: now),
            image("b.png", at: now), text("new", at: now), image("c.png", at: now),
        ]
        var history = history(items)
        #expect(history.removeImages(overBudget: 30, size: { _ in 10 }).isEmpty)
        #expect(history.items.count == 6)
        #expect(history.removeImages(overBudget: 29, size: { _ in 10 }) == [items[2]])
        #expect(history.removeImages(overBudget: 0, size: { _ in 10 }) == [items[3]])
        #expect(history.items == [items[5], items[4], items[1], items[0]])
    }

    // MARK: Search

    private func containsAsFoundation(_ field: String, _ needle: String) -> Bool {
        field.range(of: needle, options: .caseInsensitive) != nil
    }

    /// The ids `range(of:options: .caseInsensitive)` finds in the searched fields.
    private func reference(_ history: ClipboardHistory, _ query: String) -> Set<UUID> {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Set(history.items.filter { item in
            needle.isEmpty || containsAsFoundation(item.text, needle)
                || item.sourceApp.map { containsAsFoundation($0, needle) } == true
                || item.name.map { containsAsFoundation($0, needle) } == true
                || item.imageText.map { containsAsFoundation($0, needle) } == true
                || item.imageCodes?.contains { containsAsFoundation($0.text, needle) } == true
                || containsAsFoundation(item.kind.label, needle)
                || containsAsFoundation(item.typeLabel, needle)
        }.map(\.id))
    }

    private func listed(_ history: ClipboardHistory, _ query: String) -> Set<UUID> {
        Set(history.sections(query: query, filter: .all, now: now, calendar: calendar).flatMap(\.items).map(\.id))
    }

    private func scalars(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }

    @Test(arguments: [
        ("\u{FB01}le name", "file"), ("the o\u{FB03}ce", "office"), ("Hauptstra\u{DF}e 5", "strasse"),
        ("\u{17F}top", "stop"), ("300 \u{212A}", "k"), ("STRASSE", "stra\u{DF}e"), ("office", "o\u{FB03}ce"),
        ("\u{FC}ber", "\u{DC}BER"), ("cafe\u{301}", "cafe"), ("caf\u{E9}", "cafe"), ("1\u{FE0F}\u{20E3}", "1"),
        ("A\u{FE0F}", "a"), ("ok \u{1F44D}\u{1F3FD} done", "done"), ("a\r\nb", "a\rb"),
    ])
    func searchAgreesWithFoundation(clip: String, query: String) {
        let named = ClipItem(kind: .text, text: "x", name: clip, copiedAt: now)
        for history in [history([text(clip, at: now)]), history([text("x", at: now, app: clip)]), history([named])] {
            #expect(listed(history, query) == reference(history, query))
        }
    }

    @Test func searchFindsLigaturesAndSharpS() {
        let history = history([text("\u{FB01}le name", at: now), text("STRASSE", at: now), text("other", at: now)])
        func texts(_ query: String) -> [String] {
            history.sections(query: query, filter: .all, now: now, calendar: calendar).flatMap(\.items).map(\.text)
        }
        #expect(texts("file") == ["\u{FB01}le name"])
        #expect(texts("stra\u{DF}e") == ["STRASSE"])
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        /// SplitMix64.
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    @Test func generatedSearchesAgreeWithFoundation() {
        let ascii = "stfilkeaSTFILKEA1;` \t".map(String.init) + ["\r", "\n", "\r\n"]
        let other = [
            "\u{DF}", "\u{1E9E}", "\u{17F}", "\u{212A}", "\u{FB00}", "\u{FB01}", "\u{FB02}", "\u{FB03}", "\u{FB04}",
            "\u{FB05}", "\u{FB06}", "\u{E9}", "\u{C9}", "\u{301}", "\u{303}", "\u{FE0F}", "\u{20E3}", "\u{200D}",
            "\u{1F44D}", "\u{1F3FD}", "\u{130}", "\u{131}", "\u{37E}", "\u{1FEF}", "\u{600}", "\u{AD}", "\u{2019}",
            "\u{2014}", "\u{A0}", "\u{345}", "\u{1E9A}", "\u{2BE}", "\u{3B9}",
        ]
        var random = SeededGenerator(state: 42)
        func generated(_ length: ClosedRange<Int>, otherPercent: Int) -> String {
            (0..<Int.random(in: length, using: &random)).map { _ in
                let pieces = Int.random(in: 0..<100, using: &random) < otherPercent ? other : ascii
                return pieces.randomElement(using: &random)!
            }.joined()
        }
        let clips = (0..<420).map { generated(0...40, otherPercent: [0, 5, 20, 60][$0 % 4]) }
        let history = history(clips.enumerated().map { index, words in
            guard index % 10 >= 7 else { return text(words, at: now) }
            // An image shows the clip's words as text or as one of its codes.
            return ClipItem(
                kind: .image, text: "", imageFile: "\(index).png",
                imageText: index % 10 == 7 ? words : generated(0...10, otherPercent: 20),
                imageCodes: (0..<index % 3).map { _ in ImageCode(text: generated(1...10, otherPercent: 20)) }
                    + (index % 10 == 7 ? [] : [ImageCode(text: words)]),
                copiedAt: now
            )
        })
        // Clips with the same text are merged.
        #expect(history.items.count >= 400)
        let queries = (0..<200).map { index -> String in
            switch index % 4 {
            case 0, 1:
                return generated(1...4, otherPercent: 0)
            case 2:
                let scalars = Array(clips.randomElement(using: &random)!.unicodeScalars)
                guard !scalars.isEmpty else { return "a" }
                let start = Int.random(in: scalars.indices, using: &random)
                let end = min(scalars.count, start + Int.random(in: 1...6, using: &random))
                var cut = String.UnicodeScalarView()
                cut.append(contentsOf: scalars[start..<end])
                return String(cut).lowercased()
            default:
                return generated(1...4, otherPercent: 50)
            }
        }
        var partial = 0
        for query in queries {
            let expected = reference(history, query)
            if !expected.isEmpty, expected.count < history.items.count { partial += 1 }
            let found = listed(history, query)
            #expect(found == expected, "query \(scalars(query))")
        }
        #expect(partial > 50)
    }

    // MARK: Sections

    @Test func dayBoundaries() {
        let midnight = now - 8 * 3_600
        let history = history([
            text("before midnight", at: midnight - 1), text("midnight", at: midnight),
            text("tomorrow", at: midnight + day), text("yesterday's midnight", at: midnight - day),
            text("two days ago", at: midnight - day - 1),
        ])
        let sections = history.sections(query: "", filter: .all, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Today", "Yesterday", "Earlier"])
        #expect(sections.map { $0.items.map(\.text) } == [
            ["midnight"], ["yesterday's midnight", "before midnight"], ["two days ago", "tomorrow"],
        ])
    }

    private func sampleHistory() -> ClipboardHistory {
        var history = ClipboardHistory()
        history.insert(text("old note", at: now - 3 * day, app: "Notes"))
        history.insert(text("let x = 1;\nlet y = 2;", at: now - day, app: "Xcode", kind: .code))
        history.insert(text("https://a.example", at: now - 60, app: "Safari", kind: .link))
        history.insert(text("pinned text", at: now - 120, app: "Mail", pinned: true))
        return history
    }

    @Test func sectionsGroupByPinnedAndDay() {
        let sections = sampleHistory().sections(query: "", filter: .all, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Pinned", "Today", "Yesterday", "Earlier"])
        #expect(sections.map { $0.items.map(\.text) } == [
            ["pinned text"], ["https://a.example"], ["let x = 1;\nlet y = 2;"], ["old note"],
        ])
    }

    @Test func textFilterKeepsTextAndCode() {
        let sections = sampleHistory().sections(query: "", filter: .text, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Pinned", "Yesterday", "Earlier"])
        #expect(sections.flatMap(\.items).map(\.kind) == [.text, .code, .text])
    }

    @Test func queryMatchesTextAppAndLabel() {
        let history = sampleHistory()
        let byText = history.sections(query: "  OLD ", filter: .all, now: now, calendar: calendar)
        #expect(byText.flatMap(\.items).map(\.text) == ["old note"])
        #expect(byText.map(\.title) == ["Earlier"])

        let byApp = history.sections(query: "safari", filter: .all, now: now, calendar: calendar)
        #expect(byApp.flatMap(\.items).map(\.text) == ["https://a.example"])

        let byLabel = history.sections(query: "code", filter: .all, now: now, calendar: calendar)
        #expect(byLabel.flatMap(\.items).map(\.kind) == [.code])

        #expect(history.sections(query: "zzqx", filter: .all, now: now, calendar: calendar).isEmpty)
    }

    // MARK: Email addresses

    @Test(arguments: [
        "kevin@example.com", "A@B.COM", "  \n kevin@example.com \r\n",
        "kevin+news@example.com", "a_b%c-d.e@x.io", "o'brien@example.com",
        "k@mail.corp.example.co.uk", "k@xn--mnchen-3ya.de", "k@example.xn--p1ai", "k@example.XN--P1AI",
        "k@m\u{FC}nchen.de", "jos\u{E9}@example.com", "\u{7528}\u{6237}@\u{4F8B}\u{5B50}.\u{5E7F}\u{544A}",
        "mailto:kevin@example.com", "MailTo:k@example.com",
        "Kevin Galligan <kevin@example.com>", "\"Galligan, Kevin\" <k@example.com>", "<k@example.com>",
        "deploy@build.example.com", "git@github.com", "kevin@Kevins-MacBook-Pro.local", "kevin@mastodon.social",
        "user@jabber.org",
        // At the length limits.
        String(repeating: "a", count: 64) + "@example.com", "k@" + String(repeating: "a", count: 63) + ".com",
        "k@example.com" + String(repeating: " ", count: 1_011),
    ])
    func emailAddresses(text: String) {
        #expect(ClipClassifier.isEmailAddress(text))
    }

    /// `length` bytes with a valid local part and valid labels.
    private static func address(length: Int) -> String {
        let label = String(repeating: "b", count: 61) + "."
        let start = "k@" + label + label + label
        return start + String(repeating: "c", count: length - start.utf8.count - 4) + ".com"
    }

    @Test(arguments: [
        "user@host", "user@localhost", "react@latest", "a@b.c",
        "eslint@9.0.0-rc", "pkg@1.0.0-0", "foo@v1.2.3-beta", "lodash@4.17.21", "python@3.12", "root@192.168.1.10",
        "logo@2x.png", "icon@3x.jpg", "AppIcon-60@2x.png", "Logo@2x.PNG", "me@beach.jpeg",
        "getty@tty1.service", "backup@daily.timer",
        "user@[10.0.0.1]", "HEAD@{1}",
        "git@github.com:owner/repo.git", "me@host.example.com:22", "me@example.com/path", "nginx@sha256:9f2c",
        "ssh deploy@build.example.com", "Write to k@example.com",
        "@kevin", "@app.route", "@kevin@mastodon.social", "#general",
        "ftp://user@example.com", "//user@example.com", "actions/checkout@v4.1.0", "key=user@example.com",
        "k@example.com.", "k@example.com,", "k@example.com;", "(k@example.com)", "\"k@example.com\"",
        "\u{201C}k@example.com\u{201D}", "k@example.com>",
        "a@b.com, c@d.com", "a@b.com c@d.com", "a@b.com\nc@d.com", "A <a@b.com>, B <c@d.com>", "a@b.com <a@b.com>",
        "mailto:k@example.com?subject=Hi", "mailto: k@example.com", "mailto:<k@example.com>",
        "Name <mailto:k@example.com>", "Name\n<k@example.com>",
        ".a@b.com", "a.@b.com", "a..b@c.com", "a@-b.com", "a@b-.com", "a@b..com", "o\u{2019}brien@example.com",
        String(repeating: "a", count: 65) + "@example.com", "k@" + String(repeating: "a", count: 64) + ".com",
        "k@example.com" + String(repeating: " ", count: 1_100), "k@example.com" + String(repeating: " ", count: 1_012),
        "", " \n", "@", "mailto:", "<>",
    ])
    func notEmailAddresses(text: String) {
        #expect(!ClipClassifier.isEmailAddress(text))
    }

    @Test func emailAddressLengthLimits() {
        #expect(Self.address(length: 254).utf8.count == 254)
        #expect(ClipClassifier.isEmailAddress(Self.address(length: 254)))
        #expect(!ClipClassifier.isEmailAddress(Self.address(length: 255)))
        #expect(!ClipClassifier.isEmailAddress("k@example.com" + String(repeating: " x", count: 2_500_000)))
    }

    @Test(arguments: ClipClassifier.nonAddressLastLabels.sorted())
    func fileAndUnitNamesAreNotEmailAddresses(ending: String) {
        #expect(!ClipClassifier.isEmailAddress("a@2x." + ending))
        #expect(!ClipClassifier.isEmailAddress("a@b." + ending.uppercased()))
    }

    /// The pasteboard's strings are bridged and may not store UTF-8.
    @Test func bridgedTextGivesTheSameAnswers() throws {
        let address = "jos\u{E9}@example.com"
        for (text, isEmail) in [(address, true), (address + String(repeating: "\u{E9}", count: 2_000), false)] {
            let data = try #require(text.data(using: .utf16LittleEndian))
            let bridged = try #require(NSString(data: data, encoding: String.Encoding.utf16LittleEndian.rawValue)) as String
            #expect(bridged == text)
            #expect(ClipClassifier.isEmailAddress(text) == isEmail)
            #expect(ClipClassifier.isEmailAddress(bridged) == isEmail)
        }
    }

    @Test func onlyTextAndCodeAreEmailClips() {
        for kind in ClipKind.allCases {
            let item = text("k@example.com", at: now, kind: kind)
            let isEmail = kind == .text || kind == .code
            #expect(item.isEmailAddress == isEmail)
            #expect(item.typeLabel == (isEmail ? "Email" : kind.label))
            #expect(item.typeSymbol == (isEmail ? "envelope" : kind.symbol))
        }
        #expect(!image("a.png", text: "k@example.com").isEmailAddress)
        #expect(!text("https://user@example.com/", at: now, kind: .link).isEmailAddress)
        let details = text("k@example.com", at: now).details(now: now, calendar: calendar)
        #expect(details.contains(ClipDetail(label: "Type", value: "Email")))
    }

    private func filtered(_ history: ClipboardHistory, _ filter: ClipFilter, _ query: String = "") -> [String] {
        history.sections(query: query, filter: filter, now: now, calendar: calendar).flatMap(\.items).map(\.text)
    }

    @Test func emailsFilterNarrowsText() {
        let history = history([
            text("pin@example.com", at: now, pinned: true), text("a@example.com", at: now),
            text("Write to b@example.com", at: now), text("c@example.com", at: now, kind: .code),
            text("https://user@example.com/", at: now, kind: .link), image("a.png", text: "d@example.com"),
        ])
        let emails = ["pin@example.com", "c@example.com", "a@example.com"]
        #expect(ClipFilter.emails.label == "Emails")
        #expect(filtered(history, .emails) == emails)
        #expect(filtered(history, .text) == ["pin@example.com", "c@example.com", "Write to b@example.com", "a@example.com"])
        #expect(filtered(history, .all).count == 6)
        #expect(filtered(history, .emails, "a@ex") == ["a@example.com"])
        #expect(filtered(history, .images) == [""] && filtered(history, .links) == ["https://user@example.com/"])
    }

    @Test func emailClipsAreFoundByBothTypes() {
        let history = history([
            text("a@example.com", at: now), text("plain", at: now), text("c@example.com", at: now, kind: .code),
            text("https://a.example", at: now, kind: .link), image("a.png", at: now),
        ])
        #expect(filtered(history, .all, "email") == ["c@example.com", "a@example.com"])
        #expect(filtered(history, .all, "text") == ["plain", "a@example.com"])
        #expect(filtered(history, .all, "code") == ["c@example.com"])
        for query in ["email", "EMAIL", "mai", "text", "code", "e", "emails", "link"] {
            #expect(listed(history, query) == reference(history, query))
        }
    }

    @Test func editsChangeTheEmailsList() {
        var history = history([text("plain", at: now), text("a@example.com", at: now)])
        let first = history.update(id: history.items[0].id, name: nil, text: "a at example.com")
        #expect(first == nil && filtered(history, .emails).isEmpty)
        let second = history.update(id: history.items[1].id, name: nil, text: "b@example.com")
        #expect(second == nil && filtered(history, .emails) == ["b@example.com"])
    }

    @Test func emailClipsAreStoredAsText() throws {
        let old = #"{"items":[{"id":"00000000-0000-0000-0000-000000000001","kind":"text","text":"a@example.com","copiedAt":821692800,"pinned":false}]}"#
        let history = try JSONDecoder().decode(ClipboardHistory.self, from: Data(old.utf8))
        #expect(history.items.map(\.recordedAt) == [nil])
        #expect(filtered(history, .emails) == ["a@example.com"])

        func object(_ text: String) throws -> [String: Any] {
            let data = try JSONEncoder().encode(self.text(text, at: now))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let email = try object("a@example.com")
        #expect(try Set(email.keys) == Set(object("plain").keys))
        #expect(email["kind"] as? String == "text")
        #expect(ClipKind.allCases.map(\.rawValue) == ["text", "code", "link", "image", "color", "file"])
    }

    // MARK: Display strings

    @Test func rowTitles() {
        #expect(text("  a\n\n  b\t c ", at: now).rowTitle == "a b c")
        #expect(text(String(repeating: "x", count: 300), at: now).rowTitle.count == 120)

        let home = NSHomeDirectory()
        let files = ClipItem(kind: .file, text: "\(home)/Documents/Roadmap.md\n/tmp/b.txt\n/tmp/c.txt", copiedAt: now)
        #expect(files.rowTitle == "~/Documents/Roadmap.md and 2 more")
        #expect(files.filePaths.count == 3)
        let one = ClipItem(kind: .file, text: "/tmp/b.txt", copiedAt: now)
        #expect(one.rowTitle == "/tmp/b.txt")

        let image = ClipItem(kind: .image, text: "", imageFile: "x.png", pixelWidth: 1440, pixelHeight: 900, copiedAt: now)
        #expect(image.rowTitle == "Image 1440 x 900")
    }

    @Test func rowTitleReadsOnlyWhatItNeeds() {
        func whole(_ text: String) -> String {
            String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(120))
        }
        let exact = String(repeating: "ab ", count: 39) + "abc"
        #expect(exact.count == 120)
        #expect(text(exact, at: now).rowTitle == exact)
        #expect(text(exact + " \n", at: now).rowTitle == exact)
        #expect(text(String(repeating: " ", count: 500) + "late text", at: now).rowTitle == "late text")
        let long = String(String(repeating: "word \n\t", count: 20_000).prefix(100_000))
        #expect(long.count == 100_000)
        // A combining mark after a line break joins the space that replaces the break.
        let marks = String(repeating: "\n\u{301}", count: 300)
        for value in [exact + "x", long, marks, "", " \n "] {
            #expect(text(value, at: now).rowTitle == whole(value))
        }
    }

    @Test func timeAndColorLabels() {
        #expect(text("a", at: now + 9 * 60).timeLabel(calendar: calendar) == "08:09")
        let color = text("#E8A33D", at: now, kind: .color)
        #expect(color.colorHex == "#E8A33D")
        #expect(color.rgbLabel == "rgb(232, 163, 61)")
        #expect(text("#E8A33D", at: now).rgbLabel == nil)
    }

    @Test func detailsForTextItem() {
        let item = text("hello", at: now - 3 * day, app: "Notes")
        #expect(item.details(now: now, calendar: calendar) == [
            ClipDetail(label: "Source app", value: "Notes"),
            ClipDetail(label: "Copied at", value: "12 Jan 2027, 08:00"),
            ClipDetail(label: "Type", value: "Text"),
            ClipDetail(label: "Characters", value: "5"),
        ])
        #expect(text("a", at: now - 60).details(now: now, calendar: calendar)[1].value == "Today, 07:59")
        #expect(text("a", at: now - day).details(now: now, calendar: calendar)[1].value == "Yesterday, 08:00")
    }

    @Test func detailsForImageItem() {
        let item = ClipItem(kind: .image, text: "", imageFile: "x.png", pixelWidth: 1440, pixelHeight: 900, copiedAt: now)
        #expect(item.details(now: now, calendar: calendar) == [
            ClipDetail(label: "Source app", value: "Unknown"),
            ClipDetail(label: "Copied at", value: "Today, 08:00"),
            ClipDetail(label: "Type", value: "Image"),
            ClipDetail(label: "Dimensions", value: "1440 x 900"),
        ])
    }

    @Test func codableRoundTrip() throws {
        var history = sampleHistory()
        history.insert(ClipItem(kind: .image, text: "", imageFile: "x.png", pixelWidth: 2, pixelHeight: 3, copiedAt: now))
        let data = try JSONEncoder().encode(history)
        let decoded = try JSONDecoder().decode(ClipboardHistory.self, from: data)
        #expect(decoded == history)
    }

    // MARK: Formatting

    /// A history file as written before formatting was kept.
    private static let oldFile = #"""
    {"items":[
        {"id":"00000000-0000-0000-0000-000000000001","kind":"text","text":"pinned note","sourceApp":"Notes","copiedAt":821692800,"pinned":true},
        {"id":"00000000-0000-0000-0000-000000000002","kind":"text","text":"hello","sourceApp":"Safari","copiedAt":821692799.5,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000003","kind":"code","text":"let x = 1;\nlet y = 2;","sourceApp":"Xcode","copiedAt":821692798,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000004","kind":"link","text":"https:\/\/a.example","copiedAt":821692797,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000005","kind":"color","text":"#E8A33D","copiedAt":821692796,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000006","kind":"file","text":"\/tmp\/a\n\/tmp\/b","sourceApp":"Finder","copiedAt":821692795,"pinned":false},
        {"id":"00000000-0000-0000-0000-000000000007","kind":"image","text":"","imageFile":"x.png","pixelWidth":3,"pixelHeight":2,"copiedAt":821692794,"pinned":false}
    ]}
    """#

    @Test func oldFileDecodes() throws {
        let items = try JSONDecoder().decode(ClipboardHistory.self, from: Data(Self.oldFile.utf8)).items
        func id(_ index: Int) throws -> UUID {
            try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)"))
        }
        let expected = [
            ClipItem(id: try id(1), kind: .text, text: "pinned note", sourceApp: "Notes", copiedAt: now, pinned: true),
            ClipItem(id: try id(2), kind: .text, text: "hello", sourceApp: "Safari", copiedAt: now - 0.5),
            ClipItem(id: try id(3), kind: .code, text: "let x = 1;\nlet y = 2;", sourceApp: "Xcode", copiedAt: now - 2),
            ClipItem(id: try id(4), kind: .link, text: "https://a.example", copiedAt: now - 3),
            ClipItem(id: try id(5), kind: .color, text: "#E8A33D", copiedAt: now - 4),
            ClipItem(id: try id(6), kind: .file, text: "/tmp/a\n/tmp/b", sourceApp: "Finder", copiedAt: now - 5),
            ClipItem(
                id: try id(7), kind: .image, text: "", imageFile: "x.png", pixelWidth: 3, pixelHeight: 2,
                copiedAt: now - 6
            ),
        ]
        #expect(items == expected)
        #expect(items.allSatisfy { $0.rtfFile == nil && $0.htmlFile == nil && !$0.hasFormatting })
    }

    @Test func formatKeysAreWrittenOnlyWhenSet() throws {
        let plain = String(decoding: try JSONEncoder().encode(text("a", at: now)), as: UTF8.self)
        #expect(!plain.contains("rtfFile") && !plain.contains("htmlFile"))
        let item = formatted("a", rtf: "1.rtf", html: "1.html", at: now)
        let data = try JSONEncoder().encode(item)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""rtfFile":"1.rtf""#) && json.contains(#""htmlFile":"1.html""#))
        #expect(try JSONDecoder().decode(ClipItem.self, from: data) == item)
    }

    private func formatted(_ text: String, rtf: String?, html: String?, at date: Date) -> ClipItem {
        ClipItem(kind: .text, text: text, rtfFile: rtf, htmlFile: html, copiedAt: date)
    }

    @Test func mergeTakesTheNewCopysFormatting() {
        let cases: [(old: (String?, String?), new: (String?, String?))] = [
            (("1.rtf", "1.html"), (nil, nil)),
            ((nil, nil), ("2.rtf", "2.html")),
            (("1.rtf", "1.html"), ("2.rtf", "2.html")),
            (("1.rtf", "1.html"), (nil, "2.html")),
        ]
        for (old, new) in cases {
            var history = ClipboardHistory()
            let first = formatted("a", rtf: old.0, html: old.1, at: now - 100)
            history.insert(first)
            history.setPinned(true, id: first.id)
            history.insert(formatted("a", rtf: new.0, html: new.1, at: now))
            #expect(history.items.count == 1)
            #expect(history.items[0].rtfFile == new.0)
            #expect(history.items[0].htmlFile == new.1)
            #expect(history.items[0].id == first.id)
            #expect(history.items[0].pinned)
            #expect(history.items[0].copiedAt == now)
        }
    }

    @Test func webURLOfLinks() {
        func url(_ text: String, _ kind: ClipKind = .link) -> String? {
            ClipItem(kind: kind, text: text, copiedAt: now).webURL?.absoluteString
        }
        #expect(url("http://example.com") == "http://example.com")
        #expect(url("HTTPS://Example.com/a?b=c#d") == "HTTPS://Example.com/a?b=c#d")
        #expect(url(" \n https://example.com/a \n") == "https://example.com/a")
        for text in [
            "ftp://example.com", "mailto:a@example.com", "file:///etc/hosts", "https://", "https:///path",
            "https://example.com/a b", "example.com", "",
        ] {
            #expect(url(text) == nil)
        }
        for kind in ClipKind.allCases where kind != .link {
            #expect(url("https://example.com", kind) == nil)
        }
    }

    @Test func formattingDetailRow() {
        func row(_ rtf: String?, _ html: String?) -> ClipDetail? {
            formatted("a", rtf: rtf, html: html, at: now).details(now: now, calendar: calendar).last
        }
        #expect(row("1.rtf", nil) == ClipDetail(label: "Formatting", value: "Rich text"))
        #expect(row(nil, "1.html") == ClipDetail(label: "Formatting", value: "HTML"))
        #expect(row("1.rtf", "1.html") == ClipDetail(label: "Formatting", value: "Rich text, HTML"))
        #expect(row(nil, nil)?.label == "Characters")
    }

    // MARK: Text in images

    private func image(_ name: String, text: String?, failed: Bool? = nil, pinned: Bool = false) -> ClipItem {
        ClipItem(
            kind: .image, text: "", imageFile: name, imageText: text, imageTextFailed: failed, copiedAt: now,
            pinned: pinned
        )
    }

    @Test func imageTextKeysDecodeToTheirState() throws {
        func state(_ keys: String, kind: String = "image") throws -> ImageTextState? {
            let json = #"{"id":"00000000-0000-0000-0000-000000000001","kind":"\#(kind)","text":"","#
                + #""imageFile":"x.png","copiedAt":821692800,"pinned":false\#(keys)}"#
            return try JSONDecoder().decode(ClipItem.self, from: Data(json.utf8)).imageTextState
        }
        #expect(try state("") == .notRead)
        #expect(try state(#","imageText":"a""#) == .found("a"))
        #expect(try state(#","imageText":"""#) == .noText)
        #expect(try state(#","imageTextFailed":true"#) == .unreadable)
        #expect(try state(#","imageText":"a""#, kind: "text") == nil)
    }

    @Test func imageTextKeysAreWrittenOnlyWhenSet() throws {
        for item in [text("a", at: now), image("x.png", at: now)] {
            #expect(!String(decoding: try JSONEncoder().encode(item), as: UTF8.self).contains("imageText"))
        }
        for item in [image("x.png", text: "a"), image("x.png", text: ""), image("x.png", text: nil, failed: true)] {
            let data = try JSONEncoder().encode(item)
            #expect(try JSONDecoder().decode(ClipItem.self, from: data) == item)
        }
    }

    @Test func setImageTextChangesEveryClipWithTheFile() throws {
        // Only a file on disk can hold two clips with one image.
        let items = [image("a.png", at: now), text("a.png", at: now), image("b.png", at: now), image("a.png", at: now)]
        let data = try JSONEncoder().encode(["items": items])
        var history = try JSONDecoder().decode(ClipboardHistory.self, from: data)

        let changed = history.setImageText(" \n one\ntwo \n", forImageFile: "a.png")
        #expect(changed)
        #expect(history.items.map(\.imageTextState) == [.found("one\ntwo"), nil, .notRead, .found("one\ntwo")])
        #expect(history.items[1] == items[1] && history.items[2] == items[2])

        let again = history.setImageText("one\ntwo", forImageFile: "a.png")
        let unknown = history.setImageText("x", forImageFile: "c.png")
        #expect(!again && !unknown)

        history.setImageText(nil, forImageFile: "b.png")
        #expect(history.items[2].imageTextState == .unreadable && history.items[2].imageText == nil)
        history.setImageText(" \n", forImageFile: "b.png")
        #expect(history.items[2].imageTextState == .noText && history.items[2].imageTextFailed == nil)

        let long = String(repeating: "\u{E9}", count: ClipboardHistory.maxImageTextLength + 1)
        history.setImageText(long, forImageFile: "b.png")
        #expect(history.items[2].imageText == String(long.dropLast()))
        #expect(ClipboardHistory.maxImageTextLength == 30_000)

        let removed = history.removeImageText()
        let removedAgain = history.removeImageText()
        #expect(removed && !removedAgain)
        #expect(history.items == items)
    }

    @Test func recopiedImageKeepsItsText() {
        for var read in [image("a.png", text: "words"), image("a.png", text: ""), image("a.png", text: nil, failed: true)] {
            read.imageCodes = []
            var history = history([read, text("b", at: now)])
            history.insert(image("a.png", at: now + 1))
            #expect(history.items.count == 2 && history.items[0].copiedAt == now + 1)
            #expect(history.items[0].imageTextState == read.imageTextState)
            #expect(history.unreadImageFiles.isEmpty)
        }
    }

    private func image(_ name: String, text: String?, codes: [ImageCode]?, codesFailed: Bool? = nil) -> ClipItem {
        ClipItem(
            kind: .image, text: "", imageFile: name, imageText: text, imageCodes: codes, imageCodesFailed: codesFailed,
            copiedAt: now
        )
    }

    @Test func unreadImagesAreListedNewestFirst() throws {
        let failed = ClipItem(
            kind: .image, text: "", imageFile: "failed.png", imageTextFailed: true, imageCodesFailed: true, copiedAt: now
        )
        let items = [
            image("c.png", at: now), image("read.png", text: "a", codes: []), image("b.png", at: now, pinned: true),
            image("none.png", text: "", codes: [ImageCode(text: "x")]), text("t", at: now), image("c.png", at: now),
            image("codes.png", text: "a"), failed, image("a.png", at: now), image("text.png", text: nil, codes: []),
            image("unchecked.png", text: nil, codes: nil, codesFailed: true), image("codes.png", text: "a"),
        ]
        let data = try JSONEncoder().encode(["items": items])
        let history = try JSONDecoder().decode(ClipboardHistory.self, from: data)
        #expect(history.unreadImageFiles == [
            "c.png", "b.png", "codes.png", "a.png", "text.png", "unchecked.png",
        ])
        #expect(history.unreadImageCounts == (3, 2, 1))
        #expect(ClipboardHistory().unreadImageCounts == (0, 0, 0))
    }

    @Test func setImageCodesChangesEveryClipWithTheFile() throws {
        let items = [image("a.png", at: now), text("a.png", at: now), image("b.png", at: now), image("a.png", at: now)]
        let data = try JSONEncoder().encode(["items": items])
        var history = try JSONDecoder().decode(ClipboardHistory.self, from: data)

        let payloads = ["https://example.com", " \n", "WIFI:S:Harbour;P:hunter22;;", "https://example.com"]
        let codes = [
            ImageCode(text: "https://example.com"),
            ImageCode(text: "Wi-Fi network: Harbour (password not kept)", withheld: true),
        ]
        let changed = history.setImageCodes(payloads, forImageFile: "a.png")
        #expect(changed)
        #expect(history.items.map(\.imageCodesState) == [.found(codes), nil, .notRead, .found(codes)])
        #expect(history.items[1] == items[1] && history.items[2] == items[2])
        #expect(!String(decoding: try JSONEncoder().encode(history), as: UTF8.self).contains("hunter22"))

        let again = history.setImageCodes(payloads, forImageFile: "a.png")
        let unknown = history.setImageCodes(["x"], forImageFile: "c.png")
        #expect(!again && !unknown)

        history.setImageCodes(nil, forImageFile: "b.png")
        #expect(history.items[2].imageCodesState == .unreadable && history.items[2].imageCodes == nil)
        history.setImageCodes([" "], forImageFile: "b.png")
        #expect(history.items[2].imageCodesState == .noCodes && history.items[2].imageCodesFailed == nil)

        // Two Wi-Fi codes that differ only in the password become one.
        history.setImageCodes(["WIFI:S:a;P:1;;", "WIFI:S:a;P:2;;"] + (0..<10).map(String.init), forImageFile: "b.png")
        #expect(ClipboardHistory.maxImageCodes == 8)
        #expect(history.items[2].imageCodes?.map(\.text) == ["Wi-Fi network: a (password not kept)"] + (0..<7).map(String.init))

        let removed = history.removeImageText()
        let removedAgain = history.removeImageText()
        #expect(removed && !removedAgain)
        #expect(history.items == items)
    }

    @Test func recopiedImageKeepsItsCodes() {
        for read in [
            image("a.png", text: "", codes: [ImageCode(text: "zanzibar")]), image("a.png", text: "", codes: []),
            image("a.png", text: "", codes: nil, codesFailed: true),
        ] {
            var history = history([read, text("b", at: now)])
            history.insert(image("a.png", at: now + 1))
            #expect(history.items.count == 2 && history.items[0].imageCodesState == read.imageCodesState)
            #expect(history.unreadImageFiles.isEmpty)
        }
    }

    @Test func searchFindsCodesAndTheRowShowsThem() {
        let codes = [
            ImageCode(text: "ticket 5"), ImageCode(text: "https://Example.com/\u{202E}zanzibar"),
            ImageCode(text: "Wi-Fi network: Harbour (password not kept)", withheld: true),
        ]
        let read = image("a.png", text: "words harbour", codes: codes)
        let history = history([read, image("b.png", text: "words", codes: []), text("other", at: now)])
        for query in ["ZANZIBAR", "example.com", "ticket", "password not"] {
            #expect(listed(history, query) == [read.id] && reference(history, query) == [read.id])
        }
        #expect(listed(history, "ticket 5 https").isEmpty)
        #expect(read.imageTextExcerpt(matching: " zanzibar ") == "QR code: https://Example.com/<U+202E>zanzibar")
        // The text comes first.
        #expect(read.imageTextExcerpt(matching: "harbour") == "words harbour")
        #expect(read.imageTextExcerpt(matching: "zzqx") == nil && read.imageTextExcerpt(matching: " ") == nil)
        let long = image("c.png", text: nil, codes: [ImageCode(text: String(repeating: "ab \n", count: 100))])
        let excerpt = long.imageTextExcerpt(matching: "ab")
        #expect(excerpt?.hasPrefix("QR code: ab ab ab") == true && (excerpt?.count ?? 0) <= 120)
    }

    @Test func textBudgetCountsCodes() {
        let items = [
            image("old.png", text: "\u{E9}", codes: [ImageCode(text: "\u{E9}"), ImageCode(text: "abc")]),
            image("new.png", text: "b", codes: [ImageCode(text: "bbb")]),
        ]
        var history = history(items)
        #expect(history.trim(unpinnedLimit: .max, textBudget: 11).isEmpty)
        #expect(history.trim(unpinnedLimit: .max, textBudget: 10) == [items[0]])
    }

    @Test(arguments: [
        ("\u{FB01}le name", "file", true), ("STRASSE", "stra\u{DF}e", true), ("caf\u{E9}", "cafe", false),
        ("Zanzibar\nHarbour", "harbour", true), ("Zanzibar\nHarbour", "zanzibar harbour", false),
        ("words", "safari", true), ("words", "image", true), ("words", "zzqx", false),
    ])
    func imageTextSearchAgreesWithFoundation(words: String, query: String, found: Bool) {
        var read = image("a.png", text: words)
        read.sourceApp = "Safari"
        let history = history([read, image("b.png", at: now), text("other", at: now)])
        let expected = Set(history.items.filter { item in
            [item.text, item.imageText, item.sourceApp, item.kind.label].contains { field in
                field.map { containsAsFoundation($0, query) } == true
            }
        }.map(\.id))
        #expect(listed(history, query) == expected)
        #expect(expected.contains(read.id) == found)
    }

    @Test func textBudgetCountsImageText() {
        let items = [
            image("none.png", at: now), image("pin.png", text: String(repeating: "p", count: 100), pinned: true),
            image("old.png", text: "\u{E9}\u{E9}"), image("new.png", text: "bbbb"),
        ]
        var history = history(items)
        #expect(history.trim(unpinnedLimit: .max, textBudget: 8).isEmpty)
        #expect(history.trim(unpinnedLimit: .max, textBudget: 7) == [items[2]])
        #expect(history.items == [items[3], items[1], items[0]])
    }

    @Test func imageTextExcerpts() {
        func excerpt(_ words: String?, _ query: String) -> String? {
            image("a.png", text: words).imageTextExcerpt(matching: query)
        }
        #expect(excerpt("Zanzibar harbour\n\n meeting", " ZANZIBAR ") == "Zanzibar harbour meeting")
        #expect(excerpt("twelve chars match", "match") == "…chars match")
        #expect(excerpt("123456789 \n match\nnext", "match") == "123456789 match next")
        #expect(excerpt("0 123456789 \n match\nnext", "match") == "…123456789 match next")
        #expect(excerpt("die alte Hauptstra\u{DF}e 5", "STRASSE") == "…alte Hauptstra\u{DF}e 5")
        #expect(excerpt("wir fahren zur alten Stra\u{DF}enbahn", "stra\u{DF}e") == "…zur alten Stra\u{DF}enbahn")
        #expect(excerpt("we wrote a favourite about lighthouse paint", "lighthouse") == "…about lighthouse paint")
        #expect(excerpt("see https://example.com/harbour/needle here", "needle") == "…com/harbour/needle here")
        #expect(excerpt("one two  \n  three needle", "needle") == "…three needle")

        let deep = String(repeating: "word ", count: 1_000) + "needle " + String(repeating: "tail ", count: 100)
        let found = excerpt(deep, "needle")
        #expect(found?.hasPrefix("…word word needle tail") == true && found?.count == 120)
        #expect(excerpt(String(repeating: "x", count: 300), "x")?.count == 120)

        #expect(excerpt("words", "other") == nil)
        #expect(excerpt("words", " \n") == nil)
        #expect(excerpt(nil, "words") == nil && excerpt("", "words") == nil)
        #expect(text("words", at: now).imageTextExcerpt(matching: "words") == nil)
    }

    // MARK: Edit and rename

    private func named(_ text: String, _ name: String?, kind: ClipKind = .text) -> ClipItem {
        ClipItem(kind: kind, text: text, name: name, copiedAt: now)
    }

    @Test func nameKeyIsOptional() throws {
        let old = try JSONDecoder().decode(ClipboardHistory.self, from: Data(Self.oldFile.utf8))
        #expect(old.items.allSatisfy { $0.name == nil })
        func keys(_ item: ClipItem) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
            return Set(try #require(object as? [String: Any]).keys)
        }
        // The keys 0.1.3 writes.
        let known: Set = [
            "id", "kind", "text", "imageFile", "pixelWidth", "pixelHeight", "rtfFile", "htmlFile", "imageText",
            "imageTextFailed", "sourceApp", "copiedAt", "pinned",
        ]
        #expect(try keys(named("a", nil)) == ["id", "kind", "text", "copiedAt", "pinned"])
        let full = ClipItem(
            kind: .image, text: "", imageFile: "a.png", pixelWidth: 1, pixelHeight: 1, rtfFile: "a.rtf",
            htmlFile: "a.html", imageText: "a", imageTextFailed: true, name: "Name", sourceApp: "Notes", copiedAt: now
        )
        #expect(try keys(full) == known.union(["name"]))
        #expect(try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func namesAreCleaned() {
        #expect(ClipItem.cleanedName(nil) == nil && ClipItem.cleanedName(" \n\t") == nil)
        #expect(ClipItem.cleanedName("  My \n\t name ") == "My name")
        let limit = ClipboardHistory.maxNameLength
        #expect(limit == 120)
        #expect(ClipItem.cleanedName(String(repeating: "\u{E9}", count: limit + 1))?.count == limit)
        let cut = String(repeating: "a", count: limit - 1)
        #expect(ClipItem.cleanedName(cut + " b") == cut)
    }

    @Test func nameIsTheTitleAndTheFirstDetail() {
        for kind in ClipKind.allCases {
            let item = named("a", "My name", kind: kind)
            #expect(item.rowTitle == "My name")
            #expect(item.details(now: now, calendar: calendar).first == ClipDetail(label: "Name", value: "My name"))
            #expect(item.contentKey == named("a", nil, kind: kind).contentKey)
            #expect(item.isEditable == (kind != .image && kind != .file))
        }
        #expect(!named("a", nil).details(now: now, calendar: calendar).contains { $0.label == "Name" })
    }

    @Test func recopiedClipKeepsItsName() {
        var history = history([named("a", "My name"), text("b", at: now)])
        history.insert(text("a", at: now + 1))
        #expect(history.items.count == 2 && history.items[0].name == "My name")
    }

    @Test func updateChangesOnlyTheTextAndItsFormatting() {
        let item = ClipItem(
            kind: .text, text: "a", rtfFile: "1.rtf", htmlFile: "1.html", name: "Old", sourceApp: "Notes",
            copiedAt: now - day * 100, pinned: true
        )
        var history = history([text("first", at: now), item, text("last", at: now)])
        let before = history

        let renamed = history.update(id: item.id, name: " New  name ", text: "a")
        #expect(renamed == nil)
        var expected = item
        expected.name = "New name"
        #expect(history.items == [before.items[0], expected, before.items[2]])

        let edited = history.update(id: item.id, name: "", text: " edited\n")
        #expect(edited == nil)
        expected.name = nil
        expected.text = " edited\n"
        expected.rtfFile = nil
        expected.htmlFile = nil
        #expect(history.items == [before.items[0], expected, before.items[2]])
    }

    @Test func updateWorksOutTheKind() {
        let cases: [(old: ClipKind, text: String, new: ClipKind)] = [
            (.text, "#fff", .color), (.text, "https://a.example", .link), (.text, "f(\n  a,\n);", .code),
            (.link, "plain", .text), (.color, "plain", .text), (.code, "plain", .code), (.code, "#fff", .color),
        ]
        for (old, new, kind) in cases {
            var history = history([text("a", at: now, kind: old)])
            let problem = history.update(id: history.items[0].id, name: nil, text: new)
            #expect(problem == nil && history.items[0].kind == kind, "\(old) \(new)")
        }
    }

    @Test func updateProblemsChangeNothing() {
        let limit = ClipboardHistory.maxTextLength
        let clip = text("a", at: now)
        let file = text("/tmp/a", at: now, kind: .file)
        let picture = image("a.png", at: now)
        var history = history([clip, text("b", at: now), file, picture])
        let before = history
        let cases: [(id: UUID, text: String?, problem: ClipEditProblem)] = [
            (UUID(), nil, .missing), (UUID(), "new", .missing),
            (file.id, "new", .notEditable), (picture.id, "new", .notEditable),
            (clip.id, "", .empty), (clip.id, " \n\t", .empty),
            (clip.id, String(repeating: "x", count: limit + 1), .tooLong), (clip.id, "b", .duplicate),
        ]
        for (id, text, expected) in cases {
            let problem = history.update(id: id, name: "Name", text: text)
            #expect(problem == expected && history == before)
        }
        // The path of a file clip is not the text of a text clip.
        let path = history.update(id: clip.id, name: nil, text: "/tmp/a")
        let longest = history.update(id: clip.id, name: nil, text: String(repeating: "x", count: limit))
        #expect(path == nil && longest == nil)
        for id in [file.id, picture.id] {
            let problem = history.update(id: id, name: "Name", text: nil)
            #expect(problem == nil)
        }
        #expect(history.items.map(\.name) == ["Name", "Name", nil, nil])
    }

    @Test func updateTrimsNothing() {
        let half = String(repeating: "x", count: ClipboardHistory.maxTextLength)
        let items = (0..<300).map { text("\($0)" + half.dropLast(3), at: now - day * 100) }
        var history = ClipboardHistory()
        for item in items { history.insert(item, textBudget: .max) }
        let problem = history.update(id: items[0].id, name: nil, text: half)
        #expect(problem == nil && history.items.count == 300)
    }

    // MARK: Copy time and deletion

    private func copied(_ text: String, _ recordedAt: Date?, last: Date? = nil, pinned: Bool = false) -> ClipItem {
        ClipItem(kind: .text, text: text, copiedAt: last ?? recordedAt ?? now, recordedAt: recordedAt, pinned: pinned)
    }

    @Test func recordedAtKeyIsOptional() throws {
        let old = try JSONDecoder().decode(ClipboardHistory.self, from: Data(Self.oldFile.utf8))
        #expect(!old.items.isEmpty && old.items.allSatisfy { $0.recordedAt == nil })
        func keys(_ item: ClipItem) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
            return Set(try #require(object as? [String: Any]).keys)
        }
        #expect(try keys(copied("a", nil)) == ["id", "kind", "text", "copiedAt", "pinned"])
        let full = ClipItem(
            kind: .image, text: "", imageFile: "a.png", pixelWidth: 1, pixelHeight: 1, rtfFile: "a.rtf",
            htmlFile: "a.html", imageText: "a", imageTextFailed: true, name: "Name", sourceApp: "Notes",
            copiedAt: now, recordedAt: now - 1
        )
        #expect(try keys(full) == [
            "id", "kind", "text", "imageFile", "pixelWidth", "pixelHeight", "rtfFile", "htmlFile", "imageText",
            "imageTextFailed", "name", "sourceApp", "copiedAt", "recordedAt", "pinned",
        ])
        #expect(try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func onlyACopyChangesTheCopyTime() {
        var first = copied("a", now - day, pinned: true)
        first.name = "Name"
        var history = history([first, copied("b", now - 60)])
        history.insert(copied("a", now))
        #expect(history.items[0].recordedAt == now && history.items[0].id == first.id)
        #expect(history.items[0].name == "Name" && history.items[0].pinned)

        let b = history.items[1].id
        history.insert(copied("c", now))
        let moved = history.moveToTop(id: b, at: now + 5)
        #expect(moved && history.items[0].copiedAt == now + 5 && history.items[0].recordedAt == now - 60)
        let problem = history.update(id: b, name: "Named", text: "edited")
        #expect(problem == nil && history.items[0].text == "edited" && history.items[0].recordedAt == now - 60)
    }

    @Test func detailsShowTheCopyAndThePaste() {
        func times(_ item: ClipItem) -> [ClipDetail] {
            item.details(now: now, calendar: calendar).filter { $0.label.hasSuffix(" at") }
        }
        let copiedAt = ClipDetail(label: "Copied at", value: "Yesterday, 08:00")
        #expect(times(copied("a", now - day)) == [copiedAt])
        #expect(times(copied("a", nil, last: now - day)) == [copiedAt])
        let pasted = copied("a", now - day, last: now - 60)
        #expect(times(pasted) == [copiedAt, ClipDetail(label: "Pasted at", value: "Today, 07:59")])
        #expect(pasted.details(now: now, calendar: calendar).map(\.label) == [
            "Source app", "Copied at", "Pasted at", "Type", "Characters",
        ])
        #expect(pasted.timeLabel(calendar: calendar) == "07:59")
    }

    @Test func scopeIntervals() {
        #expect(ClipDeletionScope.allCases.map(\.rawValue) == ["5m", "15m", "1h", "1d", "unpinned", "everything"])
        #expect(ClipDeletionScope.allCases.map(\.interval) == [300, 900, 3_600, 86_400, nil, nil])
    }

    @Test(arguments: ClipDeletionScope.allCases.filter { $0.interval != nil })
    func rangePlanGoesByTheCopyTime(scope: ClipDeletionScope) throws {
        let cutoff = now - (try #require(scope.interval))
        let atCutoff = copied("at cutoff", cutoff)
        let atNow = copied("at now", now)
        let history = history([
            atCutoff, atNow, copied("too old", cutoff - 1), copied("pasted now", cutoff - 1, last: now),
            copied("later", now + 1), copied("pinned", now, pinned: true),
            copied("undated", nil, last: cutoff), copied("undated and old", nil, last: cutoff - 1),
            copied("undated and pinned", nil, last: now, pinned: true),
        ])
        let plan = history.deletionPlan(scope, now: now)
        #expect(plan.scope == scope)
        #expect(plan.ids == history.items.map(\.id).filter { [atCutoff.id, atNow.id].contains($0) })
        #expect(plan.ids.count == 2 && plan.pinned == 2 && plan.undated == 1 && plan.later == 1)
    }

    @Test func pastedClipIsInARangeOnlyWhenCopiedAgain() {
        var history = history([copied("a", now - 7 * day), copied("b", now - 8 * day)])
        let old = history.items.last?.id
        let moved = old.map { history.moveToTop(id: $0, at: now) }
        #expect(moved == true)
        let ranges = ClipDeletionScope.allCases.filter { $0.interval != nil }
        #expect(ranges.allSatisfy { history.deletionPlan($0, now: now).ids.isEmpty })
        guard let text = history.items.first?.text else { return }
        history.insert(copied(text, now))
        #expect(ranges.allSatisfy { history.deletionPlan($0, now: now).ids == [old] })
    }

    @Test func removeTakesPinnedClipsOnlyWhenAsked() {
        let items = [
            copied("a", now), copied("pinned", now, pinned: true), copied("undated", nil), copied("later", now + 1),
        ]
        var history = history(items)
        let all = history.items.map(\.id)
        let unpinned = history.deletionPlan(.unpinned, now: now)
        #expect(unpinned.ids == all.filter { $0 != items[1].id })
        let everything = history.deletionPlan(.everything, now: now)
        #expect(everything.ids == all)
        for plan in [unpinned, everything] {
            #expect(plan.pinned == 1 && plan.undated == 0 && plan.later == 0)
        }

        let removed = history.remove(unpinned)
        #expect(removed.map(\.id) == unpinned.ids && history.items.map(\.text) == ["pinned"])
        let none = history.remove(unpinned)
        #expect(none.isEmpty && history.items.count == 1)
        let rest = history.remove(everything)
        #expect(rest.map(\.text) == ["pinned"] && history.items.isEmpty)
    }

    /// The new copy has the id that was planned.
    @Test(arguments: ClipDeletionScope.allCases)
    func removeLeavesAClipThatWasCopiedAgain(scope: ClipDeletionScope) {
        var history = history([copied("a", now), copied("b", now), copied("undated", nil)])
        let plan = history.deletionPlan(scope, now: now)
        let id = history.items.first { $0.text == "a" }?.id
        history.insert(copied("a", now + 1))
        history.insert(copied("undated", now + 1))
        #expect(history.items.contains { $0.id == id })
        _ = history.moveToTop(id: history.items.first { $0.text == "b" }!.id, at: now + 2)
        let removed = history.remove(plan)
        #expect(removed.map(\.text) == ["b"] && Set(history.items.map(\.text)) == ["a", "undated"])
    }

    // MARK: Catalog

    private func sections(_ content: RootContent) -> [ResultSection] {
        if case .sections(let sections) = content { return sections }
        Issue.record("expected sections, got \(content)")
        return []
    }

    @Test func aliasCBPutsClipboardHistoryFirst() {
        let search = RootSearch(apps: [], commands: CommandCatalog.all, usage: UsageHistory())
        let result = sections(search.content(for: "cb", files: [], now: now))
        #expect(result.first?.results.first?.id == "macey.clipboard-history")

        let fallbacks = sections(search.content(for: "zzqx", files: [], now: now)).last
        #expect(fallbacks?.results.contains { $0.id == "macey.clipboard-history" } == false)
    }
}
