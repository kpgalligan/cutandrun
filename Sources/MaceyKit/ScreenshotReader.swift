import Foundation
import MaceyCore

/// Reads the QR codes and the text in the screenshots of the index, one at a time, and only while the store is
/// ready. The selected screenshot and those that appear while the app runs are read whatever the power; the others
/// only on power, from `ImageTextReader.launchDelay` after launch.
@MainActor
public final class ScreenshotReader {
    private let store: ScreenshotStore
    private let recognizer: any TextRecognizing
    private let gate: ImageReadGate
    private let access: any ScreenshotFolderAccess
    private let power: @MainActor () -> ImageReadingPower
    private let sleep: @Sendable (Duration) async -> Void

    /// Called when a file was not what the index says.
    var onStale: (@MainActor () -> Void)?

    /// The screenshot the user is looking at, until its turn.
    private var selected: UUID?
    /// Those that appeared while the app was running, until their turn.
    private var new: Set<UUID> = []
    /// Those whose file was not what the index says. Not tried again before a look says more.
    private var parked: Set<UUID> = []
    private(set) var backlogOpen = false
    private var retryScheduled = false
    private var loop: Task<Void, Never>?
    /// Ends the wait after an older screenshot: true when it passed, false when another one goes first.
    private var pauseEnd: CheckedContinuation<Bool, Never>?

    public init(
        store: ScreenshotStore,
        recognizer: any TextRecognizing,
        gate: ImageReadGate,
        access: any ScreenshotFolderAccess = SystemScreenshotFolder(),
        power: @escaping @MainActor () -> ImageReadingPower = { ImageTextReader.systemPower() },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.recognizer = recognizer
        self.gate = gate
        self.access = access
        self.power = power
        self.sleep = sleep
    }

    /// Call once at launch. Older screenshots are read from `ImageTextReader.launchDelay` later.
    public func start() {
        let sleep = self.sleep
        Task { [weak self] in
            await sleep(ImageTextReader.launchDelay)
            self?.backlogOpen = true
            self?.run()
        }
    }

    /// Reads the selected screenshot next, in place of one still waiting.
    public func read(selected id: UUID) {
        selected = id
        endPause(passed: false)
        run()
    }

    /// Takes over what a look found.
    func looked(_ look: ScreenshotLook) {
        if look.forStaleOnly {
            parked.subtract(look.fresh)
        } else {
            parked = []
        }
        if look.areNew, !look.fresh.isEmpty {
            new.formUnion(look.fresh)
            endPause(passed: false)
        }
        run()
    }

    /// Returns when no read is running or queued.
    func settled() async {
        while let loop {
            await loop.value
        }
    }

    // MARK: - Private

    private func run() {
        guard loop == nil else { return }
        loop = Task { await work() }
    }

    private func work() async {
        store.readWait = nil
        var pauseDue = false
        while true {
            if let (id, priority) = nextRequested() {
                await read(id, priority)
            } else if pauseDue {
                pauseDue = await !pausePassed()
            } else {
                let waiting = readable
                guard let next = waiting.first else { break }
                if let reason = waitReason() {
                    store.readWait = ScreenshotReadWait(count: waiting.count, reason: reason)
                    break
                }
                await read(next, .older)
                pauseDue = true
            }
        }
        loop = nil
        scheduleRetry()
    }

    /// The unread screenshots that can be tried, newest first. Empty unless the store is ready.
    private var readable: [UUID] {
        store.status == .ready ? store.index.unread.filter { !parked.contains($0) } : []
    }

    /// The selected screenshot, or else the newest of the new ones.
    private func nextRequested() -> (id: UUID, priority: ImageReadPriority)? {
        guard selected != nil || !new.isEmpty, store.status == .ready else { return nil }
        let readable = readable
        if let id = selected {
            selected = nil
            if readable.contains(id) {
                new.remove(id)
                return (id, .selected)
            }
        }
        guard let id = readable.first(where: new.contains) else {
            // The others were read or are gone.
            new = []
            return nil
        }
        new.remove(id)
        return (id, .new)
    }

    /// Why older screenshots are not read now; nil when they can be.
    private func waitReason() -> ScreenshotReadWait.Reason? {
        guard backlogOpen else { return .launchDelay }
        switch power() {
        case .power: return nil
        case .battery: return .battery
        case .lowPowerMode: return .lowPowerMode
        }
    }

    private struct Reading: Sendable {
        var payloads: [String]?
        var text: String?
    }

    /// Reads one screenshot, its codes and then its text. The result is stored only when the file is the same
    /// before and after.
    private func read(_ id: UUID, _ priority: ImageReadPriority) async {
        guard let entry = store.index.entries.first(where: { $0.id == id }), let url = store.url(for: entry) else { return }
        guard let before = await file(at: url), entry.isFile(before) else { return leave(entry, url, priority) }
        let reading: Reading? = await gate.run(priority) {
            // Searching can have been turned off, or the entry changed, during the wait and between the two reads.
            guard isCurrent(entry, url) else { return nil }
            let payloads = try? await recognizer.codes(inImageAt: url)
            guard isCurrent(entry, url) else { return nil }
            return Reading(payloads: payloads, text: try? await recognizer.text(inImageAt: url))
        }
        guard let reading, isCurrent(entry, url) else { return putBack(id, priority) }
        guard let after = await file(at: url), entry.isFile(after) else { return leave(entry, url, priority) }
        if !store.setRead(id: id, file: after, text: reading.text, payloads: reading.payloads) { parked.insert(id) }
    }

    /// Off the main actor: the disk can be slow.
    private func file(at url: URL) async -> ScreenshotFile? {
        let access = self.access
        return await Task.detached(priority: .utility) { access.file(at: url) }.value
    }

    /// Whether the store is ready and still has `entry` as it is here, at `url`.
    private func isCurrent(_ entry: ScreenshotEntry, _ url: URL) -> Bool {
        store.status == .ready && store.url(for: entry) == url && store.index.entries.contains(entry)
    }

    /// The file at `url` is not `entry`. Asks once for a look, and does not try the entry again before one says more.
    private func leave(_ entry: ScreenshotEntry, _ url: URL, _ priority: ImageReadPriority) {
        // A look has already changed the entry.
        guard isCurrent(entry, url) else { return putBack(entry.id, priority) }
        parked.insert(entry.id)
        onStale?()
    }

    /// Gives an entry that changed during its read its place again. One that is gone is dropped at its turn.
    private func putBack(_ id: UUID, _ priority: ImageReadPriority) {
        switch priority {
        case .selected: selected = selected ?? id
        case .new: new.insert(id)
        case .older: break
        }
    }

    /// Waits for `ImageTextReader.pause`. Returns false as soon as another screenshot is to be read first.
    private func pausePassed() async -> Bool {
        let sleep = self.sleep
        let timer = Task { [weak self] in
            await sleep(ImageTextReader.pause)
            guard !Task.isCancelled else { return }
            self?.endPause(passed: true)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { pauseEnd = $0 }
    }

    private func endPause(passed: Bool) {
        pauseEnd?.resume(returning: passed)
        pauseEnd = nil
    }

    private func scheduleRetry() {
        guard !retryScheduled, store.readWait != nil else { return }
        retryScheduled = true
        let sleep = self.sleep
        Task { [weak self] in
            await sleep(ImageTextReader.retryDelay)
            self?.retryScheduled = false
            self?.run()
        }
    }
}
