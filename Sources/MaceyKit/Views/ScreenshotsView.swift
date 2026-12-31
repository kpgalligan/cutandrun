import AppKit
import MaceyCore
import SwiftUI

private enum ScreenshotListRow: Identifiable {
    case header(String)
    case entry(ScreenshotEntry)

    var id: AnyHashable {
        switch self {
        case .header(let title): return title
        case .entry(let entry): return entry.id
        }
    }
}

/// Body of the Search Screenshots screen: a card while there is nothing to search, or the list and preview.
struct ScreenshotsView: View {
    let model: LauncherModel
    let screen: ScreenshotsScreenModel

    var body: some View {
        if let card = screen.card {
            cardView(card)
        } else {
            VStack(spacing: 0) {
                if let notice = screen.notice {
                    noticeRow(notice)
                }
                HStack(spacing: 0) {
                    listColumn
                        .frame(width: Theme.clipListWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                    Rectangle().fill(Theme.divider).frame(width: 1)
                    previewColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: Theme.clipBodyHeight)
        }
    }

    // MARK: - Card and notice

    private func cardView(_ card: ScreenshotCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(card.detail)
                .font(.system(size: Theme.captionFontSize))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(card.hint)
                .font(.system(size: Theme.captionFontSize))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.calculatorPaddingVertical)
        .padding(.horizontal, Theme.calculatorPaddingHorizontal)
        .background(RoundedRectangle(cornerRadius: Theme.calculatorRadius).fill(Theme.raisedSurface))
        .padding(Theme.calculatorMargin)
        .accessibilityElement(children: .combine)
    }

    private func noticeRow(_ notice: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12))
                .accessibilityHidden(true)
            Text(notice)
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

    // MARK: - List

