import CoreGraphics
import Foundation

/// Waits until Control, Option and Shift are up. macOS can add the modifiers held on the keyboard to the
/// events an app posts, whatever flags it sets on them. A Cmd V posted during a hotkey such as
/// Ctrl Opt Shift V can then reach the app as Ctrl Opt Shift Cmd V, which pastes nothing.
@MainActor
struct HeldModifiers {
    static let interval: Duration = .milliseconds(10)
    private static let blocking: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]

    /// The modifiers down on the keyboard. The session's state can also hold ones an app posted.
    var flags: @MainActor () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) }
    var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Returns true once none is held, false when one still is after about `limit`.
    func released(within limit: Duration) async -> Bool {
        var waited: Duration = .zero
        while !flags().isDisjoint(with: Self.blocking) {
            guard waited < limit else { return false }
            await sleep(Self.interval)
            waited += Self.interval
        }
        return true
    }
}
