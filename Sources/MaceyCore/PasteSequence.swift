import Foundation

public enum PasteSequenceCommand: String, CaseIterable, Hashable, Sendable {
    case next = "paste-sequentially"
    case restart = "restart-paste-sequence"
}

/// Seconds without a sequential paste after which the walk starts again.
public enum PasteSequenceTimeout: Int, CaseIterable, Sendable {
    case tenSeconds = 10
    case oneMinute = 60
    case fiveMinutes = 300

    public static let `default`: PasteSequenceTimeout = .oneMinute
}

/// The clips one sequence goes through, fixed when it starts.
public struct PasteWalk: Equatable, Sendable {
    private let ids: [UUID]
    private var position = 0

    /// The ids of `history.items`, in that order.
    public init(history: ClipboardHistory) {
        ids = history.items.map(\.id)
    }

    /// The next clip of the walk that `history` still holds, as `history` has it now. Moves past it
    /// and past ids `history` no longer holds. nil at the end.
    public mutating func next(in history: ClipboardHistory) -> ClipItem? {
        while position < ids.count {
            let id = ids[position]
            position += 1
            if let item = history.items.first(where: { $0.id == id }) { return item }
        }
        return nil
    }
}
