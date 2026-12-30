import AppKit
import CryptoKit
import Foundation
import IOKit.ps
import MaceyCore

/// Performs effects with NSWorkspace, NSPasteboard and injected handlers.
@MainActor
public final class SystemActionPerformer: ActionPerforming {
    private let pasteboard: NSPasteboard
    private let applyLayout: (@MainActor (WindowLayout) -> Void)?
    private let openSettings: (@MainActor () -> Void)?
    private let controlApplication: (@MainActor (AppControl, URL) -> Void)?
    private let configureHotKey: (@MainActor (String) -> Void)?
    private let runSystemCommand: (@MainActor (SystemCommand) -> Void)?
    private let pasteSequence: (@MainActor (PasteSequenceCommand) -> Void)?

    public convenience init(
        pasteboard: NSPasteboard = .general,
        applyLayout: @escaping @MainActor (WindowLayout) -> Void
    ) {
        self.init(pasteboard: pasteboard, applyLayout: applyLayout, runSystemCommand: nil)
    }

    public init(
        pasteboard: NSPasteboard = .general,
        applyLayout: (@MainActor (WindowLayout) -> Void)? = nil,
        openSettings: (@MainActor () -> Void)? = nil,
        configureHotKey: (@MainActor (String) -> Void)? = nil,
        controlApplication: (@MainActor (AppControl, URL) -> Void)? = nil,
        runSystemCommand: (@MainActor (SystemCommand) -> Void)? = nil,
        pasteSequence: (@MainActor (PasteSequenceCommand) -> Void)? = nil
    ) {
        self.pasteSequence = pasteSequence
        self.runSystemCommand = runSystemCommand
        self.controlApplication = controlApplication
        self.pasteboard = pasteboard
        self.applyLayout = applyLayout
        self.openSettings = openSettings
        self.configureHotKey = configureHotKey
    }

    public func perform(_ effect: ActionEffect) {
        switch effect {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .revealInFinder(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .copyText(let text):
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            pasteboard.setString("1", forType: SystemClipboard.ownWriteType)
        case .windowLayout(let layout):
            applyLayout?(layout)
        case .system(let command):
            runSystemCommand?(command)
        case .pasteSequence(let command):
            pasteSequence?(command)
        case .openSettings:
            openSettings?()
        case .configureHotKey(let id):
            configureHotKey?(id)
        case .appControl(let control, let url):
            controlApplication?(control, url)
        case .openInTerminal(let url):
            openInTerminal(url)
        case .pushScreen, .screenCommand, .dismissingCommand, .previewFile, .enterQuery:
            break
        }
    }

    private func openInTerminal(_ url: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Finds the System Settings panes this Mac has. It reads Info.plist files and opens nothing.
public enum SystemSettingsScanner {
    public static let defaultDirectories: [URL] = [
        URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications/System Settings.app/Contents/PlugIns", isDirectory: true),
    ]

    /// Bundle ids of the System Settings extensions directly inside `directories`.
    public nonisolated static func installedIDs(in directories: [URL] = defaultDirectories) -> Set<String> {
        var ids = Set<String>()
        for directory in directories {
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "appex" {
                guard let data = try? Data(contentsOf: item.appendingPathComponent("Contents/Info.plist")),
                      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                      attributes["EXExtensionPointIdentifier"] as? String == SettingsPaneCatalog.extensionPoint,
                      let id = info["CFBundleIdentifier"] as? String
                else { continue }
                ids.insert(id)
            }
        }
        return ids
    }

    public nonisolated static func environment(directories: [URL] = defaultDirectories) -> SettingsEnvironment {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let isAppleSilicon = true
        #else
        let isAppleSilicon = false
        #endif
        return SettingsEnvironment(
            installedIDs: installedIDs(in: directories),
            osMajor: version.majorVersion,
            osMinor: version.minorVersion,
            hasBattery: hasInternalBattery(),
            isAppleSilicon: isAppleSilicon
        )
    }

    private nonisolated static func hasInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }
}

/// Lists folders with FileManager.
public final class SystemDirectoryListing: DirectoryListing {
    public init() {}

    public func contents(of directory: URL) async -> [FileEntry]? {
        // FileManager does not list a symlink to a folder, only the folder itself.
        let folder = directory.resolvingSymlinksInPath()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        return urls.map { url in
            let isDirectory = Self.isBrowsableDirectory(url)
            // Keep the path the user followed, not the resolved one.
            let name = url.lastPathComponent
            return FileEntry(
                name: name,
                url: directory.appendingPathComponent(name, isDirectory: isDirectory),
                isDirectory: isDirectory
            )
        }
    }

    /// Stats `url` (following symlinks): folder and not a package.
    public static func isBrowsableDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return false }
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isPackageKey])
        return values?.isPackage != true
    }
}

