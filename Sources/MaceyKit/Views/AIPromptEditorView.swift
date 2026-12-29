import SwiftUI

/// Body of the prompt editor: the problem row, the instruction and a hint. The name is typed in the search
/// field.
struct AIPromptEditorView: View {
    let model: LauncherModel
    let editor: AIPromptEditorModel

    var body: some View {
        VStack(spacing: 0) {
            if let problem = editor.problem {
                AIPromptNotice(text: problem)
            }
            SnippetBodyEditor(
                model: model,
                text: editor.instruction,
                wantsFocus: !model.actionsVisible && editor.focus == .instruction,
                onChange: { editor.instruction = $0 },
                onFocus: { editor.didTakeFocus(.instruction) }
            )
            .padding(.vertical, Theme.snippetBoxPaddingVertical)
            .padding(.horizontal, Theme.snippetBoxPaddingHorizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.snippetBoxRadius).fill(Theme.raisedSurface))
            .clipShape(RoundedRectangle(cornerRadius: Theme.snippetBoxRadius))
            .padding(.top, editor.problem == nil ? Theme.snippetPreviewPadding : 0)
            .padding(.horizontal, Theme.snippetPreviewPadding)
            Text("Say what to do with the text. Tab moves between name and instruction, Return adds a line, Cmd S saves.")
                .font(.system(size: Theme.snippetCaptionFontSize))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Theme.snippetCaptionHeight)
                .padding(.top, 8)
                .padding(.horizontal, Theme.snippetPreviewPadding)
                .padding(.bottom, 12)
        }
        .frame(height: Theme.snippetBodyHeight)
    }
}
