import Foundation

/// Updates the running app. Only published builds have one.
@MainActor
public protocol AppUpdating: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    /// The display version of an update a scheduled check found and has not shown; nil otherwise.
    var pendingVersion: String? { get }
    var onPendingChange: (@MainActor () -> Void)? { get set }
    func start()
    func checkForUpdates()
}

/// The version in an Info.plist and whether that build may update itself.
public enum AppVersion {
    /// nil for a local build, whose CFBundleVersion is "0".
    public static func build(info: [String: Any]) -> Int? {
        guard let text = info["CFBundleVersion"] as? String,
              text.first != "0",
              text.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
        else { return nil }
        return Int(text)
    }

    /// "0.1.7 (7)", or "Local build".
    public static func display(info: [String: Any]) -> String {
        guard let build = build(info: info),
              let short = info["CFBundleShortVersionString"] as? String, !short.isEmpty
        else { return "Local build" }
        return "\(short) (\(build))"
    }

    /// Whether the build has a version to compare, an https feed and a key to verify updates with.
    public static func canUpdate(info: [String: Any]) -> Bool {
        guard build(info: info) != nil,
              let feed = info["SUFeedURL"] as? String, feed.hasPrefix("https://"),
              let key = info["SUPublicEDKey"] as? String, let data = Data(base64Encoded: key)
        else { return false }
        // Data accepts some non-canonical base64, so the key must also encode back to itself.
        return data.count == 32 && data.base64EncodedString() == key
    }
}
