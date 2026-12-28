import MaceyCore
import SwiftUI

/// Body of the Clear History screen: what is asked or was done, then the options.
struct ClipDeletionView: View {
    let model: LauncherModel
    let screen: ClipDeletionScreenModel

    var body: some View {
        VStack(spacing: 0) {
            card
            ResultList(
                sections: [ResultSection(title: "Options", results: screen.results)],
                selection: screen.selection,
                onSelect: { index in
                    model.actionsVisible = false
                    screen.select(index)
                },
                onActivate: { index in
                    model.actionsVisible = false
                    screen.select(index)
                    model.performPrimary()
                }
            )
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(screen.headline)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(screen.lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.calculatorPaddingVertical)
        .padding(.horizontal, Theme.calculatorPaddingHorizontal)
        .background(RoundedRectangle(cornerRadius: Theme.calculatorRadius).fill(Theme.raisedSurface))
        .padding(Theme.calculatorMargin)
    }
}
