import Foundation
import MaceyCore

/// Why a press of Paste Sequentially pasted nothing.
public enum PasteSequenceFailure: Equatable, Sendable, CaseIterable {
    case keysHeld, historyOff, pasteKeyTaken, noApp, permission, empty, endReached, imageMissing, filesMissing

    @MainActor public var message: String {
        switch self {
        case .keysHeld:
            return "Control, Option or Shift was held down for too long. Cut and Run pastes when you let go of the hotkey."
        case .historyOff:
            return "Clipboard history is off, so there is nothing to paste. "
                + "Turn on Clipboard History in Settings > General."
        case .pasteKeyTaken:
            return "Cmd V is a Cut and Run hotkey, so Cut and Run cannot paste with it. "
                + "Change that hotkey in Settings > Shortcuts."
        case .noApp:
            return "There is no app to paste into. Click the app you want, then press the hotkey again."
        case .permission:
            return PasteSettings.accessExplanation
        case .empty:
            return "Clipboard history is empty. Copy something first."
        case .endReached:
            return "That was the oldest copy in clipboard history. The next press starts again from the newest copy."
        case .imageMissing:
            return "The next copy is an image that is no longer on disk, so it was skipped. "
                + "Press again for the copy before it."
        case .filesMissing:
            return "The next copy is files that no longer exist, so it was skipped. "
                + "Press again for the copy before it."
        }
    }

    /// The button that acts on it; nil when the alert has only OK.
    public var actionTitle: String? {
        switch self {
        case .historyOff, .pasteKeyTaken: return "Open Settings"
        case .permission: return "Open Accessibility Settings"
        case .keysHeld, .noApp, .empty, .endReached, .imageMissing, .filesMissing: return nil
        }
    }
}

/// Pastes the newest clip on the first press and the next older one on each later press.
@MainActor
public final class PasteSequencer {
    public static let pasteKey = HotKey(keyCode: 9, modifiers: [.command], keyLabel: "V")
    /// Slept after every paste, before the next press is taken or the drain ends.
    public static let settle: Duration = .milliseconds(150)
    public static let panelGap: Duration = .milliseconds(120)
    /// Slept after a failure was reported, before the waiting presses are dropped.
    public static let afterAlert: Duration = .milliseconds(100)
    /// How long a press waits for the hotkey's modifiers to be let go.
    public static let holdLimit: Duration = .seconds(10)

    private struct Sequence {
        var walk: PasteWalk
        /// `store.copiesRecorded` when the walk started.
        let copies: Int
        /// When the walk last pasted; when it started, until then.
        var lastPaste: Date
    }

    private let store: ClipboardStore
    private let clipboard: any ClipboardAccess
    private let frontApps: any FrontAppProviding
    private let permission: any AccessibilityPermission
    private let paster: any Pasting
    private let settings: PasteSettings
    private let keysReleased: @MainActor (Duration) async -> Bool
    private let capture: @MainActor () -> Void
    private let pasteKeyIsBound: @MainActor () -> Bool
    private let report: @MainActor (PasteSequenceFailure) -> Bool
    private let openSettings: @MainActor () -> Void
    private let fileExists: @MainActor (String) -> Bool
    private let now: @MainActor () -> Date
    private let sleep: @MainActor (Duration) async -> Void

    private var sequence: Sequence?
    /// `panelWasOpen` of each press not handled yet.
    private var waiting: [Bool] = []
    private var drain: Task<Void, Never>?

