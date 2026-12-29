import MaceyCore
import SwiftUI

/// Body of the AI Prompts screen: the given text's row, the notice row, then the prompts.
struct AIPromptsView: View {
    let model: LauncherModel
    let screen: AIPromptsScreenModel

    var body: some View {
        let results = screen.results
        VStack(spacing: 0) {
            if let givenLine = screen.givenLine {
                AIPromptNotice(text: givenLine, symbol: "text.quote", lineLimit: 2)
            }
            if let notice = screen.notice {
                AIPromptNotice(text: notice)
            }
            if results.isEmpty {
                Text(
                    screen.store.library.prompts.isEmpty
                        ? "No prompts yet. Press Cmd N to create one."
                        : "No prompts match. Press Cmd N to create one."
                )
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 22)
                .padding(.horizontal, 18)
            } else {
                ResultList(
                    sections: [ResultSection(title: "Prompts", results: results)],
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
    }
}

/// A row that says why something is off or did not work, or what the given text is.
struct AIPromptNotice: View {
    let text: String
    var symbol = "exclamationmark.circle"
    var lineLimit = 1

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12))
            Text(text)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: Theme.aiNoticeFontSize))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 18)
        .frame(height: Theme.clipNoticeHeight)
    }
}
