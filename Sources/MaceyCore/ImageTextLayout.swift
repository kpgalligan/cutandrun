import CoreGraphics
import Foundation

/// One line of text as read in one tile of an image. `box` and `tile` are in pixels of the image that was
/// read, with the origin at the top left.
public struct ImageTextFragment: Equatable, Sendable {
    public var text: String
    public var box: CGRect
    public var tile: CGRect

    public init(text: String, box: CGRect, tile: CGRect) {
        self.text = text
        self.box = box
        self.tile = tile
    }
}

/// Every fragment read in an image `width` x `height` pixels, tile by tile.
public struct ImageTextPass: Equatable, Sendable {
    public var fragments: [ImageTextFragment]
    public var width: Int
    public var height: Int

    public init(fragments: [ImageTextFragment], width: Int, height: Int) {
        self.fragments = fragments
        self.width = width
        self.height = height
    }
}

/// One line of the result, in pixels of the full-size image.
struct ImageTextLine: Equatable {
    var text: String
    var box: CGRect
}

/// Puts the lines read in overlapping tiles of an image back together: each line once, lines that cross
/// tiles in one piece, in reading order.
public enum ImageTextLayout {
    /// The longest side of a tile. Vision's accurate recognition misses text under about 1/100 of the longer
    /// side of what it is given, so 1,024 px tiles see text from about 11 px.
    public static let tileSide = 1024
    /// What neighbouring tiles share. A line up to this high is whole in at least one tile.
    public static let tileOverlap = 192
    /// The second read is of the image at 1/`reduction` of its size.
    public static let reduction = 8
    /// Lines at least this high (full-size px) are taken from the reduced image.
    static let tallLine: CGFloat = 128
    /// A box this near a tile edge counts as touching it.
    static let edge: CGFloat = 4

    /// The tiles of an image: one when it fits in `tileSide`, else a grid of equal tiles, each at most
    /// `tileSide` px and sharing exactly `tileOverlap` px with its neighbours (the last one ends at the edge).
    public static func tiles(width: Int, height: Int) -> [CGRect] {
        func spans(_ length: Int) -> [(start: Int, size: Int)] {
            guard length > tileSide else { return [(0, max(length, 0))] }
            let count = Int((Double(length - tileOverlap) / Double(tileSide - tileOverlap)).rounded(.up))
            let size = Int((Double(length + (count - 1) * tileOverlap) / Double(count)).rounded(.up))
            return (0..<count).map { $0 == count - 1 ? (length - size, size) : ($0 * (size - tileOverlap), size) }
        }
        var rects: [CGRect] = []
        for row in spans(height) {
            for column in spans(width) {
                rects.append(CGRect(x: column.start, y: row.start, width: column.size, height: row.size))
            }
        }
        return rects
    }

    /// True when the image is larger than one tile and the full-size read saw a line high enough that the
    /// tiles may have cut it. The image is then read again at 1/`reduction` of its size.
    public static func wantsReducedRead(after fullSize: ImageTextPass) -> Bool {
        max(fullSize.width, fullSize.height) > tileSide
            && fullSize.fragments.contains { $0.box.height >= tallLine / 2 }
    }

    /// The lines of the image in reading order. `reduced` is the read of the image at 1/`reduction` size.
    public static func lines(fullSize: ImageTextPass, reduced: ImageTextPass?) -> [String] {
        var lines = merged(fullSize)
        if let reduced, reduced.width > 0, reduced.height > 0 {
            let scaleX = CGFloat(fullSize.width) / CGFloat(reduced.width)
            let scaleY = CGFloat(fullSize.height) / CGFloat(reduced.height)
            let tall = merged(reduced).map { line in
                ImageTextLine(text: line.text, box: CGRect(x: line.box.minX * scaleX, y: line.box.minY * scaleY,
                                                      width: line.box.width * scaleX, height: line.box.height * scaleY))
            }
            lines = replacingTallLines(in: lines, seen: fullSize.fragments.map(\.box), with: tall)
        }
        return ordered(lines).map(\.text)
    }

    // MARK: One read

