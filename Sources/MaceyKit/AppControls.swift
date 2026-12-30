import AppKit
import MaceyCore

/// One process of an app that is running. The flags are read live.
@MainActor
public protocol RunningApp: AnyObject {
    var name: String { get }
    var bundleID: String? { get }
    var isHidden: Bool { get }
    var isActive: Bool { get }
    var isTerminated: Bool { get }
    /// Says nothing about the outcome: read `isHidden`.
    func hide()
    func terminate() -> Bool
    func forceTerminate() -> Bool
}

@MainActor
public protocol RunningAppAccess: AnyObject {
    /// One object per process. nil when the app is not running, is not a regular app or is Cut and Run.
    func runningApp(at url: URL) -> (any RunningApp)?
    /// Returns whether the app opened.
    func open(_ url: URL) async -> Bool
}

public enum AppControlFailure: Equatable, Sendable {
    case notHidden, quitNotSent, stillOpen, quitTooLate, notReopened, forceQuitNotSent

    public func text(app name: String) -> String {
        switch self {
        case .notHidden:
            return "\(name) could not be hidden."
        case .quitNotSent:
            return "Cut and Run could not ask \(name) to quit. It is still open."
        case .stillOpen:
            return "\(name) is still open. It may be asking about unsaved changes. Cut and Run did not force it to quit and will not open it again. If it quits later, open it yourself."
        case .quitTooLate:
            return "\(name) took too long to quit, so Cut and Run did not open it again. Open it yourself."
        case .notReopened:
            return "\(name) quit, but Cut and Run could not open it again. Open it yourself."
        case .forceQuitNotSent:
            return "Cut and Run could not force \(name) to quit. It is still open."
        }
    }
}

/// Hides, quits, restarts and force quits running apps.
@MainActor
public final class AppController {
    /// How long Restart waits for the app to quit.
    public static let restartTimeout: Duration = .seconds(30)
    /// How long a hidden app may take to say so.
    public static let hideTimeout: Duration = .seconds(2)
    public static let pollInterval: Duration = .milliseconds(100)
    public static let finderBundleID = "com.apple.finder"

    private let apps: any RunningAppAccess
    private let confirmForceQuit: @MainActor (String) -> Bool
    private let report: @MainActor (AppControlFailure, String) -> Void
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleep: @MainActor (Duration) async -> Void
    /// Resolved paths of the apps that a restart is waiting for.
    private var restarting: Set<String> = []

    public init(
        apps: any RunningAppAccess,
        confirmForceQuit: @escaping @MainActor (_ appName: String) -> Bool,
        report: @escaping @MainActor (AppControlFailure, _ appName: String) -> Void,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.apps = apps
        self.confirmForceQuit = confirmForceQuit
        self.report = report
        self.now = now
        self.sleep = sleep
    }

    /// What the app at `url` can be asked to do now, empty when it is not running.
    public func controls(for url: URL) -> [AppControl] {
        guard let app = apps.runningApp(at: url) else { return [] }
        var controls: [AppControl] = app.isHidden ? [] : [.hide]
        controls += [.quit, .restart]
        // macOS opens Finder again when it is killed.
        if app.bundleID != Self.finderBundleID { controls.append(.forceQuit) }
        return controls
    }

    /// Looks the app up once and acts only on that process, never on a later one at the same URL.
    public func perform(_ control: AppControl, at url: URL) async {
        guard let app = apps.runningApp(at: url), !app.isTerminated else { return }
        switch control {
        case .hide:
            await hide(app)
        case .quit:
            if !app.terminate() { report(.quitNotSent, app.name) }
        case .forceQuit:
            guard confirmForceQuit(app.name), !app.isTerminated else { return }
            if !app.forceTerminate() { report(.forceQuitNotSent, app.name) }
        case .restart:
            await restart(app, at: url)
        }
    }

    private func hide(_ app: any RunningApp) async {
        app.hide()
        let deadline = now() + Self.hideTimeout
        while !app.isHidden, !app.isTerminated, now() < deadline {
            await sleep(Self.pollInterval)
        }
        if !app.isHidden, !app.isTerminated { report(.notHidden, app.name) }
    }

    private func restart(_ app: any RunningApp, at url: URL) async {
        let path = url.resolvingSymlinksInPath().path
        guard !restarting.contains(path) else { return }
        guard app.terminate() else {
            report(.quitNotSent, app.name)
            return
        }
        restarting.insert(path)
        let failure = await reopen(app, at: url)
        restarting.remove(path)
        if let failure { report(failure, app.name) }
    }

    /// Waits for `app` to end, then opens it again. Never opens it at or after the deadline.
    private func reopen(_ app: any RunningApp, at url: URL) async -> AppControlFailure? {
        // An instant, not a count of sleeps: an alert stops every main-actor task while it is up.
        let deadline = now() + Self.restartTimeout
        while !app.isTerminated, now() < deadline {
            await sleep(Self.pollInterval)
        }
        guard app.isTerminated else {
            // An app in front shows why it is still open.
            return app.isActive ? nil : .stillOpen
        }
        guard now() < deadline else { return .quitTooLate }
        return await apps.open(url) ? nil : .notReopened
    }
}

/// The apps that NSWorkspace lists.
@MainActor
public final class SystemRunningApps: RunningAppAccess {
    public init() {}

    public func runningApp(at url: URL) -> (any RunningApp)? {
        let path = url.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
                && $0.activationPolicy == .regular && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }.map { SystemRunningApp($0, url: url) }
    }

    public func open(_ url: URL) async -> Bool {
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            return false
        }
    }
}

@MainActor
private final class SystemRunningApp: RunningApp {
    private let app: NSRunningApplication
    let name: String

    init(_ app: NSRunningApplication, url: URL) {
        self.app = app
        name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
    }

    var bundleID: String? { app.bundleIdentifier }
    var isHidden: Bool { app.isHidden }
    var isActive: Bool { app.isActive }
    var isTerminated: Bool { app.isTerminated }
    // NSRunningApplication.hide() returns false even when the app hides.
    func hide() { _ = app.hide() }
    func terminate() -> Bool { app.terminate() }
    func forceTerminate() -> Bool { app.forceTerminate() }
}
