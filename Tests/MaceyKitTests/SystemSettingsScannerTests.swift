import Foundation
import MaceyCore
import MaceyKit
import Testing

struct SystemSettingsScannerTests {
    private func makeBundle(_ name: String, in directory: URL, id: String?, extensionPoint: String?) throws {
        let contents = directory.appendingPathComponent("\(name)/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = [:]
        info["CFBundleIdentifier"] = id
        if let extensionPoint {
            info["EXAppExtensionAttributes"] = ["EXExtensionPointIdentifier": extensionPoint]
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test func keepsOnlySettingsExtensions() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("SystemSettingsScannerTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let first = base.appendingPathComponent("Extensions", isDirectory: true)
        let second = base.appendingPathComponent("PlugIns", isDirectory: true)
        let point = SettingsPaneCatalog.extensionPoint
        try makeBundle("Displays.appex", in: first, id: "com.apple.Displays-Settings.extension", extensionPoint: point)
        try makeBundle("Widget.appex", in: first, id: "com.example.widget", extensionPoint: "com.apple.widgetkit-extension")
        try makeBundle("NoPoint.appex", in: first, id: "com.example.none", extensionPoint: nil)
        try makeBundle("NoID.appex", in: first, id: nil, extensionPoint: point)
        try makeBundle("Other.bundle", in: first, id: "com.example.bundle", extensionPoint: point)
        try makeBundle("Sound.appex", in: second, id: "com.apple.Sound-Settings.extension", extensionPoint: point)
        try FileManager.default.createDirectory(
            at: first.appendingPathComponent("Empty.appex/Contents"), withIntermediateDirectories: true
        )
        let broken = first.appendingPathComponent("Broken.appex/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: broken.appendingPathComponent("Info.plist"))

        let directories = [first, base.appendingPathComponent("Missing"), second]
        let expected: Set = ["com.apple.Displays-Settings.extension", "com.apple.Sound-Settings.extension"]
        #expect(SystemSettingsScanner.installedIDs(in: directories) == expected)
        let environment = SystemSettingsScanner.environment(directories: directories)
        #expect(environment.installedIDs == expected)
        #expect(environment.osMajor == ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        #expect(SettingsPaneCatalog.panes(in: environment).map(\.id) == ["settings:displays", "settings:sound"])
    }
}