    @ViewBuilder
    private var listColumn: some View {
        let sections = screen.sections
        if sections.isEmpty {
            Text(screen.emptyMessage)
                .font(.system(size: 13))
                .lineSpacing(4)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 16)
                .padding(.horizontal, 10)
                .padding(.vertical, Theme.clipListPaddingVertical)
                .padding(.horizontal, Theme.clipListPaddingHorizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let selectedID = screen.selectedEntry?.id
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows(of: sections)) { row in
                            switch row {
                            case .header(let title):
                                SectionHeader(title: title)
                            case .entry(let entry):
                                ScreenshotRow(screen: screen, entry: entry, selected: entry.id == selectedID)
                                    .id(entry.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        model.actionsVisible = false
                                        if screen.click(id: entry.id, clickCount: NSApp.currentEvent?.clickCount ?? 1) {
                                            model.performPrimary()
                                        }
                                    }
                            }
                        }
                    }
                    .padding(.vertical, Theme.clipListPaddingVertical)
                    .padding(.horizontal, Theme.clipListPaddingHorizontal)
                }
                .scrollIndicators(.automatic)
                .onChange(of: selectedID) { _, newValue in
                    if let newValue {
                        proxy.scrollTo(newValue)
                    }
                }
            }
        }
    }

    private func rows(of sections: [ScreenshotSection]) -> [ScreenshotListRow] {
        sections.flatMap { [.header($0.title)] + $0.entries.map(ScreenshotListRow.entry) }
    }

    // MARK: - Preview

    @ViewBuilder
    private var previewColumn: some View {
        if let entry = screen.selectedEntry {
            VStack(spacing: Theme.clipPreviewGap) {
                previewBox(entry)
                    .padding(.vertical, Theme.clipBoxPaddingVertical)
                    .padding(.horizontal, Theme.clipBoxPaddingHorizontal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: Theme.clipBoxRadius).fill(Theme.raisedSurface))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.clipBoxRadius))
                VStack(spacing: 0) {
                    ForEach(entry.details(now: screen.now(), calendar: screen.calendar), id: \.label) { detail in
                        HStack(spacing: 16) {
                            Text(detail.label)
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize()
                            Spacer(minLength: 0)
                            Text(detail.value)
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .font(.system(size: Theme.clipDetailFontSize))
                        .frame(height: Theme.clipDetailRowHeight)
                        .overlay(alignment: .top) {
                            Rectangle().fill(Theme.divider).frame(height: 1)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.clipPreviewPaddingTop)
            .padding(.horizontal, Theme.clipPreviewPaddingHorizontal)
            .padding(.bottom, Theme.clipPreviewPaddingBottom)
        } else {
            Text("Nothing selected")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func previewBox(_ entry: ScreenshotEntry) -> some View {
        VStack(spacing: Theme.clipImageTextGap) {
            ScreenshotPictureLoader(screen: screen, entry: entry, size: .preview) { state, picture in
                ZStack {
                    if let picture {
                        Image(decorative: picture.image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo")
                                .font(.system(size: 30, weight: .light))
                            if state == .unavailable {
                                Text("No preview")
                                    .font(.system(size: Theme.captionFontSize))
                            }
                        }
                        .foregroundStyle(Theme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(ScreenshotsScreenModel.pictureLabel(name: entry.name, state))
            }
            if let text = screen.previewText(for: entry) {
                Rectangle().fill(Theme.divider).frame(height: 1)
                ScreenshotTextPreview(screen: screen, id: entry.id, text: text)
                    .frame(height: Theme.clipImageTextHeight)
            } else if let note = screen.previewNote(for: entry) {
                Text(note)
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .task(id: entry.id) {
            screen.requestRead(for: entry)
        }
    }
}

/// The text and QR codes of the selected screenshot, connected to the screen's Page Up and Page Down.
private struct ScreenshotTextPreview: NSViewRepresentable {
    let screen: ScreenshotsScreenModel
    let id: UUID
    let text: String

    func makeNSView(context: Context) -> ClipPreviewScrollView {
        let view = ClipPreviewScrollView()
        view.textView.setAccessibilityLabel("Text in the screenshot")
        return view
    }

    func updateNSView(_ view: ClipPreviewScrollView, context: Context) {
        view.show(id: id, text: text, monospaced: false)
        screen.onScrollPreview = { [weak view] pages in
            view?.scroll(pages: pages)
        }
    }
}

/// Loads the picture of `entry` and gives it to `content`, never one of another screenshot or of an older version
/// of the file.
private struct ScreenshotPictureLoader<Content: View>: View {
    private struct Source: Equatable {
        let url: URL?
        let id: UUID
        let inode: UInt64
        let bytes: Int
        let modified: Date
    }

    let screen: ScreenshotsScreenModel
    let entry: ScreenshotEntry
    let size: ScreenshotThumbnails.Size
    @ViewBuilder let content: (ScreenshotPictureState, ScreenshotPicture?) -> Content
    @State private var loaded: (source: Source, picture: ScreenshotPicture?)?

    var body: some View {
        let source = Source(
            url: screen.url(for: entry), id: entry.id, inode: entry.inode, bytes: entry.size, modified: entry.modified
        )
        let shown = loaded.flatMap { $0.source == source ? $0 : nil }
        content(shown.map { $0.picture == nil ? .unavailable : .shown } ?? .loading, shown?.picture)
            .task(id: source) {
                guard let url = source.url else { return }
                let picture = await screen.thumbnails.picture(of: entry, at: url, size)
                guard !Task.isCancelled else { return }
                loaded = (source, picture)
            }
    }
}

/// One 40pt row: thumbnail, title and time.
private struct ScreenshotRow: View {
    let screen: ScreenshotsScreenModel
    let entry: ScreenshotEntry
    let selected: Bool

    var body: some View {
        let title = screen.rowTitle(for: entry)
        let time = entry.timeLabel(calendar: screen.calendar)
        HStack(spacing: Theme.clipRowGap) {
            ScreenshotPictureLoader(screen: screen, entry: entry, size: .row) { _, picture in
                if let picture {
                    Image(decorative: picture.image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                        .frame(width: Theme.iconTileSize, height: Theme.iconTileSize)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.iconTileRadius))
                } else {
                    IconTile(icon: .symbol(
                        name: CommandCatalog.screenshots.symbol, tintHex: CommandCatalog.screenshots.tintHex
                    ))
                }
            }
            Text(title)
                .font(.system(size: Theme.rowTitleFontSize, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                // The names macOS gives differ only at the end.
                .truncationMode(title == entry.name ? .middle : .tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(time)
                .font(.system(size: Theme.clipTimeFontSize).monospacedDigit())
                .foregroundStyle(selected ? Theme.selectedSecondaryText : Theme.secondaryText)
                .fixedSize()
        }
        .padding(.horizontal, Theme.rowPadding)
        .frame(height: Theme.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowRadius)
                .fill(selected ? Theme.accent : Color.clear)
        )
        // The thumbnail says nothing to VoiceOver.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ScreenshotsScreenModel.rowLabel(title: title, time: time))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
