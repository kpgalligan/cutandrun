import SwiftUI

/// Body of the clip editor: the notice row, then the text editor and a hint, or what renaming does for a
/// clip whose content cannot be edited. The name is typed in the search field.
struct ClipEditorView: View {
    let model: LauncherModel
    let editor: ClipEditorModel

    var body: some View {
        VStack(spacing: 0) {
            if let notice = editor.notice {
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
            }
            if editor.editsText {
                textEditor
                    .frame(maxHeight: .infinity)
            } else {
                Text("The content stays as it was copied. An empty name removes the name.")
                    .font(.system(size: Theme.captionFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.snippetPreviewPadding)
            }
        }
        .frame(height: editor.editsText ? Theme.snippetBodyHeight : nil)
    }

    private var textEditor: some View {
        VStack(spacing: 0) {
            SnippetBodyEditor(
                model: model,
                text: editor.text,
                wantsFocus: !model.actionsVisible && editor.focus == .text,
                onChange: { editor.text = $0 },
                onFocus: { editor.textDidTakeFocus() }
            )
            .padding(.vertical, Theme.snippetBoxPaddingVertical)
            .padding(.horizontal, Theme.snippetBoxPaddingHorizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.snippetBoxRadius).fill(Theme.raisedSurface))
            .clipShape(RoundedRectangle(cornerRadius: Theme.snippetBoxRadius))
            .padding(.top, editor.notice == nil ? Theme.snippetPreviewPadding : 0)
            .padding(.horizontal, Theme.snippetPreviewPadding)
            VStack(spacing: 0) {
                caption(
                    "Return adds a line in the text, Cmd S saves, Cmd Return saves and \(editor.usesPaste ? "pastes" : "copies"), "
                        + "Tab moves between name and text."
                )
                if editor.hasFormatting {
                    caption("Changing the text removes its formatting.")
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, Theme.snippetPreviewPadding)
            .padding(.bottom, 12)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.snippetCaptionFontSize))
            .foregroundStyle(Theme.secondaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Theme.snippetCaptionHeight)
    }
}
