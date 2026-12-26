import AppKit
import SwiftUI

/// A plain or secure single-line field for the Ask AI screen (follow-up, API key). Arrow keys,
/// Esc and Tab go to `LauncherModel`; Return runs the open action list, else `onSubmit`.
struct AuxTextField: NSViewRepresentable {
    let model: LauncherModel
    let text: String
    let placeholder: String
    var secure = false
    var fontSize: CGFloat = Theme.aiFollowUpFontSize
    let wantsFocus: Bool
    /// A change asks for focus again while `wantsFocus` stays true.
    var focusToken = 0
    /// Called when the field gains keyboard focus without having been given it through `wantsFocus`, as on a click.
    var onFocus: (@MainActor () -> Void)?
    let onChange: @MainActor (String) -> Void
    let onSubmit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, onChange: onChange, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = secure ? AuxSecureField() : AuxPlainField()
        (field as? any FocusReportingField)?.onFocus = onFocus
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isBezeled = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = .systemFont(ofSize: fontSize)
        field.textColor = NSColor(hex: "#f2f2f3")
        field.delegate = context.coordinator
        field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(hex: Theme.placeholderHex),
                .font: NSFont.systemFont(ofSize: fontSize),
            ]
        )
        context.coordinator.wantsFocus = wantsFocus
        context.coordinator.focusToken = focusToken
        if wantsFocus {
            model.focusAuxiliaryEditor(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.model = model
        context.coordinator.onChange = onChange
        context.coordinator.onSubmit = onSubmit
        (field as? any FocusReportingField)?.onFocus = onFocus
        if field.stringValue != text {
            field.stringValue = text
        }
        if wantsFocus, !context.coordinator.wantsFocus || focusToken != context.coordinator.focusToken {
            model.focusAuxiliaryEditor(field)
        }
        context.coordinator.wantsFocus = wantsFocus
        context.coordinator.focusToken = focusToken
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var model: LauncherModel
        var onChange: @MainActor (String) -> Void
        var onSubmit: @MainActor () -> Void
        var wantsFocus = false
        var focusToken = 0

        init(model: LauncherModel, onChange: @escaping @MainActor (String) -> Void, onSubmit: @escaping @MainActor () -> Void) {
            self.model = model
            self.onChange = onChange
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            onChange(field.stringValue)
        }

        func handleNewline(event: NSEvent?) -> Bool {
            if model.topScreenID == .scriptInput, let event, event.type == .keyDown, event.isARepeat {
                return true
            }
            if model.actionsVisible {
                model.performPrimary()
            } else {
                onSubmit()
            }
            return true
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                model.moveSelection(by: -1)
            case #selector(NSResponder.moveDown(_:)):
                model.moveSelection(by: 1)
            case #selector(NSResponder.cancelOperation(_:)):
                model.escape()
            case #selector(NSResponder.insertTab(_:)):
                model.handleTab()
            case #selector(NSResponder.insertNewline(_:)):
                return handleNewline(event: NSApp.currentEvent)
            case #selector(NSResponder.insertBacktab(_:)) where model.topScreenID == .scriptInput:
                model.handleBackTab()
            default:
                return false
            }
            return true
        }
    }
}

@MainActor
private protocol FocusReportingField: NSTextField {
    var onFocus: (@MainActor () -> Void)? { get set }
}

private final class AuxPlainField: NSTextField, FocusReportingField {
    var onFocus: (@MainActor () -> Void)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocus?()
        return true
    }
}

private final class AuxSecureField: NSSecureTextField, FocusReportingField {
    var onFocus: (@MainActor () -> Void)?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocus?()
        return true
    }
}

extension LauncherModel {
    /// A pending focus request can run after Cmd K has moved input to Search Actions.
    func focusAuxiliaryEditor(_ editor: NSView) {
        DispatchQueue.main.async { [weak self, weak editor] in
            guard let self, !self.actionsVisible, let editor else { return }
            // Focusing a field again selects its text, so the next key would replace what was typed.
            if let field = editor as? NSTextField, field.currentEditor() != nil { return }
            // This request came from the screen, which may have moved on since: reporting it would move it back.
            let reporting = editor as? any FocusReportingField
            let onFocus = reporting?.onFocus
            reporting?.onFocus = nil
            editor.window?.makeFirstResponder(editor)
            reporting?.onFocus = onFocus
        }
    }
}
