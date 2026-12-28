import AppKit
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

/// A sequencer on fakes. `onSleep` and `onReport` run inside the wait and inside the alert.
@MainActor
private final class SequenceRig {
    let fixture = ClipFixture()
    let store: ClipboardStore
    let clipboard = FakeClipboard()
    let frontApps = FakeFrontApps(FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42))
    let permission = FakePermission(granted: true)
    let paster = FakePaster()
    let settings: PasteSettings
    let watcher: PasteboardWatcher
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var pasteKeyIsBound = false
    var keysAreReleased = true
    var onWaitForKeys: (() -> Void)?
    private(set) var keyWaits: [Duration] = []
    var choosesAction = false
    var missingPaths: Set<String> = []
    var onSleep: ((Duration) -> Void)?
    var onReport: ((PasteSequenceFailure) -> Void)?
    private(set) var sleeps: [Duration] = []
    private(set) var reports: [PasteSequenceFailure] = []
    private(set) var settingsOpens = 0

    private(set) lazy var sequencer = PasteSequencer(
        store: store,
        clipboard: clipboard,
        frontApps: frontApps,
        permission: permission,
        paster: paster,
        settings: settings,
        keysReleased: { [unowned self] limit in
            keyWaits.append(limit)
            onWaitForKeys?()
            return keysAreReleased
        },
        capture: { [unowned self] in watcher.poll() },
        pasteKeyIsBound: { [unowned self] in pasteKeyIsBound },
        report: { [unowned self] failure in
            reports.append(failure)
            onReport?(failure)
            return choosesAction
        },
        openSettings: { [unowned self] in settingsOpens += 1 },
        fileExists: { [unowned self] in !missingPaths.contains($0) },
        now: { [unowned self] in time },
        sleep: { [unowned self] duration in
            sleeps.append(duration)
            onSleep?(duration)
        }
    )

    init(texts: [String] = [], enabled: Bool = true) {
        let date = time
        store = ClipboardStore(directory: fixture.directory, defaults: fixture.defaults, now: { date })
        settings = PasteSettings(defaults: fixture.defaults)
        watcher = PasteboardWatcher(clipboard: clipboard, store: store, frontApps: frontApps)
        store.isEnabled = true
        texts.forEach { record($0) }
        store.isEnabled = enabled
    }

    func record(_ text: String) {
        record(.text(text))
    }

    func record(_ payload: ClipPayload) {
        store.record(payload, source: nil, at: time)
    }

    /// Presses once and waits until it was handled.
    func press(panelWasOpen: Bool = false) async {
        sequencer.press(panelWasOpen: panelWasOpen)
        await sequencer.idle()
    }

    var written: [String] {
        clipboard.writes.map {
            switch $0 {
            case .text(let text), .formattedText(let text, _, _): return text
            case .files(let paths): return paths.joined(separator: ",")
            case .image: return "image"
            }
        }
    }

    func id(of text: String) throws -> UUID {
        try #require(store.history.items.first { $0.text == text }?.id)
    }
}

@MainActor
struct PasteSequencerTests {
    private let settle = PasteSequencer.settle
    private let afterAlert = PasteSequencer.afterAlert

    // MARK: Order

    @Test func pastesFromNewestToOldest() async throws {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        rig.store.setPinned(true, id: try rig.id(of: "b"))
        let items = rig.store.history.items
        for _ in 1...3 { await rig.press() }
        #expect(rig.written == ["c", "b", "a"])
        #expect(rig.paster.pasted.map(\.pid) == [42, 42, 42])
        #expect(rig.store.history.items == items)
        #expect(rig.reports.isEmpty)
    }

    @Test func pendingCopyIsRecordedAndPastedFirst() async {
        let rig = SequenceRig(texts: ["a"])
        _ = rig.sequencer
        rig.clipboard.changeCount = 1
        rig.clipboard.next = .text("pending")
        await rig.press()
        #expect(rig.store.history.items.map(\.text) == ["pending", "a"])
        #expect(rig.written == ["pending"])
        await rig.press()
        #expect(rig.written == ["pending", "a"])
    }

    // MARK: Held keys

