import AppKit
@testable import MaceyKit
import Testing

@MainActor
struct ClipPreviewTests {
    private let window: NSWindow
    private let view = ClipPreviewScrollView()

    init() {
        let frame = NSRect(x: 0, y: 0, width: 395, height: 250)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = frame
        window.contentView = view
    }

    /// Lays out what is visible, as the next frame on screen would.
    private func settle() {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    private func show(_ text: String, id: UUID = UUID(), monospaced: Bool = false) {
        view.show(id: id, text: text, monospaced: monospaced)
        settle()
    }

    private var offset: CGFloat { view.contentView.bounds.origin.y }

    /// 100,000 characters in lines of different lengths.
    private var long: String {
        var text = ""
        var line = 0
        while text.utf16.count < 100_000 {
            line += 1
            text += "line \(line) " + String(repeating: "word ", count: line % 40) + "\n"
        }
        return String(text.prefix(99_996)) + "\nend"
    }

    private func lastLineIsVisible() throws -> Bool {
        let manager = try #require(view.textView.textLayoutManager)
        var last = CGRect.zero
        manager.enumerateTextLayoutFragments(
            from: manager.documentRange.endLocation, options: [.reverse, .ensuresLayout]
        ) { fragment in
            last = fragment.layoutFragmentFrame
            return false
        }
        let visible = view.contentView.bounds
        return last.height > 0 && last.minY >= visible.minY - 1 && last.maxY <= visible.maxY + 1
    }

    @Test func plainReadOnlyTextKit2() {
        let text = view.textView
        show("hello")
        #expect(text.textLayoutManager != nil)
        view.scroll(pages: 1)
        #expect(text.textLayoutManager != nil)
        #expect(!text.isEditable && !text.isSelectable && !text.isRichText)
        #expect(text.accessibilityLabel() == "Clip preview")
        #expect(text.accessibilityValue() == "hello")
    }

    @Test func neverTakesTheKeyboard() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let container = NSView(frame: view.frame)
        window.contentView = container
        container.addSubview(view)
        container.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let responder = window.firstResponder
        #expect(!view.textView.acceptsFirstResponder)
        #expect(!view.textView.becomeFirstResponder())
        #expect(window.firstResponder === responder)
    }

    @Test func offsetBelongsToTheClip() {
        let id = UUID()
        show(long, id: id)
        #expect(view.scroll(pages: 1))
        let moved = offset
        #expect(moved > 0)
        show(long, id: id)
        #expect(offset == moved)
        show(long)
        #expect(offset == 0)
    }

    @Test func editedTextReplacesTheOldFromTheTop() {
        let id = UUID()
        show(long, id: id)
        #expect(view.scroll(pages: 1) && offset > 0)
        show("edited", id: id)
        #expect(view.textView.string == "edited" && offset == 0)
        #expect(view.textView.textLayoutManager != nil)
    }

    @Test func fontAndSpacingFollowTheKind() throws {
        func font() throws -> NSFont? {
            try #require(view.textView.textStorage).attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        }
        /// The gap laid out between the last two lines.
        func spacing() throws -> CGFloat {
            let manager = try #require(view.textView.textLayoutManager)
            var gap: CGFloat?
            manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
                gap = fragment.textLineFragments.first?.typographicBounds.minY
                return true
            }
            return try #require(gap)
        }
        for _ in 0..<2 {
            show("one\ntwo")
            #expect(try font() == .systemFont(ofSize: 14) && spacing() == 6)
            show("one\ntwo", monospaced: true)
            #expect(try font() == .monospacedSystemFont(ofSize: 13, weight: .regular) && spacing() == 5)
        }
    }

    @Test func pagesReachBothEnds() throws {
        show(long)
        #expect(try !lastLineIsVisible())
        show(long)
        var pages = 0
        while pages < 2_000, view.scroll(pages: 1) {
            settle()
            pages += 1
        }
        #expect(pages > 10 && pages < 2_000)
        #expect(try lastLineIsVisible())
        while pages > -2_000, view.scroll(pages: -1) {
            settle()
            pages -= 1
        }
        #expect(offset == 0)
        #expect(view.textView.textLayoutManager != nil)
    }

    @Test func shortTextStaysPut() {
        show("one\ntwo\nthree")
        #expect(!view.scroll(pages: 1) && !view.scroll(pages: -1))
        #expect(offset == 0)
    }
}
