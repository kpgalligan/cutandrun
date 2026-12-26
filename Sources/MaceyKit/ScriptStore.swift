import Darwin
import Foundation
import MaceyCore
import Observation

struct ScriptEntry: Hashable, Sendable {
    static let defaultIcon = IconSpec.symbol(name: "terminal", tintHex: CommandCatalog.scriptCommands.tintHex)

    let url: URL
    /// nil for a plain `.sh` file, which takes one free-text argument.
    let metadata: ScriptMetadata?
    let interpreter: ScriptInterpreter
    let icon: IconSpec

    init(
        url: URL,
        metadata: ScriptMetadata? = nil,
        interpreter: ScriptInterpreter = .shell,
        icon: IconSpec = ScriptEntry.defaultIcon
    ) {
        self.url = url
        self.metadata = metadata
        self.interpreter = interpreter
        self.icon = icon
    }

    var id: String { "script:" + url.path }

    var result: SearchResult {
        SearchResult(
            id: id,
            title: metadata?.title ?? url.deletingPathExtension().lastPathComponent,
            subtitle: subtitle,
            kind: .command,
            alias: nil,
            icon: icon,
            actions: [
                ResultAction(id: "open-script", title: "Open Script", effect: .pushScreen(.scriptInput, query: id)),
                ResultAction(id: "set-hotkey", title: "Set Hotkey\u{2026}", effect: .configureHotKey(id)),
            ]
        )
    }

    var hotKeyAction: HotKeyAction { .script(url: url, title: result.title) }

    private var subtitle: String {
        guard let metadata else { return "Local script · \(url.lastPathComponent)" }
        return metadata.packageName ?? url.deletingLastPathComponent().lastPathComponent
    }
}

enum ScriptDiscovery {
    private static let iconSizeLimit: off_t = 1_048_576

    static func scan(_ directory: URL) async throws -> [ScriptEntry] {
        try validateDirectory(directory)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var entries: [ScriptEntry] = []
        for name in files {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(name)
            if let entry = entry(for: url, in: directory) { entries.append(entry) }
        }
        return entries.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    /// A script with metadata, a plain `.sh` file, or nil for anything else.
    static func entry(
        for url: URL,
        in directory: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ScriptEntry? {
        guard eligible(url, in: directory) else { return nil }
        let source = String(decoding: head(of: url), as: UTF8.self)
        let firstLine = String(source.unicodeScalars.prefix { $0 != "\n" && $0 != "\r" })
        if let metadata = ScriptMetadata.parse(source),
           let interpreter = ScriptInterpreter.resolve(firstLine: firstLine, fileExtension: url.pathExtension) {
            guard !url.lastPathComponent.contains(".template.") else { return nil }
            return ScriptEntry(
                url: url,
                metadata: metadata,
                interpreter: interpreter,
                icon: icon(metadata.icon, scriptFolder: directory, home: home)
            )
        }
        return url.pathExtension == "sh" ? ScriptEntry(url: url) : nil
    }

    static func validate(_ entry: ScriptEntry, in directory: URL) throws {
        try validateDirectory(directory)
        guard eligible(entry.url, in: directory), entry.metadata != nil || entry.url.pathExtension == "sh" else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    /// Up to `ScriptMetadata.scanLimit` bytes, ending at a line break when the file may be longer.
    private static func head(of url: URL) -> [UInt8] {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return [] }
        let limit = ScriptMetadata.scanLimit
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: limit)
        while bytes.count < limit {
            let count = read(descriptor, &buffer, limit - bytes.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        if bytes.count == limit {
            bytes.removeSubrange((bytes.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0)...)
        }
        return bytes
    }

    private static func icon(_ source: ScriptIconSource?, scriptFolder: URL, home: URL) -> IconSpec {
        switch source {
        case .emoji(let text):
            return .emoji(text)
        case .file(let path):
            let url = ScriptMetadata.resolve(path: path, scriptFolder: scriptFolder, home: home)
            var info = stat()
            guard ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()),
                  lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= iconSizeLimit else { return ScriptEntry.defaultIcon }
            return .image(url)
        case .unsupported, nil:
            return ScriptEntry.defaultIcon
        }
    }

    private static func validateDirectory(_ directory: URL) throws {
        guard directory.isFileURL, directory.path.hasPrefix("/"), !directory.path.utf8.contains(0),
              directory.resolvingSymlinksInPath().path == directory.path else {
            throw CocoaError(.fileReadInvalidFileName)
        }
    }

    private static func eligible(_ url: URL, in directory: URL) -> Bool {
        guard url.isFileURL, !url.lastPathComponent.hasPrefix("."),
              !url.path.utf8.contains(0), url.deletingLastPathComponent().path == directory.path else {
            return false
        }
        let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && access(url.path, R_OK) == 0
            && info.st_flags & UInt32(UF_HIDDEN) == 0
            && (try? fresh.resourceValues(forKeys: [.isHiddenKey]).isHidden) == false
    }
}

@MainActor
@Observable
public final class ScriptStore {
    private static let key = "scripts.directory"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scan: @Sendable (URL) async throws -> [ScriptEntry]
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    @ObservationIgnored var onChange: (@MainActor ([SearchResult]) -> Void)?

    private(set) var directory: URL?
    private(set) var entries: [ScriptEntry] = []
    private(set) var isLoading = false
    private(set) var notice: String?

    init(
        defaults: UserDefaults = .standard,
        scan: @escaping @Sendable (URL) async throws -> [ScriptEntry] = ScriptDiscovery.scan
    ) {
        self.defaults = defaults
        self.scan = scan
        if let path = defaults.string(forKey: Self.key), path.hasPrefix("/"), !path.utf8.contains(0) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if url.path == path { directory = url }
        }
    }

    func setDirectory(_ url: URL?) {
        refreshTask?.cancel()
        if let url, url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) {
            directory = URL(fileURLWithPath: url.resolvingSymlinksInPath().path, isDirectory: true)
        } else {
            directory = nil
        }
        if let directory {
            defaults.set(directory.path, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
        entries = []
        onChange?([])
        refresh()
    }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = nil
        notice = nil
        isLoading = false
        guard let directory else { return }
        isLoading = true
        let scan = self.scan
        refreshTask = Task { [weak self] in
            let found: [ScriptEntry]?
            do {
                found = try await scan(directory)
            } catch {
                found = nil
            }
            guard let self, !Task.isCancelled else { return }
            self.entries = found ?? []
            self.notice = found == nil ? "Cannot read the script folder. Check Settings → General." : nil
            self.isLoading = false
            self.refreshTask = nil
            self.onChange?(self.entries.map(\.result))
        }
    }

    /// Scans again and returns once no scan is in flight; at once when no folder is set.
    func refreshed() async {
        refresh()
        while let refreshTask {
            await refreshTask.value
        }
    }
}