    @Test func waitsForTheHotkeyToBeLetGoBeforeItWritesOrPastes() async {
        let rig = SequenceRig(texts: ["a", "b"])
        var before: [Int] = []
        rig.onWaitForKeys = { [unowned rig] in before.append(rig.clipboard.writes.count + rig.paster.pasted.count) }
        rig.sequencer.press()
        rig.sequencer.press()
        await rig.sequencer.idle()
        #expect(rig.keyWaits == [PasteSequencer.holdLimit, PasteSequencer.holdLimit])
        #expect(before == [0, 2])
        #expect(rig.written == ["b", "a"])
    }

    @Test func usesTheAppAndHistoryOfTheMomentTheKeysAreUp() async {
        let rig = SequenceRig(texts: ["a"])
        rig.onWaitForKeys = { [unowned rig] in
            rig.frontApps.current = FrontApp(name: "Notes", bundleID: "com.apple.Notes", pid: 7)
            rig.record("late")
        }
        await rig.press()
        #expect(rig.written == ["late"])
        #expect(rig.paster.pasted.map(\.pid) == [7])
    }

    @Test func keysHeldTooLongAreReportedAndTheClipIsStillNext() async {
        let rig = SequenceRig(texts: ["a", "b"])
        await rig.press()
        rig.keysAreReleased = false
        await rig.press()
        #expect(rig.reports == [.keysHeld])
        #expect(rig.written == ["b"])
        #expect(rig.paster.pasted.count == 1)
        rig.keysAreReleased = true
        await rig.press()
        #expect(rig.written == ["b", "a"])
    }

    @Test(arguments: [CGEventFlags.maskControl, .maskAlternate, .maskShift, [.maskShift, .maskCommand]])
    func heldModifiersAreWaitedFor(_ held: CGEventFlags) async {
        var sleeps = 0
        let keys = HeldModifiers(flags: { sleeps < 5 ? held : [] }, sleep: { _ in sleeps += 1 })
        #expect(await keys.released(within: .seconds(1)))
        #expect(sleeps == 5)
    }

    @Test(arguments: [CGEventFlags(), .maskCommand, .maskAlphaShift, .maskSecondaryFn, .maskNonCoalesced])
    func otherKeysAreNotWaitedFor(_ held: CGEventFlags) async {
        var sleeps = 0
        let keys = HeldModifiers(flags: { held }, sleep: { _ in sleeps += 1 })
        #expect(await keys.released(within: .seconds(1)))
        #expect(sleeps == 0)
    }

    @Test func aModifierThatStaysDownEndsTheWait() async {
        var sleeps = 0
        let keys = HeldModifiers(flags: { .maskShift }, sleep: { _ in sleeps += 1 })
        #expect(await !keys.released(within: .seconds(1)))
        #expect(sleeps == 100)
    }

    // MARK: Restart and stability

    @Test func newCopyRestarts() async {
        let rig = SequenceRig(texts: ["a", "b"])
        await rig.press()
        rig.record("c")
        await rig.press()
        await rig.press()
        #expect(rig.written == ["b", "c", "b"])
        // Copied again, so merged with the clip that is there.
        rig.record("a")
        await rig.press()
        #expect(rig.written.last == "a")
    }

    @Test func timeoutRestarts() async {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        await rig.press()
        rig.time += 59
        await rig.press()
        rig.time += 59
        await rig.press()
        #expect(rig.written == ["c", "b", "a"])
        rig.time += 60
        await rig.press()
        #expect(rig.written.last == "c" && rig.reports.isEmpty)
        rig.settings.sequenceTimeout = .tenSeconds
        rig.time += 10
        await rig.press()
        #expect(rig.written.suffix(2) == ["c", "c"])
    }

    @Test func restartStartsAgainAndDropsWaitingPresses() async {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        await rig.press()
        await rig.press()
        rig.sequencer.restart()
        await rig.press()
        #expect(rig.written == ["c", "b", "c"])

        rig.sequencer.press()
        rig.sequencer.press()
        rig.sequencer.restart()
        await rig.sequencer.idle()
        #expect(rig.written.count == 3)
        await rig.press()
        #expect(rig.written.last == "c" && rig.written.count == 4)
    }

