import SwiftUI

/// Asks for the Anthropic API key. `onSave` returns whether the key was saved.
struct APIKeyCard: View {
    let model: LauncherModel
    let notice: String?
    let wantsFocus: Bool
    let onSave: @MainActor (String) -> Bool
    @State private var keyDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add your Anthropic API key")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            Text("Cut and Run stores it in your Keychain and sends it only to api.anthropic.com.")
                .font(.system(size: Theme.captionFontSize))
                .foregroundStyle(Theme.secondaryText)
            AuxTextField(
                model: model,
                text: keyDraft,
                placeholder: "sk-ant-...",
                secure: true,
                wantsFocus: wantsFocus,
                onChange: { keyDraft = $0 },
                onSubmit: {
                    if onSave(keyDraft) {
                        keyDraft = ""
                    }
                }
            )
            .frame(height: 28)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panelFill))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.chipBorder, lineWidth: 1)
            )
            if let notice {
                Text(notice)
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.calculatorPaddingVertical)
        .padding(.horizontal, Theme.calculatorPaddingHorizontal)
        .background(RoundedRectangle(cornerRadius: Theme.calculatorRadius).fill(Theme.raisedSurface))
        .padding(Theme.calculatorMargin)
    }
}
