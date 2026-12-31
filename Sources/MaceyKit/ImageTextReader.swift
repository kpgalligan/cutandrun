import Foundation
import IOKit.ps
import MaceyCore

/// What this Mac runs on, as far as it decides whether older images are read: only on `.power`.
public enum ImageReadingPower: Sendable {
    case power
    case battery
    case lowPowerMode
}

/// Which image is read first when several wait for the same `ImageReadGate`.
public enum ImageReadPriority: Int, Comparable, Sendable {
    case older
    case new
    case selected

    public static func < (first: Self, second: Self) -> Bool { first.rawValue < second.rawValue }
}

/// Lets one image read run at a time, whoever asks. A waiting read of higher priority goes first, and first come
/// first served within a priority.
@MainActor
public final class ImageReadGate {
    private var isBusy = false
    /// In the order they came.
    private var waiting: [(priority: ImageReadPriority, turn: CheckedContinuation<Void, Never>)] = []

    public init() {}

    public func run<T: Sendable>(_ priority: ImageReadPriority, _ read: @MainActor () async -> T) async -> T {
        if isBusy {
            // The read that ends hands its turn over, so `isBusy` stays true.
            await withCheckedContinuation { waiting.append((priority, $0)) }
        } else {
            isBusy = true
        }
        let result = await read()
        if let highest = waiting.map(\.priority).max(),
           let next = waiting.firstIndex(where: { $0.priority == highest }) {
            waiting.remove(at: next).turn.resume()
        } else {
            isBusy = false
        }
        return result
    }
}

/// Reads the QR codes and the text in the clipboard history's images, one image at a time. New copies and the
/// selected image are read whatever the power; older images only on power, from a minute after launch.
@MainActor
public final class ImageTextReader {
    public static let launchDelay: Duration = .seconds(60)
    /// The wait after each older image. A new copy or the selected image ends it, and it starts again after
    /// that read.
    public static let pause: Duration = .seconds(2)
    /// The wait before looking again for older images that could not be read yet, for example on battery.
    public static let retryDelay: Duration = .seconds(60)

    private let store: ClipboardStore
    private let recognizer: any TextRecognizing
    private let gate: ImageReadGate
    private let onPower: @MainActor () -> Bool
    private let sleep: @Sendable (Duration) async -> Void

    /// The image the user is looking at, until its turn.
    private var selected: String?
    /// New copies waiting, newest last.
    private var newCopies: [String] = []
    /// Files whose text or codes could not be saved. They are not read again before the next launch.
    private var unsaved: Set<String> = []
    private var backlogOpen = false
    private var retryScheduled = false
    private var loop: Task<Void, Never>?
    /// Ends the wait after an older image: true when it passed, false when another image goes first.
    private var pauseEnd: CheckedContinuation<Bool, Never>?

    public init(
        store: ClipboardStore,
        recognizer: any TextRecognizing,
        gate: ImageReadGate = ImageReadGate(),
        onPower: @escaping @MainActor () -> Bool = { ImageTextReader.systemOnPower() },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.recognizer = recognizer
        self.gate = gate
        self.onPower = onPower
        self.sleep = sleep
    }

    /// Call once at launch. Older images are read from `launchDelay` later.
    public func start() {
        let sleep = self.sleep
        Task { [weak self] in
            await sleep(Self.launchDelay)
            self?.openBacklog()
        }
    }

    /// Reads the image `file` that was just copied; nil only looks for work.
    public func read(newCopy file: String?) {
        if let file {
            newCopies.removeAll { $0 == file }
            newCopies.append(file)
            endPause(passed: false)
        }
        run()
    }

    /// Reads the selected image next, in place of one still waiting.
    public func read(selected file: String) {
        selected = file
        endPause(passed: false)
        run()
    }

    /// Returns when no read is running or queued.
    func settled() async {
        while let loop {
            await loop.value
        }
    }

    // MARK: - Private

    private func openBacklog() {
        backlogOpen = true
        run()
    }

    private func run() {
        guard loop == nil else { return }
        loop = Task { await work() }
    }

    private func work() async {
        var pauseDue = false
        while true {
            if let (file, priority) = nextRequested() {
                await read(file, priority)
            } else if pauseDue {
                pauseDue = await !pausePassed()
            } else if let file = nextOlder() {
                await read(file, .older)
                pauseDue = true
            } else {
                break
            }
        }
        loop = nil
        scheduleRetry()
    }