    @Test func deletedClipIsSkipped() async throws {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        await rig.press()
        rig.store.remove(id: try rig.id(of: "b"))
        await rig.press()
        #expect(rig.written == ["c", "a"] && rig.reports.isEmpty)
    }

    @Test func deletedRangeIsSkippedAndAnEmptyHistoryIsReported() async {
        let rig = SequenceRig()
        for (text, age) in [("a", 7_200.0), ("b", 1_000), ("c", 20), ("d", 10)] {
            rig.store.record(.text(text), source: nil, at: rig.time - age)
        }
        await rig.press()
        #expect(rig.store.delete(rig.store.history.deletionPlan(.last5Minutes, now: rig.time)) == .deleted(count: 2))
        await rig.press()
        #expect(rig.written == ["d", "b"] && rig.reports.isEmpty)
        #expect(rig.store.delete(rig.store.history.deletionPlan(.everything, now: rig.time)) == .deleted(count: 2))
        await rig.press()
        #expect(rig.written == ["d", "b"] && rig.reports == [.empty])
    }

    @Test func ordinaryChangesDoNotMoveTheWalk() async throws {
        let rig = SequenceRig(texts: ["a"])
        rig.record(.image(png: ClipFixture.png(), width: 3, height: 2))
        rig.record("b")
        await rig.press()
        let file = try #require(rig.store.history.items.compactMap(\.imageFile).first)
        #expect(rig.store.setImageText("words", forImageFile: file))
        rig.store.moveToTop(id: try rig.id(of: "a"), at: rig.time)
        rig.store.setPinned(true, id: try rig.id(of: "a"))
        await rig.press()
        await rig.press()
        #expect(rig.written == ["b", "image", "a"])
    }

    @Test func editedAndRenamedClipsKeepTheirPlace() async throws {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        await rig.press()
        #expect(rig.store.update(id: try rig.id(of: "b"), name: nil, text: "edited") == nil)
        #expect(rig.store.update(id: try rig.id(of: "c"), name: "Named", text: nil) == nil)
        await rig.press()
        await rig.press()
        #expect(rig.written == ["c", "edited", "a"] && rig.reports.isEmpty)
    }

    // MARK: Waits

    @Test func queuedPressesPasteInOrderWithAWaitAfterEach() async {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        for _ in 1...3 { rig.sequencer.press() }
        #expect(rig.written.isEmpty)
        await rig.sequencer.idle()
        #expect(rig.written == ["c", "b", "a"] && rig.paster.pasted.count == 3)
        #expect(rig.sleeps == [settle, settle, settle])
    }

    @Test func pressDuringTheWaitIsNotWrittenUntilItEnds() async {
        let rig = SequenceRig(texts: ["a", "b"])
        var writesInWait: [Int] = []
        rig.onSleep = { [unowned rig] _ in
            if writesInWait.isEmpty { rig.sequencer.press() }
            writesInWait.append(rig.clipboard.writes.count)
        }
        await rig.press()
        #expect(writesInWait == [1, 2])
        #expect(rig.written == ["b", "a"] && rig.sleeps == [settle, settle])
    }

    @Test func openPanelGetsTimeToHide() async {
        let rig = SequenceRig(texts: ["a"])
        var pastes: [Int] = []
        rig.onSleep = { [unowned rig] _ in pastes.append(rig.paster.pasted.count) }
        await rig.press(panelWasOpen: true)
        #expect(rig.sleeps == [PasteSequencer.panelGap, settle])
        #expect(pastes == [0, 1])
    }

    // MARK: Failures

