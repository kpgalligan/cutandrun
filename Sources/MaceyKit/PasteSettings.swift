import Foundation
import Observation

/// Whether Return copies instead of pasting, kept in `UserDefaults`, and the texts that explain it.
@MainActor
@Observable
public final class PasteSettings {
    public static let copyInsteadKey = "paste.copyInstead"
    public static let accessExplanation = "Pasting into another app needs the Accessibility permission, and macOS "
        + "reports that Cut and Run does not have it. Turn on Cut and Run in System Settings > Privacy & Security > "
        + "Accessibility. If it already looks on there, remove it from the list with the minus button and add it again."
    public static let copyNotice = "Return copies instead of pasting. Change this in Settings > General > Paste."

    @ObservationIgnored private let defaults: UserDefaults
    private var storedCopyInstead: Bool

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        storedCopyInstead = defaults.bool(forKey: Self.copyInsteadKey)
    }

    /// Return copies instead of pasting. Off by default. Only the user changes it.
    public var copyInstead: Bool {
        get { storedCopyInstead }
        set {
            storedCopyInstead = newValue
            defaults.set(newValue, forKey: Self.copyInsteadKey)
        }
    }
}
