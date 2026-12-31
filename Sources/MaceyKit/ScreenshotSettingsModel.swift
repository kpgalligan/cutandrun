import Foundation
import MaceyCore
import Observation

/// What the search of the screenshot folder is doing, for the card on the screen and for Settings.
public struct ScreenshotStateWords: Equatable, Sendable {
    public var title: String
    public var detail: String

    /// `folder` as it is shown, with "~" for the home folder.
    static func name(of folder: URL?) -> String {
        folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "the screenshot folder"
    }
}

extension ScreenshotStatus {
    /// The only source of the words for a status. `folder` is `ScreenshotStore.folder`.
    public func words(folder: URL?) -> ScreenshotStateWords {
        let name = ScreenshotStateWords.name(of: folder)
        switch self {
        case .off:
            return ScreenshotStateWords(
                title: "Searching screenshots is off",
                detail: "When it is on, Cut and Run reads the text and QR codes in the screenshots macOS saves, on this "
                    + "Mac only, so you can find one by a word in it and paste, open or show it. You turn it on in "
                    + "Settings > Screenshots, where macOS may ask for access to the folder."
            )
        case .looking:
            return ScreenshotStateWords(
                title: "Looking in \(name)…",
                detail: "If macOS asks whether Cut and Run may access this folder, choose Allow."
            )
        case .ready:
            return ScreenshotStateWords(title: "Searching \(name)", detail: "")
        case .denied:
            return ScreenshotStateWords(
                title: "macOS does not let Cut and Run read \(name)",
                detail: "macOS asks only once. To allow it, open System Settings > Privacy & Security > Files & Folders "
                    + "and turn on this folder under Cut and Run. Then come back to Settings > Screenshots in Cut and "
                    + "Run: it looks again on its own."
            )
        case .folderMissing:
            return ScreenshotStateWords(
                title: "Cut and Run cannot find the folder \(name)",
                detail: "It may have been moved, renamed or deleted, or its disk is not connected. If the folder is "
                    + "there, macOS may be blocking Cut and Run: check System Settings > Privacy & Security > Files & "
                    + "Folders. Then choose Look Again."
            )
        case .unreadable:
            return ScreenshotStateWords(
                title: "Cut and Run cannot read \(name)",
                detail: "Check that it is a folder you may read, then choose Look Again."
            )
        case .moved(let new):
            let newName = ScreenshotStateWords.name(of: new)
            return ScreenshotStateWords(
                title: "macOS now saves screenshots to \(newName)",
                detail: "Cut and Run was allowed to search \(name) and has stopped looking there. Choose Search "
                    + "\(newName) in Settings > Screenshots to switch. macOS may ask for access to it."
            )
        case .waitsForSettings:
            return ScreenshotStateWords(
                title: "Cut and Run has not read \(name) yet",
                detail: "It looks in a folder for the first time only from Settings > Screenshots, because macOS may ask "
                    + "for access to it there. Choose Look Again in Settings > Screenshots."
            )
        case .indexUnreadable:
            return ScreenshotStateWords(
                title: "The screenshot index cannot be read",
                detail: "The file is damaged or was written by a newer Cut and Run, so nothing is searched and the file "
                    + "is left as it is. Turn searching off to delete it, then on again to build a new one."
            )
        }
    }
}

/// What the user can do in Settings about a status.
public enum ScreenshotRemedy: Hashable, Sendable {
    case lookAgain
    case openFilesAndFolders
    /// Search the folder macOS saves screenshots to now.
    case follow(URL)
}

