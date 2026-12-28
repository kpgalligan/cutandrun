import Foundation
@testable import MaceyKit
import Testing

struct AppUpdatingTests {
    private static let feed = "https://github.com/kpgalligan/cutandrun/releases/latest/download/appcast.xml"
    private static let key = "v0qZeH0YUq+E1zznO2RjbaKZcIMuKSWM1hfEAuz7otI="

    private static func info(
        build: String = "7", feed: String = AppUpdatingTests.feed, key: String = AppUpdatingTests.key
    ) -> [String: Any] {
        ["CFBundleVersion": build, "SUFeedURL": feed, "SUPublicEDKey": key]
    }

    @Test func buildIsAPositiveInteger() {
        #expect(AppVersion.build(info: ["CFBundleVersion": "7"]) == 7)
        for text in ["0", "", "07", "1.2"] {
            #expect(AppVersion.build(info: ["CFBundleVersion": text]) == nil)
        }
        #expect(AppVersion.build(info: [:]) == nil)
    }

    @Test func displayNamesTheVersionOrALocalBuild() {
        #expect(AppVersion.display(info: ["CFBundleShortVersionString": "0.1.7", "CFBundleVersion": "7"]) == "0.1.7 (7)")
        #expect(AppVersion.display(info: ["CFBundleShortVersionString": "0", "CFBundleVersion": "0"]) == "Local build")
        #expect(AppVersion.display(info: ["CFBundleShortVersionString": "", "CFBundleVersion": "7"]) == "Local build")
        #expect(AppVersion.display(info: [:]) == "Local build")
    }

    @Test func onlyAPublishedBuildCanUpdate() {
        #expect(AppVersion.canUpdate(info: Self.info()))
        #expect(!AppVersion.canUpdate(info: Self.info(build: "0")))
        #expect(!AppVersion.canUpdate(info: Self.info(feed: "")))
        #expect(!AppVersion.canUpdate(info: Self.info(feed: Self.feed.replacingOccurrences(of: "https", with: "http"))))
        #expect(!AppVersion.canUpdate(info: Self.info(key: "")))
        #expect(!AppVersion.canUpdate(info: Self.info(key: Data(count: 31).base64EncodedString())))
        // The same 32 bytes, with bits set that the encoding must leave clear.
        #expect(!AppVersion.canUpdate(info: Self.info(key: Self.key.replacingOccurrences(of: "otI=", with: "otJ="))))
        #expect(!AppVersion.canUpdate(info: [:]))
    }

    @Test func menuTitleNamesAPendingUpdate() {
        #expect(AppDelegate.updateMenuTitle(pendingVersion: nil) == "Check for Updates…")
        #expect(AppDelegate.updateMenuTitle(pendingVersion: "0.1.9") == "Update Available (0.1.9)…")
    }
}
