import Foundation
import MaceyCore
import Testing

struct PasteSequenceTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func history(_ texts: [String]) -> ClipboardHistory {
        var history = ClipboardHistory()
        for (index, text) in texts.enumerated() {
            history.insert(ClipItem(kind: .text, text: text, copiedAt: start + Double(index)))
        }
        return history
    }

    private func next(_ walk: inout PasteWalk, in history: ClipboardHistory) -> ClipItem? {
        walk.next(in: history)
    }

    private func rest(_ walk: inout PasteWalk, in history: ClipboardHistory) -> [String] {
        var texts: [String] = []
        while let item = walk.next(in: history) { texts.append(item.text) }
        return texts
    }

    @Test func walksFromNewestToOldest() throws {
        var history = history(["a", "b", "c"])
        let oldest = try #require(history.items.last)
        history.setPinned(true, id: oldest.id)
        var walk = PasteWalk(history: history)
        #expect(rest(&walk, in: history) == ["c", "b", "a"])
        #expect(next(&walk, in: history) == nil)
    }

    @Test func emptyHistoryHasNoNext() {
        var walk = PasteWalk(history: ClipboardHistory())
        #expect(next(&walk, in: ClipboardHistory()) == nil)
        #expect(next(&walk, in: history(["a"])) == nil)
    }

    @Test func movedClipCountsAsNewestOnlyInALaterWalk() throws {
        var history = history(["a", "b", "c"])
        var walk = PasteWalk(history: history)
        #expect(next(&walk, in: history)?.text == "c")
        let oldest = try #require(history.items.last)
        let moved = history.moveToTop(id: oldest.id, at: start + 10)
        #expect(moved)
        #expect(rest(&walk, in: history) == ["b", "a"])
        var later = PasteWalk(history: history)
        #expect(rest(&later, in: history) == ["a", "c", "b"])
    }

    @Test func goneClipsAreSkippedAndNewOnesDoNotJoin() {
        var history = history(["a", "b", "c", "d"])
        var walk = PasteWalk(history: history)
        #expect(next(&walk, in: history)?.text == "d")
        history.remove(id: history.items[1].id)
        history.insert(ClipItem(kind: .text, text: "new", copiedAt: start + 10))
        #expect(rest(&walk, in: history) == ["b", "a"])
    }

    @Test func clipsComeAsTheHistoryHasThemNow() throws {
        var history = history(["a"])
        var walk = PasteWalk(history: history)
        let id = try #require(history.items.first?.id)
        history.setPinned(true, id: id)
        #expect(next(&walk, in: history)?.pinned == true)
    }

    @Test func timeouts() {
        #expect(PasteSequenceTimeout.allCases.map(\.rawValue) == [10, 60, 300])
        #expect(PasteSequenceTimeout.default == .oneMinute)
    }

    @Test func commandsFollowClipboardHistory() throws {
        let commands = CommandCatalog.pasteSequence
        #expect(commands.map(\.id) == ["macey.paste-sequentially", "macey.restart-paste-sequence"])
        #expect(commands.map(\.title) == ["Paste Sequentially", "Restart Paste Sequence"])
        #expect(commands.map(\.subtitle) == [
            "Clipboard History · Paste the next older copy each time",
            "Clipboard History · Start again from the newest copy",
        ])
        #expect(commands.map(\.symbol) == ["list.clipboard", "arrow.counterclockwise"])
        #expect(Array(CommandCatalog.all.prefix(3)) == [CommandCatalog.clipboardHistory] + commands)
        for (command, sequence) in zip(commands, PasteSequenceCommand.allCases) {
            #expect(command.alias == nil && command.tintHex == "#a8482a")
            #expect(command.listedInRoot && !command.usableAsFallback && !command.listedWhenEmpty)
            #expect(command.effect(query: "anything") == .pasteSequence(sequence))
            let action = try #require(HotKeyAction.command(id: command.id))
            #expect(action.target == .pasteSequence(sequence) && action.defaultHotKey == nil)
        }
    }

    @Test func rowsRunTheCommand() throws {
        let search = RootSearch(apps: [], commands: CommandCatalog.all, usage: UsageHistory())
        for command in CommandCatalog.pasteSequence {
            guard case .sections(let sections) = search.content(for: command.title, files: [], now: start) else {
                Issue.record("expected sections")
                continue
            }
            let row = try #require(sections.first?.results.first)
            #expect(row.id == command.id)
            #expect(row.actions.map(\.title) == ["Run Command", "Set Hotkey\u{2026}"])
            #expect(row.actions.first?.effect == command.effect(query: ""))
        }
    }
}
