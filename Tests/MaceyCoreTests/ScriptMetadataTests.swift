import Foundation
import MaceyCore
import Testing

struct ScriptMetadataTests {
    private let folder = URL(fileURLWithPath: "/scripts", isDirectory: true)
    private let home = URL(fileURLWithPath: "/home/me", isDirectory: true)

    /// Valid required fields followed by `lines`, each without its comment prefix.
    private func parse(_ lines: String...) -> ScriptMetadata? {
        let fields = ["schemaVersion 1", "title Test", "mode compact"] + lines
        return ScriptMetadata.parse(fields.map { "# @raycast.\($0)" }.joined(separator: "\n"))
    }

    @Test func allFields() throws {
        let metadata = try #require(ScriptMetadata.parse("""
            #!/bin/bash
            #
            # @raycast.schemaVersion 1
              #   @raycast.title   Search Flights\u{20}\u{20}
            // @raycast.mode silent
            //@raycast.packageName\tWeb Searches
            # @raycast.icon 🛩
            # @raycast.currentDirectoryPath ~/work
            # @raycast.needsConfirmation TRUE
            # @raycast.platform macos
            # @raycast.argument1 { "type": "text", "placeholder": "from", "percentEncoded": true, "extra": 1 }
            # @raycast.argument2 { "placeholder": "key", "secure": true, "optional": true }
            # @raycast.argument3 { "type": "dropdown", "placeholder": "seat", "data": [{"title": "Aisle", "value": "a"}] }
            # @raycast.author Someone
            # @raycast.title Second title
            echo @raycast.mode compact
            """))
        #expect(metadata.title == "Search Flights")
        #expect(metadata.mode == .silent)
        #expect(metadata.packageName == "Web Searches")
        #expect(metadata.icon == .emoji("🛩"))
        #expect(metadata.currentDirectoryPath == "~/work")
        #expect(metadata.needsConfirmation)
        #expect(metadata.arguments.map(\.kind) == [.text, .password, .dropdown])
        #expect(metadata.arguments.map(\.placeholder) == ["from", "key", "seat"])
        #expect(metadata.arguments.map(\.isOptional) == [false, true, false])
        #expect(metadata.arguments.map(\.percentEncoded) == [true, false, false])
        #expect(metadata.arguments.map { $0.choices.map(\.title) } == [[], [], ["Aisle"]])
        #expect(metadata.arguments[2].choices.first?.value == "a")
    }

    @Test func requiredFieldsAndDefaults() throws {
        let metadata = try #require(parse())
        #expect(metadata.packageName == nil && metadata.icon == nil && metadata.currentDirectoryPath == nil)
        #expect(!metadata.needsConfirmation && metadata.arguments.isEmpty)
        for source in [
            "", "echo hi",
            "# @raycast.title A\n# @raycast.mode compact",
            "# @raycast.schemaVersion 2\n# @raycast.title A\n# @raycast.mode compact",
            "# @raycast.schemaVersion 1\n# @raycast.mode compact",
            "# @raycast.schemaVersion 1\n# @raycast.title   \n# @raycast.mode compact",
            "# @raycast.schemaVersion 1\n# @raycast.title A",
            "# @raycast.schemaVersion 1\n# @raycast.title A\n# @raycast.mode Compact",
            "@raycast.schemaVersion 1\n@raycast.title A\n@raycast.mode compact",
        ] {
            #expect(ScriptMetadata.parse(source) == nil, "\(source)")
        }
        #expect(parse("platform windows") == nil)
        #expect(parse("platform macos") != nil)
        #expect(parse("needsConfirmation yes")?.needsConfirmation == false)
        #expect(parse("packageName   ", "packageName Later")?.packageName == "Later")
    }

    @Test func windowsLineEndings() {
        let source = "#!/bin/sh\r\n# @raycast.schemaVersion 1\r\n# @raycast.title A b\r\n# @raycast.mode inline\r\n"
        #expect(ScriptMetadata.parse(source)?.title == "A b")
        #expect(ScriptMetadata.parse(source)?.mode == .inline)
    }

    @Test(arguments: [
        "text", "[]", "{}", #"{"type":"text"}"#, #"{"placeholder":""}"#, #"{"placeholder":1}"#,
        #"{"type":"number","placeholder":"a"}"#, #"{"type":1,"placeholder":"a"}"#,
        #"{"type":null,"placeholder":"a"}"#,
        #"{"placeholder":"a","optional":"true"}"#, #"{"placeholder":"a","optional":1}"#,
        #"{"placeholder":"a","percentEncoded":0}"#, #"{"placeholder":"a","secure":"no"}"#,
        #"{"type":"dropdown","placeholder":"a"}"#, #"{"type":"dropdown","placeholder":"a","data":[]}"#,
        #"{"type":"dropdown","placeholder":"a","data":[{"title":"b"}]}"#,
        #"{"type":"dropdown","placeholder":"a","data":[{"title":"b","value":1}]}"#,
        #"{"placeholder":"a","data":"b"}"#, #"{"placeholder":"a""#,
    ])
    func invalidArgument(_ json: String) {
        #expect(parse("argument1 \(json)") == nil)
    }

    @Test func argumentNumbering() {
        let valid = #"{"placeholder":"a"}"#
        #expect(parse("argument2 \(valid)") == nil)
        #expect(parse("argument1 \(valid)", "argument3 \(valid)") == nil)
        #expect(parse("argument1 \(valid)", "argument2 {}") == nil)
        #expect(parse("argument2 \(valid)", "argument1 \(valid)")?.arguments.count == 2)
        #expect(parse("argument1 \(valid)", "argument4 {}")?.arguments.count == 1)
    }

    @Test func percentEncoding() throws {
        let plain = try #require(parse(#"argument1 {"placeholder":"a"}"#)?.arguments.first)
        let encoded = try #require(parse(#"argument1 {"placeholder":"a","percentEncoded":true}"#)?.arguments.first)
        #expect(plain.encoded("a b&c") == "a b&c")
        #expect(encoded.encoded("aZ09-._~") == "aZ09-._~")
        #expect(encoded.encoded("a b&c/+é") == "a%20b%26c%2F%2B%C3%A9")
        #expect(encoded.encoded("") == "")
    }

    @Test func iconSources() {
        #expect(parse("icon 🤖")?.icon == .emoji("🤖"))
        #expect(parse("icon 👨‍👩‍👧🇫🇷")?.icon == .emoji("👨‍👩‍👧🇫🇷"))
        #expect(parse("icon 🤖🤖🤖")?.icon == .file("🤖🤖🤖"))
        #expect(parse("icon a")?.icon == .file("a"))
        #expect(parse("icon images/logo.png")?.icon == .file("images/logo.png"))
        #expect(parse("icon HTTPS://example.com/a.png")?.icon == .unsupported)
        #expect(parse("icon http://example.com/a.png")?.icon == .unsupported)
        #expect(parse("icon light.png", "iconDark dark.png")?.icon == .file("dark.png"))
    }

    @Test func paths() throws {
        func path(_ value: String) -> String {
            ScriptMetadata.resolve(path: value, scriptFolder: folder, home: home).path
        }
        #expect(path("~") == "/home/me")
        #expect(path("~/a b/c") == "/home/me/a b/c")
        #expect(path("/opt/x") == "/opt/x")
        #expect(path("images/a.png") == "/scripts/images/a.png")
        #expect(path("./a/../b") == "/scripts/b")
        #expect(path("..") == "/")
        #expect(path("~other") == "/scripts/~other")
        let plain = try #require(parse())
        #expect(plain.workingDirectory(scriptFolder: folder, home: home) == folder)
        let moved = try #require(parse("currentDirectoryPath ~/work"))
        #expect(moved.workingDirectory(scriptFolder: folder, home: home).path == "/home/me/work")
    }

    @Test func interpreters() {
        func resolve(_ line: String, _ fileExtension: String = "py") -> ScriptInterpreter? {
            ScriptInterpreter.resolve(firstLine: line, fileExtension: fileExtension)
        }
        #expect(resolve("#!/bin/bash")?.executable == "/bin/bash")
        #expect(resolve("#!/bin/bash")?.arguments == [])
        let env = resolve("#! \t/usr/bin/env  python3\t-u ", "sh")
        #expect(env?.executable == "/usr/bin/env")
        #expect(env?.arguments == ["python3", "-u"])
        #expect(resolve("#!python3", "sh") == nil)
        #expect(resolve("#!", "sh") == nil)
        #expect(resolve("echo", "sh") == .shell)
        #expect(ScriptInterpreter.shell.executable == "/bin/sh" && ScriptInterpreter.shell.arguments.isEmpty)
        #expect(resolve("tell app", "applescript")?.executable == "/usr/bin/osascript")
        #expect(resolve("print()") == nil)
        #expect(resolve("", "") == nil)
    }

    @Test func stripsEscapeSequences() {
        #expect(ScriptOutputText.strippingANSI("plain\r\ntext") == "plain\r\ntext")
        #expect(ScriptOutputText.strippingANSI("\u{1B}[31;42mred\u{1B}[0m é") == "red é")
        #expect(ScriptOutputText.strippingANSI("\u{1B}[38:2:1:2:3mx\u{1B}[2K") == "x")
        #expect(ScriptOutputText.strippingANSI("\u{1B}]0;title\u{07}a\u{1B}]8;;url\u{1B}\\b") == "ab")
        #expect(ScriptOutputText.strippingANSI("\u{1B}(Ba\u{1B}7b\u{1B}") == "ab")
        #expect(ScriptOutputText.strippingANSI("\u{1B}]unfinished\nnext") == "\nnext")
        #expect(ScriptOutputText.strippingANSI("a\u{1B}[31") == "a")
    }

    @Test func lastLine() {
        #expect(ScriptOutputText.lastLine("") == "")
        #expect(ScriptOutputText.lastLine(" \n\t\r\n") == "")
        #expect(ScriptOutputText.lastLine("one\ntwo\n\n  \n") == "two")
        #expect(ScriptOutputText.lastLine("one\r\ntwo\r\n") == "two")
        #expect(ScriptOutputText.lastLine("start\n 10%\r 50%\r100%") == "100%")
        let limit = ScriptOutputText.lastLineLimit
        let exact = String(repeating: "é", count: limit)
        #expect(ScriptOutputText.lastLine(exact) == exact)
        let cut = ScriptOutputText.lastLine(exact + "x")
        #expect(cut.count == limit)
        #expect(cut == exact.dropLast() + "…")
    }

    @Test func displayPerMode() {
        let text = "\u{1B}[1mone\u{1B}[0m\ntwo\u{1B}[0m\n\u{1B}[0m\n"
        #expect(ScriptOutputText.display(text, mode: .fullOutput) == "one\ntwo\n\n")
        for mode in [ScriptMode.compact, .silent, .inline] {
            #expect(ScriptOutputText.display(text, mode: mode) == "two")
        }
    }
}
