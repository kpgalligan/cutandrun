import Foundation

/// What decides which System Settings panes exist on this Mac and what they are called.
public struct SettingsEnvironment: Equatable, Sendable {
    /// Bundle ids of the System Settings extensions.
    public var installedIDs: Set<String>
    public var osMajor: Int
    public var osMinor: Int
    public var hasBattery: Bool
    public var isAppleSilicon: Bool

    public init(
        installedIDs: Set<String>, osMajor: Int, osMinor: Int = 0, hasBattery: Bool = true, isAppleSilicon: Bool = true
    ) {
        self.installedIDs = installedIDs
        self.osMajor = osMajor
        self.osMinor = osMinor
        self.hasBattery = hasBattery
        self.isAppleSilicon = isAppleSilicon
    }
}

/// A pane of System Settings that the root search can open.
public struct SettingsPane: Hashable, Sendable, Identifiable {
    /// The highest score, with usage, of a pane found by a keyword or a substring of its title: one below
    /// `FuzzyMatcher.Tier.wordStart`.
    public static let weakMatchCeiling = 599

    /// "settings:<key>", the same on every macOS. It is saved in usage.json, so never rename a key.
    public let id: String
    public let title: String
    public let subtitle: String
    public let keywords: [String]
    public let url: URL

    /// Without usage. Below 600 for a keyword or a substring of the title.
    public func score(for query: String) -> Int? {
        let titleScore: Int?
        switch FuzzyMatcher.tier(query: query, candidate: title) {
        case .exact: titleScore = 999
        case .prefix: titleScore = 800
        case .wordStart: titleScore = 600
        case .substring: titleScore = 400
        case .scattered, nil: titleScore = nil
        }
        let keywordScore: Int?
        switch keywords.compactMap({ FuzzyMatcher.tier(query: query, candidate: $0) }).max() {
        case .exact: keywordScore = 590
        case .prefix, .wordStart: keywordScore = 500
        case .substring, .scattered, nil: keywordScore = nil
        }
        return [titleScore, keywordScore].compactMap { $0 }.max()
    }
}

public enum SettingsPaneCatalog {
    public static let extensionPoint = "com.apple.Settings.extension.ui"
    public static let privacyID = "com.apple.settings.PrivacySecurity.extension"

    private typealias Row = (key: String, target: String, title: String, keywords: [String])

    /// The panes whose extension is installed. No title or keyword may match "music" or "calendar".
    public static func panes(in environment: SettingsEnvironment) -> [SettingsPane] {
        let installed = environment.installedIDs
        var panes = rows(in: environment).flatMap { subtitle, rows in
            rows.filter { installed.contains("com.apple." + $0.target) }
                .compactMap { pane($0, subtitle: subtitle, address: "com.apple." + $0.target) }
        }
        if installed.contains(privacyID) {
            panes += privacyRows(in: environment).compactMap {
                pane($0, subtitle: "System Settings > Privacy & Security",
                     address: "com.apple.preference.security?" + $0.target)
            }
        }
        return panes
    }

    private static func pane(_ row: Row, subtitle: String, address: String) -> SettingsPane? {
        URL(string: "x-apple.systempreferences:" + address).map {
            SettingsPane(
                id: "settings:" + row.key, title: row.title, subtitle: subtitle, keywords: row.keywords, url: $0
            )
        }
    }

    private static func batteryRow(in environment: SettingsEnvironment) -> (id: String, title: String) {
        let battery = "Battery-Settings.extension"
        if environment.hasBattery { return (battery, "Battery") }
        let energy = "Energy-Saver-Settings.extension"
        return (
            environment.installedIDs.contains("com.apple." + energy) ? energy : battery,
            environment.osMajor == 14 ? "Energy Saver" : "Energy"
        )
    }

    private static func siriTitle(in environment: SettingsEnvironment) -> String {
        if environment.osMajor == 14 { return "Siri & Spotlight" }
        let hasAppleIntelligence = environment.isAppleSilicon
            && (environment.osMajor, environment.osMinor) >= (15, 1)
        return hasAppleIntelligence ? "Apple Intelligence & Siri" : "Siri"
    }

