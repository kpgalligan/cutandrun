import AppKit

/// Text another app's menu item handed over, held in memory only.
public struct AIPromptHandoff: Hashable, Sendable {
    /// Exactly as the pasteboard gave it, white space at its ends included.
    public let text: String
    /// `FrontAppProviding.current` when the call arrived. macOS does not name the app the text came from, so
    /// this can be another one.
    public let target: FrontApp?

    /// nil when `text` is only white space and newlines.
    public init?(text: String, target: FrontApp?) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.text = text
        self.target = target
    }
}

/// Receives the "AI Prompts in Cut and Run…" item of other apps' menus, the `NSServices` entry in
/// `App/Info.plist`. Reads only the plain text of the pasteboard it is given and writes nothing.
@MainActor
public final class AIPromptServiceProvider: NSObject {
    /// `NSMessage` in `App/Info.plist`.
    public static let message = "runAIPrompts"
    /// `NSMenuItem` > `default` in `App/Info.plist`.
    public static let menuTitle = "AI Prompts in Cut and Run\u{2026}"
    public static let noTextError = "No text was selected."

    private let frontApps: any FrontAppProviding
    private let open: @MainActor (AIPromptHandoff?) -> Void

    /// `open` gets nil when the call brought no text. The other app waits until it returns.
    public init(frontApps: any FrontAppProviding, open: @escaping @MainActor (AIPromptHandoff?) -> Void) {
        self.frontApps = frontApps
        self.open = open
    }

    @objc(runAIPrompts:userData:error:)
    public func runAIPrompts(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let handoff = pasteboard.string(forType: .string).flatMap {
            AIPromptHandoff(text: $0, target: frontApps.current)
        }
        if handoff == nil {
            error.pointee = Self.noTextError as NSString
        }
        open(handoff)
    }
}
