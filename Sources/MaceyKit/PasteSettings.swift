import Foundation
import MaceyCore
import Observation

/// Whether Return copies instead of pasting and whether it drops formatting, and how Paste Sequentially
/// pastes, kept in `UserDefaults`, and the texts that explain it.
@MainActor
@Observable
public final class PasteSettings {
    public static let copyInsteadKey = "paste.copyInstead"
    public static let plainTextKey = "paste.plainText"
    public static let sequenceLineBreakKey = "paste.sequenceLineBreak"
    /// Holds seconds.
    public static let sequenceTimeoutKey = "paste.sequenceTimeout"
    public static let accessExplanation = "Pasting into another app needs the Accessibility permission, and macOS "
        + "reports that Cut and Run does not have it. Turn on Cut and Run in System Settings > Privacy & Security > "
        + "Accessibility. If it already looks on there, remove it from the list with the minus button and add it again."
    public static let copyNotice = "Return copies instead of pasting. Change this in Settings > General > Paste."

    @ObservationIgnored private let defaults: UserDefaults
    private var storedCopyInstead: Bool
    private var storedPlainText: Bool
    private var storedSequenceLineBreak: Bool
    private var storedSequenceTimeout: PasteSequenceTimeout

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        storedCopyInstead = defaults.bool(forKey: Self.copyInsteadKey)
        storedPlainText = defaults.bool(forKey: Self.plainTextKey)
        storedSequenceLineBreak = defaults.bool(forKey: Self.sequenceLineBreakKey)
        storedSequenceTimeout = PasteSequenceTimeout(rawValue: defaults.integer(forKey: Self.sequenceTimeoutKey))
            ?? .default
    }

    /// Return copies instead of pasting. Off by default. Only the user changes it.
    public var copyInstead: Bool {
        get { storedCopyInstead }
        set {
            storedCopyInstead = newValue
            defaults.set(newValue, forKey: Self.copyInsteadKey)
        }
    }

    /// Return pastes or copies clipboard text without its formatting. Off by default.
    public var plainText: Bool {
        get { storedPlainText }
        set {
            storedPlainText = newValue
            defaults.set(newValue, forKey: Self.plainTextKey)
        }
    }

    /// Paste Sequentially ends each text with a line break and pastes it as plain text. Off by default.
    public var sequenceLineBreak: Bool {
        get { storedSequenceLineBreak }
        set {
            storedSequenceLineBreak = newValue
            defaults.set(newValue, forKey: Self.sequenceLineBreakKey)
        }
    }

    /// How long without a sequential paste before the walk starts again. `.default` when unset or unknown.
    public var sequenceTimeout: PasteSequenceTimeout {
        get { storedSequenceTimeout }
        set {
            storedSequenceTimeout = newValue
            defaults.set(newValue.rawValue, forKey: Self.sequenceTimeoutKey)
        }
    }
}