    /// Targets are extension ids without the leading "com.apple.".
    private static func rows(in environment: SettingsEnvironment) -> [(subtitle: String, rows: [Row])] {
        let is14 = environment.osMajor == 14
        let is26 = environment.osMajor >= 26
        let battery = batteryRow(in: environment)
        let siri = siriTitle(in: environment)
        let top: [Row] = [
            ("apple-account", "systempreferences.AppleIDSettings", is14 ? "Apple ID" : "Apple Account", ["apple id", "icloud"]),
            ("wifi", "wifi-settings-extension", "Wi-Fi", ["wifi", "wireless", "ssid"]),
            ("bluetooth", "BluetoothSettings", "Bluetooth", ["airpods", "pair device"]),
            ("network", "Network-Settings.extension", "Network", ["ethernet", "dns", "proxy", "ip address", "firewall"]),
            ("vpn", "NetworkExtensionSettingsUI.NESettingsUIExtension", "VPN", []),
            ("battery", battery.id, battery.title, ["battery", "energy", "energy saver", "power", "low power mode"]),
            ("general", "systempreferences.GeneralSettings", "General", []),
            ("appearance", "Appearance-Settings.extension", "Appearance", ["dark mode", "light mode", "accent color", "theme"]),
            ("accessibility", "Accessibility-Settings.extension", "Accessibility", ["voiceover", "zoom", "reduce motion", "pointer size"]),
            ("control-center", "ControlCenter-Settings.extension", is26 ? "Menu Bar" : "Control Center", ["menu bar", "control center", "menu bar icons"]),
            ("siri", "Siri-Settings.extension", siri, ["siri", "apple intelligence"]),
            ("spotlight", "Spotlight-Settings.extension", "Spotlight", ["search results"]),
            ("privacy", "settings.PrivacySecurity.extension", "Privacy & Security", ["security", "permissions", "filevault", "lockdown mode"]),
            ("desktop-dock", "Desktop-Settings.extension", "Desktop & Dock", ["stage manager", "mission control", "hot corners", "default browser", "widgets"]),
            ("displays", "Displays-Settings.extension", "Displays", ["monitor", "resolution", "brightness", "night shift", "true tone", "refresh rate", "screen"]),
            ("wallpaper", "Wallpaper-Settings.extension", "Wallpaper", ["desktop picture", "background"]),
            ("screen-saver", "ScreenSaver-Settings.extension", "Screen Saver", ["screensaver"]),
            ("notifications", "Notifications-Settings.extension", "Notifications", ["alerts", "banners", "badges"]),
            ("sound", "Sound-Settings.extension", "Sound", ["volume", "audio", "speakers", "output", "input", "alert sound"]),
            ("focus", "Focus-Settings.extension", "Focus", ["do not disturb", "dnd"]),
            ("screen-time", "Screen-Time-Settings.extension", "Screen Time", ["parental controls", "app limits", "downtime"]),
            ("lock-screen", "Lock-Screen-Settings.extension", "Lock Screen", ["require password", "login window"]),
            ("touch-id", "Touch-ID-Settings.extension", "Touch ID & Password", ["fingerprint", "login password", "change password"]),
            ("users-groups", "Users-Groups-Settings.extension", "Users & Groups", ["accounts", "add user", "guest user", "automatic login"]),
            ("passwords", "Passwords-Settings.extension", "Passwords", ["passkeys", "keychain"]),
            ("internet-accounts", "Internet-Accounts-Settings.extension", "Internet Accounts", ["mail accounts", "google account", "exchange"]),
            ("game-center", "Game-Center-Settings.extension", "Game Center", ["gaming", "nickname"]),
            ("keyboard", "Keyboard-Settings.extension", "Keyboard", ["keyboard shortcuts", "key repeat", "input sources", "dictation", "text replacements", "modifier keys"]),
            ("mouse", "Mouse-Settings.extension", "Mouse", ["tracking speed", "scroll direction", "natural scrolling"]),
            ("trackpad", "Trackpad-Settings.extension", "Trackpad", ["tap to click", "gestures", "scroll direction", "natural scrolling"]),
            ("printers", "Print-Scan-Settings.extension", "Printers & Scanners", ["print", "airprint"]),
        ]
        let general: [Row] = [
            ("about", "SystemProfiler.AboutExtension", "About", ["about this mac", "serial number", "macos version"]),
            ("software-update", "Software-Update-Settings.extension", "Software Update", ["update macos", "upgrade"]),
            ("storage", "settings.Storage", "Storage", ["disk space", "free space"]),
            ("airdrop", "AirDrop-Handoff-Settings.extension", is26 ? "AirDrop & Continuity" : "AirDrop & Handoff", ["handoff", "continuity", "airplay receiver"]),
            ("login-items", "LoginItems-Settings.extension", is14 ? "Login Items" : "Login Items & Extensions", ["startup items", "open at login", "background items", "extensions"]),
            ("language-region", "Localization-Settings.extension", "Language & Region", ["locale", "date format"]),
            ("date-time", "Date-Time-Settings.extension", "Date & Time", ["time zone", "clock"]),
            ("sharing", "Sharing-Settings.extension", "Sharing", ["screen sharing", "file sharing", "remote login", "ssh", "computer name", "hostname"]),
            ("time-machine", "Time-Machine-Settings.extension", "Time Machine", ["backup"]),
            ("transfer-reset", "Transfer-Reset-Settings.extension", "Transfer or Reset", ["erase all content and settings", "factory reset", "migration assistant"]),
            ("startup-disk", "Startup-Disk-Settings.extension", "Startup Disk", ["boot disk"]),
        ]
        return [("System Settings", top), ("System Settings > General", general)]
    }

    /// Targets are anchors in Privacy & Security.
    private static func privacyRows(in environment: SettingsEnvironment) -> [Row] {
        let is14 = environment.osMajor == 14
        return [
            ("privacy.accessibility", "Privacy_Accessibility", "Accessibility", ["accessibility access"]),
            ("privacy.full-disk-access", "Privacy_AllFiles", "Full Disk Access", ["disk access"]),
            ("privacy.screen-recording", "Privacy_ScreenCapture", is14 ? "Screen Recording" : "Screen & System Audio Recording", ["screen recording", "screen capture", "system audio"]),
            ("privacy.automation", "Privacy_Automation", "Automation", ["apple events", "applescript"]),
            ("privacy.input-monitoring", "Privacy_ListenEvent", "Input Monitoring", ["keyboard monitoring"]),
            ("privacy.files-folders", "Privacy_FilesAndFolders", "Files & Folders", ["files and folders", "folder access"]),
            ("privacy.camera", "Privacy_Camera", "Camera", ["webcam"]),
            ("privacy.microphone", "Privacy_Microphone", "Microphone", ["mic"]),
            ("privacy.location", "Privacy_LocationServices", "Location Services", ["gps"]),
        ]
    }
}

extension SearchResult {
    public static func settingsPane(_ pane: SettingsPane) -> SearchResult {
        SearchResult(
            id: pane.id,
            title: pane.title,
            subtitle: pane.subtitle,
            kind: .setting,
            alias: nil,
            icon: .fileIcon(URL(fileURLWithPath: "/System/Applications/System Settings.app")),
            actions: [ResultAction(id: "open", title: "Open in System Settings", effect: .open(pane.url))]
        )
    }
}
