import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct EmojiStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("MaceyEmojiTests-\(UUID().uuidString)", isDirectory: true)

    private var file: URL {
        folder.appendingPathComponent("Emoji/emoji.json")
    }

    private func write(_ json: String) throws -> Data {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let data = Data(json.utf8)
        try data.write(to: file)
        return data
    }

    private func expectEveryChangeFails(_ store: EmojiStore) {
        #expect(!store.setPinned(true, id: "😀"))
        #expect(!store.recordUse(id: "😀"))
        #expect(!store.clearRecent())
        #expect(!store.setSkinTone(.dark))
        #expect(store.preferences == EmojiPreferences())
    }

    @Test func changesAreSaved() throws {
        let store = EmojiStore(fileURL: file)
        #expect(!store.isReadOnly && store.preferences == EmojiPreferences())
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        #expect(store.setPinned(true, id: "👍"))
        #expect(store.recordUse(id: "😀"))
        #expect(store.setSkinTone(.medium))
        let mode = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        #expect(mode[.posixPermissions] as? Int == 0o700)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
        #expect(saved == ["version": 1, "pinned": ["👍"], "recent": ["😀"], "skinTone": "medium"])
        #expect(EmojiStore(fileURL: file).preferences == store.preferences)

        #expect(store.setPinned(false, id: "👍") && store.clearRecent() && store.setSkinTone(nil))
        let cleared = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
        #expect(cleared == ["version": 1, "pinned": [String](), "recent": [String]()])
    }

    @Test func missingListsAreEmpty() throws {
        _ = try write(#"{"version":1}"#)
        let store = EmojiStore(fileURL: file)
        #expect(!store.isReadOnly && store.preferences == EmojiPreferences())
    }

    @Test(arguments: [
        "not json", #"{"pinned":[]}"#, #"{"version":1,"skinTone":"green"}"#,
        #"{"version":2,"pinned":["👍"],"recent":[]}"#,
    ])
    func unreadableOrNewerFilesKeepTheirBytes(json: String) throws {
        let data = try write(json)
        let store = EmojiStore(fileURL: file)
        #expect(store.isReadOnly)
        expectEveryChangeFails(store)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func aDanglingLinkIsReadOnly() throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let target = folder.appendingPathComponent("elsewhere.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let store = EmojiStore(fileURL: file)
        #expect(store.isReadOnly)
        expectEveryChangeFails(store)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aFailedWriteChangesNothing() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = EmojiStore(fileURL: file)
        #expect(!store.isReadOnly)
        // A file where the folder should be.
        try Data().write(to: file.deletingLastPathComponent())
        expectEveryChangeFails(store)
    }
}
