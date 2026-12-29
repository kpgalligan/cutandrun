import AppKit
import MaceyCore
import SwiftUI

/// Body of the run screen: why there is no text, or the request to review, or the answer.
struct AIPromptRunView: View {
    let model: LauncherModel
    let screen: AIPromptRunModel

    var body: some View {
        if screen.needsAPIKey {
            APIKeyCard(
                model: model,
                notice: screen.keyNotice,
                wantsFocus: !model.actionsVisible,
                onSave: { screen.saveAPIKey($0) }
            )
        } else if case .blocked(let problem) = screen.phase {
            blocked(problem)
        } else if let preview = screen.preview {
            VStack(spacing: 0) {
                header(preview)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                    .padding(.horizontal, Theme.aiAnswerPaddingHorizontal)
                Rectangle().fill(Theme.divider).frame(height: 1)
                AIPromptText(screen: screen, id: preview.prompt.id, text: shownText(preview))
                    .opacity(isDimmed ? 0.5 : 1)
                    .padding(.vertical, Theme.aiAnswerGap)
                    .padding(.horizontal, Theme.aiAnswerPaddingHorizontal)
                    .frame(height: Theme.aiAnswerHeight)
                if let caption = screen.caption {
                    Rectangle().fill(Theme.divider).frame(height: 1)
                    note(caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .padding(.horizontal, Theme.aiAnswerPaddingHorizontal)
                }
            }
        }
    }

    // MARK: - No text

    private func blocked(_ problem: AIPromptInputProblem) -> some View {
        VStack(spacing: 0) {
            Text(AIPromptRunModel.message(for: problem, app: screen.target?.name))
                .font(.system(size: Theme.aiAnswerFontSize))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Theme.calculatorPaddingVertical)
                .padding(.horizontal, Theme.calculatorPaddingHorizontal)
                .background(RoundedRectangle(cornerRadius: Theme.calculatorRadius).fill(Theme.raisedSurface))
                .padding(Theme.calculatorMargin)
            ResultList(
                sections: [ResultSection(title: "Options", results: screen.options)],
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

    // MARK: - Request and answer

    @ViewBuilder
    private func header(_ preview: AIPromptPreview) -> some View {
        switch screen.phase {
        case .review:
            VStack(alignment: .leading, spacing: 6) {
                row("From", source(preview))
                row("Prompt", preview.prompt.name)
                row("Model", preview.model.name)
                note(
                    "Return sends everything below to Anthropic (api.anthropic.com) with your API key, and Anthropic "
                        + "charges that key. Cut and Run saves none of it."
                )
                if screen.trust == .notAsked {
                    note(
                        "Return also trusts this prompt: later runs send the selected text without showing it "
                            + "first. Cmd Return sends once and keeps reviewing."
                    )
                }
                if let reviewNote = screen.reviewNote {
                    note(reviewNote)
                }
            }
        case .waiting:
            HStack(spacing: 10) {
                notes("Waiting for \(preview.model.name)")
                Spacer(minLength: 0)
                stopButton
            }
        case .streaming:
            HStack(spacing: 10) {
                notes("\(preview.model.name) is answering")
                Spacer(minLength: 0)
                stopButton
            }
        case .failed(let message):
            notes(message)
        case .stopped:
            notes("Stopped. The answer is not complete.")
        case .done:
            notes("Answer from \(preview.model.name)")
        case .blocked:
            EmptyView()
        }
    }

    /// `status`, then what was sent without a review and what became of the trust choice.
    private func notes(_ status: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            note(status)
            if let sentLine = screen.sentLine {
                note(sentLine)
            }
            if let trustNote = screen.trustNote {
                note(trustNote)
            }
        }
    }

    private var stopButton: some View {
        Button("Stop") { screen.perform(command: AIPromptCommand.stop) }
            // Typing stays in the search field.
            .focusable(false)
    }

    private func source(_ preview: AIPromptPreview) -> String {
        let size = AIPromptRunModel.characters(preview.text.count)
        switch preview.source {
        case .selection:
            return "\(screen.target?.name ?? "App"), selected text, \(size)"
        case .clipboard:
            return "Copied text, \(size)"
        case .given:
            return "Text from the menu, \(size)"
        }
    }

    private func shownText(_ preview: AIPromptPreview) -> String {
        switch screen.phase {
        case .review, .waiting: return AIPromptRequest.display(preview.request)
        case .done: return screen.output
        default: return screen.answer
        }
    }

    private var isDimmed: Bool {
        switch screen.phase {
        case .failed, .stopped: return true
        default: return false
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: Theme.aiYouFontSize))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.captionFontSize))
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The scrolling plain text of the request or the answer.
private struct AIPromptText: NSViewRepresentable {
    let screen: AIPromptRunModel
    let id: UUID
    let text: String

    /// Whether the last update showed a growing answer.
    final class Coordinator {
        var wasStreaming = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ClipPreviewScrollView {
        let view = ClipPreviewScrollView()
        view.textView.setAccessibilityLabel("Request or answer")
        return view
    }

    func updateNSView(_ view: ClipPreviewScrollView, context: Context) {
        let offset = view.contentView.bounds.origin
        view.show(id: id, text: text, monospaced: false)
        // New text starts at the top, as the answer does after the request, but a growing answer must not
        // scroll back while it is read.
        let isStreaming = screen.phase == .streaming
        if isStreaming, context.coordinator.wasStreaming, offset.y > 0 {
            view.contentView.scroll(to: offset)
            view.reflectScrolledClipView(view.contentView)
        }
        context.coordinator.wasStreaming = isStreaming
        screen.onScrollPreview = { [weak view] pages in
            view?.scroll(pages: pages)
        }
    }
}
