import Foundation

public enum ScriptMode: String, Sendable {
    case fullOutput, compact, silent, inline
}

/// One typed value a script asks for before it runs.
public struct ScriptArgument: Hashable, Sendable {
    public enum Kind: String, Sendable { case text, password, dropdown }

    public struct Choice: Hashable, Sendable {
        public let title: String
        public let value: String
    }

    public let kind: Kind
    public let placeholder: String
    public let isOptional: Bool
    public let percentEncoded: Bool
    /// Non-empty only for `.dropdown`.
    public let choices: [Choice]

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Percent-encodes `value` when `percentEncoded` is set.
    public func encoded(_ value: String) -> String {
        guard percentEncoded else { return value }
        return value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? value
    }

    /// nil when the JSON is malformed or a known field is missing or has the wrong type.
    fileprivate static func parse(_ json: String) -> ScriptArgument? {
        guard let fields = try? JSONDecoder().decode(Fields.self, from: Data(json.utf8)),
              !fields.placeholder.isEmpty else { return nil }
        var kind = Kind.text
        if let type = fields.type {
            guard let known = Kind(rawValue: type) else { return nil }
            kind = known
        }
        if kind == .text, fields.secure { kind = .password }
        if kind == .dropdown, fields.choices.isEmpty { return nil }
        return ScriptArgument(
            kind: kind,
            placeholder: fields.placeholder,
            isOptional: fields.optional,
            percentEncoded: fields.percentEncoded,
            choices: kind == .dropdown ? fields.choices : []
        )
    }

    private struct Fields: Decodable {
        struct Item: Decodable {
            let title: String
            let value: String
        }

        enum Key: String, CodingKey { case type, placeholder, optional, percentEncoded, secure, data }

        let type: String?
        let placeholder: String
        let optional: Bool
        let percentEncoded: Bool
        let secure: Bool
        let choices: [Choice]

        /// Checks `contains` rather than using `decodeIfPresent`, so that `null` counts as a wrong type.
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            func flag(_ key: Key) throws -> Bool {
                try values.contains(key) ? values.decode(Bool.self, forKey: key) : false
            }
            type = try values.contains(.type) ? values.decode(String.self, forKey: .type) : nil
            placeholder = try values.decode(String.self, forKey: .placeholder)
            optional = try flag(.optional)
            percentEncoded = try flag(.percentEncoded)
            secure = try flag(.secure)
            let items = try values.contains(.data) ? values.decode([Item].self, forKey: .data) : []
            choices = items.map { Choice(title: $0.title, value: $0.value) }
        }
    }
}

public enum ScriptIconSource: Hashable, Sendable {
    case emoji(String)
    case file(String)
    case unsupported

    fileprivate init(_ value: String) {
        let lowercased = value.lowercased()
        if value.count <= 2, !value.unicodeScalars.contains(where: \.isASCII) {
            self = .emoji(value)
        } else if lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") {
            self = .unsupported
        } else {
            self = .file(value)
        }
    }
}

/// The Raycast metadata comments at the top of a script.
public struct ScriptMetadata: Hashable, Sendable {
    /// How many bytes from the start of a file are searched for metadata.
    public static let scanLimit = 16_384

    public let title: String
    public let mode: ScriptMode
    public let packageName: String?
    /// From `iconDark` when present, else `icon`.
    public let icon: ScriptIconSource?
    public let currentDirectoryPath: String?
    public let needsConfirmation: Bool
    /// Zero to three, in the order they are passed to the script.
    public let arguments: [ScriptArgument]

    /// nil when `source` has no metadata, or metadata that is incomplete, invalid or for another platform.
    public static func parse(_ source: String) -> ScriptMetadata? {
        var values: [String: String] = [:]
        // Splits on scalars because Swift treats "\r\n" as one Character.
        for line in source.unicodeScalars.split(separator: "\n") {
            guard let (key, value) = field(String(line)), values[key] == nil else { continue }
            values[key] = value
        }
        guard values["schemaVersion"] == "1", let title = values["title"],
              let mode = values["mode"].flatMap(ScriptMode.init(rawValue:)),
              values["platform"] ?? "macos" == "macos" else { return nil }
        let sources = (1...3).map { values["argument\($0)"] }
        let present = sources.prefix { $0 != nil }.compactMap { $0 }
        guard present.count == sources.compactMap({ $0 }).count else { return nil }
        let arguments = present.compactMap(ScriptArgument.parse)
        guard arguments.count == present.count else { return nil }
        return ScriptMetadata(
            title: title,
            mode: mode,
            packageName: values["packageName"],
            icon: (values["iconDark"] ?? values["icon"]).map(ScriptIconSource.init),
            currentDirectoryPath: values["currentDirectoryPath"],
            needsConfirmation: values["needsConfirmation"]?.lowercased() == "true",
            arguments: arguments
        )
    }

