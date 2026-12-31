import Foundation
import MaceyCore
import os

/// The pictures one Search Screenshots screen shows: at most `rowLimit` and `previewLimit` of them, loaded off the
/// main actor, one at a time.
@MainActor
public final class ScreenshotThumbnails {
    /// The longest side, in pixels.
    public enum Size: Int, Sendable {
        case row = 64
        case preview = 1_024
    }

    /// Pictures kept per size. The least recently used one goes first.
    public static let rowLimit = 400, previewLimit = 6

    /// A file that changed under the same name has another key.
    private struct Key: Hashable {
        let id: UUID
        let inode: UInt64
        let bytes: Int
        let modified: Date
        let size: Size
    }

    /// `picture` is nil when it could not be made.
    private struct Kept {
        let picture: ScreenshotPicture?
        var used: Int
    }

    private struct Request {
        let number: Int
        let key: Key
        let url: URL
        let isCancelled: OSAllocatedUnfairLock<Bool>
        let answer: CheckedContinuation<ScreenshotPicture?, Never>
    }

    private let load: @Sendable (URL, Int) async -> ScreenshotPicture?
    private var kept: [Key: Kept] = [:]
    private var waiting: [Request] = []
    private var loop: Task<Void, Never>?
    /// Numbers requests and uses in the order they came.
    private var clock = 0
    /// Raised by `drop()`: a load that began before it is not kept.
    private var generation = 0

    public init(load: @escaping @Sendable (URL, Int) async -> ScreenshotPicture?) {
        self.load = load
    }

    /// nil when the picture cannot be made, and when the task was cancelled or `drop()` was called before it was.
    public func picture(of entry: ScreenshotEntry, at url: URL, _ size: Size) async -> ScreenshotPicture? {
        let key = Key(id: entry.id, inode: entry.inode, bytes: entry.size, modified: entry.modified, size: size)
        if kept[key] != nil { return use(key) }
        let number = tick()
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                waiting.append(Request(number: number, key: key, url: url, isCancelled: isCancelled, answer: answer))
                run()
            }
        } onCancel: {
            isCancelled.withLock { $0 = true }
            Task { @MainActor in self.removeCancelled() }
        }
    }

    /// Empties the cache and the queue.
    public func drop() {
        generation += 1
        kept = [:]
        let dropped = waiting
        waiting = []
        dropped.forEach { $0.answer.resume(returning: nil) }
    }

    // MARK: - Private

    private func tick() -> Int {
        clock += 1
        return clock
    }

    private func use(_ key: Key) -> ScreenshotPicture? {
        kept[key]?.used = tick()
        return kept[key]?.picture
    }

    private func removeCancelled() {
        let cancelled = waiting.filter { $0.isCancelled.withLock { $0 } }
        guard !cancelled.isEmpty else { return }
        let numbers = Set(cancelled.map(\.number))
        waiting.removeAll { numbers.contains($0.number) }
        cancelled.forEach { $0.answer.resume(returning: nil) }
    }

    private func run() {
        guard loop == nil else { return }
        loop = Task {
            while let request = next() {
                request.answer.resume(returning: await answer(to: request))
            }
            loop = nil
        }
    }

    /// A preview before any row, and the newest request first.
    private func next() -> Request? {
        removeCancelled()
        let first = waiting.indices.max { first, second in
            let one = waiting[first], other = waiting[second]
            guard one.key.size == other.key.size else { return other.key.size == .preview }
            return one.number < other.number
        }
        return first.map { waiting.remove(at: $0) }
    }

    private func answer(to request: Request) async -> ScreenshotPicture? {
        // An earlier request for the same picture may have loaded it.
        if kept[request.key] != nil { return use(request.key) }
        let started = generation
        let picture = await load(request.url, request.key.size.rawValue)
        guard started == generation else { return nil }
        keep(picture, request.key)
        return picture
    }

    private func keep(_ picture: ScreenshotPicture?, _ key: Key) {
        kept[key] = Kept(picture: picture, used: tick())
        let sameSize = kept.filter { $0.key.size == key.size }
        let limit = key.size == .row ? Self.rowLimit : Self.previewLimit
        guard sameSize.count > limit, let oldest = sameSize.min(by: { $0.value.used < $1.value.used }) else { return }
        kept[oldest.key] = nil
    }
}
