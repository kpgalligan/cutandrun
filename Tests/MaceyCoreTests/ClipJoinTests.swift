import Foundation
import MaceyCore
import Testing

struct ClipJoinTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        _ kind: ClipKind, _ text: String = "", imageText: String? = nil, failed: Bool? = nil
    ) -> ClipItem {
        ClipItem(
            kind: kind, text: text, imageFile: kind == .image ? "a.png" : nil, imageText: imageText,
            imageTextFailed: failed, copiedAt: now
        )
    }

    @Test func theTextAClipAdds() {
        for kind in [ClipKind.text, .code, .link, .color] {
            #expect(ClipJoin.text(of: item(kind, " words\n")) == " words\n")
        }
        #expect(ClipJoin.text(of: item(.file, "/tmp/a")) == nil)
        #expect(ClipJoin.text(of: item(.image, imageText: "read")) == "read")
        #expect(ClipJoin.text(of: item(.image)) == nil)
        #expect(ClipJoin.text(of: item(.image, imageText: "")) == nil)
        #expect(ClipJoin.text(of: item(.image, failed: true)) == nil)
    }

    @Test func fitsCountsCharactersAndGaps() {
        let limit = ClipJoin.maxLength
        #expect(limit == 100_000 && ClipJoin.fits([]))
        #expect(ClipJoin.fits([String(repeating: "a", count: limit)]))
        #expect(!ClipJoin.fits([String(repeating: "a", count: limit + 1)]))
        // Two for the gap.
        let half = String(repeating: "a", count: limit / 2)
        #expect(ClipJoin.fits([half, String(half.dropLast(2))]))
        #expect(!ClipJoin.fits([half, String(half.dropLast(1))]))
        // Characters, not bytes.
        #expect(ClipJoin.fits([String(repeating: "é", count: limit / 2), String(repeating: "👩‍🚀", count: limit / 2 - 2)]))
        #expect(!ClipJoin.fits([String(repeating: "é", count: limit / 2), String(repeating: "é", count: limit / 2 - 1)]))
    }

    @Test func linesKeepWhatIsInsideAClip() {
        func join(_ parts: String...) -> String { ClipJoin.join(parts, style: .lines) }
        #expect(join("a", "b", "c") == "a\nb\nc")
        #expect(join("a") == "a" && join() == "")
        #expect(join("a\n", "\n\nb\r\n\r\n", "c\n") == "a\nb\nc")
        #expect(join("one\r\ntwo", "three\n\nfour") == "one\r\ntwo\nthree\n\nfour")
        #expect(join("    if a {\n        b\n    }\n", "  x  ") == "    if a {\n        b\n    }\n  x  ")
        // A part left empty is skipped.
        #expect(join("a", "\r\n\n", "b") == "a\nb")
    }

    @Test func commasGiveOneLine() {
        func join(_ parts: String...) -> String { ClipJoin.join(parts, style: .commas) }
        #expect(join("a", "b", "c") == "a, b, c")
        #expect(join("a, b", "\"c\"") == "a, b, \"c\"")
        #expect(join(" one\r\n\r\n  two \n", "three") == "one two, three")
        #expect(join("a", " \n ", "b") == "a, b")
        #expect(join("a\nb", "c\u{2028}d\r\n") == "a b, c d")
    }
}