    /// The lines of one read. Fragments cut by the top or bottom of their tile go, as do fragments that lie
    /// wholly in the strip a neighbouring tile also covers and touch the tile's side there: the neighbour has
    /// them whole. Of two fragments on one line that overlap, the one that adds nothing goes; otherwise the
    /// two are parts of one line and become one line, unless their texts do not agree where they overlap.
    static func merged(_ read: ImageTextPass) -> [ImageTextLine] {
        let pieces = read.fragments
            .filter { !$0.text.isEmpty && !isCut($0, width: read.width, height: read.height) }
            .sorted { ($0.box.minX, $0.box.minY) < ($1.box.minX, $1.box.minY) }
        var lines: [ImageTextLine] = []
        // For each line, the right edge of the tile that showed its end.
        var tileEnds: [CGFloat] = []
        for piece in pieces {
            guard let index = lines.lastIndex(where: { sameLine($0.box, piece.box) && $0.box.maxX > piece.box.minX }) else {
                lines.append(ImageTextLine(text: piece.text, box: piece.box))
                tileEnds.append(piece.tile.maxX)
                continue
            }
            let line = lines[index]
            // This little is the rest of a character when it lies past the edge of the line's tile. Otherwise it is
            // only two boxes of one line that differ a bit.
            let addsLittle = piece.box.maxX <= line.box.maxX + 0.25 * min(line.box.height, piece.box.height)
            if addsLittle, piece.box.maxX <= max(line.box.maxX, tileEnds[index]) { continue }
            let perCharacter = piece.box.width / CGFloat(max(1, piece.text.count))
            let shared = Int(((line.box.maxX - piece.box.minX) / max(1, perCharacter)).rounded())
            // Boxes that only touch are two parts of a line that Vision split at a gap. Pieces that do not
            // agree on the stretch they share stay two lines.
            let touches = shared < 1 && !addsLittle
            guard let text = touches ? line.text + " " + piece.text : joined(line.text, piece.text, shared: shared) else {
                if addsLittle { continue }
                lines.append(ImageTextLine(text: piece.text, box: piece.box))
                tileEnds.append(piece.tile.maxX)
                continue
            }
            lines[index] = ImageTextLine(text: text, box: line.box.union(piece.box))
            tileEnds[index] = piece.tile.maxX
        }
        return lines
    }

    static func isCut(_ fragment: ImageTextFragment, width: Int, height: Int) -> Bool {
        let box = fragment.box, tile = fragment.tile
        if tile.minY > 0, box.minY <= tile.minY + edge { return true }
        if tile.maxY < CGFloat(height), box.maxY >= tile.maxY - edge { return true }
        let overlap = CGFloat(tileOverlap)
        if tile.maxX < CGFloat(width), box.maxX >= tile.maxX - edge, box.minX >= tile.maxX - overlap { return true }
        // Only when it ends clear of the left tile's edge: text that fills the strip is cut there by the rule above.
        if tile.minX > 0, box.minX <= tile.minX + edge, box.maxX < tile.minX + overlap - edge { return true }
        return false
    }