    /// `keysReleased` waits at most that long for `HeldModifiers`; false when one is still down.
    /// `report` returns true when the user chose the failure's `actionTitle`.
    public init(
        store: ClipboardStore,
        clipboard: any ClipboardAccess,
        frontApps: any FrontAppProviding,
        permission: any AccessibilityPermission,
        paster: any Pasting,
        settings: PasteSettings,
        keysReleased: @escaping @MainActor (Duration) async -> Bool,
        capture: @escaping @MainActor () -> Void,
        pasteKeyIsBound: @escaping @MainActor () -> Bool,
        report: @escaping @MainActor (PasteSequenceFailure) -> Bool,
        openSettings: @escaping @MainActor () -> Void,
        fileExists: @escaping @MainActor (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.clipboard = clipboard
        self.frontApps = frontApps
        self.permission = permission
        self.paster = paster
        self.settings = settings
        self.keysReleased = keysReleased
        self.capture = capture
        self.pasteKeyIsBound = pasteKeyIsBound
        self.report = report
        self.openSettings = openSettings
        self.fileExists = fileExists
        self.now = now
        self.sleep = sleep
    }

    public func press(panelWasOpen: Bool = false) {
        waiting.append(panelWasOpen)
        guard drain == nil else { return }
        drain = Task { await handleWaiting() }
    }

    /// Forgets the walk and the waiting presses.
    public func restart() {
        sequence = nil
        waiting = []
    }

    /// Returns when no press is waiting or being handled and the wait after the last one is over. For tests.
    func idle() async {
        while let drain {
            await drain.value
        }
    }

    // MARK: - Private

    private func handleWaiting() async {
        while !waiting.isEmpty {
            let panelWasOpen = waiting.removeFirst()
            guard let failure = await paste(panelWasOpen: panelWasOpen) else {
                await sleep(Self.settle)
                continue
            }
            if report(failure) { act(on: failure) }
            // Presses made while the alert was up arrive only once this task suspends.
            await sleep(Self.afterAlert)
            waiting = []
        }
        drain = nil
    }

    private func act(on failure: PasteSequenceFailure) {
        switch failure {
        case .historyOff, .pasteKeyTaken: openSettings()
        case .permission: permission.requestAndOpenSettings()
        case .keysHeld, .noApp, .empty, .endReached, .imageMissing, .filesMissing: break
        }
    }

    /// Handles one press; nil when it pasted.
    private func paste(panelWasOpen: Bool) async -> PasteSequenceFailure? {
        // First, so that everything below goes by what is true when the keys are up.
        guard await keysReleased(Self.holdLimit) else { return .keysHeld }
        guard store.isEnabled else {
            sequence = nil
            return .historyOff
        }
        if pasteKeyIsBound() { return .pasteKeyTaken }
        guard let app = frontApps.current else { return .noApp }
        guard permission.isGranted else { return .permission }
        // Records a copy the watcher has not polled yet, which the write below would replace.
        capture()
        guard !store.history.items.isEmpty else {
            sequence = nil
            return .empty
        }

        var current: Sequence
        if let sequence, !isOver(sequence) {
            current = sequence
        } else {
            sequence = nil
            current = Sequence(
                walk: PasteWalk(history: store.history), copies: store.copiesRecorded, lastPaste: now()
            )
        }
        guard let item = current.walk.next(in: store.history) else {
            sequence = nil
            return .endReached
        }
        sequence = current

        if item.kind == .file, !item.filePaths.contains(where: fileExists) { return .filesMissing }
        guard let payload = payload(for: item) else { return .imageMissing }
        clipboard.write(payload)
        if panelWasOpen { await sleep(Self.panelGap) }
        await paster.pasteNow(into: app)
        sequence?.lastPaste = now()
        return nil
    }

    private func isOver(_ sequence: Sequence) -> Bool {
        store.copiesRecorded != sequence.copies
            || now().timeIntervalSince(sequence.lastPaste) >= TimeInterval(settings.sequenceTimeout.rawValue)
    }

    private func payload(for item: ClipItem) -> ClipPayload? {
        guard item.kind != .image, item.kind != .file else { return store.payload(for: item) }
        let lineBreak = settings.sequenceLineBreak
        let payload = store.payload(for: item, plainText: settings.plainText || lineBreak)
        guard lineBreak, case .text(let text)? = payload, text.last?.isNewline != true else { return payload }
        return .text(text + "\n")
    }
}