/// Finds files by name in the user's home folder with Spotlight.
public final class SpotlightFileSearch: FileSearching {
    public init() {}

    public func search(name: String, limit: Int) async -> [FileEntry] {
        guard limit > 0, !Task.isCancelled else { return [] }
        if LauncherDestination.isPath(name) {
            guard !name.contains("\0") else { return [] }
            let path = (name as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return [] }
            let url = URL(fileURLWithPath: path)
            return [FileEntry(
                name: url.lastPathComponent, url: url,
                isDirectory: SystemDirectoryListing.isBrowsableDirectory(url)
            )]
        }
        return await Self.runQuery(name: name, limit: limit)
    }

    @MainActor
    private static func runQuery(name: String, limit: Int) async -> [FileEntry] {
        let lookup = MetadataLookup()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lookup.start(name: name, limit: limit, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in lookup.cancel() }
        }
    }
}

/// One `NSMetadataQuery` run. Created, started and stopped on the main actor; the continuation
/// is resumed exactly once.
@MainActor
private final class MetadataLookup {
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var continuation: CheckedContinuation<[FileEntry], Never>?
    private var limit = 0
    private var cancelled = false

    func start(name: String, limit: Int, continuation: CheckedContinuation<[FileEntry], Never>) {
        guard !cancelled, !Task.isCancelled else {
            continuation.resume(returning: [])
            return
        }
        self.continuation = continuation
        self.limit = limit

        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.predicate = NSPredicate(
            format: "kMDItemFSName CONTAINS[cd] %@ AND kMDItemContentType != %@",
            name,
            "com.apple.application-bundle"
        )
        query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish()
            }
        }
        self.query = query
        if !query.start() {
            tearDown()
            resume(with: [])
        }
    }

    func cancel() {
        cancelled = true
        tearDown()
        resume(with: [])
    }

    private func finish() {
        guard let query else { return }
        query.disableUpdates()
        var entries: [FileEntry] = []
        let count = min(query.resultCount, limit)
        for index in 0..<max(count, 0) {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
            else { continue }
            let name = item.value(forAttribute: NSMetadataItemFSNameKey) as? String
                ?? (path as NSString).lastPathComponent
            let url = URL(fileURLWithPath: path)
            entries.append(FileEntry(
                name: name, url: url, isDirectory: SystemDirectoryListing.isBrowsableDirectory(url)
            ))
        }
        tearDown()
        resume(with: entries)
    }

    private func tearDown() {
        query?.stop()
        query = nil
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }

    private func resume(with entries: [FileEntry]) {
        continuation?.resume(returning: entries)
        continuation = nil
    }
}

/// Persists `UsageHistory` as JSON, written atomically on every record.
@MainActor
public final class UsageStore {
    public nonisolated static let defaultURL: URL = AppSupport.directory
        .appendingPathComponent("usage.json")

    private let fileURL: URL
    public private(set) var history: UsageHistory
    public var onReset: (@MainActor () -> Void)?

    public init(fileURL: URL = UsageStore.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(UsageHistory.self, from: data) {
            history = decoded
        } else {
            history = UsageHistory()
        }
    }

    private static func queryKey(_ query: String) -> String? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        guard (2...12).contains(normalized.count), normalized.allSatisfy(\.isLetter) else { return nil }
        return Data(SHA256.hash(data: Data(normalized.utf8))).base64EncodedString()
    }

    public func preferredID(for query: String) -> String? {
        Self.queryKey(query).flatMap { history.preferredID(forKey: $0) }
    }

    public func record(id: String, query: String? = nil) {
        history.record(id: id, at: Date(), queryKey: query.flatMap(Self.queryKey))
        do {
            try save(history)
        } catch {
            NSLog("Cut and Run: could not save usage history.")
        }
    }

    public func reset() throws {
        let empty = UsageHistory()
        try save(empty)
        history = empty
        onReset?()
    }

    private func save(_ value: UsageHistory) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(value).write(to: fileURL, options: .atomic)
    }
}