    /// A rig whose next press fails with `failure`, and what makes the press after it work.
    private func failing(_ failure: PasteSequenceFailure) async -> (SequenceRig, @MainActor () -> Void) {
        let rig: SequenceRig
        switch failure {
        case .keysHeld:
            rig = SequenceRig(texts: ["a"])
            rig.keysAreReleased = false
            return (rig, { rig.keysAreReleased = true })
        case .historyOff:
            rig = SequenceRig(texts: ["a"], enabled: false)
            return (rig, { rig.store.isEnabled = true })
        case .pasteKeyTaken:
            rig = SequenceRig(texts: ["a"])
            rig.pasteKeyIsBound = true
            return (rig, { rig.pasteKeyIsBound = false })
        case .noApp:
            rig = SequenceRig(texts: ["a"])
            let app = rig.frontApps.current
            rig.frontApps.current = nil
            return (rig, { rig.frontApps.current = app })
        case .permission:
            rig = SequenceRig(texts: ["a"])
            rig.permission.isGranted = false
            return (rig, { rig.permission.isGranted = true })
        case .empty:
            rig = SequenceRig()
            return (rig, { rig.record("a") })
        case .endReached:
            // One clip pasted, so the walk is at its end.
            rig = SequenceRig(texts: ["a"])
            await rig.press()
            return (rig, {})
        case .imageMissing:
            rig = SequenceRig(texts: ["a"])
            rig.record(.image(png: ClipFixture.png(), width: 3, height: 2))
            try? FileManager.default.removeItem(at: rig.fixture.imagesDirectory)
            return (rig, {})
        case .filesMissing:
            rig = SequenceRig(texts: ["a"])
            rig.record(.files(["/gone/1", "/gone/2"]))
            rig.missingPaths = ["/gone/1", "/gone/2"]
            return (rig, {})
        }
    }

    @Test(arguments: PasteSequenceFailure.allCases)
    func failureIsReportedOnceAndPastesNothing(_ failure: PasteSequenceFailure) async {
        let (rig, fix) = await failing(failure)
        let writes = rig.clipboard.writes.count
        let sleeps = rig.sleeps.count
        // One press inside the alert and one that arrives in the wait after it: both are dropped.
        rig.onReport = { [unowned rig] _ in rig.sequencer.press() }
        rig.onSleep = { [unowned rig] duration in
            if duration == PasteSequencer.afterAlert { rig.sequencer.press() }
        }
        await rig.press()
        #expect(rig.reports == [failure])
        #expect(rig.clipboard.writes.count == writes && rig.paster.pasted.count == writes)
        #expect(Array(rig.sleeps.dropFirst(sleeps)) == [afterAlert])
        #expect(rig.settingsOpens == 0 && rig.permission.requests == 0 && rig.permission.settingsOpens == 0)

        fix()
        await rig.press()
        #expect(rig.reports == [failure])
        #expect(rig.written.count == writes + 1 && rig.written.last == "a")
        #expect(rig.paster.pasted.count == writes + 1)
    }

    @Test(arguments: PasteSequenceFailure.allCases)
    func chosenActionOpensTheRightSettings(_ failure: PasteSequenceFailure) async {
        let (rig, _) = await failing(failure)
        rig.choosesAction = true
        await rig.press()
        #expect(rig.reports == [failure])
        #expect(rig.settingsOpens == ([.historyOff, .pasteKeyTaken].contains(failure) ? 1 : 0))
        #expect(rig.permission.requests == (failure == .permission ? 1 : 0))
        #expect(rig.permission.settingsOpens == (failure == .permission ? 1 : 0))
    }