    /// Two boxes of one line share at least half the height of the higher one.
    static func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) - max(a.minY, b.minY) >= 0.5 * max(a.height, b.height)
    }

    /// `a` then `b`, where the end of `a` and the start of `b` show the same stretch of a line. `shared` is
    /// the number of characters the boxes say that stretch holds. The stretch is found in the text: a run of
    /// at least two characters near the end of `a` that also stands near the start of `b`. What follows the
    /// run in `a` and what precedes it in `b` are taken to be glyphs the tile edge cut. nil when no run fits.
    static func joined(_ a: String, _ b: String, shared: Int) -> String? {
        let left = Array(a), right = Array(b)
        let reach = shared + 3
        let tail = Array(left.suffix(2 * reach)), head = Array(right.prefix(2 * reach))
        var best: (score: Int, off: Int, length: Int, endInTail: Int, endInHead: Int)?
        // previous[j]: length of the common run that ends at tail[i - 2] and head[j - 1]
        var previous = [Int](repeating: 0, count: head.count + 1)
        for i in stride(from: 1, through: tail.count, by: 1) {
            var current = [Int](repeating: 0, count: head.count + 1)
            for j in stride(from: 1, through: head.count, by: 1) where tail[i - 1] == head[j - 1] {
                let length = previous[j - 1] + 1
                current[j] = length
                let after = tail.count - i, before = j - length
                guard length >= 2, 3 * length >= shared, after <= reach, before <= reach else { continue }
                // How far the stretch this run implies is from what the boxes say.
                let off = abs(after + length + before - shared)
                guard 2 * off <= shared + 4 else { continue }
                let candidate = (score: length - off, off: off, length: length, endInTail: i, endInHead: j)
                if let best, (best.score, -best.off, best.length) >= (candidate.score, -candidate.off, candidate.length) {
                    continue
                }
                best = candidate
            }
            previous = current
        }
        guard let best else { return nil }
        return String(left.prefix(left.count - tail.count + best.endInTail)) + String(right.dropFirst(best.endInHead))
    }

    // MARK: Tall lines

    /// `lines` with its tall lines replaced by what the reduced image shows in their place. A reduced line
    /// counts only when it is at least `tallLine` high and touches a box the full-size read saw (`seen`)
    /// that is at least half that high. It replaces the lines at least half of `tallLine` high that it
    /// covers by half or more.
    static func replacingTallLines(in lines: [ImageTextLine], seen: [CGRect], with reduced: [ImageTextLine]) -> [ImageTextLine] {
        let tall = seen.filter { $0.height >= tallLine / 2 }
        let used = reduced.filter { line in
            line.box.height >= tallLine && tall.contains { $0.intersects(line.box) }
        }
        let kept = lines.filter { line in
            guard line.box.height >= tallLine / 2 else { return true }
            return !used.contains { other in
                let shared = other.box.intersection(line.box)
                return !shared.isNull && shared.width * shared.height >= 0.5 * line.box.width * line.box.height
            }
        }
        return kept + used
    }

    // MARK: Order

    /// Reading order. Lines split into a left and a right part at the widest gutter that has lines beside
    /// each other on its two sides; the left part is read first. Without such a gutter they split at the
    /// highest blank band, top first. Lines that allow neither are read left to right, then down.
    static func ordered(_ lines: [ImageTextLine]) -> [ImageTextLine] {
        var result: [ImageTextLine] = []
        var waiting: [[ImageTextLine]] = [lines]
        while let group = waiting.popLast() {
            if group.count <= 1 {
                result.append(contentsOf: group)
            } else if let (left, right) = columns(group) {
                waiting.append(right)
                waiting.append(left)
            } else if let (top, bottom) = rows(group) {
                waiting.append(bottom)
                waiting.append(top)
            } else {
                result.append(contentsOf: group.sorted { a, b in
                    sameLine(a.box, b.box) ? a.box.minX < b.box.minX : a.box.midY < b.box.midY
                })
            }
        }
        return result
    }

    /// A gutter is a gap at least half the median line height wide that no line crosses. It separates
    /// columns when, on the side with fewer lines, at least a quarter of the lines have a line of the other
    /// side beside them (their vertical extents overlap).
    static func columns(_ group: [ImageTextLine]) -> ([ImageTextLine], [ImageTextLine])? {
        let heights = group.map(\.box.height).sorted()
        let least = 0.5 * heights[heights.count / 2]
        let byLeft = group.sorted { $0.box.minX < $1.box.minX }
        var reach = byLeft[0].box.maxX
        var gutters: [(width: CGFloat, at: CGFloat)] = []
        for line in byLeft.dropFirst() {
            if line.box.minX - reach >= least { gutters.append((line.box.minX - reach, line.box.minX)) }
            reach = max(reach, line.box.maxX)
        }
        for gutter in gutters.sorted(by: { $0.width > $1.width }) {
            let left = group.filter { $0.box.minX < gutter.at }, right = group.filter { $0.box.minX >= gutter.at }
            let (fewer, other) = left.count <= right.count ? (left, right) : (right, left)
            let beside = fewer.filter { line in
                other.contains { $0.box.minY < line.box.maxY && line.box.minY < $0.box.maxY }
            }.count
            if beside > 0, beside * 4 >= fewer.count { return (left, right) }
        }
        return nil
    }

    /// Splits at the highest blank band between lines; the first one from the top among equals.
    static func rows(_ group: [ImageTextLine]) -> ([ImageTextLine], [ImageTextLine])? {
        let byTop = group.sorted { $0.box.minY < $1.box.minY }
        var reach = byTop[0].box.maxY
        var best: (height: CGFloat, at: CGFloat)?
        for line in byTop.dropFirst() {
            let gap = line.box.minY - reach
            if gap > 0, gap > (best?.height ?? 0) { best = (gap, line.box.minY) }
            reach = max(reach, line.box.maxY)
        }
        guard let best else { return nil }
        return (group.filter { $0.box.minY < best.at }, group.filter { $0.box.minY >= best.at })
    }
}
