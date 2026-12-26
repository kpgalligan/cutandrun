import MaceyCore
import SwiftUI

struct ScriptListView: View {
    let model: LauncherModel
    let screen: ScriptListScreenModel

    var body: some View {
        if let status = screen.status {
            Text(status)
                .foregroundStyle(Theme.secondaryText)
                .padding()
        } else {
            ResultList(
                sections: [ResultSection(title: "Local Scripts", results: screen.results)],
                selection: screen.selection,
                onSelect: { index in
                    model.actionsVisible = false
                    screen.select(index)
                },
                onActivate: { index in
                    guard model.top === screen, screen.results.indices.contains(index) else { return }
                    model.actionsVisible = false
                    screen.select(index)
                    model.performPrimary()
                }
            )
        }
    }
}

struct ScriptInputView: View {
    let model: LauncherModel
    let screen: ScriptInputScreenModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let entry = screen.entry {
                Text(entry.url.path)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } else {
                Text("This script is unavailable. Go back and choose a current script.")
            }
            if !screen.arguments.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(screen.arguments.enumerated()), id: \.offset) { index, argument in
                        ScriptArgumentRow(model: model, screen: screen, argument: argument, index: index)
                    }
                }
                Text(argumentHint)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if screen.isRunning {
                ScriptRunningRow(background: screen.runsInBackground)
            } else if let error = screen.errorMessage {
                Text(error)
                    .foregroundStyle(.orange)
                    .lineLimit(4)
            } else if screen.isConfirming {
                Text("Press Return again to run, or Esc to go back.").bold()
            } else if let output = screen.output {
                Text(output.end.summary).bold()
            } else if screen.entry != nil, screen.arguments.isEmpty {
                Text("Press Return to run this script.")
            }
            if let mode = screen.metadata?.mode {
                if let text = screen.resultText {
                    if mode == .fullOutput {
                        outputScroll { outputText(text) }
                    } else {
                        Text(text.isEmpty ? "No output" : text)
                            .font(.system(size: 14, design: .monospaced))
                            .lineLimit(4)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                        truncationNotice
                    }
                }
            } else if let input = screen.submittedInput {
                outputScroll {
                    Text(input.isEmpty ? "Empty argument" : "Argument  \(input)")
                        .foregroundStyle(Theme.secondaryText)
                    if let text = screen.resultText { outputText(text) }
                }
            }
        }
        .foregroundStyle(Theme.primaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private var argumentHint: String {
        screen.arguments.count > 1
            ? "Press Tab to move between arguments and Return to run this script."
            : "Press Return to run this script."
    }

    private func outputScroll(@ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10, content: content)
                .font(.system(size: 14, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(height: 220)
    }

    @ViewBuilder
    private func outputText(_ text: String) -> some View {
        Text(text.isEmpty ? "No output" : text)
        truncationNotice
    }

    @ViewBuilder
    private var truncationNotice: some View {
        if screen.output?.truncated == true {
            Text("Output truncated after 65,536 bytes.")
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

struct ScriptRunningRow: View {
    let background: Bool

    var body: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(
                background
                    ? "Running… Press Esc to stop. It keeps running if the panel hides."
                    : "Running… Press Esc to cancel."
            )
            .lineLimit(1)
        }
    }
}

/// One argument: a text field, or a dropdown that Up and Down change while it has focus.
private struct ScriptArgumentRow: View {
    let model: LauncherModel
    let screen: ScriptInputScreenModel
    let argument: ScriptArgument
    let index: Int

    var body: some View {
        let focused = screen.focusedArgument == index
        Group {
            if argument.kind == .dropdown {
                HStack(spacing: 10) {
                    Text(argument.placeholder)
                        .foregroundStyle(Theme.secondaryText)
                    Text(argument.choices[screen.choiceIndexes[index]].title)
                    Spacer(minLength: 0)
                    if focused {
                        Text("Up/Down to change")
                            .font(.system(size: Theme.chipFontSize))
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize()
                    }
                }
                .lineLimit(1)
                .contentShape(Rectangle())
                .onTapGesture { screen.focus(index) }
            } else {
                AuxTextField(
                    model: model,
                    text: screen.texts[index],
                    placeholder: argument.placeholder,
                    secure: argument.kind == .password,
                    wantsFocus: !model.actionsVisible && focused,
                    focusToken: screen.focusRequest,
                    onFocus: { screen.focus(index) },
                    onChange: { screen.setText($0, at: index) },
                    onSubmit: { model.performPrimary() }
                )
                .frame(height: 24)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowRadius)
                .strokeBorder(focused ? Theme.accent : Theme.chipBorder, lineWidth: 1)
        )
    }
}
