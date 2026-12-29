import Foundation
import MaceyCore
@testable import MaceyKit
import Observation
import Testing

@MainActor
struct PasteAccessTests {
    @Observable
    final class FakeSource: ScreenModel, PasteSource {
        let title = "Source"
        let placeholder = ""
        var query = ""
        var selectedResult: SearchResult? { nil }
        let target: FrontApp?
        private(set) var copies = 0

        init(target: FrontApp?) {
            self.target = target
        }

        func moveSelection(by delta: Int) {}

        func copySelection() {
            copies += 1
        }
    }

    @Observable
    final class PlainSource: ScreenModel, PasteSource {
        let title = "Source"
        let placeholder = ""
        var query = ""
        var selectedResult: SearchResult? { nil }
        let target: FrontApp? = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
        private(set) var copies: [Bool] = []

        func moveSelection(by delta: Int) {}

        func copySelection() {
            copySelection(plainText: false)
        }

        func copySelection(plainText: Bool) {
            copies.append(plainText)
        }
    }

    @Observable
    final class WarningSource: ScreenModel, PasteSource {
        let title = "Source"
        let placeholder = ""
        var query = ""
        var selectedResult: SearchResult? { nil }
        let target: FrontApp? = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
        let settingsSubtitle = "Closes it"

        func moveSelection(by delta: Int) {}
        func copySelection() {}
    }

    let safari = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    let defaults = UserDefaults(suiteName: "MaceyPasteTests-\(UUID().uuidString)")!
    let permission = FakePermission(granted: false)
    let settings: PasteSettings
    let source: FakeSource
    let cancels = LauncherModelTests.Counter()

    init() {
        settings = PasteSettings(defaults: defaults)
        source = FakeSource(target: safari)
    }

    private func make(_ source: (any ScreenModel)?) -> PasteAccessScreenModel? {
        let cancels = self.cancels
        return PasteAccessScreenModel.make(source: source, permission: permission, settings: settings) {
            cancels.count += 1
        }
    }

    // MARK: Settings

    @Test func copyInsteadIsOffByDefaultAndPersists() {
        #expect(!settings.copyInstead)
        settings.copyInstead = true
        #expect(PasteSettings(defaults: defaults).copyInstead)
        settings.copyInstead = false
        #expect(!PasteSettings(defaults: defaults).copyInstead)
    }

    @Test func plainTextIsOffByDefaultAndPersists() {
        #expect(!settings.plainText)
        settings.plainText = true
        #expect(PasteSettings(defaults: defaults).plainText)
        #expect(!PasteSettings(defaults: defaults).copyInstead)
        settings.plainText = false
        #expect(!PasteSettings(defaults: defaults).plainText)
    }

    @Test func oldAskedFlagHasNoEffect() {
        defaults.set(true, forKey: "paste.accessAsked")
        #expect(!PasteSettings(defaults: defaults).copyInstead)
    }

    // MARK: Prompt

    @Test func makeNeedsAPasteSourceWithATarget() {
        #expect(make(nil) == nil)
        #expect(make(FileSearchScreenModel(query: "", files: StubFiles())) == nil)
        #expect(make(FakeSource(target: nil)) == nil)
        #expect(make(source) != nil)
    }

    @Test func optionsAndSelection() throws {
        let prompt = try #require(make(source))
        #expect(prompt.headline == "Cut and Run cannot paste into Safari")
        #expect(prompt.message == PasteSettings.accessExplanation)
        #expect(prompt.results.map(\.id) == [
            "paste-access:open-settings", "paste-access:use-copy", "paste-access:cancel",
        ])
        #expect(prompt.results.map(\.actions.first?.effect) == [
            .dismissingCommand("open-settings"), .dismissingCommand("use-copy"), .screenCommand("cancel"),
        ])
        #expect(prompt.results.allSatisfy { $0.actions.count == 1 })
        #expect(prompt.selection == 0)

        prompt.moveSelection(by: -1)
        #expect(prompt.selection == 0)
        prompt.moveSelection(by: 9)
        #expect(prompt.selectedResult?.title == "Cancel")
        prompt.select(7)
        #expect(prompt.selection == 2)
        prompt.select(1)
        #expect(prompt.selectedResult?.title == "Use Copy to Clipboard")

        prompt.query = "typed"
        #expect(prompt.query.isEmpty)
        #expect(prompt.selection == 1)
    }

    @Test func settingsSubtitleComesFromTheSource() throws {
        #expect(try #require(make(source)).results[0].subtitle == "Then paste again")
        #expect(try #require(make(WarningSource())).results[0].subtitle == "Closes it")
    }

    @Test func openSettingsRequestsAndOpens() throws {
        try #require(make(source)).perform(command: PasteAccessCommand.openSettings)
        #expect(permission.requests == 1 && permission.settingsOpens == 1)
        #expect(source.copies == 0 && cancels.count == 0)
        #expect(!settings.copyInstead)
    }

    @Test func useCopySetsThePreferenceAndCopies() throws {
        try #require(make(source)).perform(command: PasteAccessCommand.useCopy)
        #expect(settings.copyInstead)
        #expect(source.copies == 1)
        #expect(permission.requests == 0 && permission.settingsOpens == 0 && cancels.count == 0)
    }

    @Test func useCopyPassesPlainTextToTheSource() throws {
        let source = PlainSource()
        try #require(make(source)).perform(command: PasteAccessCommand.useCopy)
        let plain = PasteAccessScreenModel.make(
            source: source, permission: permission, settings: settings, plainText: true
        ) {}
        try #require(plain).perform(command: PasteAccessCommand.useCopy)
        #expect(source.copies == [false, true])
        #expect(!settings.plainText)
    }

    @Test func cancelOnlyCallsTheClosure() throws {
        try #require(make(source)).perform(command: PasteAccessCommand.cancel)
        #expect(cancels.count == 1)
        #expect(source.copies == 0 && permission.requests == 0 && permission.settingsOpens == 0)
        #expect(!settings.copyInstead)
    }
}
