import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

@MainActor
struct AIPromptStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("MaceyPromptTests-\(UUID().uuidString)", isDirectory: true)
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private var file: URL {
        folder.appendingPathComponent("Prompts/prompts.json")
    }

    private func prompt(_ name: String) -> AIPrompt {
        AIPrompt(name: name, instruction: "Do it.", modifiedAt: date)
    }

    private func write(_ json: String) throws -> Data {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let data = Data(json.utf8)
        try data.write(to: file)
        return data
    }

    /// Every change fails and calls nothing.
    private func expectReadOnly(_ store: AIPromptStore) {
        var changes = 0
        store.onChange = { _ in changes += 1 }
        store.onRemove = { _ in changes += 1 }
        #expect(store.isReadOnly)
        #expect(store.library == AIPromptLibrary())
        #expect(!store.save(prompt("New")))
        #expect(!store.remove(id: AIPromptLibrary.builtIns[0].id))
        #expect(!store.restoreBuiltIns())
        #expect(!store.setTrust(.trusted, for: AIPromptLibrary.builtIns[0].id))
        #expect(store.library == AIPromptLibrary())
        #expect(changes == 0)
    }

    @Test func builtInsAreNotWrittenUntilAChange() throws {
        let store = AIPromptStore(fileURL: file)
        #expect(!store.isReadOnly)
        #expect(store.library.prompts == AIPromptLibrary.builtIns)
        #expect(store.restoreBuiltIns())
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        #expect(store.save(prompt("New")))
        let mode = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        #expect(mode[.posixPermissions] as? Int == 0o700)
        let reloaded = AIPromptStore(fileURL: file)
        #expect(reloaded.library == store.library)
        #expect(reloaded.library.prompts.map(\.name).last == "New")
    }

    @Test func anEmptyLibraryStaysEmpty() {
        let store = AIPromptStore(fileURL: file)
        for prompt in AIPromptLibrary.builtIns {
            #expect(store.remove(id: prompt.id))
        }
        #expect(!store.remove(id: UUID()))
        let reloaded = AIPromptStore(fileURL: file)
        #expect(!reloaded.isReadOnly && reloaded.library.prompts.isEmpty && reloaded.rootResults.isEmpty)
        #expect(reloaded.restoreBuiltIns())
        #expect(AIPromptStore(fileURL: file).library.prompts == AIPromptLibrary.builtIns)
    }

    @Test func eachChangeReportsTheRootRows() {
        let store = AIPromptStore(fileURL: file)
        var reports: [[SearchResult]] = []
        store.onChange = { reports.append($0) }
        let added = prompt("Alpha")
        store.save(added)
        store.remove(id: AIPromptLibrary.builtIns[0].id)
        store.restoreBuiltIns()
        #expect(reports.map(\.count) == [4, 3, 4])
        #expect(reports.last == store.rootResults)

        let row = store.rootResults[0]
        #expect(row.id == "prompt:\(added.id.uuidString)" && row.title == "Alpha" && row.kind == .command)
        #expect(row.actions.map(\.id) == ["run", "set-hotkey"])
        #expect(row.actions.map(\.effect) == [
            .pushScreen(.aiPromptRun, query: added.id.uuidString), .configureHotKey(row.id),
        ])
        #expect(store.hotKeyActions.map(\.id) == store.rootResults.map(\.id))
        #expect(store.hotKeyActions.map(\.title) == store.rootResults.map(\.title))
    }

    @Test func trustIsSavedAndReported() throws {
        let store = AIPromptStore(fileURL: file)
        var changes = 0
        store.onChange = { _ in changes += 1 }
        let id = AIPromptLibrary.builtIns[1].id
        #expect(store.setTrust(.trusted, for: id) && changes == 1)
        #expect(!store.setTrust(.trusted, for: UUID()) && changes == 1)
        #expect(AIPromptStore(fileURL: file).library.prompts.map(\.trust) == [.notAsked, .trusted, .notAsked])
        #expect(store.setTrust(.review, for: id))
        #expect(AIPromptStore(fileURL: file).library.prompt(id: id)?.trust == .review)
        #expect(store.remove(id: id) && store.restoreBuiltIns())
        #expect(store.library.prompt(id: id)?.trust == .notAsked)
    }

    @Test func removalIsReportedAfterTheChange() {
        let store = AIPromptStore(fileURL: file)
        var events: [String] = []
        store.onChange = { events.append("change \($0.count)") }
        store.onRemove = { events.append("remove \($0.uuidString)") }
        let id = AIPromptLibrary.builtIns[0].id
        store.remove(id: id)
        store.remove(id: id)
        #expect(events == ["change 2", "remove \(id.uuidString)"])
    }

    @Test func anUnreadableFileIsNeverWritten() throws {
        let bytes = try write("{ not json")
        expectReadOnly(AIPromptStore(fileURL: file))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func aNewerFileIsNeverWritten() throws {
        let bytes = try write(#"{"version":2,"prompts":[]}"#)
        expectReadOnly(AIPromptStore(fileURL: file))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func aDanglingLinkIsNeverWritten() throws {
        let target = folder.appendingPathComponent("missing.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        expectReadOnly(AIPromptStore(fileURL: file))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aFailedWriteKeepsTheLibrary() throws {
        // A file where the folder should be.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = AIPromptStore(fileURL: file)
        try Data().write(to: file.deletingLastPathComponent())
        store.onRemove = { _ in Issue.record("Nothing was removed") }
        #expect(!store.save(prompt("New")))
        #expect(!store.setTrust(.trusted, for: AIPromptLibrary.builtIns[0].id))
        #expect(!store.remove(id: AIPromptLibrary.builtIns[0].id))
        #expect(store.library == AIPromptLibrary())
        #expect(!store.isReadOnly)
    }
}
