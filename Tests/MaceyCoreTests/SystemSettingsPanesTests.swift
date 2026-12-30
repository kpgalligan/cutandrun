import Foundation
import MaceyCore
import Testing

struct SystemSettingsPanesTests {
    static let allIDs = Set([
        "systempreferences.AppleIDSettings", "wifi-settings-extension", "BluetoothSettings", "Network-Settings.extension",
        "NetworkExtensionSettingsUI.NESettingsUIExtension", "Battery-Settings.extension", "Energy-Saver-Settings.extension",
        "systempreferences.GeneralSettings", "Appearance-Settings.extension", "Accessibility-Settings.extension",
        "ControlCenter-Settings.extension", "Siri-Settings.extension", "Spotlight-Settings.extension",
        "settings.PrivacySecurity.extension", "Desktop-Settings.extension", "Displays-Settings.extension",
        "Wallpaper-Settings.extension", "ScreenSaver-Settings.extension", "Notifications-Settings.extension",
        "Sound-Settings.extension", "Focus-Settings.extension", "Screen-Time-Settings.extension",
        "Lock-Screen-Settings.extension", "Touch-ID-Settings.extension", "Users-Groups-Settings.extension",
        "Passwords-Settings.extension", "Internet-Accounts-Settings.extension", "Game-Center-Settings.extension",
        "Keyboard-Settings.extension", "Mouse-Settings.extension", "Trackpad-Settings.extension",
        "Print-Scan-Settings.extension", "SystemProfiler.AboutExtension", "Software-Update-Settings.extension",
        "settings.Storage", "AirDrop-Handoff-Settings.extension", "LoginItems-Settings.extension",
        "Localization-Settings.extension", "Date-Time-Settings.extension", "Sharing-Settings.extension",
        "Time-Machine-Settings.extension", "Transfer-Reset-Settings.extension", "Startup-Disk-Settings.extension",
    ].map { "com.apple." + $0 })

    static let environments: [SettingsEnvironment] = [(14, 0), (15, 0), (15, 1), (26, 0)].flatMap { major, minor in
        [true, false].flatMap { battery in
            [true, false].map {
                SettingsEnvironment(
                    installedIDs: allIDs, osMajor: major, osMinor: minor, hasBattery: battery, isAppleSilicon: $0
                )
            }
        }
    }

    private func title(_ key: String, _ environment: SettingsEnvironment) -> String? {
        SettingsPaneCatalog.panes(in: environment).first { $0.id == "settings:" + key }?.title
    }

    private func pane(_ key: String) throws -> SettingsPane {
        let environment = SettingsEnvironment(installedIDs: Self.allIDs, osMajor: 26)
        return try #require(SettingsPaneCatalog.panes(in: environment).first { $0.id == "settings:" + key })
    }

