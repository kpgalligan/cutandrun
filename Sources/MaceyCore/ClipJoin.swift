import Foundation

/// How the texts of several clips become one.
public enum ClipJoinStyle: Sendable {
    case lines
    case commas
}

/// Joins the texts of several clips into one plain text.
public enum ClipJoin {
    /// The most Characters clips joined together may have.
    public static let maxLength = ClipboardHistory.maxTextLength

    /// The text `item` adds: the text of a text, code, link or color clip, or the text read in an image. nil
    /// for copied files and for an image without text.
    public static func text(of item: ClipItem) -> String? {
        switch item.kind {
        case .text, .code, .link, .color:
            return item.text
        case .image:
            guard case .found(let text) = item.imageTextState else { return nil }
            return text
        case .file:
            return nil
        }
    }

    /// Whether the Characters of all `parts`, and two for each gap between them, are at most `maxLength`.
    public static func fits(_ parts: [String]) -> Bool {
        let room = maxLength - 2 * max(parts.count - 1, 0)
        // A text never has more Characters than UTF-8 bytes, and counting those is much faster.
        if parts.reduce(0, { $0 + $1.utf8.count }) <= room { return true }
        return parts.reduce(0) { $0 + $1.count } <= room
    }

    /// `.lines` puts each part, without the line breaks at its start and end, on lines of its own. `.commas`
    /// puts each part on one line and ", " between them, so the result is one line; nothing is quoted. A part
    /// left empty is skipped.
    public static func join(_ parts: [String], style: ClipJoinStyle) -> String {
        switch style {
        case .lines:
            return parts.map(withoutOuterLineBreaks).filter { !$0.isEmpty }.joined(separator: "\n")
        case .commas:
            return parts.map(PasteTransforms.oneLine).filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    private static func withoutOuterLineBreaks(_ text: String) -> Substring {
        guard let first = text.firstIndex(where: { !$0.isNewline }),
              let last = text.lastIndex(where: { !$0.isNewline }) else { return "" }
        return text[first...last]
    }
}
