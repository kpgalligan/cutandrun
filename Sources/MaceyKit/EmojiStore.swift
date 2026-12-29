import Foundation
import MaceyCore
import Observation

/// Persists `EmojiPreferences` as JSON, written atomically after every change.
@MainActor
@Observable
public final class EmojiStore {
    public nonisolated static let defaultURL: URL = AppSupport.directory
        .appendingPathComponent("Emoji", isDirectory: true)
        .appendingPathComponent("emoji.json")

    @ObservationIgnored private let fileURL: URL

    public private(set) var preferences: EmojiPreferences
    /// True when the file cannot be read or a newer version wrote it. `preferences` is then empty, every
    /// change fails and the file keeps its bytes.
    public private(set) var isReadOnly: Bool

    public init(fileURL: URL = EmojiStore.defaultURL) {
        self.fileURL = fileURL
        do {
            let saved = try JSONDecoder().decode(EmojiPreferences.self, from: Data(contentsOf: fileURL))
            isReadOnly = saved.version > EmojiPreferences.currentVersion
            preferences = saved.version > EmojiPreferences.currentVersion ? EmojiPreferences() : saved
        } catch CocoaError.fileReadNoSuchFile {
            preferences = EmojiPreferences()
            // A dangling link is an existing entry, even though its target is missing.
            isReadOnly = (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil
        } catch {
            preferences = EmojiPreferences()
            isReadOnly = true
        }
    }

    /// Like every change, returns false and changes nothing when it cannot be saved.
    @discardableResult
    public func setPinned(_ pinned: Bool, id: String) -> Bool {
        change { $0.setPinned(pinned, id: id) }
    }

    @discardableResult
    public func recordUse(id: String) -> Bool {
        change { $0.recordUse(id: id) }
    }

    @discardableResult
    public func clearRecent() -> Bool {
        change { $0.clearRecent() }
    }

    @discardableResult
    public func setSkinTone(_ tone: EmojiSkinTone?) -> Bool {
        change { $0.skinTone = tone }
    }

    private func change(_ edit: (inout EmojiPreferences) -> Void) -> Bool {
        guard !isReadOnly else { return false }
        var candidate = preferences
        edit(&candidate)
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONEncoder().encode(candidate).write(to: fileURL, options: .atomic)
        } catch {
            return false
        }
        preferences = candidate
        return true
    }
}
