import Foundation

/// What one QR code in an image says. The password of a Wi-Fi code and the secret of a login code are left out:
/// `init?(payload:)` keeps only a description of such a code. A field added later must be optional and never an
/// enum: a value an older build cannot decode empties its clipboard history.
public struct ImageCode: Codable, Hashable, Sendable {
    /// What the code says; for a withheld code only its description.
    public var text: String
    /// True when the code held a password or secret, which was not kept. nil otherwise.
    public var withheld: Bool?

    public init(text: String, withheld: Bool? = nil) {
        self.text = text
        self.withheld = withheld
    }

    /// nil when `payload` is empty or white space.
    public init?(payload: String) {
        guard !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let scalars = payload.unicodeScalars
        guard let colon = scalars.firstIndex(of: ":") else {
            self.init(text: payload)
            return
        }
        let rest = scalars[scalars.index(after: colon)...]
        switch Self.scheme(scalars[..<colon]) {
        case "wifi":
            let network = Self.networkName(rest)
            self.init(text: "Wi-Fi network\(network.map { ": " + $0 } ?? "") (password not kept)", withheld: true)
        case "otpauth", "otpauth-migration":
            let label = Self.loginLabel(rest)
            self.init(text: "Login code setup\(label.map { ": " + $0 } ?? "") (secret not kept)", withheld: true)
        default:
            self.init(text: payload)
        }
    }

    // MARK: Secrets

    /// `text` in lower case without white space, control and format characters.
    private static func scheme(_ text: Substring.UnicodeScalarView) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text where !scalar.properties.isWhitespace {
            switch scalar.properties.generalCategory {
            case .control, .format: continue
            default: kept.append(scalar)
            }
        }
        return String(kept).lowercased()
    }

    /// The `S:` field of what follows `WIFI:`. Fields end at a `;`, and `\` escapes the next character.
    /// nil when a code that escapes nothing could have put a part of the password in it.
    private static func networkName(_ text: Substring.UnicodeScalarView) -> String? {
        var fields = [String.UnicodeScalarView()]
        var escaped = false
        for scalar in text {
            if escaped {
                fields[fields.count - 1].append(scalar)
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else if scalar == ";" {
                fields.append(String.UnicodeScalarView())
            } else {
                fields[fields.count - 1].append(scalar)
            }
        }
        let names = fields.filter { $0.starts(with: "S:".unicodeScalars) }
        guard names.count == 1, let field = names.first else { return nil }
        let name = String(String.UnicodeScalarView(field.dropFirst(2)))
        return name.isEmpty || name.range(of: ";P:", options: .caseInsensitive) != nil ? nil : name
    }

    /// The percent-decoded text between `//<type>/` and the first `?` or `#` of what follows `otpauth:`.
    /// nil when it still looks like it holds parameters, one of which could be the secret.
    private static func loginLabel(_ text: Substring.UnicodeScalarView) -> String? {
        let path = text.prefix { $0 != "?" && $0 != "#" }
        guard path.starts(with: "//".unicodeScalars) else { return nil }
        let typed = path.dropFirst(2)
        guard let slash = typed.firstIndex(of: "/") else { return nil }
        let label = String(typed[typed.index(after: slash)...]).removingPercentEncoding ?? ""
        return label.isEmpty || label.contains(where: { "?#&=%".contains($0) }) ? nil : label
    }

    // MARK: Links

    private static let maxURLBytes = 2_048
    private static let maxHostBytes = 253
    private static let hostLabelLimit = 40

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The length of `http://` or `https://` when `text` starts with it, in any case.
    private static func schemeLength(_ text: String) -> Int? {
        ["http://", "https://"].first { text.prefix($0.count).lowercased() == $0 }?.count
    }

    /// Whether the trimmed text starts with `http://` or `https://`, in any case.
    public var looksLikeWebAddress: Bool {
        Self.schemeLength(trimmed) != nil
    }

    /// The link and its host, when the link is plain enough to open: no user name, no character outside
    /// printable ASCII, no `\`, and a host that everyone reads the same way.
    private var link: (url: URL, host: String)? {
        guard withheld != true else { return nil }
        let address = trimmed
        guard address.utf8.count <= Self.maxURLBytes,
              address.utf8.allSatisfy({ (0x21...0x7E).contains($0) && $0 != UInt8(ascii: "\\") }),
              let schemeLength = Self.schemeLength(address) else { return nil }
        let authority = address.dropFirst(schemeLength).prefix { !"/?#".contains($0) }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first.map(String.init), parts.count <= 2 else { return nil }
        if parts.count == 2 {
            guard !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) else { return nil }
        }
        // Every character is ASCII here.
        guard (1...Self.maxHostBytes).contains(host.utf8.count),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
              let first = host.first, let last = host.last, !".-".contains(first), !".-".contains(last),
              // `host` would decode an `xn--` host.
              let components = URLComponents(string: address), components.encodedHost == host,
              components.user == nil, components.password == nil, let url = components.url else { return nil }
        return (url, host)
    }

    /// The link Cmd K may open; nil for everything else.
    public var webURL: URL? {
        link?.url
    }

    /// The host of `webURL` in lower case. A long one shows its end, which says whose it is.
    public var hostLabel: String? {
        guard let host = link?.host.lowercased() else { return nil }
        return host.count > Self.hostLabelLimit ? "…" + host.suffix(Self.hostLabelLimit - 1) : host
    }

    // MARK: Display

    /// `text` with every character that is invisible or changes how others are shown as `<U+XXXX>`.
    public var displayText: String {
        var shown = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { continue }
            switch scalar.properties.generalCategory {
            case .control where scalar == "\n" || scalar == "\t":
                shown.append(scalar)
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                shown.append(contentsOf: "<U+\(String(format: "%04X", scalar.value))>".unicodeScalars)
            default:
                shown.append(scalar)
            }
        }
        return String(shown)
    }
}
