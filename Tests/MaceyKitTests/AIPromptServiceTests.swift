import AppKit
@testable import MaceyKit
import Testing

/// The menu item of other apps: its entry in `App/Info.plist` and the object that receives the call.
@MainActor
struct AIPromptServiceTests {
    private let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)

    /// What a call on `pasteboard` opened, and the error it left for the other app.
    private func call(
        _ pasteboard: NSPasteboard, frontApp: FrontApp?
    ) -> (opened: [AIPromptHandoff?], error: String) {
        var opened: [AIPromptHandoff?] = []
        let provider = AIPromptServiceProvider(frontApps: FakeFrontApps(frontApp)) { opened.append($0) }
        var error: NSString = ""
        provider.runAIPrompts(pasteboard, userData: nil, error: &error)
        return (opened, error as String)
    }

    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try body(pasteboard)
    }

    @Test func aStringArrivesUnchanged() {
        withPasteboard { pasteboard in
            let text = "  one\u{A0}two\r\nthree \n"
            pasteboard.setString(text, forType: .string)
            let changes = pasteboard.changeCount
            let result = call(pasteboard, frontApp: safari)
            #expect(result.opened == [AIPromptHandoff(text: text, target: safari)])
            #expect(result.opened.first??.text == text && result.opened.first??.target == safari)
            #expect(result.error.isEmpty && pasteboard.changeCount == changes)
            #expect(call(pasteboard, frontApp: nil).opened == [AIPromptHandoff(text: text, target: nil)])
        }
    }

    @Test func formattingBesideTheStringIsNotUsed() {
        withPasteboard { pasteboard in
            pasteboard.declareTypes([.rtf, .html, .string], owner: nil)
            pasteboard.setData(Data("{\\rtf1 rich}".utf8), forType: .rtf)
            pasteboard.setString("<b>markup</b>", forType: .html)
            pasteboard.setString("plain", forType: .string)
            #expect(call(pasteboard, frontApp: safari).opened.map(\.?.text) == ["plain"])
        }
    }

    @Test(arguments: [nil, "", " \n\t\u{A0}\r\n"] as [String?])
    func withoutTextTheListOpensAndSaysSo(_ text: String?) {
        withPasteboard { pasteboard in
            if let text {
                pasteboard.setString(text, forType: .string)
            } else {
                pasteboard.setData(Data([1]), forType: .png)
            }
            let changes = pasteboard.changeCount
            let result = call(pasteboard, frontApp: safari)
            #expect(result.opened == [nil] && result.error == "No text was selected.")
            #expect(pasteboard.changeCount == changes)
        }
    }

    // MARK: Info.plist

    @Test func theInfoPlistEntryMatchesTheProvider() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Info.plist")
        let plist = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        let services = try #require(plist["NSServices"] as? [[String: Any]])
        #expect(services.count == 1)
        let entry = try #require(services.first)
        #expect(Set(entry.keys) == ["NSMenuItem", "NSMessage", "NSPortName", "NSSendTypes", "NSRequiredContext"])

        let message = try #require(entry["NSMessage"] as? String)
        #expect(message == AIPromptServiceProvider.message)
        let provider = AIPromptServiceProvider(frontApps: FakeFrontApps()) { _ in }
        #expect(provider.responds(to: NSSelectorFromString(message + ":userData:error:")))

        #expect(entry["NSMenuItem"] as? [String: String] == ["default": AIPromptServiceProvider.menuTitle])
        #expect(AIPromptServiceProvider.menuTitle == "AI Prompts in Cut and Run…")
        #expect(entry["NSPortName"] as? String == "$(PRODUCT_NAME)")
        #expect(entry["NSSendTypes"] as? [String] == ["NSStringPboardType", "public.utf8-plain-text"])
        #expect((entry["NSRequiredContext"] as? [String: Any])?.isEmpty == true)

        #expect(plist["SUFeedURL"] as? String == "$(SPARKLE_FEED_URL)")
        #expect(plist["SUPublicEDKey"] as? String == "$(SPARKLE_PUBLIC_KEY)")
        #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
    }
}
