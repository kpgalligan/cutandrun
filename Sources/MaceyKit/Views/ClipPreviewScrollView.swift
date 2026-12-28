import AppKit

/// Takes no keyboard focus, so typing stays in the search field.
private final class ClipPreviewTextView: NSTextView {
    override var acceptsFirstResponder: Bool { false }
    override func becomeFirstResponder() -> Bool { false }
}

/// The scrolling plain-text preview of one clip. It is a TextKit 2 view, which lays out only what is
/// visible: reading `textView.layoutManager` would switch it to TextKit 1 for good, so never do.
final class ClipPreviewScrollView: NSScrollView {
    let textView: NSTextView
    private var shownID: UUID?
    private var shownText: String?
    private var shownMonospaced: Bool?

    init() {
        textView = ClipPreviewTextView(usingTextLayoutManager: true)
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = false
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textColor = NSColor(hex: "#f2f2f3")
        textView.setAccessibilityLabel("Clip preview")
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = textView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows `text` from the top. The same `id` and text again keep the scroll offset.
    func show(id: UUID, text: String, monospaced: Bool) {
        if monospaced != shownMonospaced {
            shownMonospaced = monospaced
            let style = NSMutableParagraphStyle()
            style.lineSpacing = monospaced ? 5 : 6
            textView.defaultParagraphStyle = style
            // New text takes over the attributes of the text it replaces, so the default alone is not enough.
            if let storage = textView.textStorage {
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            }
            textView.font = monospaced
                ? .monospacedSystemFont(ofSize: Theme.clipMonoFontSize, weight: .regular)
                : .systemFont(ofSize: Theme.clipProseFontSize)
        }
        guard id != shownID || text != shownText else { return }
        shownID = id
        shownText = text
        textView.string = text
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }

    /// Moves by the visible height less one line. The document height is an estimate that TextKit 2
    /// corrects while scrolling, so it is read again every time. Returns whether the offset changed.
    @discardableResult
    func scroll(pages: Int) -> Bool {
        let before = contentView.bounds.origin.y
        let visible = contentView.bounds.height
        let step = max(visible - lineHeight, lineHeight)
        let limit = max(textView.frame.height - visible, 0)
        contentView.scroll(to: NSPoint(x: 0, y: min(max(before + CGFloat(pages) * step, 0), limit)))
        reflectScrolledClipView(contentView)
        return abs(contentView.bounds.origin.y - before) > 0.5
    }

    private var lineHeight: CGFloat {
        guard let font = textView.font else { return 0 }
        return ceil(font.ascender - font.descender + font.leading) + (textView.defaultParagraphStyle?.lineSpacing ?? 0)
    }
}
