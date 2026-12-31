import Foundation
import MaceyCore
import Testing

struct ScreenshotsTests {
    let calendar = ClipboardHistoryTests.calendar
    /// 15 Jan 2027 08:00 UTC.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    /// A file whose dates are `age` seconds before `now`.
    private func file(_ name: String, inode: UInt64, size: Int = 10, age: TimeInterval = 0, modified: Date? = nil) -> ScreenshotFile {
        ScreenshotFile(name: name, inode: inode, size: size, created: now - age, modified: modified ?? now - age)
    }

    private func index(_ files: [ScreenshotFile]) -> ScreenshotIndex {
        var index = ScreenshotIndex()
        _ = index.merge(files)
        return index
    }

    private func entry(_ name: String, in index: ScreenshotIndex) throws -> ScreenshotEntry {
        try #require(index.entries.first { $0.name == name })
    }

    @discardableResult
    private func read(
        _ file: ScreenshotFile, in index: inout ScreenshotIndex, text: String? = "", payloads: [String]? = []
    ) throws -> Bool {
        index.setRead(id: try entry(file.name, in: index).id, file: file, text: text, payloads: payloads)
    }

    // MARK: Folder

    @Test func resolvesTheFolder() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        for (location, path) in [
            (nil, "/Users/someone/Desktop"), ("", "/Users/someone/Desktop"), ("Shots", "/Users/someone/Desktop"),
            ("~other/Shots", "/Users/someone/Desktop"), ("~", "/Users/someone"), ("~/Shots", "/Users/someone/Shots"),
            ("~/Shots/", "/Users/someone/Shots"), ("/Volumes/Disk/../Other", "/Volumes/Other"),
        ] {
            #expect(ScreenshotFolder.resolve(location: location, home: home).path == path)
        }
    }

    @Test func consentIsNeededOutsideHomeAndInItsGuardedFolders() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        for (path, expected) in [
            ("/Users/someone/Pictures/Shots", false), ("/Users/someone/Shots", false), ("/Users/someone/Desktops", false),
            ("/Users/someone/Desktop", true), ("/Users/someone/desktop/Shots", true), ("/Users/someone/Documents/a", true),
            ("/Users/someone/Downloads", true), ("/Users/someone/Library/Mobile Documents/a", true),
            ("/Users/someone", true), ("/Users/someoneelse/Shots", true), ("/Volumes/Disk", true), ("/", true),
            ("/Users/someone/Shots/../Desktop", true),
        ] {
            #expect(ScreenshotFolder.needsConsent(URL(fileURLWithPath: path, isDirectory: true), home: home) == expected)
        }
    }

    // MARK: Merge

    @Test func mergeAddsNewestFirstAndDropsWhatIsGone() throws {
        var index = ScreenshotIndex()
        let ids = (0..<3).map { _ in UUID() }
        var next = ids.makeIterator()
        let files = [file("b", inode: 1, age: 5), file("c", inode: 2, age: 9), file("a", inode: 3, age: 5)]
        let merge = index.merge(files, makeID: { next.next()! })
        #expect(index.entries.map(\.name) == ["a", "b", "c"])
        #expect(merge.fresh == [ids[2], ids[0], ids[1]] && merge.changed && merge.leftOut == 0)
        #expect(index.unread == merge.fresh)

        let same = index.merge(files.reversed())
        #expect(!same.changed && same.leftOut == 0 && same.fresh.isEmpty)

        let gone = index.merge([files[1]])
        #expect(gone.changed && gone.fresh.isEmpty && index.entries.map(\.name) == ["c"])
    }

    @Test func aRenamedFileKeepsItsEntry() throws {
        var index = index([file("a", inode: 1)])
        let id = index.entries[0].id
        try read(file("a", inode: 1), in: &index, text: "harbour", payloads: ["code"])
        let merge = index.merge([file("b", inode: 1)])
        #expect(merge.changed && merge.fresh.isEmpty)
        #expect(index.entries.map(\.id) == [id] && index.entries[0].name == "b")
        #expect(index.entries[0].text == "harbour" && index.entries[0].codes == [ImageCode(text: "code")])
    }

    @Test func aFileMatchedByNameIsTheEntryAfterwards() throws {
        let old = file("a", inode: 1)
        for (new, keepsText) in [
            (file("a", inode: 2), true), (file("a", inode: 2, size: 11), false),
            (file("a", inode: 2, modified: now + 1), false), (file("a", inode: 1, size: 11), false),
        ] {
            var index = index([old])
            let id = index.entries[0].id
            try read(old, in: &index, text: "harbour")
            let merge = index.merge([new])
            let entry = index.entries[0]
            #expect(entry.id == id && entry.isFile(new) && !entry.isFile(old))
            #expect(entry.isRead == keepsText && entry.text == (keepsText ? "harbour" : nil))
            #expect(merge.fresh == (keepsText ? [] : [id]))
        }
        // Unread and with another inode: fresh, although the contents are the same.
        var unread = index([old])
        #expect(unread.merge([file("a", inode: 2)]).fresh == unread.entries.map(\.id))
    }

    @Test func aRenamedFileAndACopyUnderItsOldNameAreTwoEntries() throws {
        for reversed in [false, true] {
            var index = index([file("a", inode: 1)])
            let id = index.entries[0].id
            let files = [file("a", inode: 3), file("b", inode: 1)]
            let merge = index.merge(reversed ? files.reversed() : files)
            #expect(Set(index.entries.map(\.id)).count == 2)
            #expect(try entry("b", in: index).id == id)
            #expect(merge.fresh == [try entry("a", in: index).id])
        }
    }

    @Test func hardLinksAreTwoEntriesThatKeepTheirIDs() throws {
        let files = [file("a", inode: 1), file("b", inode: 1)]
        var index = index(files)
        let before = index
        #expect(Set(index.entries.map(\.id)).count == 2)
        #expect(!index.merge(files.reversed()).changed && index == before)
    }

    @Test func onlyTheNewestEntriesStay() {
        let limit = ScreenshotIndex.maxEntries
        var index = ScreenshotIndex()
        let merge = index.merge((0..<limit + 3).map { file("\($0)", inode: UInt64($0), age: Double($0)) })
        #expect(index.entries.count == limit && merge.leftOut == 3 && merge.fresh.count == limit)
        #expect(index.entries.first?.name == "0" && index.entries.last?.name == "\(limit - 1)")
    }

    // MARK: Reading

    @Test func setReadStoresOnlyForTheSameFile() throws {
        let a = file("a", inode: 1)
        var index = index([a])
        let before = index
        let id = index.entries[0].id
        for other in [file("a", inode: 2), file("a", inode: 1, size: 11), file("a", inode: 1, modified: now + 1)] {
            let stored = index.setRead(id: id, file: other, text: "x", payloads: [])
            #expect(!stored && index == before)
        }
        let unknown = index.setRead(id: UUID(), file: a, text: "x", payloads: [])
        #expect(!unknown && index == before)
        #expect(!before.entries[0].isRead && before.entries[0].textState == .notRead && before.entries[0].codesState == .notRead)

        #expect(try read(a, in: &index, text: " harbour\n", payloads: ["one", " ", "one", "two"]))
        #expect(index.entries[0].textState == .found("harbour"))
        #expect(index.entries[0].codesState == .found([ImageCode(text: "one"), ImageCode(text: "two")]))
        #expect(index.unread.isEmpty)
    }

    @Test func textAndCodesAreLimited() throws {
        let a = file("a", inode: 1)
        var index = index([a])
        try read(
            a, in: &index, text: String(repeating: "x", count: ClipboardHistory.maxImageTextLength + 5),
            payloads: (0..<20).map { "code \($0)" }
        )
        #expect(index.entries[0].text?.count == ClipboardHistory.maxImageTextLength)
        #expect(index.entries[0].codes?.map(\.text) == (0..<ClipboardHistory.maxImageCodes).map { "code \($0)" })
    }

    @Test func whatCannotBeReadIsReadUntilItsFileChanges() throws {
        let a = file("a", inode: 1), b = file("b", inode: 2, age: 1), c = file("c", inode: 3, age: 2), d = file("d", inode: 4, age: 3)
        var index = index([a, b, c, d])
        try read(a, in: &index, text: nil, payloads: nil)
        try read(b, in: &index, text: "harbour", payloads: nil)
        try read(c, in: &index, text: "", payloads: [])
        #expect(index.entries.map(\.textState) == [.unreadable, .found("harbour"), .noText, .notRead])
        #expect(index.entries.map(\.codesState) == [.unreadable, .unreadable, .noCodes, .notRead])
        #expect(index.entries.map(\.isRead) == [true, true, true, false] && index.unread == [index.entries[3].id])
        #expect(index.counts == (found: 4, read: 3, waiting: 1, unreadable: 2, overLimit: 0))

        _ = index.merge([file("a", inode: 1, size: 11), b, c, d])
        #expect(index.unread == [index.entries[0].id, index.entries[3].id])
        #expect(index.entries[0].textFailed == nil && index.entries[0].codesFailed == nil)
    }

    @Test func theOldestTextGoesOverTheBudget() throws {
        let files = (0..<4).map { file("\($0)", inode: UInt64($0), age: Double($0)) }
        var index = index(files)
        let half = String(repeating: "x", count: ScreenshotIndex.textBudgetBytes / 2)
        // The oldest has nothing to give up.
        try read(files[3], in: &index)
        try read(files[2], in: &index, text: "old", payloads: [half])
        try read(files[0], in: &index, payloads: [half])
        #expect(index.entries.map(\.overLimit) == [nil, nil, true, nil])
        let over = index.entries[2]
        #expect(over.isRead && over.text == nil && over.codes == nil && over.textFailed == nil && over.codesFailed == nil)
        #expect(over.textState == .notRead && over.codesState == .notRead)
        #expect(index.unread == [index.entries[1].id])
        #expect(index.counts == (found: 4, read: 3, waiting: 1, unreadable: 0, overLimit: 1))
        #expect(index.sections(query: "old", now: now, calendar: calendar).isEmpty)
        #expect(index.sections(query: "2", now: now, calendar: calendar).flatMap(\.entries) == [over])

        // Exactly the budget stays.
        try read(files[1], in: &index, payloads: [half])
        #expect(index.entries.map(\.overLimit) == [nil, nil, true, nil])

        // Its file changed: it is unread again.
        _ = index.merge([files[0], files[1], file("2", inode: 2, size: 11, age: 2), files[3]])
        #expect(index.entries[2].overLimit == nil && index.unread == [index.entries[2].id])
    }

    @Test func secretsAreNotKept() throws {
        let a = file("a", inode: 1)
        var index = index([a])
        try read(a, in: &index, payloads: [
            "WIFI:S:Harbour;P:hunter22;;", "otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP&issuer=Example",
        ])
        let saved = String(decoding: try JSONEncoder().encode(index), as: UTF8.self)
        #expect(saved.contains("Harbour") && !saved.contains("hunter22") && !saved.contains("JBSWY3DPEHPK3PXP"))
    }

    @Test func theIndexSurvivesSaving() throws {
        let files = [
            ScreenshotFile(name: "a\u{202F}PM.png", inode: .max, size: 7, created: now + 0.123_456_789, modified: now + 1.000_000_7),
            file("b", inode: 2),
        ]
        var index = index(files)
        try read(files[0], in: &index, text: "harbour", payloads: nil)
        var loaded = try JSONDecoder().decode(ScreenshotIndex.self, from: JSONEncoder().encode(index))
        #expect(loaded == index && loaded.version == ScreenshotIndex.currentVersion)
        #expect(!loaded.merge(files).changed)
    }

    // MARK: Search

    @Test func searchFindsWhatRangeOfFinds() throws {
        let texts = [
            "Harbour report", "HARBOUR", "caf\u{E9} Zu\u{308}rich", "stra\u{DF}e", "e\u{301}clair", "\u{FB01}le", "a\u{202F}b", "k\u{212A}", "",
            "line one\nline two", "I\u{307}stanbul", "\u{1F469}\u{200D}\u{1F680} rocket",
        ]
        var files: [ScreenshotFile] = []
        for (number, text) in texts.enumerated() {
            for part in 0..<3 {
                let inode = UInt64(number * 3 + part)
                files.append(file(part == 0 ? "\(text) \(inode).png" : "shot \(inode).png", inode: inode, age: Double(inode)))
            }
        }
        var index = index(files)
        for (number, text) in texts.enumerated() {
            try read(files[number * 3 + 1], in: &index, text: text)
            try read(files[number * 3 + 2], in: &index, payloads: ["code " + text])
        }
        for query in [
            "harbour", "OUR R", "e", "\u{E9}", "e\u{301}", "u", "\u{FC}", "ss", "\u{DF}", "fi", "f", "k", "\u{212A}", "a b", "a\u{202F}b", "i",
            "one\nline", "\u{1F680}", "code", "png", "zebra", " harbour ",
        ] {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let expected = index.entries.filter { entry in
                ([entry.name, entry.text ?? ""] + (entry.codes ?? []).map(\.text)).contains {
                    $0.range(of: needle, options: .caseInsensitive) != nil
                }
            }
            #expect(index.sections(query: query, now: now, calendar: calendar).flatMap(\.entries) == expected, "\(query)")
        }
    }

    @Test func sectionsAreDays() throws {
        let index = index([
            file("earlier", inode: 1, age: 2 * day), file("yesterday", inode: 2, age: 9 * 3_600), file("today", inode: 3, age: 60),
        ])
        for query in ["", " \n", "a"] {
            let sections = index.sections(query: query, now: now, calendar: calendar)
            #expect(sections.map(\.title) == ["Today", "Yesterday", "Earlier"])
            #expect(sections.map { $0.entries.map(\.name) } == [["today"], ["yesterday"], ["earlier"]])
        }
        #expect(index.sections(query: "today", now: now, calendar: calendar).map(\.title) == ["Today"])
        #expect(ScreenshotIndex().sections(query: "", now: now, calendar: calendar).isEmpty)
    }

    @Test func labelsAndExcerpts() throws {
        let a = file("a.png", inode: 1, size: 2_000_000, age: day)
        var index = index([a])
        try read(a, in: &index, text: "the quick brown fox\njumps over the lazy dog", payloads: ["https://example.com/harbour"])
        let entry = index.entries[0]
        #expect(entry.timeLabel(calendar: calendar) == "08:00")
        let details = entry.details(now: now, calendar: calendar)
        #expect(details.map(\.label) == ["Name", "Taken", "File size"])
        #expect(details[0].value == "a.png" && details[1].value == "Yesterday, 08:00")
        #expect(details[2].value == ByteCountFormatter.string(fromByteCount: 2_000_000, countStyle: .file))

        let clip = ClipItem(kind: .image, text: "", imageText: entry.text, imageCodes: entry.codes, copiedAt: now)
        for query in ["LAZY", "the", "harbour", "zebra", ""] {
            #expect(entry.excerpt(matching: query) == clip.imageTextExcerpt(matching: query))
        }
        #expect(entry.excerpt(matching: "lazy")?.contains("lazy") == true)
        #expect(entry.excerpt(matching: "harbour")?.hasPrefix("QR code: ") == true)
    }

    // MARK: The command

    @Test func theCommandIsFoundBySearch() throws {
        let command = CommandCatalog.screenshots
        #expect(command.id == "macey.screenshots" && command.title == "Search Screenshots" && command.alias == "ss")
        #expect(command.subtitle == "Find a screenshot by the words or QR codes in it")
        #expect(command.symbol == "camera.viewfinder" && command.tintHex == "#2a7a8c")
        #expect(command.target == .screen(.screenshots) && ScreenID.screenshots.rawValue == command.id)
        #expect(command.listedInRoot && !command.usableAsFallback && !command.listedWhenEmpty)
        let ids = CommandCatalog.all.map(\.id)
        let place = try #require(ids.firstIndex(of: command.id))
        #expect(ids[place - 1] == CommandCatalog.browseFolders.id && ids[place + 1] == CommandCatalog.settings.id)
        let aliases = CommandCatalog.all.compactMap(\.alias)
        #expect(Set(aliases).count == aliases.count)

        let search = RootSearch(apps: [], commands: CommandCatalog.all, usage: UsageHistory())
        for query in ["ss", "screenshots"] {
            guard case .sections(let sections) = search.content(for: query, files: [], now: now) else {
                Issue.record("no sections")
                return
            }
            #expect(sections.first?.results.first?.id == command.id, "\(query)")
        }
    }
}
