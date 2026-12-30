import Foundation
import MaceyCore
import MaceyKit
import Testing

@MainActor
private final class StubRunningApp: RunningApp {
    let name = "Notes"
    var bundleID: String?
    var isHidden = false
    var isActive = false
    var isTerminated = false
    var accepts = true
    private(set) var calls: [String] = []

    init(bundleID: String? = "com.example.notes") {
        self.bundleID = bundleID
    }

    func hide() { _ = record("hide") }
    func terminate() -> Bool { record("terminate") }
    func forceTerminate() -> Bool { record("forceTerminate") }

    private func record(_ call: String) -> Bool {
        calls.append(call)
        return accepts
    }
}

/// Lists `running` in order, one per lookup; the last one stays.
@MainActor
private final class StubApps: RunningAppAccess {
    var running: [StubRunningApp]
    var opens = true
    private(set) var lookups = 0
    private(set) var opened: [URL] = []

    init(_ running: [StubRunningApp]) {
        self.running = running
    }

    func runningApp(at url: URL) -> (any RunningApp)? {
        lookups += 1
        return running.count > 1 ? running.removeFirst() : running.first
    }

    func open(_ url: URL) async -> Bool {
        opened.append(url)
        return opens
    }
}

@MainActor
struct AppControlsTests {
    private let url = URL(fileURLWithPath: "/Applications/Notes.app")

    /// A controller with a clock that only `sleep` moves.
    @MainActor
    private final class Bench {
        let app: StubRunningApp
        let apps: StubApps
        var confirms = true
        var confirmations: [String] = []
        var onConfirm: () -> Void = {}
        var reports: [AppControlFailure] = []
        var sleeps = 0
        /// Runs in each sleep with its number, from 1, and returns how far the clock moves.
        var onSleep: @MainActor (Int) async -> Duration = { _ in AppController.pollInterval }
        private var instant = ContinuousClock.now
        private(set) var controller: AppController!

        init(_ app: StubRunningApp = StubRunningApp(), then later: [StubRunningApp] = []) {
            self.app = app
            apps = StubApps([app] + later)
            controller = AppController(
                apps: apps,
                confirmForceQuit: { [unowned self] name in
                    confirmations.append(name)
                    onConfirm()
                    return confirms
                },
                report: { [unowned self] failure, name in
                    #expect(name == "Notes")
                    reports.append(failure)
                },
                now: { [unowned self] in instant },
                sleep: { [unowned self] _ in
                    sleeps += 1
                    instant += await onSleep(sleeps)
                }
            )
        }
    }

    @Test func controlsOfAnApp() {
        let bench = Bench()
        #expect(bench.controller.controls(for: url) == [.hide, .quit, .restart, .forceQuit])
        bench.app.isHidden = true
        #expect(bench.controller.controls(for: url) == [.quit, .restart, .forceQuit])
        bench.app.isHidden = false
        bench.app.bundleID = AppController.finderBundleID
        #expect(bench.controller.controls(for: url) == [.hide, .quit, .restart])
        bench.apps.running = []
        #expect(bench.controller.controls(for: url).isEmpty)
    }

    @Test(arguments: AppControl.allCases)
    func anAppThatIsGoneIsLeftAlone(control: AppControl) async {
        let bench = Bench()
        bench.app.isTerminated = true
        await bench.controller.perform(control, at: url)
        bench.apps.running = []
        await bench.controller.perform(control, at: url)
        #expect(bench.app.calls.isEmpty && bench.reports.isEmpty && bench.confirmations.isEmpty)
        #expect(bench.apps.opened.isEmpty && bench.sleeps == 0)
    }

    @Test func hideGoesByWhatTheAppShows() async {
        let bench = Bench()
        bench.onSleep = { sleep in
            if sleep == 3 { bench.app.isHidden = true }
            return AppController.pollInterval
        }
        await bench.controller.perform(.hide, at: url)
        #expect(bench.app.calls == ["hide"] && bench.sleeps == 3 && bench.reports.isEmpty)
    }

    @Test func hideReportsAnAppThatStaysVisible() async {
        let bench = Bench()
        await bench.controller.perform(.hide, at: url)
        #expect(bench.reports == [.notHidden])
        #expect(bench.sleeps == Int(AppController.hideTimeout / AppController.pollInterval))
    }

    @Test func hideSaysNothingOfAnAppThatEnds() async {
        let bench = Bench()
        bench.onSleep = { _ in
            bench.app.isTerminated = true
            return AppController.pollInterval
        }
        await bench.controller.perform(.hide, at: url)
        #expect(bench.sleeps == 1 && bench.reports.isEmpty)
    }

    @Test func quitReportsARefusal() async {
        let bench = Bench()
        await bench.controller.perform(.quit, at: url)
        #expect(bench.app.calls == ["terminate"] && bench.reports.isEmpty)
        bench.app.accepts = false
        await bench.controller.perform(.quit, at: url)
        #expect(bench.reports == [.quitNotSent])
        #expect(bench.confirmations.isEmpty && bench.apps.opened.isEmpty)
    }