    /// The key and value of a `# @raycast.key value` or `// @raycast.key value` line.
    private static func field(_ line: String) -> (key: String, value: String)? {
        var rest = line.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if rest.hasPrefix("#") {
            rest = rest.dropFirst()
        } else if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
        } else {
            return nil
        }
        rest = rest.drop(while: \.isWhitespace)
        let prefix = "@raycast."
        guard rest.hasPrefix(prefix) else { return nil }
        rest = rest.dropFirst(prefix.count)
        guard let end = rest.firstIndex(where: \.isWhitespace) else { return nil }
        let value = rest[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : (String(rest[..<end]), value)
    }

    /// `path` as an absolute URL: `~` is under `home`, a relative path is under `scriptFolder`.
    public static func resolve(path: String, scriptFolder: URL, home: URL) -> URL {
        let full: String
        if path == "~" || path.hasPrefix("~/") {
            full = home.path + path.dropFirst()
        } else if path.hasPrefix("/") {
            full = path
        } else {
            full = scriptFolder.path + "/" + path
        }
        return URL(fileURLWithPath: full, isDirectory: false).standardized
    }

    public func workingDirectory(scriptFolder: URL, home: URL) -> URL {
        guard let currentDirectoryPath else { return scriptFolder }
        return Self.resolve(path: currentDirectoryPath, scriptFolder: scriptFolder, home: home)
    }
}

/// The program that reads a script.
public struct ScriptInterpreter: Hashable, Sendable {
    /// An absolute path.
    public let executable: String
    /// Shebang arguments, placed before the script path.
    public let arguments: [String]

    public static let shell = ScriptInterpreter(executable: "/bin/sh", arguments: [])

    /// From the shebang in `firstLine`, or from the extension when there is no shebang.
    public static func resolve(firstLine: String, fileExtension: String) -> ScriptInterpreter? {
        if firstLine.hasPrefix("#!") {
            let tokens = firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let executable = tokens.first, executable.hasPrefix("/") else { return nil }
            return ScriptInterpreter(executable: executable, arguments: Array(tokens.dropFirst()))
        }
        switch fileExtension {
        case "sh": return .shell
        case "applescript": return ScriptInterpreter(executable: "/usr/bin/osascript", arguments: [])
        default: return nil
        }
    }
}

/// Turns captured script output into the text a result shows.
public enum ScriptOutputText {
    /// The most Characters `lastLine` returns.
    public static let lastLineLimit = 300

    /// Removes terminal escape sequences, such as colours and window titles.
    public static func strippingANSI(_ text: String) -> String {
        let escape: Unicode.Scalar = "\u{1B}"
        let scalars = text.unicodeScalars
        guard scalars.contains(escape) else { return text }
        var output = String.UnicodeScalarView()
        var index = scalars.startIndex

        func skip(_ range: ClosedRange<UInt32>) {
            while index < scalars.endIndex, range.contains(scalars[index].value) {
                index = scalars.index(after: index)
            }
        }
        func skipOne(_ range: ClosedRange<UInt32>) {
            if index < scalars.endIndex, range.contains(scalars[index].value) {
                index = scalars.index(after: index)
            }
        }

        while index < scalars.endIndex {
            let scalar = scalars[index]
            index = scalars.index(after: index)
            guard scalar == escape else {
                output.append(scalar)
                continue
            }
            guard index < scalars.endIndex else { break }
            if scalars[index] == "[" {
                index = scalars.index(after: index)
                skip(0x20...0x3F)
                skipOne(0x40...0x7E)
            } else if scalars[index] == "]" {
                // Ends at BEL or ESC \. An unfinished one stops at the end of its line.
                while index < scalars.endIndex, !["\u{07}", "\n", escape].contains(scalars[index]) {
                    index = scalars.index(after: index)
                }
                skipOne(0x07...0x07)
            } else {
                skip(0x20...0x2F)
                skipOne(0x30...0x7E)
            }
        }
        return String(output)
    }

    /// The last line with visible text, trimmed and cut to `lastLineLimit`; "" when there is none.
    /// A carriage return also ends a line, so a redrawn progress line gives its final state.
    public static func lastLine(_ text: String) -> String {
        let lines = text.unicodeScalars.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for line in lines.reversed() {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return trimmed.count > lastLineLimit ? trimmed.prefix(lastLineLimit - 1) + "…" : trimmed
        }
        return ""
    }

    public static func display(_ text: String, mode: ScriptMode) -> String {
        let plain = strippingANSI(text)
        switch mode {
        case .fullOutput: return plain
        case .compact, .silent, .inline: return lastLine(plain)
        }
    }
}
