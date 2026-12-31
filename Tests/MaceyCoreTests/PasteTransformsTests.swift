import Foundation
import MaceyCore
import Testing

struct PasteTransformsTests {
    private func offered(_ text: String, code: Bool = false) -> [PasteTransform] {
        PasteTransforms.choices(for: text, code: code).map(\.transform)
    }

    private func outcome(_ transform: PasteTransform, _ text: String, code: Bool = false) -> PasteChoice.Outcome? {
        PasteTransforms.choices(for: text, code: code).first { $0.transform == transform }?.outcome
    }

    private func summary(_ transform: PasteTransform, _ text: String) -> String? {
        PasteTransforms.choices(for: text, code: false).first { $0.transform == transform }?.summary
    }

    // MARK: The list

    @Test func titlesAndOrder() {
        #expect(PasteTransform.allCases.map(\.title) == [
            "Remove Tracking Codes", "Tidy JSON", "UPPER CASE", "lower case", "One Line", "Remove Extra Spaces",
        ])
        #expect(offered("{\"A\":  1,\n\"b\": 2}") == [.tidyJSON, .upperCase, .lowerCase, .oneLine, .trimSpaces])
        #expect(offered("https://example.com?utm_source=a\n") == [.cleanLink, .oneLine, .trimSpaces])
    }

    @Test func whatChangesNothingIsLeftOut() {
        #expect(offered("Hello there") == [.upperCase, .lowerCase])
        #expect(offered("HELLO") == [.lowerCase])
        #expect(offered("hello") == [.upperCase])
        #expect(offered("123").isEmpty)
        #expect(offered("https://example.com/A?b=C").isEmpty)
        #expect(offered("{\n  \"1\": 2\n}") == [.oneLine, .trimSpaces])
        for text in ["Hello  there\nAgain ", "{\"A\":1}", " https://x.com/a?s=1 ", "[1, 2,]"] {
            for choice in PasteTransforms.choices(for: text, code: false) {
                #expect(choice.outcome != .text(text))
            }
        }
    }

    @Test func codeKeepsItsIndentation() {
        let text = "def a():\n    return  1\n"
        #expect(offered(text) == [.upperCase, .oneLine, .trimSpaces])
        #expect(offered(text, code: true) == [.upperCase, .oneLine])
        #expect(outcome(.oneLine, text, code: true) == .text("def a(): return  1"))
    }

    @Test func summaries() {
        let text = "{\"a\":  \"B\",\n\"c\": 1}"
        #expect(summary(.tidyJSON, text) == "Indented by two spaces, one item per line")
        #expect(summary(.upperCase, text) == "Every letter as a capital")
        #expect(summary(.lowerCase, text) == "Every letter as a small letter")
        #expect(summary(.oneLine, text) == "Line breaks become single spaces")
        #expect(summary(.trimSpaces, text) == "Trims every line and leaves one space between words")
        let link = "https://example.com/?"
        #expect(summary(.cleanLink, link + "gclid=1") == "Removes gclid")
        #expect(summary(.cleanLink, link + "gclid=1&fbclid=2") == "Removes gclid and fbclid")
        #expect(summary(.cleanLink, link + "utm_source=1&fbclid=2&gclid=3") == "Removes utm_source, fbclid and gclid")
        #expect(summary(.cleanLink, link + "utm_a=1&utm_b=2&utm_c=3&utm_d=4&utm_e=5")
            == "Removes utm_a, utm_b, utm_c and 2 more")
    }

    @Test func shortTextIsAtMostTheLimit() {
        let limit = PasteTransforms.immediateLimit
        #expect(PasteTransforms.isShort(""))
        #expect(PasteTransforms.isShort(String(repeating: "a", count: limit)))
        #expect(!PasteTransforms.isShort(String(repeating: "a", count: limit + 1)))
        // Two bytes each.
        #expect(PasteTransforms.isShort(String(repeating: "é", count: limit / 2)))
        #expect(!PasteTransforms.isShort(String(repeating: "é", count: limit / 2) + "a"))
        for letter in ["a", "é"] {
            let count = limit / letter.utf8.count
            let bridged = NSMutableString(string: String(repeating: letter, count: count))
            #expect(PasteTransforms.isShort(bridged as String))
            bridged.append("a")
            #expect(!PasteTransforms.isShort(bridged as String))
        }
    }

    // MARK: Letters and spaces

    @Test func caseUsesTheUnicodeDefault() {
        #expect(PasteTransforms.upperCase("straße i é") == "STRASSE I É")
        #expect(PasteTransforms.lowerCase("TITLE É Σ") == "title é σ")
    }

    @Test func oneLineJoinsTheLines() {
        #expect(PasteTransforms.oneLine("a\nb") == "a b")
        #expect(PasteTransforms.oneLine("a\r\nb\rc\u{2028}d\u{2029}e\u{85}f") == "a b c d e f")
        #expect(PasteTransforms.oneLine("\n\n  a \t\n\n \u{A0}\n\u{A0}b\u{A0}\n") == "a b")
        #expect(PasteTransforms.oneLine("a\tb  c\u{A0}d\ne") == "a\tb  c\u{A0}d e")
        #expect(!offered("a  b").contains(.oneLine))
        #expect(outcome(.oneLine, "a\n") == .text("a"))
    }

    @Test func extraSpacesGo() {
        #expect(PasteTransforms.trimSpaces("  a  b \t c\t") == "a b c")
        #expect(PasteTransforms.trimSpaces("a\tb\u{A0}c") == "a\tb\u{A0}c")
        #expect(PasteTransforms.trimSpaces("a\u{A0}\u{A0}b\t\tc") == "a b c")
        #expect(PasteTransforms.trimSpaces("\u{A0}a\n    b\u{A0}\n\tc") == "a\nb\nc")
    }

    @Test func blankLinesAreJoined() {
        #expect(PasteTransforms.trimSpaces("\n \n a\nb\n\n") == "a\nb")
        #expect(PasteTransforms.trimSpaces("a\n\nb") == "a\n\nb")
        #expect(PasteTransforms.trimSpaces("a\n \n\t\n\nb") == "a\n\nb")
        #expect(PasteTransforms.trimSpaces("a\r\nb\u{2029}c") == "a\r\nb\u{2029}c")
        // The break after a line and the one before the next line are the ones that stay.
        #expect(PasteTransforms.trimSpaces("a\r\n\n \r\u{2029}b") == "a\r\n\u{2029}b")
        // CR and LF side by side would be one break.
        #expect(PasteTransforms.trimSpaces("a\r \nb") == "a\r\rb")
        #expect(!offered("a b\n\nc").contains(.trimSpaces))
    }

    // MARK: Links

    @Test(arguments: [
        ("https://example.com/a?utm_source=x&id=1&utm_medium=y", "https://example.com/a?id=1", ["utm_source", "utm_medium"]),
        ("https://example.com/?gclid=1&gclid=2", "https://example.com/", ["gclid"]),
        ("https://example.com/?utm_source", "https://example.com/", ["utm_source"]),
        ("https://example.com/?a=1&&fbclid=x&b=%2f+c&a=1#t?utm_source=q", "https://example.com/?a=1&&b=%2f+c&a=1#t?utm_source=q", ["fbclid"]),
        ("HTTPS://Example.COM/%7Ea?b=ü&_ga=1", "HTTPS://Example.COM/%7Ea?b=ü", ["_ga"]),
        ("https://youtu.be/x?si=1&t=30", "https://youtu.be/x?t=30", ["si"]),
        ("https://www.YouTube.com/watch?v=a&si=1", "https://www.YouTube.com/watch?v=a", ["si"]),
        ("https://open.spotify.com/track/1?si=2", "https://open.spotify.com/track/1", ["si"]),
        ("https://x.com/a/status/1?s=20&t=abc", "https://x.com/a/status/1", ["s", "t"]),
        ("https://twitter.com/a?ref_src=b&ref_url=c&lang=en", "https://twitter.com/a?lang=en", ["ref_src", "ref_url"]),
        ("https://www.instagram.com/p/1/?igsh=a", "https://www.instagram.com/p/1/", ["igsh"]),
        ("https://www.tiktok.com/@a/video/1?_t=1&_r=1", "https://www.tiktok.com/@a/video/1", ["_t", "_r"]),
        ("https://www.linkedin.com/in/a?trk=b&trackingId=c", "https://www.linkedin.com/in/a", ["trk", "trackingId"]),
        ("https://www.reddit.com/r/a?share_id=b", "https://www.reddit.com/r/a", ["share_id"]),
        ("https://www.facebook.com/a?mibextid=b", "https://www.facebook.com/a", ["mibextid"]),
        (" https://youtu.be/x?si=1", " https://youtu.be/x", ["si"]),
        ("https://x.com/a?utm_source=b\n", "https://x.com/a\n", ["utm_source"]),
    ])
    func trackingCodesGo(text: String, cleaned: String, removed: [String]) throws {
        let result = try #require(PasteTransforms.cleanLink(text))
        #expect(Array(result.text.utf8) == Array(cleaned.utf8))
        #expect(result.removed == removed)
        #expect(outcome(.cleanLink, text) == .text(cleaned))
    }

    @Test(arguments: [
        "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "twclid", "ttclid", "yclid", "igshid", "li_fat_id", "mc_cid",
        "mc_eid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "oly_enc_id", "oly_anon_id", "vero_id",
        "srsltid", "_gl",
    ])
    func namesRemovedOnAnyHost(name: String) {
        #expect(PasteTransforms.cleanLink("https://a.example/?\(name)=1&b=2")?.text == "https://a.example/?b=2")
    }

    @Test(arguments: [
        "https://example.com/a", "https://example.com/?", "https://example.com/?a=1&&b=%20#utm_source=c",
        "https://app.example.com/#/login?utm_source=mail", "https://example.com/?UTM_source=a&Gclid=b&utm%5Fsource=c",
        "https://example.com/?si=1&s=2&t=3&igsh=4&trk=5&_t=6&share_id=7&mibextid=8&ref_src=9",
        "https://notyoutube.com/?si=1", "https://youtube.com.example/?si=1", "https://netflix.com/?s=1",
        "https://example.com/?q=utm_source=a",
    ])
    func otherLinksStay(text: String) throws {
        let result = try #require(PasteTransforms.cleanLink(text))
        #expect(Array(result.text.utf8) == Array(text.utf8) && result.removed.isEmpty)
        #expect(!offered(text).contains(.cleanLink))
    }

    @Test func onlyALinkIsCleaned() {
        for text in ["see https://example.com/?gclid=1", "example.com/?gclid=1", "ftp://example.com/?gclid=1", ""] {
            #expect(!PasteTransforms.isLink(text) && PasteTransforms.cleanLink(text) == nil)
        }
        #expect(PasteTransforms.isLink(" https://example.com\n"))
        #expect(offered("https://Example.com/A?gclid=1") == [.cleanLink])
    }

    // MARK: JSON

    @Test(arguments: [
        "{}", "[]", " \n{ }", "[[]]", "[ [ {\"a\": 1} ] ]", "[1]", "[-1.5e+3 , 2]", "[true]", "[null,1]", "[\"a\"]",
        "{'a': 1}", "{a: 1}", "{ $a_1 : 1}", "[{a: 1}]", "['a', 'b']", "[ 'a' ]", "{\"", "[1, 2",
    ])
    func startsAsJSON(text: String) {
        #expect(PasteTransforms.looksLikeJSON(text))
    }

    @Test(arguments: [
        "", " ", "1", "word", "\"a\"", "true", "a {\"b\": 1}", "[", "{", "{name} said {thing}", "{a b: 1}", "{1", "[x]",
        "[note] call", "[01, 02]", "[1 2]", "[truely]", "[12:30] hi", "['a' b]", "['a\n', 1]", "[1", "(1)",
    ])
    func doesNotStartAsJSON(text: String) {
        #expect(!PasteTransforms.looksLikeJSON(text))
        #expect(!offered(text).contains(.tidyJSON))
    }

    @Test(arguments: [
        "[1] see ref [2]", "[ ] buy milk", "[12:30] hi", "[x] done [ok]", "[[Page Name]] is here", "[note] call",
        "[1]: https://example.com", "[2024-01-01] Released", "{name} said {thing}", "[] // empty",
    ])
    func bracketedTextHasNoJSONRow(text: String) {
        #expect(!offered(text).contains(.tidyJSON))
    }

    @Test(arguments: [
        ("{\"a\": 1,}", 1, 8, "this comma has nothing after it"),
        ("[1, 2,]", 1, 6, "this comma has nothing after it"),
        ("[1, 2", 1, 6, "the text ends before the JSON is closed"),
        ("{\"a\": 1},", 1, 9, "there is more text after the JSON ends"),
        ("{\"a\": 1}\n{\"a\": 2}", 2, 1, "there is more text after the JSON ends"),
        ("[1]]", 1, 4, "there is more text after the JSON ends"),
        ("{'a': 1}", 1, 2, "text must be in double quotes, not single quotes"),
        ("{a: 1}", 1, 2, "a name in double quotes is expected here"),
        ("[{a: 1}]", 1, 3, "a name in double quotes is expected here"),
        ("['a', 'b']", 1, 2, "text must be in double quotes, not single quotes"),
        ("{\"a\": 'b'}", 1, 7, "text must be in double quotes, not single quotes"),
        ("{\"a\":}", 1, 6, "a value is expected here"),
        ("[1,,2]", 1, 4, "a value is expected here"),
        ("{\"a\" 1}", 1, 6, "a colon is missing after the name"),
        ("{\"a\": 1 \"b\": 2}", 1, 9, "a comma is missing before this"),
        ("{\"a\": 1]", 1, 8, "this ] should be }"),
        ("[\"a\"}", 1, 5, "this } should be ]"),
        ("[\"a, 1]", 1, 2, "this text has no closing double quote"),
        ("[\"a\\", 1, 2, "this text has no closing double quote"),
        ("[\"\\u12", 1, 2, "this text has no closing double quote"),
        ("[\"a\\x\"]", 1, 4, "the backslash here does not start a JSON escape"),
        ("[\"\\u12G4\"]", 1, 3, "the backslash here does not start a JSON escape"),
        ("[\"a\tb\"]", 1, 4, "text may not contain a raw line break, tab or other control character"),
        ("[\"a\r\nb\"]", 1, 4, "text may not contain a raw line break, tab or other control character"),
        ("[1, 02]", 1, 5, "this number is not written the JSON way"),
        ("[1, 1., 2]", 1, 5, "this number is not written the JSON way"),
        ("[1, .5]", 1, 5, "this number is not written the JSON way"),
        ("[1, +5]", 1, 5, "this number is not written the JSON way"),
        ("[1, -]", 1, 5, "this number is not written the JSON way"),
        ("[1, 1e]", 1, 5, "this number is not written the JSON way"),
        ("[1, True]", 1, 5, "only true, false and null may be written without quotes"),
        ("[1, // one\n2]", 1, 5, "comments are not allowed in JSON"),
        ("[\"a\" /* one */]", 1, 6, "comments are not allowed in JSON"),
        ("{} []", 1, 4, "there is more text after the JSON ends"),
        // CR LF, CR and LF each end a line; a flag, a letter with a mark and a tab are one Character each.
        ("{\r\n\r\"a\": 1,\n\t\"\u{1F1EB}\u{1F1F7}e\u{301}\": x}", 4, 8, "only true, false and null may be written without quotes"),
        ("{\"a\": 1\n", 2, 1, "the text ends before the JSON is closed"),
    ])
    func problemsSayWhatAndWhere(text: String, line: Int, column: Int, reason: String) {
        let problem = JSONProblem(line: line, column: column, reason: reason)
        #expect(PasteTransforms.tidyJSON(text) == .failure(problem))
        let message = "Not valid JSON. Line \(line), column \(column): \(reason)."
        #expect(problem.message == message)
        #expect(PasteTransforms.choices(for: text, code: false).first
            == PasteChoice(transform: .tidyJSON, summary: "Not valid JSON at line \(line), column \(column)",
                           outcome: .problem(message)))
    }

    @Test func tidyJSONKeepsWhatWasWritten() {
        let text = #" {"b":1.0,"a":[ ],"b":{ },"c":[1E5,-0,12345678901234567890.10,"\u00e9\/é"],"d":{"e":null,"f":[[true]]}} "#
        #expect(PasteTransforms.tidyJSON(text) == .success(#"""
            {
              "b": 1.0,
              "a": [],
              "b": {},
              "c": [
                1E5,
                -0,
                12345678901234567890.10,
                "\u00e9\/é"
              ],
              "d": {
                "e": null,
                "f": [
                  [
                    true
                  ]
                ]
              }
            }
            """#))
        #expect(PasteTransforms.tidyJSON("{\r\n\"a\":\t1}") == .success("{\n  \"a\": 1\n}"))
        #expect(PasteTransforms.tidyJSON(" \"a\" ") == .success("\"a\""))
        #expect(PasteTransforms.tidyJSON("") == .failure(JSONProblem(line: 1, column: 1, reason: "a value is expected here")))
    }

    /// A quote or an escape letter with a combining mark after it is one Character.
    @Test(arguments: ["{\"k\":\"\u{301}x\"}", "{\"k\":\"a\\n\u{301}\"}"])
    func combiningMarksDoNotHideQuotes(text: String) {
        let value = text.unicodeScalars.dropFirst(5).dropLast()
        let expected = "{\n  \"k\": " + String(String.UnicodeScalarView(value)) + "\n}"
        #expect(PasteTransforms.tidyJSON(text) == .success(expected))
        #expect(outcome(.tidyJSON, text) == .text(expected))
    }

    @Test func nestingHasALimit() {
        let limit = PasteTransforms.maxJSONDepth
        func nested(_ depth: Int) -> String {
            String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        }
        guard case .success = PasteTransforms.tidyJSON(nested(limit)) else {
            Issue.record("\(limit) levels are allowed")
            return
        }
        #expect(PasteTransforms.tidyJSON(nested(limit + 1)) == .failure(JSONProblem(
            line: 1, column: limit + 1, reason: "it is nested more than 512 levels deep"
        )))
        #expect(PasteTransforms.looksLikeJSON(nested(100_000)))
    }

    // MARK: Preview

    @Test func previewIsCutAtTheLimit() {
        let limit = PasteTransforms.previewLimit
        let whole = String(repeating: "é", count: limit)
        #expect(PasteTransforms.preview(of: "a\nb") == PastePreview(text: "a\nb", total: nil))
        #expect(PasteTransforms.preview(of: whole) == PastePreview(text: whole, total: nil))
        #expect(PasteTransforms.preview(of: whole + "\r\nx") == PastePreview(text: whole, total: limit + 2))
    }
}
