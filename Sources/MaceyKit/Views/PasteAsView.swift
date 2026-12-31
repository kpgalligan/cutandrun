import MaceyCore
import SwiftUI

/// Body of the Paste As screen: the changes, what the selected one gives, and why one cannot be done.
struct PasteAsView: View {
    private static let previewHeight: CGFloat = 190
    private static let noteGap: CGFloat = 8
    private static let paddingHorizontal: CGFloat = 16
    private static let paddingBottom: CGFloat = 12

    let model: LauncherModel
    let screen: PasteAsScreenModel

    var body: some View {
        VStack(spacing: 0) {
            if let caption = screen.caption {
                lineRow(caption, symbol: "info.circle")
            }
            if let notice = screen.notice {
                lineRow(notice, symbol: "exclamationmark.circle")
            }
            if let message = screen.emptyMessage {
                Text(message)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                list
                previewColumn
            }
        }
    }

    private var list: some View {
        ResultList(
            sections: [ResultSection(title: "Changes", results: screen.results)],
            selection: screen.selection,
            onSelect: { index in
                model.actionsVisible = false
                screen.select(index)
            },
            onActivate: { index in
                model.actionsVisible = false
                screen.select(index)
                if screen.activatesOnDoubleClick { model.performPrimary() }
            }
        )
    }

    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: Self.noteGap) {
            ZStack {
                if let preview = screen.preview {
                    PasteAsPreview(screen: screen, text: preview.text, monospaced: screen.previewIsMonospaced)
                } else if let problem = screen.previewNote {
                    Text(problem)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(Theme.primaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(.vertical, Theme.clipBoxPaddingVertical)
            .padding(.horizontal, Theme.clipBoxPaddingHorizontal)
            .frame(maxWidth: .infinity)
            .frame(height: Self.previewHeight)
            .background(RoundedRectangle(cornerRadius: Theme.clipBoxRadius).fill(Theme.raisedSurface))
            .clipShape(RoundedRectangle(cornerRadius: Theme.clipBoxRadius))
            if screen.preview != nil, let note = screen.previewNote {
                Text(note)
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Self.paddingHorizontal)
        .padding(.bottom, Self.paddingBottom)
    }

    private func lineRow(_ text: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12))
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: Theme.aiNoticeFontSize))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 18)
        .frame(height: Theme.clipNoticeHeight)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.divider).frame(height: 1)
        }
    }
}

/// The start of the text the selected change gives. Connects the screen's Page Up and Page Down to the view.
private struct PasteAsPreview: NSViewRepresentable {
    /// The same for every change: other text alone scrolls the view back to the top.
    private static let previewID = UUID()

    let screen: PasteAsScreenModel
    let text: String
    let monospaced: Bool

    func makeNSView(context: Context) -> ClipPreviewScrollView {
        ClipPreviewScrollView()
    }

    func updateNSView(_ view: ClipPreviewScrollView, context: Context) {
        view.show(id: Self.previewID, text: text, monospaced: monospaced)
        screen.onScrollPreview = { [weak view] pages in
            view?.scroll(pages: pages)
        }
    }
}
