import AppKit
import MaceyCore
@testable import MaceyKit
import SwiftUI
import Testing

private actor TestScriptRunner: ScriptRunning {
    private(set) var calls: [[String]] = []
    /// The arguments of every call in one list; a script without metadata adds exactly one per call.
    var inputs: [String] { calls.flatMap { $0 } }
    var fail = false
    let gate: AsyncStream<Void>?
    private(set) var cancelled = false

    private let output: ScriptOutput?

    init(gate: AsyncStream<Void>? = nil, output: ScriptOutput? = nil) {
        self.gate = gate
        self.output = output
    }

    func failNext() { fail = true }

    func run(_ entry: ScriptEntry, in directory: URL, arguments: [String]) async throws -> ScriptOutput {
        calls.append(arguments)
        if fail {
            fail = false
            throw CocoaError(.fileReadNoPermission)
        }
        if let gate {
            for await _ in gate {}
            cancelled = Task.isCancelled
        }
        return output ?? ScriptOutput(text: arguments.joined(separator: "|"), truncated: false, end: .exited(0))
    }
}

/// Every run waits for `finish(_:text:end:)`, even after it is cancelled.
private actor HeldScriptRunner: ScriptRunning {
    /// The id of each script in the order the runs started.
    private(set) var started: [String] = []
    /// Whether each run was cancelled, in the order the runs ended.
    private(set) var cancelled: [Bool] = []
    private var waiting: [(id: String, end: CheckedContinuation<ScriptOutput, Never>)] = []

    func run(_ entry: ScriptEntry, in directory: URL, arguments: [String]) async throws -> ScriptOutput {
        started.append(entry.id)
        let output = await withCheckedContinuation { waiting.append((entry.id, $0)) }
        cancelled.append(Task.isCancelled)
        return output
    }

    func waitForStarts(_ count: Int) async throws {
        while started.count < count { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Ends the oldest waiting run of the script once there is one.
    func finish(_ id: String, text: String = "done", end: ScriptOutput.End = .exited(0)) async throws {
        while true {
            if let index = waiting.firstIndex(where: { $0.id == id }) {
                waiting.remove(at: index).end.resume(returning: ScriptOutput(text: text, truncated: false, end: end))
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ScriptCommandsTests {
    private let fixture: ScriptFixture
    private let suite = "ScriptCommandsTests.\(UUID())"
    private let defaults: UserDefaults
    private let store: ScriptStore
    private let usage: UsageStore
    private let performer = StubPerformer()

    init() throws {
        fixture = try ScriptFixture()
        defaults = try #require(UserDefaults(suiteName: suite))
        store = ScriptStore(defaults: defaults)
        usage = UsageStore(fileURL: fixture.directory.appendingPathComponent("usage.json"))
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        fixture.remove()
    }

    private func launcher(_ runner: any ScriptRunning) -> LauncherModel {
        launcher(ScriptRunCenter(runner: runner))
    }

    private func launcher(_ runs: ScriptRunCenter) -> LauncherModel {
        let root = RootScreenModel(
            indexer: AppIndexer(roots: []), catalog: CommandCatalog.all, files: StubFiles(), usage: usage
        )
        store.onChange = { [weak root] in root?.updateScriptResults($0) }
        weak var weakModel: LauncherModel?
        let model = LauncherModel(root: root, performer: performer, usage: usage) { [store] id, query in
            switch id {
            case .scriptCommands: return ScriptListScreenModel(store: store, runs: runs)
            case .scriptInput:
                return ScriptInputScreenModel(
                    scriptID: query, store: store, runs: runs, dismiss: { weakModel?.onDismiss?() }
                )
            default: return nil
            }
        }
        weakModel = model
        model.onShow = { [store] in store.refresh() }
        return model
    }

    @Test func discoveryAndPreference() async throws {
        defer { cleanUp() }
        let list = ScriptListScreenModel(store: store, runs: ScriptRunCenter(runner: TestScriptRunner()))
        store.refresh()
        #expect(store.refreshTask == nil)
        #expect(list.status?.contains("Settings") == true)
        for path in ["relative", "/bad\0path"] {
            defaults.set(path, forKey: "scripts.directory")
            #expect(ScriptStore(defaults: defaults).directory == nil)
        }
        let first = try fixture.write("", name: "Alpha.sh")
        let second = try fixture.write("", name: "Beta.sh")
        for name in ["hidden.SH", ".hidden.sh", "other.txt"] {
            _ = try fixture.write("", name: name)
        }
        let sub = fixture.directory.appendingPathComponent("folder.sh")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try "".write(to: sub.appendingPathComponent("nested.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: fixture.directory.appendingPathComponent("linked.sh"), withDestinationURL: first.url
        )
        let fifo = fixture.directory.appendingPathComponent("pipe.sh")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        let alias = fixture.directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.directory)
        store.setDirectory(alias)
        #expect(store.isLoading)
        await store.refreshTask?.value
        #expect(store.entries == [first, second])
        #expect(ScriptStore(defaults: defaults).directory == fixture.directory)
        #expect(list.selectedResult == first.result)
        list.moveSelection(by: 99)
        #expect(list.selectedResult == second.result)
        list.query = "bt"
        #expect(list.selection == 0)
        #expect(list.results == [second.result])
        list.query = "zz"
        #expect(list.selectedResult == nil)
        #expect(list.status == "No matching scripts.")
        store.setDirectory(sub)
        #expect(store.entries.isEmpty)
        await store.refreshTask?.value
        #expect(store.entries.map(\.result.title) == ["nested"])
        try FileManager.default.removeItem(at: sub)
        store.refresh()
        await store.refreshTask?.value
        #expect(store.entries.isEmpty)
        #expect(store.notice != nil)
        store.setDirectory(nil)
        #expect(defaults.object(forKey: "scripts.directory") == nil)
        #expect(fixture.exists("Alpha.sh"))
    }

    @Test func staleScansAreIgnored() async throws {
        defer { cleanUp() }
        let entry = try fixture.write("")
        let ready = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let delayed = ScriptStore(defaults: defaults) { _ in
            await withCheckedContinuation { ready.continuation.yield($0) }
            return [entry]
        }
        var iterator = ready.stream.makeAsyncIterator()
        delayed.setDirectory(fixture.directory)
        let stale = try #require(delayed.refreshTask)
        let first = try #require(await iterator.next())
        delayed.refresh()
        let current = try #require(delayed.refreshTask)
        let second = try #require(await iterator.next())
        delayed.setDirectory(nil)
        first.resume()
        second.resume()
        await stale.value
        await current.value
        #expect(delayed.entries.isEmpty)
        #expect(!delayed.isLoading)
        #expect(delayed.notice == nil)
    }

    @Test func searchAndRefresh() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let model = launcher(runner)
        let entry = try fixture.write("", name: "Rare Name.sh")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        #expect(!model.root.flatResults.contains(entry.result))
        model.query = "rare name"
        #expect(model.top.selectedResult == entry.result)
        model.query = "1+1"
        #expect(model.top.selectedResult?.id == SearchResult.calculatorID)
        model.query = "Script Commands"
        model.performPrimary()
        #expect(model.topScreenID == .scriptCommands)
        model.prepareForShow(opening: .scriptCommands)
        await store.refreshTask?.value
        #expect(model.top.selectedResult == entry.result)
        model.performPrimary()
        #expect(model.query.isEmpty)
        try FileManager.default.removeItem(at: entry.url)
        store.refresh()
        await store.refreshTask?.value
        #expect(model.top.selectedResult == nil)
        model.performPrimary()
        model.pop()
        #expect(model.top.selectedResult == nil)
        model.push(.scriptInput, query: entry.url.path)
        #expect(model.top.selectedResult == nil)
        #expect(await runner.inputs.isEmpty)
    }

    @Test(arguments: [UInt16(36), UInt16(76)])
    func returnRepeats(key: UInt16) async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let model = launcher(runner)
        let coordinator = SearchTextField.Coordinator(model: model)
        let text = key == 36 ? "\r" : "\u{3}"
        func event(_ repeated: Bool) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: key
            ))
        }
        let fresh = try event(false)
        let repeated = try event(true)
        _ = try fixture.write("")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.push(.scriptCommands, query: "")
        #expect(coordinator.handleNewline(event: fresh))
        let screen = try #require(model.top as? ScriptInputScreenModel)
        model.handleTab()
        #expect(coordinator.handleNewline(event: repeated))
        model.actionsVisible = true
        #expect(coordinator.handleNewline(event: repeated))
        #expect(model.actionsVisible)
        #expect(screen.runTask == nil)
        #expect(await runner.inputs.isEmpty)
        #expect(coordinator.handleNewline(event: fresh))
        await screen.runTask?.value
        #expect(await runner.inputs == [""])
        #expect(coordinator.handleNewline(event: repeated))
        #expect(screen.runTask == nil)
        model.query = "  argument  "
        #expect(coordinator.handleNewline(event: fresh))
        await screen.runTask?.value
        #expect(await runner.inputs == ["", "  argument  "])
    }

    @Test func retryAndInputValidation() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let entry = try fixture.write("")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        let screen = ScriptInputScreenModel(scriptID: entry.id, store: store, runs: ScriptRunCenter(runner: runner))
        screen.query = "bad\0input"
        screen.perform(command: "run-script")
        #expect(screen.errorMessage != nil)
        #expect(screen.runTask == nil)
        await runner.failNext()
        screen.query = "first"
        screen.perform(command: "run-script")
        await screen.runTask?.value
        #expect(screen.errorMessage != nil)
        screen.query = "second"
        screen.perform(command: "run-script")
        screen.perform(command: "run-script")
        #expect(screen.selectedResult == nil)
        screen.query = "updated"
        await screen.runTask?.value
        #expect(screen.submittedInput == "second")
        #expect(screen.output?.text == "second")
        #expect(screen.errorMessage == nil)
        #expect(await runner.inputs == ["first", "second"])
    }

    @Test(arguments: ["pop", "hide", "show"])
    func teardown(_ operation: String) async throws {
        defer { cleanUp() }
        let gate = AsyncStream<Void>.makeStream()
        let runner = TestScriptRunner(gate: gate.stream)
        let model = launcher(runner)
        let entry = try fixture.write("")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.push(.scriptInput, query: entry.id)
        let screen = try #require(model.top as? ScriptInputScreenModel)
        model.performPrimary()
        let task = try #require(screen.runTask)
        let deadline = ContinuousClock.now + .seconds(30)
        while await runner.inputs.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await runner.inputs == [""])
        switch operation {
        case "pop": model.escape()
        case "hide": model.panelDidHide()
        default: model.prepareForShow()
        }
        gate.continuation.finish()
        await task.value
        #expect(await runner.cancelled)
        #expect(screen.output == nil)
        #expect(screen.errorMessage == nil)
        #expect(!screen.isRunning)
        screen.perform(command: "run-script")
        #expect(screen.runTask == nil)
    }

    @Test func isolatedLauncherRun() async throws {
        defer { cleanUp() }
        let model = launcher(ScriptRunner(timeout: .seconds(5)))
        var dismissed = false
        model.onDismiss = { dismissed = true }
        let entry = try fixture.write(#"touch marker; printf 'Hello, %s!\n' "$1""#, name: "Greet Me.sh")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.query = "Greet Me"
        #expect(model.top.selectedResult == entry.result)
        #expect(!fixture.exists("marker"))
        model.performPrimary()
        let screen = try #require(model.top as? ScriptInputScreenModel)
        #expect(screen.query.isEmpty)
        let input = "  $HOME; *  "
        model.query = input
        #expect(!fixture.exists("marker"))
        model.performPrimary()
        let task = try #require(screen.runTask)
        await task.value
        #expect(fixture.exists("marker"))
        #expect(screen.output == ScriptOutput(text: "Hello, \(input)!\n", truncated: false, end: .exited(0)))
        #expect(model.top === screen)
        #expect(!dismissed)
        #expect(usage.history.records.isEmpty)
        #expect(performer.effects.isEmpty)
    }

    // MARK: Scripts with metadata

    /// Puts `entry`'s folder in the store and opens the script on its own screen.
    private func open(
        _ entry: ScriptEntry, _ runner: any ScriptRunning, dismiss: @escaping @MainActor () -> Void = {}
    ) async throws -> ScriptInputScreenModel {
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        try #require(store.entries.contains(entry))
        return ScriptInputScreenModel(
            scriptID: entry.id, store: store, runs: ScriptRunCenter(runner: runner), dismiss: dismiss
        )
    }

    @Test func metadataDiscovery() async throws {
        defer { cleanUp() }
        let named = try fixture.writeMetadata(
            "print()", fields: ["packageName Tools", "icon 🤖"], shebang: "#!/usr/bin/env python3", name: "a.py"
        )
        let plain = try fixture.writeMetadata("", name: "b.sh")
        let script = try fixture.writeMetadata("", name: "c.applescript")
        _ = try fixture.write("# @raycast.title Incomplete", name: "d.sh")
        let header = "# @raycast.schemaVersion 1\n# @raycast.title T\n# @raycast.mode compact\n"
        for name in ["no-shebang.py", "e.template.sh", ".hidden.sh"] {
            _ = try fixture.write(header, name: name)
        }
        _ = try fixture.write("#!sh\n" + header, name: "f.sh")
        try FileManager.default.createSymbolicLink(
            at: fixture.directory.appendingPathComponent("linked.py"), withDestinationURL: named.url
        )
        let entries = try await ScriptDiscovery.scan(fixture.directory)
        #expect(entries.map(\.url.lastPathComponent) == ["a.py", "b.sh", "c.applescript", "d.sh", "f.sh"])
        #expect(entries.map { $0.metadata != nil } == [true, true, true, false, false])
        #expect(entries[3] == ScriptEntry(url: entries[3].url))
        #expect(entries[4] == ScriptEntry(url: entries[4].url))
        #expect(named.interpreter.arguments == ["python3"])
        #expect(plain.interpreter == .shell)
        #expect(script.interpreter.executable == "/usr/bin/osascript")
        #expect(named.result == SearchResult(
            id: "script:" + named.url.path, title: "Titled", subtitle: "Tools", kind: .command, alias: nil,
            icon: .emoji("🤖"),
            actions: [
                ResultAction(id: "open-script", title: "Open Script", effect: .pushScreen(.scriptInput, query: named.id)),
                ResultAction(id: "set-hotkey", title: "Set Hotkey…", effect: .configureHotKey(named.id)),
            ]
        ))
        #expect(plain.result.subtitle == fixture.directory.lastPathComponent)
        #expect(plain.icon == ScriptEntry.defaultIcon)
        #expect(entries[3].result.title == "d" && entries[3].result.subtitle == "Local script · d.sh")
    }

    @Test func longAndUndecodableHeads() throws {
        defer { cleanUp() }
        let limit = ScriptMetadata.scanLimit
        var bytes = Array("""
            #!/bin/bash
            # @raycast.schemaVersion 1
            # @raycast.title Long
            # @raycast.mode compact

            """.utf8)
        bytes += Array(repeating: UInt8(ascii: "#"), count: limit - 1 - bytes.count)
        bytes += Array("é\n".utf8)
        #expect(String(bytes: bytes.prefix(limit), encoding: .utf8) == nil)
        let url = fixture.directory.appendingPathComponent("long.sh")
        try Data(bytes).write(to: url)
        let long = try #require(ScriptDiscovery.entry(for: url, in: fixture.directory, home: fixture.directory))
        #expect(long.metadata?.title == "Long")
        #expect(long.interpreter.executable == "/bin/bash")

        let stray = fixture.directory.appendingPathComponent("stray.sh")
        try Data(Array("# @raycast.schemaVersion 1\n# @raycast.title Stray\n# @raycast.mode compact\n".utf8) + [0xFF])
            .write(to: stray)
        let entry = try #require(ScriptDiscovery.entry(for: stray, in: fixture.directory, home: fixture.directory))
        #expect(entry.metadata?.title == "Stray")

        // One line with no break before the limit holds no complete metadata line.
        let single = try fixture.write(String(repeating: "x", count: limit + 1), name: "single.sh")
        #expect(ScriptDiscovery.entry(for: single.url, in: fixture.directory, home: fixture.directory) == single)
    }

    @Test func iconFiles() throws {
        defer { cleanUp() }
        let image = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let logo = fixture.directory.appendingPathComponent("logo.PNG")
        try png.write(to: logo)
        try png.write(to: fixture.directory.appendingPathComponent("logo.gif"))
        try Data(count: 1_048_577).write(to: fixture.directory.appendingPathComponent("huge.png"))
        try FileManager.default.createSymbolicLink(
            at: fixture.directory.appendingPathComponent("link.png"), withDestinationURL: logo
        )
        for path in ["logo.PNG", "./logo.PNG", "~/logo.PNG", logo.path] {
            let entry = try fixture.writeMetadata("", fields: ["icon \(path)"])
            #expect(entry.icon == .image(logo), "\(path)")
        }
        for path in ["logo.gif", "huge.png", "link.png", "missing.png", "https://example.com/a.png"] {
            let entry = try fixture.writeMetadata("", fields: ["icon \(path)"])
            #expect(entry.icon == ScriptEntry.defaultIcon, "\(path)")
        }
        #expect(IconCache.image(for: logo) != nil)
        #expect(IconCache.image(for: fixture.directory.appendingPathComponent("huge.png")) == nil)
    }

    @Test func metadataNeverRunsBeforeReturn() async throws {
        defer { cleanUp() }
        let model = launcher(ScriptRunner(timeout: .seconds(5), home: fixture.directory))
        let entry = try fixture.writeMetadata(
            #"touch marker; printf '%s\n' "$1""#,
            fields: [#"argument1 {"placeholder":"a"}"#, #"argument2 {"placeholder":"b","optional":true}"#]
        )
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.query = "Titled"
        #expect(model.top.selectedResult == entry.result)
        model.performPrimary()
        let screen = try #require(model.top as? ScriptInputScreenModel)
        model.inputText = "typed"
        #expect(screen.query.isEmpty && model.inputText.isEmpty)
        screen.setText("one", at: 0)
        model.handleTab()
        #expect(screen.focusedArgument == 1)
        model.handleTab()
        #expect(screen.focusedArgument == 0)
        model.handleBackTab()
        #expect(screen.focusedArgument == 1)
        #expect(screen.runTask == nil)
        #expect(!fixture.exists("marker"))
        model.performPrimary()
        await screen.runTask?.value
        #expect(fixture.exists("marker"))
        #expect(screen.resultText == "one\n")
        #expect(screen.submittedInput == nil)
        #expect(usage.history.records.isEmpty && performer.effects.isEmpty)
    }

    @Test func requiredArgumentsAndDropdowns() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"type":"dropdown","placeholder":"size","percentEncoded":true,"#
                + #""data":[{"title":"S","value":"s m"},{"title":"L","value":"l"}]}"#,
            #"argument2 {"type":"password","placeholder":"key"}"#,
            #"argument3 {"placeholder":"note","optional":true,"percentEncoded":true}"#,
        ])
        let screen = try await open(entry, runner)
        #expect(screen.placeholder == "Titled" && screen.title == "Script")
        #expect(screen.texts == ["", "", ""] && screen.choiceIndexes == [0, 0, 0])
        #expect(screen.focusedArgument == 0 && screen.searchFieldHasFocus)
        screen.moveSelection(by: 5)
        #expect(screen.choiceIndexes == [1, 0, 0])
        screen.moveSelection(by: -5)
        #expect(screen.choiceIndexes == [0, 0, 0])
        screen.setText("ignored", at: 0)
        screen.setText("ignored", at: 9)
        screen.focus(9)
        #expect(screen.texts == ["", "", ""] && screen.focusedArgument == 0)

        screen.perform(command: "run-script")
        #expect(screen.errorMessage == "Enter key.")
        #expect(screen.focusedArgument == 1 && !screen.searchFieldHasFocus)
        #expect(screen.runTask == nil)
        screen.moveSelection(by: 1)
        #expect(screen.choiceIndexes == [0, 0, 0])
        screen.setText("  ", at: 1)
        screen.perform(command: "run-script")
        #expect(screen.errorMessage == "Enter key.")

        screen.setText("p w", at: 1)
        screen.setText("a&b", at: 2)
        #expect(screen.focusedArgument == 2)
        screen.perform(command: "run-script")
        await screen.runTask?.value
        #expect(await runner.calls == [["s%20m", "p w", "a%26b"]])
        screen.setText("", at: 2)
        screen.perform(command: "run-script")
        await screen.runTask?.value
        #expect(await runner.calls.last == ["s%20m", "p w", ""])
        #expect(screen.errorMessage == nil && screen.submittedInput == nil)
    }

    @Test func confirmation() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let entry = try fixture.writeMetadata("", fields: [
            "needsConfirmation true", #"argument1 {"placeholder":"a"}"#,
            #"argument2 {"type":"dropdown","placeholder":"b","data":[{"title":"1","value":"1"},{"title":"2","value":"2"}]}"#,
        ])
        let screen = try await open(entry, runner)
        screen.perform(command: "run-script")
        #expect(!screen.isConfirming && screen.errorMessage == "Enter a.")
        screen.setText("x", at: 0)
        func confirm() {
            #expect(screen.selectedResult?.actions.first?.title == "Run Script")
            screen.perform(command: "run-script")
            #expect(screen.isConfirming && screen.runTask == nil)
            #expect(screen.selectedResult?.actions.first?.title == "Confirm and Run")
        }
        confirm()
        screen.setText("y", at: 0)
        #expect(!screen.isConfirming)
        confirm()
        screen.perform(command: ScreenCommand.tab)
        #expect(!screen.isConfirming)
        confirm()
        screen.moveSelection(by: 1)
        #expect(!screen.isConfirming)
        #expect(await runner.calls.isEmpty)
        confirm()
        screen.perform(command: "run-script")
        #expect(!screen.isConfirming)
        await screen.runTask?.value
        #expect(await runner.calls == [["y", "2"]])
        confirm()
        screen.teardown()
        #expect(!screen.isConfirming)
        #expect(screen.texts == ["", ""])
        screen.setText("late", at: 0)
        #expect(screen.texts == ["", ""])
    }

    @Test func confirmationWithoutArguments() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let screen = try await open(try fixture.writeMetadata("", fields: ["needsConfirmation true"]), runner)
        #expect(screen.focusedArgument == nil && screen.searchFieldHasFocus)
        screen.perform(command: ScreenCommand.tab)
        screen.perform(command: "run-script")
        #expect(screen.isConfirming)
        screen.perform(command: "run-script")
        await screen.runTask?.value
        #expect(await runner.calls == [[]])
    }

    @Test(arguments: ["fullOutput", "compact", "silent", "inline"], [Int32(0), 3])
    func outputModes(mode: String, code: Int32) async throws {
        defer { cleanUp() }
        let output = ScriptOutput(text: "one\n\u{1B}[31mtwo\u{1B}[0m\n", truncated: false, end: .exited(code))
        let entry = try fixture.writeMetadata("", mode: mode)
        var dismissals = 0
        let screen = try await open(entry, TestScriptRunner(output: output)) { dismissals += 1 }
        #expect(screen.resultText == nil)
        screen.perform(command: "run-script")
        #expect(screen.resultText == nil)
        await screen.runTask?.value
        #expect(screen.output == output)
        #expect(screen.resultText == (mode == "fullOutput" ? "one\ntwo\n" : "two"))
        #expect(dismissals == (mode == "silent" && code == 0 ? 1 : 0))
    }

    // MARK: Background runs

    private func load() async {
        store.setDirectory(fixture.directory)
        await store.refreshed()
    }

    /// Opens the script the way its hotkey does.
    private func reopen(_ entry: ScriptEntry, in model: LauncherModel) throws -> ScriptInputScreenModel {
        model.prepareForShow(opening: .scriptInput, query: entry.id)
        return try #require(model.top as? ScriptInputScreenModel)
    }

    @Test func metadataRunOutlivesThePanel() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("", fields: [#"argument1 {"placeholder":"a"}"#], mode: "compact")
        await load()
        let first = try reopen(entry, in: model)
        first.setText("typed", at: 0)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        try await runner.waitForStarts(1)
        model.panelDidHide()
        #expect(first.texts == [""])
        model.prepareForShow()
        #expect(runs.states == [entry.id: .running] && runs.isRunning)
        try await runner.finish(entry.id, text: "one\ntwo\n")
        await task.value
        #expect(await runner.cancelled == [false])
        let output = ScriptOutput(text: "one\ntwo\n", truncated: false, end: .exited(0))
        #expect(runs.states == [entry.id: .finished(output, text: "two")] && !runs.isRunning)
        #expect(runs.task(for: entry.id) == nil)

        let second = try reopen(entry, in: model)
        #expect(second !== first)
        #expect(second.output == output && second.resultText == "two")
        #expect(second.texts == [""] && second.selectedResult != nil)
        model.panelDidHide()
        #expect(runs.states[entry.id] == nil)
        #expect(await runner.started == [entry.id])
        await store.refreshed()
    }

    @Test(arguments: [false, true])
    func runOutlivesAChangeToItsFile(deleted: Bool) async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("", name: "a.sh")
        await load()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        try await runner.waitForStarts(1)
        model.panelDidHide()
        if deleted {
            try FileManager.default.removeItem(at: entry.url)
        } else {
            _ = try fixture.write("", name: "a.sh")
        }
        await store.refreshed()
        let screen = try reopen(entry, in: model)
        #expect((screen.entry == nil) == deleted && screen.metadata == nil)
        #expect(screen.isRunning && screen.runsInBackground)
        model.panelDidHide()
        #expect(runs.states == [entry.id: .running])
        try await runner.finish(entry.id)
        await task.value
        #expect(await runner.cancelled == [false])
        #expect(runs.states[entry.id]?.summary == "Completed")
        await store.refreshed()
    }

    @Test(arguments: ["compact", "silent"])
    func reopeningDuringTheRun(mode: String) async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        let entry = try fixture.writeMetadata("", mode: mode)
        await load()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        try await runner.waitForStarts(1)
        model.panelDidHide()
        let screen = try reopen(entry, in: model)
        #expect(screen.isRunning && screen.selectedResult == nil && screen.output == nil)
        model.performPrimary()
        screen.perform(command: "run-script")
        try await runner.finish(entry.id)
        await task.value
        #expect(await runner.started == [entry.id])
        #expect(!screen.isRunning && screen.output?.text == "done" && screen.resultText == "done")
        #expect(screen.selectedResult != nil)
        #expect(dismissals == 0 && model.top === screen)
        await store.refreshed()
    }

    @Test(arguments: [false, true])
    func escapeStopsAMetadataRun(reopened: Bool) async throws {
        defer { cleanUp() }
        let gate = AsyncStream<Void>.makeStream()
        let runner = TestScriptRunner(gate: gate.stream)
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        var dismissed = false
        model.onDismiss = { dismissed = true }
        let entry = try fixture.writeMetadata("", mode: "silent")
        await load()
        var screen = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(screen.runTask)
        let deadline = ContinuousClock.now + .seconds(30)
        while await runner.calls.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await runner.calls.count == 1)
        if reopened {
            model.panelDidHide()
            screen = try reopen(entry, in: model)
            #expect(screen.isRunning)
        }
        model.escape()
        #expect(runs.states[entry.id] == nil && runs.task(for: entry.id) == nil)
        #expect(model.stack.count == 1 && model.top === model.root)
        gate.continuation.finish()
        await task.value
        #expect(await runner.cancelled)
        #expect(runs.states.isEmpty)
        #expect(screen.output == nil && screen.resultText == nil && !screen.isRunning)
        #expect(!dismissed)
        await store.refreshed()
    }

    @Test func oneRunPerScript() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let first = try fixture.writeMetadata("", name: "a.sh")
        let second = try fixture.writeMetadata("", name: "b.sh")
        var ends: [String] = []
        func start(_ entry: ScriptEntry, _ label: String) -> Bool {
            runs.start(entry, in: fixture.directory, arguments: []) { ends.append(label) }
        }
        #expect(start(first, "first"))
        #expect(!start(first, "refused"))
        #expect(start(second, "second"))
        try await runner.waitForStarts(2)
        #expect(await runner.started.sorted() == [first.id, second.id])
        #expect(runs.states == [first.id: .running, second.id: .running])

        let stopped = try #require(runs.task(for: first.id))
        runs.stop(first.id)
        #expect(runs.states[first.id] == nil && runs.task(for: first.id) == nil)
        #expect(start(first, "again"))
        try await runner.waitForStarts(3)
        let again = try #require(runs.task(for: first.id))
        // The stopped run ends late, while the next one is in flight.
        try await runner.finish(first.id, text: "late")
        await stopped.value
        #expect(await runner.cancelled == [true])
        #expect(ends.isEmpty && runs.states[first.id] == .running && runs.task(for: first.id) != nil)
        try await runner.finish(first.id, text: "again")
        await again.value
        let output = ScriptOutput(text: "again", truncated: false, end: .exited(0))
        #expect(ends == ["again"] && runs.states[first.id] == .finished(output, text: "again"))

        let last = try #require(runs.task(for: second.id))
        runs.stop(second.id)
        try await runner.finish(second.id)
        await last.value
        #expect(ends == ["again"] && runs.states[second.id] == nil)
    }

    @Test func failedRunIsKeptForTheNextScreen() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("")
        await load()
        await runner.failNext()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        model.panelDidHide()
        await task.value
        #expect(runs.states[entry.id]?.summary == "Could not run")
        let screen = try reopen(entry, in: model)
        #expect(screen.errorMessage?.hasPrefix("Could not run the script") == true)
        #expect(screen.output == nil && screen.selectedResult != nil)
        await store.refreshed()
    }

    @Test func editingClearsARunFailure() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"placeholder":"a"}"#,
            #"argument2 {"type":"dropdown","placeholder":"b","data":[{"title":"1","value":"1"},{"title":"2","value":"2"}]}"#,
        ])
        await load()
        let screen = ScriptInputScreenModel(scriptID: entry.id, store: store, runs: runs)
        screen.setText("x", at: 0)
        func fail() async {
            await runner.failNext()
            screen.perform(command: "run-script")
            await screen.runTask?.value
            #expect(screen.errorMessage?.hasPrefix("Could not run the script") == true)
        }
        await fail()
        screen.focus(1)
        #expect(screen.errorMessage?.hasPrefix("Could not run the script") == true)
        screen.setText("y", at: 0)
        #expect(screen.errorMessage == nil && runs.states[entry.id] == nil)
        await fail()
        screen.focus(1)
        screen.moveSelection(by: 1)
        #expect(screen.errorMessage == nil && runs.states[entry.id] == nil)

        screen.perform(command: "run-script")
        let task = try #require(screen.runTask)
        runs.clearFailure(entry.id)
        #expect(runs.states[entry.id] == .running && screen.runTask != nil)
        await task.value
        let finished = runs.states
        #expect(screen.output?.text == "y|2")
        runs.clearFailure(entry.id)
        #expect(runs.states == finished && !finished.isEmpty)
    }

    @Test func pruneKeepsRunsInFlight() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let first = try fixture.writeMetadata("", name: "a.sh")
        let second = try fixture.writeMetadata("", name: "b.sh")
        runs.start(first, in: fixture.directory, arguments: [])
        runs.start(second, in: fixture.directory, arguments: [])
        let ended = try #require(runs.task(for: first.id))
        let running = try #require(runs.task(for: second.id))
        try await runner.finish(first.id)
        await ended.value
        let before = runs.states
        #expect(before[first.id]?.summary == "Completed" && before[second.id] == .running)
        runs.prune(keeping: [first.id])
        #expect(runs.states == before)
        runs.prune(keeping: [])
        #expect(runs.states == [second.id: .running])
        try await runner.finish(second.id)
        await running.value
        #expect(await runner.cancelled == [false, false])
        #expect(runs.states[second.id]?.summary == "Completed")
    }

    @Test func hiddenRunStillTimesOut() async throws {
        defer { cleanUp() }
        let runs = ScriptRunCenter(runner: ScriptRunner(timeout: .milliseconds(300), home: fixture.directory))
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("sleep 5; touch finished")
        await load()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        model.panelDidHide()
        await task.value
        guard case .finished(let output, _) = runs.states[entry.id] else {
            Issue.record("No finished record")
            return
        }
        #expect(output.end == .timedOut && output.end.summary == "Timed out after 30 seconds")
        #expect(!fixture.exists("finished"))
        await store.refreshed()
    }

    @Test func stopAllWaitsForRunsStoppedBefore() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let entry = try fixture.writeMetadata("")
        #expect(!runs.hasUnendedRuns)
        runs.start(entry, in: fixture.directory, arguments: [])
        try await runner.waitForStarts(1)
        #expect(runs.isRunning && runs.hasUnendedRuns)
        runs.stop(entry.id)
        #expect(!runs.isRunning && runs.hasUnendedRuns)
        var returned = false
        let stopAll = Task {
            await runs.stopAll()
            returned = true
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!returned && runs.hasUnendedRuns)
        try await runner.finish(entry.id)
        await stopAll.value
        #expect(returned && !runs.hasUnendedRuns && runs.states.isEmpty)
        #expect(await runner.cancelled == [true])
    }

    @Test(arguments: [false, true])
    func stopAllEndsTheProcesses(stoppedBefore: Bool) async throws {
        defer { cleanUp() }
        let runs = ScriptRunCenter(runner: ScriptRunner(timeout: .seconds(60), home: fixture.directory))
        let quick = try fixture.writeMetadata("printf quick", name: "a.sh")
        let stubborn = try fixture.writeMetadata("""
            echo $$ > leader
            /bin/sh -c 'trap "" TERM; touch ready; sleep 60'
            """, name: "b.sh")
        runs.start(quick, in: fixture.directory, arguments: [])
        await runs.task(for: quick.id)?.value
        let record = runs.states
        #expect(record[quick.id]?.summary == "Completed")
        runs.start(stubborn, in: fixture.directory, arguments: [])
        let deadline = ContinuousClock.now + .seconds(30)
        while !fixture.exists("ready"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(fixture.exists("ready"))
        if stoppedBefore {
            runs.stop(stubborn.id)
            #expect(!runs.isRunning && runs.hasUnendedRuns)
        }
        await runs.stopAll()
        let leader = try String(contentsOf: fixture.directory.appendingPathComponent("leader"), encoding: .utf8)
        let pid = try #require(Int32(leader.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
        // The rest of the group has had SIGKILL; allow a moment for the kernel to end it.
        let killed = ContinuousClock.now + .seconds(10)
        while kill(-pid, 0) == 0, ContinuousClock.now < killed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(-pid, 0) == -1)
        #expect(!runs.isRunning && !runs.hasUnendedRuns && runs.states == record)
    }

    @Test func listShowsRunStates() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("", name: "a.sh")
        let other = try fixture.writeMetadata("", name: "b.sh")
        await load()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        model.prepareForShow(opening: .scriptCommands)
        let list = try #require(model.top as? ScriptListScreenModel)
        func expectRow(_ subtitle: String) {
            let row = list.results.first
            #expect(list.results.count == 2 && row?.subtitle == subtitle)
            #expect(row?.id == entry.id && row?.title == entry.result.title && row?.icon == entry.icon)
            #expect(row?.actions == entry.result.actions)
            #expect(list.results.last == other.result)
        }
        expectRow("Running…")
        try await runner.finish(entry.id, end: .exited(3))
        await task.value
        expectRow("Failed with exit code 3")
        model.performPrimary()
        #expect((model.top as? ScriptInputScreenModel)?.output?.end == .exited(3))
        model.escape()
        #expect(model.top === list && list.results == [entry.result, other.result])
        await store.refreshed()
    }

    @Test func runStateHoldsNoArguments() async throws {
        defer { cleanUp() }
        let gate = AsyncStream<Void>.makeStream()
        let runner = TestScriptRunner(
            gate: gate.stream, output: ScriptOutput(text: "fixed", truncated: false, end: .exited(0))
        )
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("", fields: [#"argument1 {"type":"password","placeholder":"key"}"#])
        await load()
        let hidden = try reopen(entry, in: model)
        hidden.setText("s3cret", at: 0)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        #expect(!String(reflecting: runs.states).contains("s3cret"))
        model.panelDidHide()
        #expect(hidden.texts == [""])
        gate.continuation.finish()
        await task.value
        #expect(await runner.calls == [["s3cret"]])
        #expect(!String(reflecting: runs.states).contains("s3cret"))
        let screen = try reopen(entry, in: model)
        #expect(screen.resultText == "fixed")
        #expect(screen.texts == [""] && screen.submittedInput == nil)
        await store.refreshed()
    }

    @Test(arguments: [false, true])
    func runningRowFits(background: Bool) {
        let row = ScriptRunningRow(background: background).fixedSize()
        #expect(NSHostingView(rootView: row).fittingSize.width <= Theme.panelWidth - 32)
    }

    @Test func reopenedScreenHeightIsBounded() async throws {
        defer { cleanUp() }
        let runner = HeldScriptRunner()
        let runs = ScriptRunCenter(runner: runner)
        let model = launcher(runs)
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"placeholder":"a","optional":true}"#,
            #"argument2 {"type":"password","placeholder":"b","optional":true}"#,
            #"argument3 {"type":"dropdown","placeholder":"c","data":[{"title":"One","value":"1"}]}"#,
        ])
        await load()
        _ = try reopen(entry, in: model)
        model.performPrimary()
        let task = try #require(runs.task(for: entry.id))
        func height() throws -> CGFloat {
            model.panelDidHide()
            let view = ScriptInputView(model: model, screen: try reopen(entry, in: model))
                .frame(width: Theme.panelWidth).fixedSize(horizontal: false, vertical: true)
            return NSHostingView(rootView: view).fittingSize.height
        }
        let running = try height()
        #expect(running > 0 && running < 500)
        model.panelDidHide()
        try await runner.finish(entry.id, text: String(repeating: "W", count: 65_536))
        await task.value
        let ended = try height()
        #expect(ended > running && ended < 500)
        await store.refreshed()
    }

    @Test func argumentFieldReturn() async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner())
        let entry = try fixture.writeMetadata("", fields: [#"argument1 {"placeholder":"a"}"#])
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.push(.scriptInput, query: entry.id)
        var submissions = 0
        let coordinator = AuxTextField.Coordinator(model: model, onChange: { _ in }, onSubmit: { submissions += 1 })
        func event(_ repeated: Bool) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36
            ))
        }
        #expect(coordinator.handleNewline(event: try event(true)))
        #expect(submissions == 0)
        #expect(coordinator.handleNewline(event: try event(false)))
        #expect(submissions == 1)
        model.pop()
        // Other screens keep submitting on a repeated Return.
        #expect(coordinator.handleNewline(event: try event(true)))
        #expect(submissions == 2)
    }

    /// A click makes the field first responder without going through the screen.
    @Test func argumentFieldReportsFocus() async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner())
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"placeholder":"a"}"#, #"argument2 {"type":"password","placeholder":"b"}"#,
            #"argument3 {"type":"dropdown","placeholder":"c","data":[{"title":"One","value":"1"}]}"#,
        ])
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.push(.scriptInput, query: entry.id)
        let screen = try #require(model.top as? ScriptInputScreenModel)
        let host = NSHostingView(rootView: ScriptInputView(model: model, screen: screen))
        host.frame = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) }
        }
        func field(_ placeholder: String) throws -> NSTextField {
            try #require(fields(in: host).first { $0.placeholderAttributedString?.string == placeholder })
        }
        /// Lets SwiftUI redraw and pending focus requests run until `condition` holds.
        func wait(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            #expect(condition())
        }
        let plain = try field("a")
        let secure = try field("b")
        #expect(secure is NSSecureTextField)
        try await wait { plain.currentEditor() != nil }
        #expect(screen.focusedArgument == 0)
        screen.setText("typed", at: 0)
        try await wait { plain.stringValue == "typed" }

        #expect(window.makeFirstResponder(secure))
        #expect(screen.focusedArgument == 1)
        #expect(window.makeFirstResponder(plain))
        #expect(screen.focusedArgument == 0)
        // The redraw that follows must keep the cursor and must not select the text again.
        host.layoutSubtreeIfNeeded()
        #expect(plain.stringValue == "typed" && screen.texts == ["typed", "", ""])
        let caret = NSRange(location: 5, length: 0)
        plain.currentEditor()?.selectedRange = caret
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        #expect(plain.currentEditor()?.selectedRange == caret)

        // Tab continues from the field that was clicked, and a click also takes over from a dropdown.
        model.handleTab()
        #expect(screen.focusedArgument == 1)
        try await wait { secure.currentEditor() != nil }
        #expect(screen.focusedArgument == 1)
        model.handleTab()
        #expect(screen.focusedArgument == 2 && screen.searchFieldHasFocus)
        #expect(window.makeFirstResponder(plain))
        #expect(screen.focusedArgument == 0 && !screen.searchFieldHasFocus)
    }

    @Test func editingArgumentClearsError() async throws {
        defer { cleanUp() }
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"type":"dropdown","placeholder":"a","data":[{"title":"1","value":"1"},{"title":"2","value":"2"}]}"#,
            #"argument2 {"placeholder":"Message"}"#,
        ])
        let screen = try await open(entry, TestScriptRunner())
        screen.perform(command: "run-script")
        #expect(screen.errorMessage == "Enter Message.")
        screen.setText("h", at: 1)
        #expect(screen.errorMessage == nil)
        screen.setText("", at: 1)
        screen.perform(command: "run-script")
        #expect(screen.errorMessage == "Enter Message.")
        screen.focus(0)
        #expect(screen.errorMessage == "Enter Message.")
        screen.moveSelection(by: 1)
        #expect(screen.errorMessage == nil)
    }

    @Test func searchFieldRejectsTextForMetadata() async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner())
        let titled = try fixture.writeMetadata("", name: "a.sh")
        let plain = try fixture.write("", name: "b.sh")
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        let coordinator = SearchTextField.Coordinator(model: model)
        let field = NSTextField()
        for (entry, expected) in [(titled, ""), (plain, "typed")] {
            model.push(.scriptInput, query: entry.id)
            field.stringValue = "typed"
            coordinator.controlTextDidChange(
                Notification(name: NSControl.textDidChangeNotification, object: field)
            )
            #expect(field.stringValue == expected && model.inputText == expected)
            model.pop()
        }
    }

    @Test func confirmationFooterFits() {
        let footer = FooterBar(
            screenTitle: "Script", primaryTitle: "Confirm and Run", alternateTitle: nil, shortcuts: []
        )
        #expect(NSHostingView(rootView: footer.fixedSize()).fittingSize.width <= Theme.panelWidth)
    }

    /// A result line of the longest allowed length, or a long capture, must not stretch the panel.
    @Test(arguments: ["compact", "fullOutput"])
    func resultHeightIsBounded(mode: String) async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner(output: ScriptOutput(
            text: String(repeating: "W", count: 65_536), truncated: true, end: .exited(0)
        )))
        let entry = try fixture.writeMetadata("", fields: [
            #"argument1 {"placeholder":"a","optional":true}"#,
            #"argument2 {"type":"password","placeholder":"b","optional":true}"#,
            #"argument3 {"type":"dropdown","placeholder":"c","data":[{"title":"One","value":"1"}]}"#,
        ], mode: mode)
        store.setDirectory(fixture.directory)
        await store.refreshTask?.value
        model.push(.scriptInput, query: entry.id)
        let screen = try #require(model.top as? ScriptInputScreenModel)
        model.performPrimary()
        await screen.runTask?.value
        let view = ScriptInputView(model: model, screen: screen)
            .frame(width: Theme.panelWidth).fixedSize(horizontal: false, vertical: true)
        #expect(NSHostingView(rootView: view).fittingSize.height < 500)
    }

    // MARK: Hotkeys

    @Test func openingByHotkeyShowsTheScriptWithoutRunningIt() async throws {
        defer { cleanUp() }
        let model = launcher(ScriptRunner(timeout: .seconds(5), home: fixture.directory))
        let entry = try fixture.writeMetadata("touch marker", fields: [#"argument1 {"placeholder":"a"}"#], name: "a.sh")
        let plain = try fixture.write("touch marker", name: "b.sh")
        store.setDirectory(fixture.directory)
        await store.refreshed()
        #expect(entry.hotKeyAction.id == entry.id && entry.hotKeyAction.title == "Titled")
        #expect(entry.hotKeyAction.scriptURL == entry.url)
        #expect(!model.isShowing(script: entry.id))
        model.prepareForShow(opening: .scriptInput, query: entry.id)
        let screen = try #require(model.top as? ScriptInputScreenModel)
        #expect(screen.arguments.map(\.placeholder) == ["a"])
        #expect(model.isShowing(script: entry.id) && !model.isShowing(script: plain.id))

        model.prepareForShow(opening: .scriptInput, query: plain.id)
        #expect(model.isShowing(script: plain.id) && !model.isShowing(script: entry.id))
        #expect(model.stack.count == 2)
        #expect((model.top as? ScriptInputScreenModel)?.runTask == nil)
        model.panelDidHide()
        #expect(!model.isShowing(script: plain.id))
        await store.refreshed()
        #expect(!fixture.exists("marker"))
        #expect(performer.effects.isEmpty && usage.history.records.isEmpty)
    }

    @Test func refreshedPicksUpChangedArguments() async throws {
        defer { cleanUp() }
        await store.refreshed()
        #expect(store.entries.isEmpty && !store.isLoading)
        let model = launcher(TestScriptRunner())
        let entry = try fixture.writeMetadata("", fields: [#"argument1 {"placeholder":"old"}"#])
        store.setDirectory(fixture.directory)
        await store.refreshed()
        #expect(store.refreshTask == nil && store.entries == [entry])
        let changed = try fixture.writeMetadata(
            "", fields: [#"argument1 {"placeholder":"new"}"#, #"argument2 {"placeholder":"more"}"#]
        )
        #expect(changed.id == entry.id)
        await store.refreshed()
        model.prepareForShow(opening: .scriptInput, query: entry.id)
        #expect((model.top as? ScriptInputScreenModel)?.arguments.map(\.placeholder) == ["new", "more"])
    }

    @Test func setHotkeyFromAScriptRow() async throws {
        defer { cleanUp() }
        let runner = TestScriptRunner()
        let model = launcher(runner)
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        let entry = try fixture.writeMetadata("")
        store.setDirectory(fixture.directory)
        await store.refreshed()
        model.query = "Titled"
        let row = try #require(model.top.selectedResult)
        let action = try #require(row.actions.last)
        #expect(row.id == entry.id && action.title == "Set Hotkey…")
        model.actionsVisible = true
        model.perform(action, on: row)
        #expect(performer.effects == [.configureHotKey(entry.id)])
        #expect(dismissals == 1 && model.stack.count == 1)
        #expect(usage.history.records.isEmpty)
        #expect(await runner.calls.isEmpty)
    }

    @Test func focusRequests() async throws {
        defer { cleanUp() }
        let single = try await open(
            try fixture.writeMetadata("", fields: [#"argument1 {"placeholder":"a"}"#]), TestScriptRunner()
        )
        #expect(single.focusRequest == 0)
        single.perform(command: ScreenCommand.tab)
        #expect(single.focusRequest == 1 && single.focusedArgument == 0)
        single.perform(command: ScreenCommand.backTab)
        #expect(single.focusRequest == 2)
        single.perform(command: "run-script")
        #expect(single.errorMessage == "Enter a." && single.focusRequest == 3)
        single.teardown()
        single.requestArgumentFocus()
        #expect(single.focusRequest == 3)
        let none = try await open(try fixture.writeMetadata(""), TestScriptRunner())
        none.requestArgumentFocus()
        none.perform(command: ScreenCommand.tab)
        #expect(none.focusRequest == 0)
    }

    /// The whole panel content in a window, as `PanelController` hosts it.
    @MainActor
    private final class HostedLauncher {
        let host: NSHostingView<LauncherRootView>
        let window: NSWindow

        init(_ model: LauncherModel) {
            host = NSHostingView(rootView: LauncherRootView(model: model, onHeightChange: { _ in }))
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: 500)
            window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        private func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields(in: $0) }
        }

        func search() throws -> LauncherTextField {
            try #require(fields(in: host).lazy.compactMap { $0 as? LauncherTextField }.first)
        }

        func arguments(_ placeholder: String) -> [NSTextField] {
            fields(in: host).filter {
                !($0 is LauncherTextField) && $0.placeholderAttributedString?.string == placeholder
            }
        }

        /// Lets SwiftUI redraw and pending focus requests run for a while.
        func settle() async throws {
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
        }

        func wait(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            #expect(condition())
        }
    }

    @Test func searchBarClickReturnsToTheTextArgument() async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner())
        let text = try fixture.writeMetadata("", fields: [#"argument1 {"placeholder":"a"}"#], name: "a.sh")
        let dropdown = try fixture.writeMetadata("", fields: [
            #"argument1 {"type":"dropdown","placeholder":"d","data":[{"title":"One","value":"1"}]}"#,
            #"argument2 {"placeholder":"e"}"#,
        ], name: "b.sh")
        let plain = try fixture.write("", name: "c.sh")
        store.setDirectory(fixture.directory)
        await store.refreshed()
        model.push(.scriptInput, query: text.id)
        let hosted = HostedLauncher(model)
        defer { hosted.window.close() }
        try await hosted.wait { hosted.arguments("a").first?.currentEditor() != nil }
        let screen = try #require(model.top as? ScriptInputScreenModel)
        screen.setText("typed", at: 0)
        try await hosted.wait { hosted.arguments("a").first?.stringValue == "typed" }
        let search = try hosted.search()
        let before = screen.focusRequest
        #expect(hosted.window.makeFirstResponder(search))
        #expect(screen.focusRequest == before + 1)
        #expect(hosted.arguments("a").first?.currentEditor() == nil)
        try await hosted.wait { hosted.arguments("a").first?.currentEditor() != nil }
        try await hosted.settle()
        #expect(hosted.arguments("a").first?.currentEditor() != nil && search.currentEditor() == nil)
        #expect(screen.texts == ["typed"])

        for entry in [dropdown, plain] {
            model.pop()
            model.push(.scriptInput, query: entry.id)
            try await hosted.settle()
            let opened = try #require(model.top as? ScriptInputScreenModel)
            let requests = opened.focusRequest
            hosted.window.makeFirstResponder(nil)
            #expect(hosted.window.makeFirstResponder(search))
            try await hosted.settle()
            #expect(search.currentEditor() != nil, "\(entry.id)")
            #expect(opened.focusRequest == requests)
        }
    }

    /// A hotkey for one script while another is showing: the password must never land in the old plain field.
    @Test func anotherScriptGetsItsOwnArgumentFields() async throws {
        defer { cleanUp() }
        let model = launcher(TestScriptRunner())
        let first = try fixture.writeMetadata("", fields: [#"argument1 {"type":"text","placeholder":"a"}"#], name: "a.sh")
        let second = try fixture.writeMetadata("", fields: [#"argument1 {"type":"password","placeholder":"b"}"#], name: "b.sh")
        store.setDirectory(fixture.directory)
        await store.refreshed()
        model.prepareForShow(opening: .scriptInput, query: first.id)
        let hosted = HostedLauncher(model)
        defer { hosted.window.close() }
        try await hosted.wait { hosted.arguments("a").first?.currentEditor() != nil }

        model.prepareForShow(opening: .scriptInput, query: second.id)
        let search = try hosted.search()
        #expect(hosted.window.makeFirstResponder(search))
        try await hosted.wait { hosted.arguments("b").first?.currentEditor() != nil }
        try await hosted.settle()
        let fields = hosted.arguments("b")
        #expect(fields.count == 1)
        #expect(fields.first is NSSecureTextField)
        #expect(fields.first?.currentEditor() != nil)
        #expect(hosted.arguments("a").isEmpty)
    }
}
