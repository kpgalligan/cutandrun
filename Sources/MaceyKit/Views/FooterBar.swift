import SwiftUI

/// Footer: accent badge and screen title on the left, Return, Cmd Return, screen shortcut and Cmd K
/// hints on the right. Clicking a hint does the same as its key.
struct FooterBar: View {
    let screenTitle: String
    let primaryTitle: String?
    let alternateTitle: String?
    let shortcuts: [ScreenShortcut]
    var showsActions = true
    var onHint: (FooterHint) -> Void = { _ in }

    var body: some View {
        // Stacks offer their children equal shares, which cuts a short title beside a wide keycap even
        // when the whole row fits. So use the ideal widths if they fit and share the space only if not.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                screenLabel.fixedSize()
                Spacer(minLength: 0)
                hints.fixedSize()
            }
            HStack(spacing: 16) {
                screenLabel
                Spacer(minLength: 0)
                hints
            }
        }
        .font(.system(size: Theme.footerFontSize))
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: Theme.footerHeight)
        .background(Theme.footerFill)
    }

    private var screenLabel: some View {
        HStack(spacing: 8) {
            Text("M")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.accent))
            Text(screenTitle)
        }
    }

    private var hints: some View {
        HStack(spacing: 0) {
            if let primaryTitle {
                hint(.primary, title: primaryTitle, key: "Return", prominent: true)
                separator
            }
            if let alternateTitle {
                hint(.alternate, title: alternateTitle, key: "Cmd Return")
                separator
            }
            ForEach(shortcuts, id: \.self) { shortcut in
                hint(.shortcut(shortcut), title: shortcut.title, key: shortcut.keyLabel)
                separator
            }
            if showsActions {
                hint(.actions, title: "Actions", key: "Cmd K")
            }
        }
        // The outer hints' own padding reaches into the footer's margins.
        .padding(.horizontal, -FooterHintStyle.padding)
    }

    private var separator: some View {
        Rectangle()
            .fill(Theme.panelBorder)
            .frame(width: 1, height: 16)
    }

    private func hint(_ hint: FooterHint, title: String, key: String, prominent: Bool = false) -> some View {
        Button {
            onHint(hint)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .fontWeight(prominent ? .medium : nil)
                    .foregroundStyle(prominent ? Theme.primaryText : Theme.secondaryText)
                Keycap(label: key)
            }
        }
        .buttonStyle(FooterHintStyle())
        // Typing stays in the search field.
        .focusable(false)
    }
}

/// Fills the footer's height, so there is no gap to miss, and lights up under the pointer.
private struct FooterHintStyle: ButtonStyle {
    static let padding: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, FooterHintStyle.padding)
                .frame(height: Theme.footerHeight)
                .background {
                    RoundedRectangle(cornerRadius: Theme.rowRadius)
                        .fill(Theme.chipBorder.opacity(configuration.isPressed ? 0.9 : hovering ? 0.5 : 0))
                        .padding(5)
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct Keycap: View {
    let label: String
    /// Drawn on an accent-filled row.
    var selected = false

    var body: some View {
        Text(label)
            .font(.system(size: Theme.chipFontSize))
            .foregroundStyle(selected ? Theme.selectedSecondaryText : Theme.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .strokeBorder(selected ? Theme.selectedChipBorder : Theme.chipBorder, lineWidth: 1)
            )
            .fixedSize()
    }
}