/// State of the Screenshots tab in Settings. It is the only caller of what may make macOS ask about the screenshot
/// folder.
@MainActor
@Observable
public final class ScreenshotSettingsModel {
    public static let filesAndFoldersURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    )!

    @ObservationIgnored private let scanner: ScreenshotScanner
    @ObservationIgnored private let openFilesAndFolders: @MainActor () -> Void
    private let store: ScreenshotStore

    /// What turning the search off did.
    public private(set) var notice: String?
    /// Whether a look this model asked for has not ended yet.
    public private(set) var isLooking = false
    @ObservationIgnored private var looks = 0

    public init(scanner: ScreenshotScanner, openFilesAndFolders: @escaping @MainActor () -> Void = {}) {
        self.scanner = scanner
        self.openFilesAndFolders = openFilesAndFolders
        store = scanner.store
    }

    public var isEnabled: Bool { store.isEnabled }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != store.isEnabled else { return }
        if enabled {
            notice = nil
            scanner.turnOn()
        } else {
            notice = scanner.turnOff()
                ? "Searching is off and the index was deleted."
                : "The index could not be deleted, so searching stays on. Check the Cut and Run folder in Application "
                    + "Support, then try again."
        }
    }

    /// nil while off. While a look runs, the words that say macOS may be asking.
    public var words: ScreenshotStateWords? {
        guard store.isEnabled else { return nil }
        let status = isLooking && store.status != .ready ? .looking : store.status
        return status.words(folder: store.folder)
    }

    public var remedies: [ScreenshotRemedy] {
        switch store.status {
        case .ready, .unreadable, .waitsForSettings: return [.lookAgain]
        case .denied, .folderMissing: return [.openFilesAndFolders, .lookAgain]
        case .moved(let folder): return [.follow(folder)]
        case .off, .looking, .indexUnreadable: return []
        }
    }

    public func title(of remedy: ScreenshotRemedy) -> String {
        switch remedy {
        case .lookAgain: return "Look Again"
        case .openFilesAndFolders: return "Open Files & Folders"
        case .follow(let folder): return "Search \(ScreenshotStateWords.name(of: folder))"
        }
    }

    public func perform(_ remedy: ScreenshotRemedy) {
        switch remedy {
        case .lookAgain: look()
        case .openFilesAndFolders: openFilesAndFolders()
        case .follow: scanner.follow()
        }
    }

    /// The facts below the state. Empty while off.
    public var details: [ClipDetail] {
        guard store.isEnabled else { return [] }
        var details = [ClipDetail(label: "Folder", value: ScreenshotStateWords.name(of: store.folder))]
        if store.status == .ready { details += countDetails }
        details.append(ClipDetail(
            label: "Space used",
            value: store.savedBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                ?? "Nothing saved yet"
        ))
        if store.saveFailed {
            details.append(ClipDetail(
                label: "Not saved", value: "The index could not be saved. It is tried again at the next change."
            ))
        }
        return details
    }

    /// Call when the window becomes key or the tab is chosen: the user may come back from System Settings.
    public func reload() {
        notice = nil
        switch store.status {
        case .denied, .folderMissing, .unreadable, .moved, .waitsForSettings: look()
        case .off, .looking, .ready, .indexUnreadable: break
        }
    }

    // MARK: - Private

    private func look() {
        looks += 1
        let look = looks
        isLooking = true
        scanner.lookFromSettings()
        Task {
            await scanner.settled()
            if look == looks { isLooking = false }
        }
    }

    private var countDetails: [ClipDetail] {
        let counts = store.index.counts
        func number(_ count: Int) -> String { AIPromptRunModel.grouped(count) }
        var details = [
            ClipDetail(label: "Screenshots found", value: number(counts.found)),
            ClipDetail(label: "Read", value: number(counts.read - counts.unreadable - counts.overLimit)),
        ]
        if counts.waiting > 0 {
            let reason: String
            switch store.readWait?.reason {
            case .launchDelay: reason = ", from a minute after launch"
            case .battery: reason = ", older ones wait: this Mac is on battery"
            case .lowPowerMode: reason = ", older ones wait: Low Power Mode is on"
            case nil: reason = ""
            }
            details.append(ClipDetail(label: "Waiting to be read", value: number(counts.waiting) + reason))
        }
        if counts.unreadable > 0 {
            details.append(ClipDetail(label: "Text or codes could not be read", value: number(counts.unreadable)))
        }
        if counts.overLimit > 0 {
            details.append(ClipDetail(label: "Found by name only", value: number(counts.overLimit)))
        }
        if store.leftOut > 0 {
            details.append(ClipDetail(
                label: "Left out",
                value: "\(number(store.leftOut)) older than the newest \(number(ScreenshotIndex.maxEntries))"
            ))
        }
        if store.placeholders > 0 {
            details.append(ClipDetail(
                label: "Only in the cloud",
                value: store.placeholders == 1 ? "1 image, left out" : "\(number(store.placeholders)) images, left out"
            ))
        }
        return details
    }
}
