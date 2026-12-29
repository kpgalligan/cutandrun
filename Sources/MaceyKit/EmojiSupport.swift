import AppKit
import CoreText
import MaceyCore

/// Whether this macOS can draw an entry, so that newer emoji are left out instead of shown as boxes.
@MainActor
public enum EmojiSupport {
    private static let emojiFontName = "AppleColorEmoji"
    private static let emojiFont = CTFontCreateWithName(emojiFontName as CFString, 20, nil)
    private static let systemFont = NSFont.systemFont(ofSize: 22) as CTFont

    /// Checks the untoned string.
    public static func draws(_ entry: EmojiEntry) -> Bool {
        entry.isSymbol ? drawsSymbol(entry.id) : drawsEmoji(entry.id)
    }

    /// One emoji run in which only the last glyph moves on. Not "one glyph": the kiss and
    /// couple-with-heart emoji are two overlapping ones.
    private static func drawsEmoji(_ string: String) -> Bool {
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): emojiFont]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1, let run = runs.first,
              let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String],
              (CTFontCopyPostScriptName(font as! CTFont) as String).contains(emojiFontName)
        else { return false }
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
        var advances = [CGSize](repeating: .zero, count: count)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
        return !glyphs.contains(0) && advances.dropLast().allSatisfy { $0.width == 0 }
    }

    private static func drawsSymbol(_ string: String) -> Bool {
        let range = CFRange(location: 0, length: string.utf16.count)
        let font = CTFontCreateForString(systemFont, string as CFString, range)
        return !(CTFontCopyPostScriptName(font) as String).contains("LastResort")
    }
}

/// Holds the catalog. `catalog` is parsed and checked on the first read, then kept.
@MainActor
public final class EmojiCatalogSource {
    private let isAvailable: @MainActor (EmojiEntry) -> Bool
    private var kept: EmojiCatalog?

    public init(isAvailable: @escaping @MainActor (EmojiEntry) -> Bool = EmojiSupport.draws) {
        self.isAvailable = isAvailable
    }

    public var catalog: EmojiCatalog {
        if let kept { return kept }
        let catalog = EmojiCatalog(isAvailable: { isAvailable($0) })
        kept = catalog
        return catalog
    }
}
