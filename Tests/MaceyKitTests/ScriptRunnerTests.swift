import Darwin
import Foundation
@testable import MaceyKit
import Testing

struct ScriptFixture {
    let directory: URL

    init() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("Scripts \(UUID())", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: path.path, isDirectory: true)
    }

    func write(_ source: String, name: String = "Test.sh") throws -> ScriptEntry {
        let url = directory.appendingPathComponent(name)
        try source.write(to: url, atomically: true, encoding: .utf8)
        return ScriptEntry(url: url)
    }

    /// Writes a script with valid metadata plus `fields`, then reads it back the way a scan does.
    func writeMetadata(
        _ source: String, fields: [String] = [], mode: String = "fullOutput", shebang: String? = nil,
        name: String = "Test.sh"
    ) throws -> ScriptEntry {
        let header = ["schemaVersion 1", "title Titled", "mode \(mode)"] + fields
        let lines = [shebang].compactMap { $0 } + header.map { "# @raycast.\($0)" } + [source]
        let url = try write(lines.joined(separator: "\n"), name: name).url
        return try #require(ScriptDiscovery.entry(for: url, in: directory, home: directory))
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ScriptRunnerTests {
    @Test(arguments: ["", "  \"'; $(touch marker) & * \\ $HOME  "])
    func oneLiteralArgument(_ input: String) async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let entry = try fixture.write(#"printf '%s|%s|%s' "$#" "$(pwd -P)" "$1""#, name: "Two words.sh")
        let result = try await ScriptRunner().run(entry, in: fixture.directory, arguments: [input])
        let physical = try #require(realpath(fixture.directory.path, nil))
        defer { free(physical) }
        #expect(result == ScriptOutput(text: "1|\(String(cString: physical))|\(input)", truncated: false, end: .exited(0)))
        #expect(!fixture.exists("marker"))
    }

    @Test func emptyOutputAndDiagnostics() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let runner = ScriptRunner()
        let silent = try fixture.write("read value || exit 0")
        let result = try await runner.run(silent, in: fixture.directory, arguments: [""])
        #expect(result == ScriptOutput(text: "", truncated: false, end: .exited(0)))
        let failed = try fixture.write("printf 'out'; printf 'err' >&2; exit 7")
        let diagnostic = try await runner.run(failed, in: fixture.directory, arguments: [""])
        #expect(diagnostic == ScriptOutput(text: "outerr", truncated: false, end: .exited(7)))
        let killed = try fixture.write("kill -TERM $$")
        let signal = try await runner.run(killed, in: fixture.directory, arguments: [""])
        #expect(signal.end == .signaled(SIGTERM))
    }

    @Test func boundedCapture() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let large = try fixture.write("printf 'start'; /bin/dd if=/dev/zero bs=65536 count=32 2>/dev/null")
        let output = try await ScriptRunner(timeout: .seconds(5)).run(large, in: fixture.directory, arguments: [""])
        #expect(output.end == .exited(0))
        #expect(output.truncated)
        #expect(output.text.utf8.count == 65_536)
        #expect(output.text.hasPrefix("start"))
        let invalid = try fixture.write(#"printf '\377abc'"#)
        let small = try await ScriptRunner(outputLimit: 2).run(invalid, in: fixture.directory, arguments: [""])
        #expect(small == ScriptOutput(text: "�a", truncated: true, end: .exited(0)))
    }

    @Test func rejectsInvalidPathsAndInput() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let other = try ScriptFixture()
        defer { other.remove() }
        let entry = try fixture.write("touch marker")
        let runner = ScriptRunner()
        await #expect(throws: (any Error).self) {
            try await runner.run(entry, in: other.directory, arguments: [""])
        }
        await #expect(throws: (any Error).self) {
            try await runner.run(entry, in: fixture.directory, arguments: ["bad\0input"])
        }
        let target = try other.write("touch marker")
        try FileManager.default.removeItem(at: entry.url)
        try FileManager.default.createSymbolicLink(at: entry.url, withDestinationURL: target.url)
        await #expect(throws: (any Error).self) {
            try await runner.run(entry, in: fixture.directory, arguments: [""])
        }
        #expect(!fixture.exists("marker"))
        #expect(!other.exists("marker"))
    }

    @Test func cancellationBeforeLaunch() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let entry = try fixture.write("touch marker")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ScriptRunner().run(entry, in: fixture.directory, arguments: [""])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!fixture.exists("marker"))
    }

    @Test func continuousOutputTimesOut() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let entry = try fixture.write("/usr/bin/yes")
        let output = try await ScriptRunner(timeout: .milliseconds(300)).run(entry, in: fixture.directory, arguments: [""])
        #expect(output.end == .timedOut)
        #expect(output.truncated)
    }

    /// Goes by the script's own marks, never by how fast it starts: on the CI runner that can take seconds.
    @Test(arguments: [true, false])
    func stopsForegroundChild(cancel: Bool) async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let entry = try fixture.write("""
            echo $$ > leader
            /bin/sh -c 'trap "" TERM; echo $$ > child; touch ready; sleep 60; touch delayed'
            touch finished
            """)
        let runner = ScriptRunner(timeout: .seconds(cancel ? 60 : 8))
        let task = Task { try await runner.run(entry, in: fixture.directory, arguments: [""]) }
        defer { task.cancel() }
        let start = ContinuousClock.now
        while !fixture.exists("ready"), ContinuousClock.now < start + .seconds(30) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(fixture.exists("ready"))
        let ready = ContinuousClock.now
        if cancel {
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            let result = try await task.value
            #expect(result.end == .timedOut)
        }
        // Long before the child would have ended by itself.
        #expect(ContinuousClock.now < ready + .seconds(40))
        for name in ["leader", "child"] {
            let text = try String(contentsOf: fixture.directory.appendingPathComponent(name), encoding: .utf8)
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(try await isGone(pid), "\(name) is still running")
        }
        #expect(!fixture.exists("delayed"))
        #expect(!fixture.exists("finished"))
    }

    /// Waits for launchd to collect a process whose parent was killed too.
    private func isGone(_ pid: Int32) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if kill(pid, 0) == -1, errno == ESRCH { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func threeLiteralArguments() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let entry = try fixture.writeMetadata(#"printf '%s\n' "$#" "$1" "$2" "$3""#)
        let arguments = ["$(touch marker)", "`touch marker`; *", #" "a" 'b' \ $HOME && x "#]
        let result = try await ScriptRunner(home: fixture.directory)
            .run(entry, in: fixture.directory, arguments: arguments)
        #expect(result.text == "3\n" + arguments.map { $0 + "\n" }.joined())
        #expect(!fixture.exists("marker"))
        await #expect(throws: (any Error).self) {
            try await ScriptRunner().run(entry, in: fixture.directory, arguments: ["a", "bad\0input"])
        }
    }

    @Test func shebangInterpreters() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let runner = ScriptRunner(home: fixture.directory)
        let bash = try fixture.writeMetadata(
            #"values=("$1" two); printf '%s|%s' "${BASH##*/}" "${values[0]}""#, shebang: "#!/bin/bash"
        )
        let first = try await runner.run(bash, in: fixture.directory, arguments: ["one"])
        #expect(first == ScriptOutput(text: "bash|one", truncated: false, end: .exited(0)))
        // awk reads the file through its shebang arguments, so this passes only if /bin/sh is not involved.
        let awk = try fixture.writeMetadata(
            #"BEGIN { printf "%s|%s", ARGC, ARGV[1] }"#, shebang: "#!/usr/bin/env awk -f", name: "report.awk"
        )
        let second = try await runner.run(awk, in: fixture.directory, arguments: ["a b"])
        #expect(second == ScriptOutput(text: "2|a b", truncated: false, end: .exited(0)))
    }

    @Test func workingDirectory() async throws {
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let runner = ScriptRunner(home: fixture.directory)
        let sub = fixture.directory.appendingPathComponent("sub dir", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        for (path, expected) in [("sub dir", "sub dir"), ("~/sub dir", "sub dir"), ("~", nil), (nil, nil)] {
            let fields = path.map { ["currentDirectoryPath \($0)"] } ?? []
            let entry = try fixture.writeMetadata("printf x > here; pwd -P", fields: fields)
            let output = try await runner.run(entry, in: fixture.directory, arguments: [])
            #expect(output.end == .exited(0))
            let here = expected.map { "\($0)/here" } ?? "here"
            #expect(fixture.exists(here))
            try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent(here))
        }
        for path in ["missing", "Test.sh"] {
            let entry = try fixture.writeMetadata("touch marker", fields: ["currentDirectoryPath \(path)"])
            let error = await #expect(throws: CocoaError.self) {
                try await runner.run(entry, in: fixture.directory, arguments: [])
            }
            #expect(error?.code == .fileNoSuchFile)
        }
        #expect(!fixture.exists("marker"))
    }

    @Test func searchPath() async throws {
        let base = "/usr/bin:/bin:/usr/sbin:/sbin"
        #expect(ScriptRunner.searchPath(nil) == base + ":/usr/local/bin:/opt/homebrew/bin")
        #expect(ScriptRunner.searchPath("") == base + ":/usr/local/bin:/opt/homebrew/bin")
        #expect(ScriptRunner.searchPath("/opt/homebrew/bin:/bin") == "/opt/homebrew/bin:/bin:/usr/local/bin")
        #expect(ScriptRunner.searchPath("/usr/local/bin:/opt/homebrew/bin") == "/usr/local/bin:/opt/homebrew/bin")
        let fixture = try ScriptFixture()
        defer { fixture.remove() }
        let runner = ScriptRunner(home: fixture.directory)
        let inherited = ProcessInfo.processInfo.environment["PATH"]
        let titled = try fixture.writeMetadata(#"printf %s "$PATH""#)
        let extended = try await runner.run(titled, in: fixture.directory, arguments: [])
        #expect(extended.text == ScriptRunner.searchPath(inherited))
        let plain = try fixture.write(#"printf %s "$PATH""#)
        let unchanged = try await runner.run(plain, in: fixture.directory, arguments: [""])
        if let inherited { #expect(unchanged.text == inherited) }
    }
}
