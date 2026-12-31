import AppKit
import MaceyCore
import SwiftUI

/// The text field the launcher types into. It sees Command keys pressed anywhere in the panel.
final class LauncherTextField: NSTextField {
    /// Gets every key equivalent first; returns whether it was handled.
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    /// Called after the field takes keyboard focus.
    var onFocus: (() -> Void)?
    var wantsFocus = true

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocus?()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus {
            window?.makeFirstResponder(self)
        }
    }
}

/// Wraps `LauncherTextField`. Key commands go to `LauncherModel` only, never to a screen model.
struct SearchTextField: NSViewRepresentable {
    let model: LauncherModel
    let text: String
    let placeholder: String
    let wantsFocus: Bool
    let screenDepth: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> LauncherTextField {
        let field = LauncherTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isBezeled = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.allowsUndo = true
        field.font = .systemFont(ofSize: Theme.searchFontSize)
        field.textColor = NSColor(hex: "#f2f2f3")
        field.delegate = context.coordinator
        field.stringValue = text
        field.placeholderAttributedString = placeholderString(placeholder)
        field.onKeyEquivalent = { [weak coordinator = context.coordinator] event in
            coordinator?.handleKeyEquivalent(event) ?? false
        }
        field.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.fieldDidTakeFocus()
        }
        field.wantsFocus = wantsFocus
        context.coordinator.wantsFocus = wantsFocus
        context.coordinator.screenDepth = screenDepth
        return field
    }

    func updateNSView(_ field: LauncherTextField, context: Context) {
        context.coordinator.model = model
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
        if field.placeholderAttributedString?.string != placeholder {
            field.placeholderAttributedString = placeholderString(placeholder)
            context.coordinator.placeholderIsStale = !text.isEmpty
        } else if text.isEmpty, context.coordinator.placeholderIsStale {
            field.placeholderAttributedString = nil
            field.placeholderAttributedString = placeholderString(placeholder)
            context.coordinator.placeholderIsStale = false
        }
        field.wantsFocus = wantsFocus
        if wantsFocus, !context.coordinator.wantsFocus || screenDepth != context.coordinator.screenDepth {
            DispatchQueue.main.async { [weak field] in
                guard let field, field.wantsFocus, field.currentEditor() == nil else { return }
                field.window?.makeFirstResponder(field)
            }
        }
        context.coordinator.wantsFocus = wantsFocus
        context.coordinator.screenDepth = screenDepth
    }

    private func placeholderString(_ text: String) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .foregroundColor: NSColor(hex: Theme.placeholderHex),
                .font: NSFont.systemFont(ofSize: Theme.searchFontSize),
            ]
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var model: LauncherModel
        var wantsFocus = false
        var screenDepth = 0
        /// The placeholder changed while the field had text. The field editor then still shows the old one
        /// once the text is gone, until it is set again.
        var placeholderIsStale = false

        init(model: LauncherModel) {
            self.model = model
        }

        /// Cmd K, Cmd Return and the top screen's Cmd-letter shortcuts, pressed with no other modifier.
        /// Caps Lock and the keypad flag do not matter.
        func handleKeyEquivalent(_ event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.shift, .control, .option, .command]) == .command else { return false }
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if key == "k" {
                model.actionsVisible.toggle()
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                if !event.isARepeat { model.performAlternate() }
                return true
            }
            guard key.count == 1, key.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return false }
            return model.performShortcut(key, isRepeat: event.isARepeat)
        }

        /// Tells an editor that its name has the keyboard, and gives focus back to a script's text
        /// argument, as after a click in the search bar.
        func fieldDidTakeFocus() {
            guard !model.actionsVisible else { return }
            if let editor = model.top as? ClipEditorModel { return editor.nameDidTakeFocus() }
            if let editor = model.top as? SnippetEditorModel { return editor.didTakeFocus(.name) }
            if let editor = model.top as? AIPromptEditorModel { return editor.didTakeFocus(.name) }
            guard let script = model.top as? ScriptInputScreenModel,
                  !script.searchFieldHasFocus else { return }
            script.requestArgumentFocus()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.inputText = field.stringValue
            // A script with metadata takes no text here: its arguments have their own fields. The paste
            // prompt, Clear History and a running AI prompt take none either.
            if let id = model.topScreenID, [.scriptInput, .pasteAccess, .clipDeletion, .aiPromptRun].contains(id),
               field.stringValue != model.inputText {
                field.stringValue = model.inputText
            }
        }

        func handleNewline(event: NSEvent?) -> Bool {
            let ignoresRepeats: [ScreenID?] = [
                .scriptInput, .pasteAccess, .clipboardHistory, .clipEditor, .clipDeletion, .aiPrompts, .aiPromptRun,
                .emojiPicker, .pasteAs, .screenshots,
            ]
            if ignoresRepeats.contains(model.topScreenID),
               let event, event.type == .keyDown, event.isARepeat {
                return true
            }
            // Without a Shift Return shortcut it is an ordinary Return.
            if let event, event.type == .keyDown,
               event.modifierFlags.intersection([.shift, .control, .option, .command]) == .shift,
               model.performShortcut(ScreenShortcut.shiftReturn) {
                return true
            }
            model.performPrimary()
            return true
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                model.moveSelection(by: -1)
            case #selector(NSResponder.moveDown(_:)):
                model.moveSelection(by: 1)
            case #selector(NSResponder.moveLeft(_:)):
                return model.moveSelectionSideways(by: -1)
            case #selector(NSResponder.moveRight(_:)):
                return model.moveSelectionSideways(by: 1)
            case #selector(NSResponder.scrollPageUp(_:)):
                return model.scrollPreview(pages: -1)
            case #selector(NSResponder.scrollPageDown(_:)):
                return model.scrollPreview(pages: 1)
            case #selector(NSResponder.insertNewline(_:)):
                return handleNewline(event: NSApp.currentEvent)
            case #selector(NSResponder.cancelOperation(_:)):
                model.escape()
            case #selector(NSResponder.insertTab(_:)):
                model.handleTab()
            case #selector(NSResponder.insertBacktab(_:))
                where model.topScreenID == .directoryBrowser || model.topScreenID == .scriptInput:
                model.handleBackTab()
            default:
                return false
            }
            return true
        }
    }
}