    /// Reads what the image `file` lacks: its codes, then its text.
    private func read(_ file: String, _ priority: ImageReadPriority) async {
        let item = image(file)
        guard item?.imageCodesState == .notRead || item?.imageTextState == .notRead else {
            // Only another clip with this file lacks something, which no build saves. Do not come back to it.
            unsaved.insert(file)
            return
        }
        if item?.imageCodesState == .notRead {
            store.setImageCodes(await codes(in: file, priority), forImageFile: file)
            // Still unread after its codes were given to the store: the history could not be saved.
            if isWaiting(file), image(file)?.imageCodesState == .notRead { unsaved.insert(file) }
        }
        // Reading can have been turned off, or the clip deleted, while the codes were read.
        if isWaiting(file), image(file)?.imageTextState == .notRead {
            store.setImageText(await text(in: file, priority), forImageFile: file)
            if isWaiting(file), image(file)?.imageTextState == .notRead { unsaved.insert(file) }
        }
    }

    private func image(_ file: String) -> ClipItem? {
        store.history.items.first { $0.kind == .image && $0.imageFile == file }
    }

    private func isWaiting(_ file: String) -> Bool {
        store.unreadImageFiles.contains(file)
    }

    /// Waits for `pause`. Returns false as soon as another image is to be read first.
    private func pausePassed() async -> Bool {
        let sleep = self.sleep
        let timer = Task { [weak self] in
            await sleep(Self.pause)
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

    /// The selected image, or else the newest copy waiting.
    private func nextRequested() -> (file: String, priority: ImageReadPriority)? {
        let unread = readableFiles
        if let file = selected {
            selected = nil
            if unread.contains(file) { return (file, .selected) }
        }
        while let file = newCopies.popLast() {
            if unread.contains(file) { return (file, .new) }
        }
        return nil
    }

    private func nextOlder() -> String? {
        guard backlogOpen, let file = readableFiles.first, onPower() else { return nil }
        return file
    }

    private var readableFiles: [String] {
        store.unreadImageFiles.filter { !unsaved.contains($0) }
    }

    /// nil when the image cannot be read. The error is not logged: it can name the file.
    private func text(in file: String, _ priority: ImageReadPriority) async -> String? {
        await gate.run(priority) {
            guard let url = waitingURL(file) else { return nil }
            return try? await recognizer.text(inImageAt: url)
        }
    }

    /// nil when the image cannot be checked. Neither the codes nor the error are logged.
    private func codes(in file: String, _ priority: ImageReadPriority) async -> [String]? {
        await gate.run(priority) {
            guard let url = waitingURL(file) else { return nil }
            return try? await recognizer.codes(inImageAt: url)
        }
    }

    /// The image `file` when its turn comes. nil when it is missing, and when reading was turned off or the clip
    /// deleted during the wait: the store then drops the result.
    private func waitingURL(_ file: String) -> URL? {
        isWaiting(file) ? image(file).flatMap(store.imageURL) : nil
    }

    private func scheduleRetry() {
        guard !retryScheduled, !readableFiles.isEmpty else { return }
        retryScheduled = true
        let sleep = self.sleep
        Task { [weak self] in
            await sleep(Self.retryDelay)
            self?.retry()
        }
    }

    private func retry() {
        retryScheduled = false
        read(newCopy: nil)
    }

    // MARK: Power

    public nonisolated static func systemOnPower() -> Bool {
        systemPower() == .power
    }

    public nonisolated static func systemPower() -> ImageReadingPower {
        let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = snapshot.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        return power(source: source, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Whether `source`, as `IOPSGetProvidingPowerSourceType` names it, is good for reading older images.
    /// Unknown answers count as power, so a Mac without a battery is never held back.
    public nonisolated static func onPower(source: String?, lowPowerMode: Bool) -> Bool {
        power(source: source, lowPowerMode: lowPowerMode) == .power
    }

    /// What `source` and Low Power Mode come to. A battery or UPS is `.battery` whatever Low Power Mode says.
    public nonisolated static func power(source: String?, lowPowerMode: Bool) -> ImageReadingPower {
        if source == kIOPMBatteryPowerKey || source == kIOPMUPSPowerKey { return .battery }
        return lowPowerMode ? .lowPowerMode : .power
    }
}
