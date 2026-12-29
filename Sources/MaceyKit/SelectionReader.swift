import ApplicationServices
import Foundation

public enum SelectionReadFailure: Error, Hashable, Sendable {
    case noFocus
    case secureField
    case unsupported
    case empty
    case noAnswer
}

/// Whether the app says its selected text can be replaced. `.unknown` is treated as `.editable`.
public enum SelectionEditability: Hashable, Sendable {
    case editable
    case readOnly
    case unknown
}

public struct SelectedText: Hashable, Sendable {
    /// Exactly as the app gave it, white space at its ends included.
    public let text: String
    public let editability: SelectionEditability

    public init(text: String, editability: SelectionEditability) {
        self.text = text
        self.editability = editability
    }
}

/// Reads the text selected in another app.
@MainActor
public protocol SelectionReading: AnyObject {
    func selection(in app: FrontApp) -> Result<SelectedText, SelectionReadFailure>
}

/// The time one read may still take, shared by all its Accessibility calls.
struct SelectionDeadline {
    static let minimum: TimeInterval = 0.05

    private let end: TimeInterval

    init(budget: TimeInterval, start: TimeInterval) {
        end = start + budget
    }

    /// The timeout for a call made at `uptime`, nil when less than `minimum` is left. Never 0, which
    /// would restore the system's default timeout.
    func timeout(at uptime: TimeInterval) -> Float? {
        let left = end - uptime
        return left < Self.minimum ? nil : Float(left)
    }
}

/// Reads the selection through Accessibility. It posts no key and changes nothing in the other app.
@MainActor
public final class SystemSelectionReader: SelectionReading {
    /// The longest one read blocks the main actor, in seconds.
    public static let budget: TimeInterval = 1

    private static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))

    public init() {}

    public func selection(in app: FrontApp) -> Result<SelectedText, SelectionReadFailure> {
        let deadline = SelectionDeadline(budget: Self.budget, start: ProcessInfo.processInfo.systemUptime)

        let application = AXUIElementCreateApplication(app.pid)
        let focused = Self.copy(kAXFocusedUIElementAttribute, of: application, within: deadline)
        if focused.error == .cannotComplete { return .failure(.noAnswer) }
        guard focused.error == .success, let value = focused.value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return .failure(.noFocus) }
        let element = unsafeDowncast(value, to: AXUIElement.self)

        let subrole = Self.copy(kAXSubroleAttribute, of: element, within: deadline)
        if subrole.error == .cannotComplete { return .failure(.noAnswer) }
        if subrole.value as? String == kAXSecureTextFieldSubrole { return .failure(.secureField) }
        // Without a clear answer it may be a password field.
        guard Self.rulesOutSecureField(subrole.error) else { return .failure(.unsupported) }

        let selected = Self.copy(kAXSelectedTextAttribute, of: element, within: deadline)
        if selected.error == .cannotComplete { return .failure(.noAnswer) }
        guard selected.error == .success, let text = selected.value as? String else { return .failure(.unsupported) }
        guard !text.trimmingCharacters(in: Self.blank).isEmpty else { return .failure(.empty) }

        return .success(SelectedText(text: text, editability: Self.editability(of: element, within: deadline)))
    }

    /// Whether a read of the subrole that ended with `error`, and did not name a secure field, shows there is none.
    nonisolated static func rulesOutSecureField(_ error: AXError) -> Bool {
        error == .success || error == .noValue || error == .attributeUnsupported
    }

    private static func editability(of element: AXUIElement, within deadline: SelectionDeadline) -> SelectionEditability {
        var settable: DarwinBoolean = false
        guard setTimeout(of: element, within: deadline),
              AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success
        else { return .unknown }
        return settable.boolValue ? .editable : .readOnly
    }

    /// `.cannotComplete`, as for an app that does not answer, when no time is left for the call.
    private static func copy(
        _ attribute: String, of element: AXUIElement, within deadline: SelectionDeadline
    ) -> (error: AXError, value: CFTypeRef?) {
        guard setTimeout(of: element, within: deadline) else { return (.cannotComplete, nil) }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (error, value)
    }

    /// Returns false when no time is left, and the call must then not be made.
    private static func setTimeout(of element: AXUIElement, within deadline: SelectionDeadline) -> Bool {
        guard let timeout = deadline.timeout(at: ProcessInfo.processInfo.systemUptime) else { return false }
        return AXUIElementSetMessagingTimeout(element, timeout) == .success
    }
}