/// The 56pt bar: search glyph, pushed-screen chip (or the Ask AI chip), field and back hint
/// (or the `Tab for AI` hint on the root).
struct SearchBar: View {
    let model: LauncherModel

    var body: some View {
        let pushed = model.stack.count > 1
        let askScreen = model.top as? AskAIScreenModel
        HStack(spacing: 12) {
            if askScreen != nil {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 14, weight: .semibold))
                    Text(model.top.title)
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.leading, 8)
                .padding(.trailing, 10)
                .frame(height: Theme.aiChipHeight)
                .background(RoundedRectangle(cornerRadius: Theme.aiChipRadius).fill(Theme.aiTint))
                .fixedSize()
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
            }
            if pushed, askScreen == nil {
                Text(model.top.title)
                    .font(.system(size: Theme.chipFontSize, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Theme.chipBorder, lineWidth: 1)
                    )
                    .fixedSize()
            }
            SearchTextField(
                model: model,
                text: model.inputText,
                placeholder: model.actionsVisible ? "Search Actions" : model.top.placeholder,
                wantsFocus: searchFieldWantsFocus,
                screenDepth: model.stack.count
            )
                .frame(maxWidth: .infinity)
                .frame(height: 44)
            if pushed || model.actionsVisible || model.previewURL != nil {
                Text(model.escapeHint)
                    .font(.system(size: Theme.chipFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
            } else {
                Text("Tab for AI")
                    .font(.system(size: Theme.chipFontSize))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Theme.chipBorder, lineWidth: 1)
                    )
                    .fixedSize()
            }
        }
        .padding(.horizontal, Theme.searchBarPadding)
        .frame(height: Theme.searchBarHeight)
    }

    private var searchFieldWantsFocus: Bool {
        if model.actionsVisible { return true }
        if let askScreen = model.top as? AskAIScreenModel {
            return askScreen.focus == .question
        }
        if let editor = model.top as? SnippetEditorModel {
            return editor.focus == .name
        }
        if let clipEditor = model.top as? ClipEditorModel {
            return clipEditor.focus == .name
        }
        if let promptEditor = model.top as? AIPromptEditorModel {
            return promptEditor.focus == .name
        }
        if let promptRun = model.top as? AIPromptRunModel {
            return !promptRun.needsAPIKey
        }
        if let script = model.top as? ScriptInputScreenModel {
            return script.searchFieldHasFocus
        }
        return true
    }
}
