import Foundation
import MaceyCore
import Testing

struct ImageCodeTests {
    private let secret = "JBSWY3DPEHPK3PXP"

    private func json(_ code: ImageCode) throws -> String {
        String(decoding: try JSONEncoder().encode(code), as: UTF8.self)
    }

    // MARK: Payloads

    @Test func plainPayloadsAreKeptUnchanged() {
        for payload in ["hello", " two\nlines ", "https://example.com/?a=1", "mailto:a@example.com", "a: b", ":", "wifi"] {
            #expect(ImageCode(payload: payload) == ImageCode(text: payload))
        }
        for payload in ["", " ", "\n\t \r\n"] {
            #expect(ImageCode(payload: payload) == nil)
        }
    }

    @Test(arguments: [
        ("WIFI:T:WPA;S:Harbour;P:hunter22;;", "Wi-Fi network: Harbour (password not kept)"),
        (#"WIFI:S:Har\;bour\\ \"5\";T:WPA;P:hunter22;;"#, #"Wi-Fi network: Har;bour\ "5" (password not kept)"#),
        ("WIFI:T:WPA;P:hunter22;;", "Wi-Fi network (password not kept)"),
        ("WIFI:T:WPA;P:hunter22;S:;;", "Wi-Fi network (password not kept)"),
        (#"WIFI:T:WPA;P:a\;S:hunter22;;"#, "Wi-Fi network (password not kept)"),
        ("WIFI:", "Wi-Fi network (password not kept)"),
        // Made without escapes: a part of the password would end up in the name.
        (#"WIFI:S:Home\;P:hunter22;;"#, "Wi-Fi network (password not kept)"),
        (#"WIFI:S:Home\;p:hunter22;;"#, "Wi-Fi network (password not kept)"),
        ("WIFI:T:WPA;P:ab;S:hunter22;S:Harbour;;", "Wi-Fi network (password not kept)"),
        ("wifi:T:WPA;S:Harbour;P:hunter22;;", "Wi-Fi network: Harbour (password not kept)"),
        ("WiFi:T:WPA;S:Harbour;P:hunter22;;", "Wi-Fi network: Harbour (password not kept)"),
        ("WIFI\n:T:WPA;S:Harbour;P:hunter22;;", "Wi-Fi network: Harbour (password not kept)"),
    ])
    func wifiPasswordsAreNotKept(payload: String, text: String) throws {
        let code = try #require(ImageCode(payload: payload))
        #expect(code == ImageCode(text: text, withheld: true))
        #expect(try !json(code).contains("hunter22"))
    }

    @Test(arguments: [
        ("otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP", "Login code setup: Example:me (secret not kept)"),
        ("otpauth://totp/Big%20Example:me%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=Big",
         "Login code setup: Big Example:me@example.com (secret not kept)"),
        ("otpauth://totp/Example:me#secret=JBSWY3DPEHPK3PXP", "Login code setup: Example:me (secret not kept)"),
        ("OTPAUTH://TOTP/Example:me?secret=JBSWY3DPEHPK3PXP", "Login code setup: Example:me (secret not kept)"),
        ("OtpAuth://totp/Example:me?secret=JBSWY3DPEHPK3PXP", "Login code setup: Example:me (secret not kept)"),
        ("ot\tpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP", "Login code setup: Example:me (secret not kept)"),
        ("otpauth://totp?secret=JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth://totp/?secret=JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth:JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth://totp/Me%3Fsecret%3DJBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth://totp/Me%253Fsecret%253DJBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth://totp/Me&secret=JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("otpauth-migration://offline?data=JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
        ("Otpauth-Migration://offline?data=JBSWY3DPEHPK3PXP", "Login code setup (secret not kept)"),
    ])
    func loginSecretsAreNotKept(payload: String, text: String) throws {
        let code = try #require(ImageCode(payload: payload))
        #expect(code == ImageCode(text: text, withheld: true))
        #expect(try !json(code).contains(secret))
    }

    @Test(arguments: ["  \n ", "\u{200B}", "\u{FEFF}", "\u{200E}\r\n"])
    func secretsAfterInvisibleCharactersAreNotKept(lead: String) throws {
        for (payload, text) in [
            ("WIFI:T:WPA;S:Harbour;P:\(secret);;", "Wi-Fi network: Harbour (password not kept)"),
            ("otpauth://totp/Example:me?secret=\(secret)", "Login code setup: Example:me (secret not kept)"),
            ("otpauth-migration://offline?data=\(secret)", "Login code setup (secret not kept)"),
        ] {
            let code = try #require(ImageCode(payload: lead + payload))
            #expect(code == ImageCode(text: text, withheld: true))
            #expect(try !json(code).contains(secret))
        }
    }

    @Test func aSchemeAfterOtherWordsIsNoSecret() {
        let payload = "Scan WIFI:T:WPA;S:x;P:y;;"
        #expect(ImageCode(payload: payload) == ImageCode(text: payload))
    }

    // MARK: Links

    @Test(arguments: [
        ("https://example.com/@a?b#c", "example.com"), ("HTTP://EXAMPLE.com:8080", "example.com"),
        ("http://192.168.0.1/", "192.168.0.1"), ("https://xn--mnchen-3ya.de/", "xn--mnchen-3ya.de"),
        (" \nhttps://example.com\n", "example.com"), ("https://example.com?q=a@b", "example.com"),
    ])
    func plainLinksOpen(text: String, host: String) {
        let code = ImageCode(text: text)
        #expect(code.webURL?.absoluteString == text.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(code.hostLabel == host && code.looksLikeWebAddress)
    }

    @Test(arguments: [
        "https://user@evil.example/", "https://user:pass@evil.example/", #"https://good.example\@evil.example"#,
        "https://m\u{FC}nchen.de/", "https://ex\u{430}mple.com/", "https://example.com/\u{202E}gpj", "https://example.com/a b",
        "https://example.com/a\nb", "https://", "https:///path", "https://-a.example/", "https://a.example./",
        "https://a.example:/", "https://a.example:80:80/", "https://a.example:x/", "https://[::1]/", "https://a%2Eexample/",
        "https://a_b.example/",
    ])
    func otherAddressesDoNotOpen(text: String) {
        let code = ImageCode(text: text)
        #expect(code.webURL == nil && code.hostLabel == nil && code.looksLikeWebAddress)
    }

    @Test func onlyWebAddressesAreLinks() {
        for text in ["ftp://example.com/", "javascript:alert(1)", "example.com", "file:///etc/hosts", "https:/example.com", ""] {
            let code = ImageCode(text: text)
            #expect(code.webURL == nil && !code.looksLikeWebAddress, "\(text)")
        }
        #expect(ImageCode(text: "https://example.com/", withheld: true).webURL == nil)
        #expect(ImageCode(payload: "WIFI:S:https://example.com;P:x;;")?.webURL == nil)
    }

    @Test func linkLengthLimits() {
        let start = "https://example.com/"
        let longest = start + String(repeating: "a", count: 2_048 - start.utf8.count)
        #expect(ImageCode(text: longest).webURL != nil)
        #expect(ImageCode(text: longest + "a").webURL == nil && ImageCode(text: longest + "a").looksLikeWebAddress)

        func host(_ length: Int) -> String {
            String(String(repeating: "abcdefghi.", count: 30).prefix(length - 1)) + "z"
        }
        #expect(ImageCode(text: "https://\(host(253))/").webURL != nil)
        #expect(ImageCode(text: "https://\(host(254))/").webURL == nil)
    }

    @Test func longHostsShowTheirEnd() {
        func label(_ host: String) -> String? { ImageCode(text: "https://\(host)/").hostLabel }
        let forty = String(repeating: "a", count: 28) + ".Example.com"
        #expect(forty.count == 40 && label(forty) == forty.lowercased())
        #expect(label("bank.example." + forty) == "\u{2026}" + forty.lowercased().dropFirst())
    }

    // MARK: Display

    @Test func invisibleCharactersAreShown() {
        for (text, shown) in [
            ("a\r\nb\nc\td", "a\nb\nc\td"), ("a\rb", "a<U+000D>b"), ("\r\r\n", "<U+000D>\n"),
            ("gpj\u{202E}exe", "gpj<U+202E>exe"), ("a\u{200B}b\u{0}", "a<U+200B>b<U+0000>"),
            ("\u{2028}\u{2029}", "<U+2028><U+2029>"), ("\u{E000}\u{378}\u{10FFFF}", "<U+E000><U+0378><U+10FFFF>"),
            ("caf\u{E9} \u{65E5}\u{672C} \u{1F44D}", "caf\u{E9} \u{65E5}\u{672C} \u{1F44D}"),
        ] {
            #expect(ImageCode(text: text).displayText == shown)
        }
    }

    // MARK: Files

    @Test func keysAreWrittenOnlyWhenSet() throws {
        #expect(try json(ImageCode(text: "a")) == #"{"text":"a"}"#)
        let withheld = ImageCode(text: "a", withheld: true)
        #expect(try json(withheld).contains(#""withheld":true"#))
        #expect(try JSONDecoder().decode(ImageCode.self, from: Data(json(withheld).utf8)) == withheld)

        func item(_ codes: [ImageCode]?, failed: Bool? = nil) -> ClipItem {
            ClipItem(kind: .image, text: "", imageFile: "a.png", imageCodes: codes, imageCodesFailed: failed,
                     copiedAt: Date(timeIntervalSince1970: 1_800_000_000))
        }
        #expect(!String(decoding: try JSONEncoder().encode(item(nil)), as: UTF8.self).contains("imageCodes"))
        for item in [item([]), item([ImageCode(text: "a"), withheld]), item(nil, failed: true)] {
            #expect(try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(item)) == item)
        }
    }

    @Test func codeKeysDecodeToTheirState() throws {
        func state(_ keys: String, kind: String = "image") throws -> ImageCodesState? {
            let json = #"{"id":"00000000-0000-0000-0000-000000000001","kind":"\#(kind)","text":"","#
                + #""imageFile":"x.png","copiedAt":821692800,"pinned":false\#(keys)}"#
            return try JSONDecoder().decode(ClipItem.self, from: Data(json.utf8)).imageCodesState
        }
        #expect(try state("") == ImageCodesState?.some(.notRead))
        #expect(try state(#","imageCodes":[]"#) == ImageCodesState?.some(.noCodes))
        #expect(try state(#","imageCodes":[{"text":"a"}]"#) == ImageCodesState?.some(.found([ImageCode(text: "a")])))
        // A field of a newer version is ignored.
        #expect(try state(#","imageCodes":[{"text":"a","kind":"new"}]"#) == ImageCodesState?.some(.found([ImageCode(text: "a")])))
        #expect(try state(#","imageCodesFailed":true"#) == ImageCodesState?.some(.unreadable))
        #expect(try state(#","imageCodes":[]"#, kind: "text") == nil)
    }
}