    @Test func forceQuitAsksFirst() async {
        let bench = Bench()
        bench.confirms = false
        await bench.controller.perform(.forceQuit, at: url)
        #expect(bench.confirmations == ["Notes"])
        #expect(bench.app.calls.isEmpty && bench.reports.isEmpty)
        bench.confirms = true
        await bench.controller.perform(.forceQuit, at: url)
        #expect(bench.app.calls == ["forceTerminate"] && bench.reports.isEmpty)
        bench.app.accepts = false
        await bench.controller.perform(.forceQuit, at: url)
        #expect(bench.reports == [.forceQuitNotSent])
    }

    @Test func forceQuitNeverReachesALaterProcess() async {
        let later = StubRunningApp()
        let bench = Bench(then: [later])
        bench.onConfirm = { [app = bench.app] in app.isTerminated = true }
        await bench.controller.perform(.forceQuit, at: url)
        #expect(bench.confirmations.count == 1 && bench.apps.lookups == 1)
        #expect(bench.app.calls.isEmpty && later.calls.isEmpty)
        #expect(bench.reports.isEmpty)
    }

    @Test func restartOpensAnAppThatQuitInTime() async {
        let later = StubRunningApp()
        let bench = Bench(then: [later])
        bench.onSleep = { [app = bench.app] count in
            if count == 3 { app.isTerminated = true }
            return AppController.pollInterval
        }
        await bench.controller.perform(.restart, at: url)
        #expect(bench.app.calls == ["terminate"] && later.calls.isEmpty)
        #expect(bench.sleeps == 3 && bench.apps.lookups == 1)
        #expect(bench.apps.opened == [url] && bench.reports.isEmpty)
    }

    @Test func restartReportsARefusalAndAFailedOpen() async {
        let refused = Bench()
        refused.app.accepts = false
        await refused.controller.perform(.restart, at: url)
        #expect(refused.reports == [.quitNotSent] && refused.sleeps == 0 && refused.apps.opened.isEmpty)
        // A refusal leaves no waiting restart behind.
        refused.app.accepts = true
        refused.onSleep = { [app = refused.app] _ in
            app.isTerminated = true
            return .zero
        }
        await refused.controller.perform(.restart, at: url)
        #expect(refused.apps.opened == [url])

        let failed = Bench()
        failed.apps.opens = false
        failed.onSleep = { [app = failed.app] _ in
            app.isTerminated = true
            return .zero
        }
        await failed.controller.perform(.restart, at: url)
        #expect(failed.apps.opened == [url] && failed.reports == [.notReopened])
    }

    @Test(arguments: [true, false])
    func restartStopsAtTheDeadline(inFront: Bool) async {
        let bench = Bench()
        bench.app.isActive = inFront
        await bench.controller.perform(.restart, at: url)
        #expect(bench.sleeps == 300)
        #expect(bench.reports == (inFront ? [] : [.stillOpen]))
        bench.app.isTerminated = true
        for _ in 0..<5 { await Task.yield() }
        #expect(bench.apps.opened.isEmpty && bench.app.calls == ["terminate"])
        #expect(bench.reports.count == (inFront ? 0 : 1))
    }

    @Test(arguments: [Duration.seconds(30), .seconds(600)])
    func restartNeverOpensAtOrAfterTheDeadline(pause: Duration) async {
        let bench = Bench()
        bench.onSleep = { [app = bench.app] _ in
            app.isTerminated = true
            return pause
        }
        await bench.controller.perform(.restart, at: url)
        #expect(bench.sleeps == 1)
        #expect(bench.apps.opened.isEmpty && bench.reports == [.quitTooLate])
    }

    @Test func aSecondRestartDoesNothingWhileOneWaits() async {
        let bench = Bench()
        bench.onSleep = { [unowned bench, url] count in
            if count == 1 {
                await bench.controller.perform(.restart, at: url)
                bench.app.isTerminated = true
            }
            return AppController.pollInterval
        }
        await bench.controller.perform(.restart, at: url)
        #expect(bench.app.calls == ["terminate"] && bench.apps.opened == [url])
        #expect(bench.sleeps == 1 && bench.reports.isEmpty)
        // The app can be restarted again afterwards.
        bench.app.isTerminated = false
        bench.onSleep = { [app = bench.app] _ in
            app.isTerminated = true
            return .zero
        }
        await bench.controller.perform(.restart, at: url)
        #expect(bench.app.calls.count == 2 && bench.apps.opened == [url, url])
    }

    @Test func failureTexts() {
        let failures: [AppControlFailure] = [.notHidden, .quitNotSent, .stillOpen, .quitTooLate, .notReopened, .forceQuitNotSent]
        for failure in failures {
            let text = failure.text(app: "Notes")
            #expect(text.contains("Notes") && !text.contains(where: \.isNumber))
        }
        #expect(AppControlFailure.stillOpen.text(app: "Notes") == "Notes is still open. It may be asking about unsaved changes. Cut and Run did not force it to quit and will not open it again. If it quits later, open it yourself.")
        #expect(AppControlFailure.quitTooLate.text(app: "Notes") == "Notes took too long to quit, so Cut and Run did not open it again. Open it yourself.")
    }
}
