import Foundation
import MaceyCore
import Observation

/// Persists `AIPromptLibrary` as JSON, written atomically after every change. Holds the editor's unsaved
/// draft in memory only.
@MainActor
@Observable
public final class AIPromptStore {
    public nonisolated static let defaultURL: URL = AppSupport.directory
        .appendingPathComponent("Prompts", isDirectory: true)
        .appendingPathComponent("prompts.json")

    static let tintHex = "#8a3f9c"

    @ObservationIgnored private let fileURL: URL

    public private(set) var library: AIPromptLibrary
    /// True when the file cannot be read or a newer version wrote it. `library` is then the built-in prompts,
    /// every change fails and the file keeps its bytes.
    public private(set) var isReadOnly: Bool
    /// The editor's unsaved fields; never written to disk.
    @ObservationIgnored public var draft: AIPromptDraft?
    /// Gets `rootResults` after every change.
    @ObservationIgnored public var onChange: (@MainActor ([SearchResult]) -> Void)?

    public init(fileURL: URL = AIPromptStore.defaultURL) {
        self.fileURL = fileURL
        do {
            let saved = try JSONDecoder().decode(AIPromptLibrary.self, from: Data(contentsOf: fileURL))
            isReadOnly = saved.version > AIPromptLibrary.currentVersion
            library = saved.version > AIPromptLibrary.currentVersion ? AIPromptLibrary() : saved
        } catch CocoaError.fileReadNoSuchFile {
            library = AIPromptLibrary()
            // A dangling link is an existing entry, even though its target is missing.
            isReadOnly = (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil
        } catch {
            library = AIPromptLibrary()
            isReadOnly = true
        }
    }

    @discardableResult
    public func save(_ prompt: AIPrompt) -> Bool {
        var candidate = library
        candidate.upsert(prompt)
        return persist(candidate)
    }

    @discardableResult
    public func remove(id: UUID) -> Bool {
        var candidate = library
        guard candidate.remove(id: id) != nil else { return false }
        return persist(candidate)
    }

    /// Adds the built-in prompts that are missing. True without writing when none are.
    @discardableResult
    public func restoreBuiltIns() -> Bool {
        guard !isReadOnly else { return false }
        var candidate = library
        guard candidate.restoreBuiltIns() > 0 else { return true }
        return persist(candidate)
    }

    /// One root search row for each prompt, by name.
    public var rootResults: [SearchResult] {
        library.matches(query: "").map { prompt in
            Self.row(prompt, subtitle: "AI Prompt", actions: [Self.runAction(prompt)])
        }
    }

    static func row(_ prompt: AIPrompt, subtitle: String, actions: [ResultAction]) -> SearchResult {
        SearchResult(
            id: "prompt:\(prompt.id.uuidString)",
            title: prompt.name,
            subtitle: subtitle,
            kind: .command,
            alias: nil,
            icon: .symbol(name: AIPrompt.symbol, tintHex: tintHex),
            actions: actions
        )
    }

    static func runAction(_ prompt: AIPrompt) -> ResultAction {
        ResultAction(
            id: AIPromptCommand.run,
            title: "Run on Selected Text",
            effect: .pushScreen(.aiPromptRun, query: prompt.id.uuidString)
        )
    }

    private func persist(_ candidate: AIPromptLibrary) -> Bool {
        guard !isReadOnly else { return false }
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
        library = candidate
        onChange?(rootResults)
        return true
    }
}
