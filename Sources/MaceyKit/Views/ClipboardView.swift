import AppKit
import MaceyCore
import SwiftUI

private enum ClipListRow: Identifiable {
    case header(String)
    case clip(ClipItem)

    var id: AnyHashable {
        switch self {
        case .header(let title): return title
        case .clip(let item): return item.id
        }
    }
}

/// Body of the Clipboard History screen: the off card, or the filter bar, list and preview.
struct ClipboardView: View {
    let model: LauncherModel
    let screen: ClipboardScreenModel

    private static let pickedSectionHeight: CGFloat = 200
    private static let pickedSectionGap: CGFloat = 8
    /// One id for the text of the selected clips, whatever clips make it.
    private static let pickedPreviewID = UUID()

    var body: some View {
        if screen.isEnabled {
            VStack(spacing: 0) {
                filterBar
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
        } else {
            offCard
        }
    }

    // MARK: - Off

    private var offCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Clipboard history is off")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            Text("Cut and Run keeps up to \(screen.store.limit.rawValue.formatted()) unpinned copies when history is on. Your retention setting still applies while recording is off. Pins survive expiry. Copies marked as passwords are skipped.")
                .font(.system(size: Theme.captionFontSize))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text("Press Return to turn it on.")
                .font(.system(size: Theme.captionFontSize))
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.calculatorPaddingVertical)
        .padding(.horizontal, Theme.calculatorPaddingHorizontal)
        .background(RoundedRectangle(cornerRadius: Theme.calculatorRadius).fill(Theme.raisedSurface))
        .padding(Theme.calculatorMargin)
    }

    // MARK: - Filter bar and notice

    private var filterBar: some View {
        HStack(spacing: Theme.clipFilterGap) {
            ForEach(ClipFilter.allCases, id: \.self) { filter in
                let selected = filter == screen.filter
                Button {
                    model.actionsVisible = false
                    screen.setFilter(filter)
                } label: {
                    Text(filter.label)
                        .font(.system(size: Theme.clipFilterFontSize, weight: .medium))
                        .foregroundStyle(selected ? Theme.primaryText : Theme.secondaryText)
                        .padding(.horizontal, Theme.clipFilterButtonPadding)
                        .frame(height: Theme.clipFilterButtonHeight)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.clipFilterButtonRadius)
                                .fill(selected ? Theme.clipFilterSelectedFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.clipFilterBarPadding)
        .frame(height: Theme.clipFilterBarHeight)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.divider).frame(height: 1)
        }
    }

    private func noticeRow(_ notice: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12))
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
            let selectedID = screen.selectedItem?.id
            let pickCount = screen.picks.count
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows(of: sections)) { row in
                            switch row {
                            case .header(let title):
                                SectionHeader(title: title)
                            case .clip(let item):
                                let excerpt = item.name == nil ? item.imageTextExcerpt(matching: screen.query) : nil
                                let title = excerpt ?? item.rowTitle
                                ClipRow(
                                    item: item,
                                    title: title,
                                    selected: item.id == selectedID,
                                    pickNumber: screen.pickNumber(of: item.id),
                                    pickCount: pickCount,
                                    calendar: screen.calendar
                                )
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        model.actionsVisible = false
                                        let event = NSApp.currentEvent
                                        if screen.click(
                                            id: item.id,
                                            command: event?.modifierFlags.contains(.command) == true,
                                            clickCount: event?.clickCount ?? 1
                                        ) {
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

    /// One flat list. With a `ForEach` for each section, a clip that moved to another section, as when it is
    /// pinned, kept its highlight after the selection had moved on.
    private func rows(of sections: [ClipSection]) -> [ClipListRow] {
        sections.flatMap { [.header($0.title)] + $0.items.map(ClipListRow.clip) }
    }

    // MARK: - Preview

    @ViewBuilder
    private var previewColumn: some View {
        if let picked = screen.picked {
            VStack(spacing: Theme.clipPreviewGap) {
                if let item = screen.selectedItem {
                    boxed(previewBox(item, takesPageKeys: false))
                    pickedSection(picked)
                        .frame(height: Self.pickedSectionHeight)
                } else {
                    pickedSection(picked)
                }
            }
            .padding(.top, Theme.clipPreviewPaddingTop)
            .padding(.horizontal, Theme.clipPreviewPaddingHorizontal)
            .padding(.bottom, Theme.clipPreviewPaddingBottom)
        } else if let item = screen.selectedItem {
            VStack(spacing: Theme.clipPreviewGap) {
                boxed(previewBox(item, takesPageKeys: true))
                VStack(spacing: 0) {
                    ForEach(item.details(now: screen.now(), calendar: screen.calendar), id: \.label) { detail in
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

    private func boxed(_ content: some View) -> some View {
        content
            .padding(.vertical, Theme.clipBoxPaddingVertical)
            .padding(.horizontal, Theme.clipBoxPaddingHorizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Theme.clipBoxRadius).fill(Theme.raisedSurface))
            .clipShape(RoundedRectangle(cornerRadius: Theme.clipBoxRadius))
    }

    /// The clips selected to be pasted together: how many, the text Return writes and what to know about it.
    private func pickedSection(_ picked: PickedClips) -> some View {
        VStack(alignment: .leading, spacing: Self.pickedSectionGap) {
            HStack(spacing: Self.pickedSectionGap) {
                Text(picked.headline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Button("Deselect All") {
                    model.actionsVisible = false
                    screen.deselectAll()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize()
                // Typing stays in the search field.
                .focusable(false)
            }
            .font(.system(size: Theme.captionFontSize, weight: .medium))
            boxed(ClipTextPreview(
                screen: screen,
                id: Self.pickedPreviewID,
                text: picked.preview.text,
                monospaced: picked.monospaced,
                takesPageKeys: true
            ))
            ForEach(picked.notes, id: \.self) { note in
                Text(note)
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func previewBox(_ item: ClipItem, takesPageKeys: Bool) -> some View {
        switch item.kind {
        case .text, .code, .link, .file:
            ClipTextPreview(
                screen: screen,
                id: item.id,
                text: item.kind == .file
                    ? item.filePaths.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
                    : item.text,
                monospaced: item.kind != .text,
                takesPageKeys: takesPageKeys
            )
        case .color:
            VStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(hex: item.colorHex ?? "#000000"))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Theme.chipBorder, lineWidth: 1)
                    )
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.colorHex ?? "")
                        .font(.system(size: Theme.clipColorHexFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 0)
                    Text(item.rgbLabel ?? "")
                        .font(.system(size: Theme.clipRGBFontSize, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
        case .image:
            VStack(spacing: Theme.clipImageTextGap) {
                ClipImagePreview(id: item.id, url: screen.store.imageURL(for: item))
                if let text = screen.imagePreviewText(for: item) {
                    Rectangle().fill(Theme.divider).frame(height: 1)
                    ClipTextPreview(
                        screen: screen, id: item.id, text: text, monospaced: false, takesPageKeys: takesPageKeys
                    )
                        .frame(height: Theme.clipImageTextHeight)
                } else if let note = screen.imageTextNote(for: item) {
                    Text(note)
                        .font(.system(size: Theme.captionFontSize))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            .task(id: item.id) {
                screen.requestImageText(for: item)
            }
        }
    }
}

/// The whole text of the selected clip, or the text of the clips to paste together. With `takesPageKeys` it
/// connects the screen's Page Up and Page Down to the view.
private struct ClipTextPreview: NSViewRepresentable {
    let screen: ClipboardScreenModel
    let id: UUID
    let text: String
    let monospaced: Bool
    let takesPageKeys: Bool

    func makeNSView(context: Context) -> ClipPreviewScrollView {
        ClipPreviewScrollView()
    }

    func updateNSView(_ view: ClipPreviewScrollView, context: Context) {
        view.show(id: id, text: text, monospaced: monospaced)
        guard takesPageKeys else { return }
        screen.onScrollPreview = { [weak view] pages in
            view?.scroll(pages: pages)
        }
    }
}

/// One 40pt clip row: kind tile (or a colour swatch), title, place among the clips to paste together and copy
/// time.
private struct ClipRow: View {
    private static let badgePadding: CGFloat = 6
    private static let badgeHeight: CGFloat = 18

    let item: ClipItem
    let title: String
    let selected: Bool
    let pickNumber: Int?
    let pickCount: Int
    let calendar: Calendar

    var body: some View {
        HStack(spacing: Theme.clipRowGap) {
            if let hex = item.colorHex {
                RoundedRectangle(cornerRadius: Theme.iconTileRadius)
                    .fill(Color(hex: hex))
                    .frame(width: Theme.iconTileSize, height: Theme.iconTileSize)
            } else {
                IconTile(icon: .symbol(name: item.typeSymbol, tintHex: item.kind.tintHex))
            }
            Text(title)
                .font(.system(size: Theme.rowTitleFontSize, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let pickNumber {
                Text(String(pickNumber))
                    .font(.system(size: Theme.clipTimeFontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? Theme.accent : Color.white)
                    .padding(.horizontal, Self.badgePadding)
                    .frame(height: Self.badgeHeight)
                    .background(Capsule().fill(selected ? Color.white : Theme.accent))
                    .fixedSize()
                    .accessibilityLabel(ClipboardScreenModel.pickLabel(number: pickNumber, of: pickCount))
            }
            Text(item.timeLabel(calendar: calendar))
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
    }
}

/// The selected image, scaled to fit; decoded once per selected item.
private struct ClipImagePreview: View {
    let id: UUID
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: id) {
            image = url.flatMap { NSImage(contentsOf: $0) }
        }
    }
}
