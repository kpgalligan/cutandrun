import CoreGraphics
import Foundation
@testable import MaceyCore
import Testing

struct ImageTextLayoutTests {
    private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 20) -> ImageTextLine {
        ImageTextLine(text: text, box: rect(x, y, width, height))
    }

    // MARK: Tiles

    @Test func smallImagesAreOneTile() {
        #expect(ImageTextLayout.tiles(width: 480, height: 320) == [rect(0, 0, 480, 320)])
        #expect(ImageTextLayout.tiles(width: 1024, height: 1024) == [rect(0, 0, 1024, 1024)])
    }

    @Test func largeImagesAreAGridOfTiles() {
        let expected = [0, 681, 1361].flatMap { y in
            [0, 816, 1632, 2448].map { rect($0, y, 1008, 873) }
        }
        #expect(ImageTextLayout.tiles(width: 3456, height: 2234) == expected)
        #expect(ImageTextLayout.tiles(width: 2000, height: 900) == [0, 603, 1205].map { rect($0, 0, 795, 900) })
        #expect(ImageTextLayout.tiles(width: 1200, height: 20_000).count == 48)
    }

    @Test(arguments: [(1025, 100), (1440, 900), (2560, 1440), (5120, 2880), (1216, 1217)])
    func tilesCoverTheImageAndOverlap(width: Int, height: Int) {
        let tiles = ImageTextLayout.tiles(width: width, height: height)
        #expect(tiles.allSatisfy { rect(0, 0, CGFloat(width), CGFloat(height)).contains($0) })
        #expect(tiles.allSatisfy { $0.width <= 1024 && $0.height <= 1024 })
        #expect(tiles.contains { Int($0.maxX) == width } && tiles.contains { Int($0.maxY) == height })
        let columns = Set(tiles.map(\.minX)).sorted(), rows = Set(tiles.map(\.minY)).sorted()
        #expect(zip(columns, columns.dropFirst()).allSatisfy { $0.0 + tiles[0].width - $0.1 >= 192 })
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.0 + tiles[0].height - $0.1 >= 192 })
    }

    // MARK: Joining two pieces

    @Test func piecesJoinWhereTheyAgree() {
        let joins: [(String, String, Int, String)] = [
            ("the quick brown fox ju", "wn fox jumps over", 9, "the quick brown fox jumps over"),
            ("budget signal s\u{142}", "udget signal shovel", 15, "budget signal shovel"),
            ("river meadov", "#eadow fence", 6, "river meadow fence"),
            ("total 10000", "000 units", 2, "total 100000 units"),
            ("total 10000", "000 units", 3, "total 10000 units"),
            ("see /usr/local/bin/pyth", "cal/bin/python3 --version", 12, "see /usr/local/bin/python3 --version"),
            ("今天下午三点在港口办公", "港口办公室开会", 4, "今天下午三点在港口办公室开会"),
            ("harbour signaI sh", "our signal shovel", 13, "harbour signal shovel"),
            ("very very ve", "very very very well", 7, "very very very very well"),
            ("Harbour", "ur lighthouse", 2, "Harbour lighthouse"),
        ]
        for (a, b, shared, expected) in joins {
            #expect(ImageTextLayout.joined(a, b, shared: shared) == expected)
        }
    }

    @Test func piecesThatDisagreeDoNotJoin() {
        #expect(ImageTextLayout.joined("Harbou", "ur lighthouse", shared: 1) == nil)
        #expect(ImageTextLayout.joined(
            "Harbour parrot glacier market beetle", "ot pocket whistle museum violin", shared: 19
        ) == nil)
    }

    // MARK: One read, across tiles at x 0, 603 and 1205

    private let wide = ImageTextLayout.tiles(width: 2000, height: 900)

    private func wideRead(_ fragments: [ImageTextFragment]) -> ImageTextPass {
        ImageTextPass(fragments: fragments, width: 2000, height: 900)
    }

    /// What `tile` shows of a line of 10 px wide characters: whole characters, and "#" for one its edge cuts.
    private func piece(_ line: String, x: CGFloat, y: CGFloat, in tile: CGRect) -> ImageTextFragment? {
        var text = "", minX = CGFloat.infinity, maxX = -CGFloat.infinity
        for (index, character) in line.enumerated() {
            let left = x + CGFloat(index) * 10, right = left + 10
            guard right > tile.minX, left < tile.maxX else { continue }
            text.append(left >= tile.minX && right <= tile.maxX ? character : "#")
            minX = min(minX, max(left, tile.minX))
            maxX = max(maxX, min(right, tile.maxX))
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // A box starts and ends at ink.
        minX += CGFloat(text.prefix { $0 == " " }.count) * 10
        maxX -= CGFloat(text.reversed().prefix { $0 == " " }.count) * 10
        return ImageTextFragment(text: trimmed, box: rect(minX, y, maxX - minX, 20), tile: tile)
    }

    private func merged(_ lines: (String, x: CGFloat)...) -> [ImageTextLine] {
        ImageTextLayout.merged(wideRead(wide.flatMap { tile in
            lines.compactMap { piece($0.0, x: $0.x, y: 100, in: tile) }
        }))
    }

    @Test func lineAcrossTilesIsOneLine() {
        let long = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu one two three four five"
        #expect(merged((long, x: 40)) == [line(long, 40, 100, CGFloat(long.count) * 10)])
    }

    @Test func lineInTheSharedStripIsKeptOnce() {
        let whole = "short line in the shared strip", runsOn = "starts in the strip and runs on to the right for a while"
        #expect(merged((whole, x: 620)).map(\.text) == [whole])
        #expect(merged((runsOn, x: 700)).map(\.text) == [runsOn])
    }

    @Test func linesAtOneHeightStayApart() {
        let lines = merged(("left column text", x: 40), ("right column text", x: 1300))
        #expect(lines.map(\.text) == ["left column text", "right column text"])
    }

    @Test func randomLinesComeBackWhole() {
        let words = [
            "harbour", "invoice", "project", "approved", "office", "meeting", "lighthouse", "paint", "window", "garden",
            "silver", "market", "bridge", "river", "station", "x", "of", "a", "1000", "0x00ff", "very", "very",
        ]
        var seed: UInt64 = 7
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        for _ in 0..<400 {
            let x = CGFloat(next() % 600)
            var line = ""
            while (line.count + 12) * 10 + Int(x) < 1990 {
                line += (line.isEmpty ? "" : " ") + words[next() % words.count]
            }
            #expect(merged((line, x: x)).map(\.text) == [line], "x \(x)")
        }
    }

    /// The first tile ends at 795 and cuts the last character of a line that ends at 799.
    @Test func lineEndingJustPastATileKeepsItsLastCharacter() {
        let lines = ImageTextLayout.merged(wideRead([
            ImageTextFragment(text: "the harbour office opens the flood gate contro", box: rect(329, 100, 466, 20), tile: wide[0]),
            ImageTextFragment(text: "the flood gate control", box: rect(603, 100, 196, 20), tile: wide[1]),
        ]))
        #expect(lines == [line("the harbour office opens the flood gate control", 329, 100, 470)])
    }

    @Test func boxesOfOneLineThatDifferABitStayOneLine() {
        for second in ["Whole in both", "Whole in bot)", "Something else"] {
            let lines = ImageTextLayout.merged(wideRead([
                ImageTextFragment(text: "Whole in both", box: rect(640, 100, 130, 20), tile: wide[0]),
                ImageTextFragment(text: second, box: rect(641, 101, 133, 20), tile: wide[1]),
            ]))
            #expect(lines.map(\.text) == ["Whole in both"])
        }
    }

    /// The tiles 0..1008 and 816..1824 both show this text whole, from edge to edge of what they share.
    @Test func textThatFillsTheSharedStripIsKeptOnce() {
        let tiles = ImageTextLayout.tiles(width: 3456, height: 2234)
        let box = rect(818, 100, 188, 20)
        let lines = ImageTextLayout.merged(ImageTextPass(fragments: [
            ImageTextFragment(text: "flood gate control", box: box, tile: tiles[0]),
            ImageTextFragment(text: "flood gate control", box: box, tile: tiles[1]),
        ], width: 3456, height: 2234))
        #expect(lines == [ImageTextLine(text: "flood gate control", box: box)])
    }

    /// Every start and end near the edges of the strip that the first two tiles share, 603..795.
    @Test func linesAroundTheSharedStripComeBackWhole() {
        let words = "harbour gate opens at nine when the silver market bridge is clear of river traffic and fog"
        for start in 590...615 {
            for count in 15...25 {
                let text = String(words.prefix(count)).trimmingCharacters(in: .whitespaces)
                #expect(merged((text, x: CGFloat(start))).map(\.text) == [text], "x \(start)")
            }
        }
        for end in 780...810 {
            // The same place at the edge of the second tile, 1398, for a line that also crosses the first one.
            #expect(merged((words, x: CGFloat(end + 603 - words.count * 10))).map(\.text) == [words], "end \(end + 603)")
            let text = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
            #expect(merged((text, x: CGFloat(end - text.count * 10))).map(\.text) == [text], "end \(end)")
        }
    }

    @Test func linesCutByTheTopOrBottomOfATileGo() {
        let tiles = ImageTextLayout.tiles(width: 900, height: 2000)
        #expect(tiles == [0, 603, 1205].map { rect(0, $0, 900, 795) })
        let lines = ImageTextLayout.merged(ImageTextPass(fragments: [
            ImageTextFragment(text: "Cut thr", box: rect(60, 780, 300, 15), tile: tiles[0]),
            ImageTextFragment(text: "Cut through the middle", box: rect(60, 780, 420, 26), tile: tiles[1]),
            ImageTextFragment(text: "First line of the image", box: rect(60, 2, 400, 20), tile: tiles[0]),
            ImageTextFragment(text: "Last line of the image", box: rect(60, 1978, 400, 20), tile: tiles[2]),
            ImageTextFragment(text: "Whole in both", box: rect(60, 700, 300, 24), tile: tiles[0]),
            ImageTextFragment(text: "Whole in both", box: rect(61, 701, 299, 23), tile: tiles[1]),
        ], width: 900, height: 2000))
        #expect(lines.map(\.text).sorted() == [
            "Cut through the middle", "First line of the image", "Last line of the image", "Whole in both",
        ])
    }

    /// First letters of several lines, cut by the right edge of a tile and read as one upright line.
    @Test func cutLettersAtTheSideOfATileGo() {
        let lines = ImageTextLayout.merged(wideRead([
            ImageTextFragment(text: "GaTmcacn", box: rect(757, 206, 36, 270), tile: wide[0]),
            ImageTextFragment(text: "Glacier cellar blanket", box: rect(760, 207, 386, 14), tile: wide[1]),
            ImageTextFragment(text: "Tower beetle lantern", box: rect(759, 226, 388, 14), tile: wide[1]),
        ]))
        #expect(lines.map(\.text).sorted() == ["Glacier cellar blanket", "Tower beetle lantern"])
        #expect(!ImageTextLayout.sameLine(rect(757, 206, 23, 270), rect(760, 207, 386, 14)))
    }

    @Test func partsThatOnlyTouchJoinWithASpace() {
        let lines = ImageTextLayout.merged(wideRead([
            ImageTextFragment(text: "Kitchen", box: rect(19, 197, 63, 13), tile: wide[0]),
            ImageTextFragment(text: "stream ticket gate", box: rect(79, 198, 400, 15), tile: wide[0]),
        ]))
        #expect(lines.map(\.text) == ["Kitchen stream ticket gate"])
    }

    @Test func piecesThatDisagreeStayTwoLines() {
        let texts = ["Harbour parrot glacier market beetle", "ot pocket whistle museum violin camera forest pock"]
        let lines = ImageTextLayout.merged(wideRead([
            ImageTextFragment(text: texts[0], box: rect(1000, 86, 396, 24), tile: wide[1]),
            ImageTextFragment(text: texts[1], box: rect(1205, 86, 513, 24), tile: wide[2]),
        ]))
        #expect(lines.map(\.text) == texts)
    }

    // MARK: Tall lines

    @Test func tallPiecesAreReplacedByTheReducedLine() {
        let lines = [
            line("small note", 220, 1300, 400, 30), line("Harbol", 200, 340, 800, 220),
            line("ur lighth", 820, 340, 900, 222), line("caption inside", 300, 420, 200, 28),
        ]
        let result = ImageTextLayout.replacingTallLines(in: lines, seen: lines.map(\.box), with: [
            line("Harbour lighthouse", 201, 343, 2289, 259), line("junk", 220, 1290, 300, 60),
        ])
        #expect(result.map(\.text) == ["small note", "caption inside", "Harbour lighthouse"])
    }

    @Test func reducedLineOverSmallTextIsNotUsed() {
        let note = line("small note", 220, 1300, 400, 30)
        let result = ImageTextLayout.replacingTallLines(
            in: [note], seen: [note.box], with: [line("Inhullal", 0, 0, 350, 1376)]
        )
        #expect(result == [note])
    }

    @Test func onlyTallTextInALargeImageWantsTheReducedRead() {
        func wants(lineHeight: CGFloat, width: Int, height: Int) -> Bool {
            let tile = ImageTextLayout.tiles(width: width, height: height)[0]
            let fragment = ImageTextFragment(text: "x", box: rect(10, 10, 300, lineHeight), tile: tile)
            return ImageTextLayout.wantsReducedRead(
                after: ImageTextPass(fragments: [fragment], width: width, height: height)
            )
        }
        #expect(wants(lineHeight: 64, width: 3456, height: 2234))
        #expect(!wants(lineHeight: 63, width: 3456, height: 2234))
        #expect(!wants(lineHeight: 200, width: 1000, height: 700))
    }

    // MARK: Order

    @Test func columnsAreReadOneAfterTheOther() {
        let columns = [
            line("R2", 520, 133, 300), line("L1", 40, 100, 400), line("R1", 520, 96, 380),
            line("L3", 40, 160, 350), line("L2", 40, 130, 410), line("R3", 520, 170, 200),
        ]
        #expect(ImageTextLayout.ordered(columns).map(\.text) == ["L1", "L2", "L3", "R1", "R2", "R3"])
        let titled = columns + [line("title", 40, 20, 700, 40)]
        #expect(ImageTextLayout.ordered(titled).map(\.text) == ["title", "L1", "L2", "L3", "R1", "R2", "R3"])
        let code = [line("2", 10, 130, 12), line("let b", 60, 130, 200), line("1", 10, 100, 12), line("let a", 60, 100, 180)]
        #expect(ImageTextLayout.ordered(code).map(\.text) == ["1", "2", "let a", "let b"])
    }

    @Test func chatIsReadTopToBottom() {
        let chat = [
            line("them 1", 20, 20, 300), line("me 1a", 600, 70, 280), line("me 1b", 640, 96, 240),
            line("them 2", 20, 150, 200), line("me 2", 700, 200, 180), line("them 3a", 20, 250, 260),
            line("them 3b", 20, 276, 310),
        ]
        #expect(ImageTextLayout.ordered(chat.reversed()) == chat)
    }

    @Test func orderOfOneRowOneLineAndNone() {
        let row = [line("value", 300, 101, 100), line("Name", 40, 100, 80)]
        #expect(ImageTextLayout.ordered(row).map(\.text) == ["Name", "value"])
        #expect(ImageTextLayout.ordered([row[0]]) == [row[0]])
        #expect(ImageTextLayout.ordered([]).isEmpty)
    }

    // MARK: Both reads

    @Test func linesComeFromBothReads() {
        let tiles = ImageTextLayout.tiles(width: 3456, height: 2234)
        let fullSize = ImageTextPass(fragments: [
            ImageTextFragment(text: "Harbol", box: rect(200, 340, 800, 220), tile: tiles[0]),
            ImageTextFragment(text: "small note", box: rect(220, 1300, 400, 30), tile: tiles[4]),
        ], width: 3456, height: 2234)
        let reduced = ImageTextPass(fragments: [
            ImageTextFragment(text: "Harbour lighthouse", box: rect(25, 43, 286, 32), tile: rect(0, 0, 432, 279)),
        ], width: 432, height: 279)
        #expect(ImageTextLayout.lines(fullSize: fullSize, reduced: reduced) == ["Harbour lighthouse", "small note"])
        #expect(ImageTextLayout.lines(fullSize: ImageTextPass(fragments: [], width: 480, height: 320), reduced: nil).isEmpty)
    }
}