    @Test func listsOnlyInstalledPanes() {
        #expect(SettingsPaneCatalog.panes(in: .init(installedIDs: [], osMajor: 26)).isEmpty)
        let panes = SettingsPaneCatalog.panes(in: .init(
            installedIDs: ["com.apple.Displays-Settings.extension", "com.apple.settings.Storage", "com.example.other"],
            osMajor: 26
        ))
        #expect(panes.map(\.id) == ["settings:displays", "settings:storage"])
        #expect(panes.map(\.subtitle) == ["System Settings", "System Settings > General"])
        #expect(panes.map(\.url.absoluteString) == [
            "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            "x-apple.systempreferences:com.apple.settings.Storage",
        ])
    }

    @Test(arguments: environments)
    func idsAreUniqueAndStable(environment: SettingsEnvironment) {
        let ids = SettingsPaneCatalog.panes(in: environment).map(\.id)
        #expect(ids.count == 51)
        #expect(Set(ids).count == ids.count)
    }

    @Test func titlesFollowTheEnvironment() {
        func environment(_ major: Int, _ minor: Int = 0, battery: Bool = true, silicon: Bool = true) -> SettingsEnvironment {
            .init(installedIDs: Self.allIDs, osMajor: major, osMinor: minor, hasBattery: battery, isAppleSilicon: silicon)
        }
        let titles: [(String, SettingsEnvironment, String)] = [
            ("apple-account", environment(14), "Apple ID"), ("apple-account", environment(15), "Apple Account"),
            ("wifi", environment(14), "Wi-Fi"),
            ("battery", environment(14), "Battery"), ("battery", environment(26), "Battery"),
            ("battery", environment(14, battery: false), "Energy Saver"), ("battery", environment(15, battery: false), "Energy"),
            ("control-center", environment(15, 1), "Control Center"), ("control-center", environment(26), "Menu Bar"),
            ("siri", environment(14), "Siri & Spotlight"), ("siri", environment(15), "Siri"),
            ("siri", environment(15, 1), "Apple Intelligence & Siri"), ("siri", environment(26), "Apple Intelligence & Siri"),
            ("siri", environment(26, silicon: false), "Siri"),
            ("airdrop", environment(15), "AirDrop & Handoff"), ("airdrop", environment(26), "AirDrop & Continuity"),
            ("login-items", environment(14), "Login Items"), ("login-items", environment(15), "Login Items & Extensions"),
            ("privacy.screen-recording", environment(14), "Screen Recording"),
            ("privacy.screen-recording", environment(15), "Screen & System Audio Recording"),
        ]
        for (key, environment, expected) in titles {
            #expect(title(key, environment) == expected)
        }
    }

    @Test func energyUsesTheFirstInstalledExtension() {
        let battery = "com.apple.Battery-Settings.extension"
        let energy = "com.apple.Energy-Saver-Settings.extension"
        func urls(_ ids: Set<String>, hasBattery: Bool) -> [String] {
            SettingsPaneCatalog.panes(in: .init(installedIDs: ids, osMajor: 15, hasBattery: hasBattery)).map(\.url.absoluteString)
        }
        #expect(urls([battery, energy], hasBattery: false) == ["x-apple.systempreferences:" + energy])
        #expect(urls([battery], hasBattery: false) == ["x-apple.systempreferences:" + battery])
        #expect(urls([battery, energy], hasBattery: true) == ["x-apple.systempreferences:" + battery])
        #expect(urls([energy], hasBattery: true).isEmpty)
    }

    @Test func privacyRowsNeedThePrivacyPane() throws {
        let without = Self.allIDs.subtracting([SettingsPaneCatalog.privacyID])
        let panes = SettingsPaneCatalog.panes(in: .init(installedIDs: without, osMajor: 26))
        #expect(!panes.contains { $0.id.hasPrefix("settings:privacy") })
        let only = SettingsPaneCatalog.panes(in: .init(installedIDs: [SettingsPaneCatalog.privacyID], osMajor: 26))
        #expect(only.count == 10)
        let access = try #require(only.first { $0.id == "settings:privacy.full-disk-access" })
        #expect(access.subtitle == "System Settings > Privacy & Security")
        #expect(access.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    @Test func scoresByTier() throws {
        let displays = try pane("displays")
        #expect(displays.score(for: "DISPLAYS") == 999)
        #expect(displays.score(for: "disp") == 800)
        #expect(displays.score(for: "play") == 400)
        #expect(displays.score(for: "dsp") == nil)
        #expect(displays.score(for: "monitor") == 590)
        #expect(displays.score(for: "moni") == 500)
        #expect(displays.score(for: "shift") == 500)
        #expect(displays.score(for: "onitor") == nil)
        #expect(displays.score(for: "") == nil)
        let dock = try pane("desktop-dock")
        #expect(dock.score(for: "dock") == 600)
        #expect(try pane("wifi").score(for: "wifi") == 590)
        #expect(SettingsPane.weakMatchCeiling == FuzzyMatcher.Tier.wordStart.rawValue - 1)
    }

    @Test(arguments: environments)
    func musicAndCalendarFindNoPane(environment: SettingsEnvironment) {
        for query in ["music", "calendar"] {
            #expect(SettingsPaneCatalog.panes(in: environment).allSatisfy { $0.score(for: query) == nil })
        }
    }

    @Test func resultOpensThePane() throws {
        let pane = try pane("sound")
        let result = SearchResult.settingsPane(pane)
        #expect(result.id == "settings:sound" && result.title == "Sound" && result.subtitle == "System Settings")
        #expect(result.kind == .setting && result.alias == nil)
        #expect(result.actions == [ResultAction(id: "open", title: "Open in System Settings", effect: .open(pane.url))])
    }
}
