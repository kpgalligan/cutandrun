import AppKit
import MaceyCore
import SwiftUI

/// Body of the emoji and symbol picker: the notice row, the grid and the selected entry's details.
struct EmojiView: View {
    let model: LauncherModel
    let screen: EmojiScreenModel

    var body: some View {
        VStack(spacing: 0) {
            if let notice = screen.notice {
                noticeRow(notice)
            }
            grid
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let entry = screen.selectedEntry {
                detailRow(entry)
            }
        }
        .frame(height: Theme.emojiBodyHeight)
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

    // MARK: - Grid

    @ViewBuilder
    private var grid: some View {
        let rows = screen.rows
        if rows.isEmpty {
            Text("No emoji or symbols match.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
                .padding(.vertical, 16)
                .padding(.horizontal, 10)
                .padding(.top, Theme.listPaddingTop)
                .padding(.horizontal, Theme.listPaddingHorizontal)
        } else {
            let selectedIndex = screen.selectedIndex
            let tone = screen.tone
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            rowView(row, selectedIndex: selectedIndex, tone: tone)
                                .id(row.id)
                        }
                    }
                    .padding(.bottom, Theme.listPaddingBottom)
                }
                .scrollIndicators(.automatic)
                // Not on the row or the index: both can stay the same while the selected cell is out of view.
                .onChange(of: screen.scrollRequest, initial: true) {
                    scrollToSelection(proxy)
                }
            }
        }
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard let selected = screen.selectedRowID else { return }
        // The first row of cells brings its header along.
        let isFirst = screen.rows.first { !$0.entries.isEmpty }?.id == selected
        proxy.scrollTo(isFirst ? 0 : selected)
    }

    @ViewBuilder
    private func rowView(_ row: EmojiGridRow, selectedIndex: Int?, tone: EmojiSkinTone?) -> some View {
        if let title = row.title {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.listPaddingHorizontal)
                .frame(height: Theme.sectionHeaderHeight)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(row.entries.enumerated()), id: \.offset) { offset, entry in
                    let index = row.start + offset
                    EmojiCell(entry: entry, tone: tone, selected: index == selectedIndex)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.actionsVisible = false
                            screen.select(index: index)
                            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                                model.performPrimary()
                            }
                        }
                }
            }
            .padding(.horizontal, Theme.emojiGridPadding)
            .frame(height: Theme.emojiCellSize)
        }
    }

    // MARK: - Details

    private func detailRow(_ entry: EmojiEntry) -> some View {
        HStack(spacing: 10) {
            Text(entry.string(tone: screen.tone))
                .font(.system(size: Theme.emojiDetailGlyphSize))
                .foregroundStyle(Theme.primaryText)
                .fixedSize()
            Text(entry.name)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Text(entry.keywords.joined(separator: ", "))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if screen.isPinned(entry) {
                Text("Pinned")
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
            }
        }
        .font(.system(size: Theme.emojiDetailFontSize))
        .padding(.horizontal, 18)
        .frame(height: Theme.emojiDetailHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.divider).frame(height: 1)
        }
    }
}

/// One square cell of the grid.
private struct EmojiCell: View {
    let entry: EmojiEntry
    let tone: EmojiSkinTone?
    let selected: Bool

    var body: some View {
        Text(entry.string(tone: tone))
            .font(.system(size: entry.isSymbol ? Theme.emojiSymbolSize : Theme.emojiGlyphSize))
            .foregroundStyle(Theme.primaryText)
            .lineLimit(1)
            .frame(width: Theme.emojiCellSize, height: Theme.emojiCellSize)
            .background(
                RoundedRectangle(cornerRadius: Theme.rowRadius)
                    .fill(selected ? Theme.accent : Color.clear)
            )
            .accessibilityLabel(entry.name)
    }
}