    @Test func failureTexts() {
        #expect(PasteSequenceFailure.allCases.map(\.actionTitle) == [
            nil, "Open Settings", "Open Settings", nil, "Open Accessibility Settings", nil, nil, nil, nil,
        ])
        #expect(PasteSequenceFailure.permission.message == PasteSettings.accessExplanation)
        #expect(Set(PasteSequenceFailure.allCases.map(\.message)).count == 9)
    }

    @Test func pressesPastTheEndAreDropped() async {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        for _ in 1...5 { rig.sequencer.press() }
        await rig.sequencer.idle()
        #expect(rig.written == ["c", "b", "a"] && rig.reports == [.endReached])
        #expect(rig.sleeps == [settle, settle, settle, afterAlert])
        await rig.press()
        #expect(rig.written == ["c", "b", "a", "c"] && rig.reports == [.endReached])
    }

    @Test func emptyHistoryIsReportedEachTime() async {
        let rig = SequenceRig()
        await rig.press()
        await rig.press()
        #expect(rig.reports == [.empty, .empty])
    }

    @Test func blockedPressKeepsThePlaceExceptWhenHistoryIsOff() async {
        let rig = SequenceRig(texts: ["a", "b", "c"])
        await rig.press()
        rig.permission.isGranted = false
        await rig.press()
        rig.permission.isGranted = true
        await rig.press()
        #expect(rig.written == ["c", "b"])
        rig.store.isEnabled = false
        await rig.press()
        rig.store.isEnabled = true
        await rig.press()
        #expect(rig.written == ["c", "b", "c"] && rig.reports == [.permission, .historyOff])
    }

    @Test func filesPasteWhileOneOfThemExists() async {
        let rig = SequenceRig()
        rig.settings.sequenceLineBreak = true
        rig.record(.files(["/gone", "/here"]))
        rig.missingPaths = ["/gone"]
        await rig.press()
        #expect(rig.clipboard.writes == [.files(["/gone", "/here"])] && rig.reports.isEmpty)
    }

    // MARK: Settings

    @Test func settingsPersist() {
        let defaults = ClipFixture().defaults
        let settings = PasteSettings(defaults: defaults)
        #expect(!settings.sequenceLineBreak && settings.sequenceTimeout == .oneMinute)
        settings.sequenceLineBreak = true
        settings.sequenceTimeout = .fiveMinutes
        #expect(defaults.bool(forKey: "paste.sequenceLineBreak"))
        #expect(defaults.integer(forKey: "paste.sequenceTimeout") == 300)
        let reloaded = PasteSettings(defaults: defaults)
        #expect(reloaded.sequenceLineBreak && reloaded.sequenceTimeout == .fiveMinutes)
        defaults.set(7, forKey: "paste.sequenceTimeout")
        #expect(PasteSettings(defaults: defaults).sequenceTimeout == .oneMinute)
    }

    @Test func copyInsteadStillPastes() async {
        let rig = SequenceRig(texts: ["a"])
        rig.settings.copyInstead = true
        await rig.press()
        #expect(rig.paster.pasted.count == 1 && rig.settings.copyInstead)
    }

    @Test func lineBreakFollowsTextOnly() async {
        let rig = SequenceRig()
        let png = ClipFixture.png()
        rig.record(.image(png: png, width: 3, height: 2))
        rig.record("ends\n")
        rig.record(.formattedText("styled", rtf: Data("rtf".utf8), html: nil))
        rig.record("plain")
        rig.settings.sequenceLineBreak = true
        let items = rig.store.history.items
        for _ in 1...4 { await rig.press() }
        #expect(rig.clipboard.writes == [
            .text("plain\n"), .text("styled\n"), .text("ends\n"), .image(png: png, width: 3, height: 2),
        ])
        #expect(rig.store.history.items == items)
    }

    @Test func formattingStaysUnlessPlainTextIsChosen() async {
        let rig = SequenceRig()
        let styled = ClipPayload.formattedText("styled", rtf: Data("rtf".utf8), html: nil)
        rig.record(styled)
        await rig.press()
        rig.sequencer.restart()
        rig.settings.plainText = true
        await rig.press()
        #expect(rig.clipboard.writes == [styled, .text("styled")])
    }

    // MARK: Launcher

    @Test func launcherRowRunsTheCommandAndDismisses() throws {
        let fixture = try Fixture(apps: [])
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var commands: [PasteSequenceCommand] = []
        let usage = UsageStore(fileURL: fixture.usageURL)
        let root = RootScreenModel(
            indexer: AppIndexer(roots: [fixture.appsRoot]),
            catalog: CommandCatalog.all,
            files: StubFiles(),
            usage: usage
        )
        let model = LauncherModel(
            root: root,
            performer: SystemActionPerformer(pasteboard: pasteboard, pasteSequence: { commands.append($0) }),
            usage: usage
        ) { _, _ in nil }
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        for title in ["Paste Sequentially", "Restart Paste Sequence"] {
            root.query = title
            model.performPrimary()
        }
        #expect(commands == [.next, .restart] && dismissals == 2)
    }
}
