import Foundation
import MaceyCore
import Observation

/// A list screen whose selected item can be pasted or copied.
@MainActor
public protocol PasteSource: AnyObject {
    var target: FrontApp? { get }
    /// Writes the selected item to the clipboard and pastes nothing.
    func copySelection()
    /// As `copySelection()`, without formatting when `plainText` is true.
    func copySelection(plainText: Bool)
    /// What the prompt's Open Accessibility Settings row says happens next.
    var settingsSubtitle: String { get }
}

extension PasteSource {
    public func copySelection(plainText: Bool) {
        copySelection()
    }

    public var settingsSubtitle: String { "Then paste again" }
}

/// `.screenCommand` and `.dismissingCommand` ids the paste prompt handles.
public enum PasteAccessCommand {
    public static let openSettings = "open-settings"
    public static let useCopy = "use-copy"
    public static let cancel = "cancel"
}

/// State of the prompt shown when a paste needs Accessibility: the explanation and three options.
@MainActor
@Observable
public final class PasteAccessScreenModel: ScreenModel {
    static let tintHex = "#a8482a"
    /// The `.pushScreen` query for a paste that was to be plain text.
    public static let plainTextQuery = "plain"

    public let title = "Paste Needs Accessibility"
    public let placeholder = "Choose what to do"
    public let headline: String
    public let message = PasteSettings.accessExplanation
    public let results: [SearchResult]
    public private(set) var selection = 0

    @ObservationIgnored private let source: any PasteSource
    @ObservationIgnored private let permission: any AccessibilityPermission
    @ObservationIgnored private let settings: PasteSettings
    @ObservationIgnored private let plainText: Bool
    @ObservationIgnored private let cancel: @MainActor () -> Void

    public init(
        source: any PasteSource,
        target: FrontApp,
        permission: any AccessibilityPermission,
        settings: PasteSettings,
        plainText: Bool = false,
        cancel: @escaping @MainActor () -> Void
    ) {
        self.source = source
        self.permission = permission
        self.settings = settings
        self.plainText = plainText
        self.cancel = cancel
        headline = "Cut and Run cannot paste into \(target.name)"
        results = [
            Self.option(
                PasteAccessCommand.openSettings,
                title: "Open Accessibility Settings",
                subtitle: source.settingsSubtitle,
                symbol: "gearshape",
                effect: .dismissingCommand(PasteAccessCommand.openSettings)
            ),
            Self.option(
                PasteAccessCommand.useCopy,
                title: "Use Copy to Clipboard",
                subtitle: "Return copies from now on. Change it in Settings.",
                symbol: "clipboard",
                effect: .dismissingCommand(PasteAccessCommand.useCopy)
            ),
            Self.option(
                PasteAccessCommand.cancel,
                title: "Cancel",
                subtitle: "Nothing is copied or pasted",
                symbol: "xmark",
                effect: .screenCommand(PasteAccessCommand.cancel)
            ),
        ]
    }

    /// nil unless `source` is a `PasteSource` with a target.
    public static func make(
        source: (any ScreenModel)?,
        permission: any AccessibilityPermission,
        settings: PasteSettings,
        plainText: Bool = false,
        cancel: @escaping @MainActor () -> Void
    ) -> PasteAccessScreenModel? {
        guard let source = source as? any PasteSource, let target = source.target else { return nil }
        return PasteAccessScreenModel(
            source: source,
            target: target,
            permission: permission,
            settings: settings,
            plainText: plainText,
            cancel: cancel
        )
    }

    /// Always empty: the prompt takes no text.
    public var query: String {
        get { "" }
        set {}
    }

    public var selectedResult: SearchResult? {
        results.indices.contains(selection) ? results[selection] : nil
    }

    public func moveSelection(by delta: Int) {
        selection = min(max(selection + delta, 0), results.count - 1)
    }

    public func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        selection = index
    }

    public func perform(command: String) {
        switch command {
        case PasteAccessCommand.openSettings:
            permission.requestAndOpenSettings()
        case PasteAccessCommand.useCopy:
            settings.copyInstead = true
            source.copySelection(plainText: plainText)
        case PasteAccessCommand.cancel:
            cancel()
        default:
            break
        }
    }

    private static func option(
        _ command: String,
        title: String,
        subtitle: String,
        symbol: String,
        effect: ActionEffect
    ) -> SearchResult {
        SearchResult(
            id: "paste-access:\(command)",
            title: title,
            subtitle: subtitle,
            kind: .command,
            alias: nil,
            icon: .symbol(name: symbol, tintHex: tintHex),
            actions: [ResultAction(id: command, title: title, effect: effect)]
        )
    }
}
