import Foundation
import MaceyCore
import Observation

/// `.screenCommand` ids the Clear History screen handles.
public enum ClipDeletionCommand {
    /// Followed by a `ClipDeletionScope` raw value.
    public static let choosePrefix = "choose:"
    public static let confirm = "confirm"
    public static let cancel = "cancel"
    public static let done = "done"
}

/// State of the Clear History screen: what to delete, then the count and the question, then what was deleted.
@MainActor
@Observable
public final class ClipDeletionScreenModel: ScreenModel {
    /// How long Delete does nothing after a confirmation appeared, so that the third click of a
    /// triple-click on a choice does not confirm it.
    public static let confirmHold: TimeInterval = LauncherModel.returnHold
    private static let tintHex = "#a8482a"

    private struct Confirmation {
        let plan: ClipDeletionPlan
        let shownAt: Date
        /// Whether the last Delete could not be saved.
        var saveFailed = false
    }

    private struct Report {
        let plan: ClipDeletionPlan
        let deleted: Int
        /// Clips the same choice would delete now, which the confirmation did not count.
        let left: Int
    }

    private enum State {
        case choosing
        case confirming(Confirmation)
        case finished(Report)
    }

    public let title = "Clear Clipboard History"
    public let placeholder = "Choose what to delete"
    public private(set) var selection = 0
    private var state = State.choosing

    @ObservationIgnored private let store: ClipboardStore
    @ObservationIgnored private let onClose: @MainActor () -> Void

    private init(store: ClipboardStore, onClose: @escaping @MainActor () -> Void) {
        self.store = store
        self.onClose = onClose
    }

    /// Opens on the choices. nil while history is off.
    public static func make(
        store: ClipboardStore, onClose: @escaping @MainActor () -> Void
    ) -> ClipDeletionScreenModel? {
        guard store.isEnabled else { return nil }
        return ClipDeletionScreenModel(store: store, onClose: onClose)
    }

    /// Always empty: the screen takes no text.
    public var query: String {
        get { "" }
        set {}
    }

    // MARK: Card

    public var headline: String {
        switch state {
        case .choosing:
            return "Clear clipboard history"
        case .confirming(let confirmation):
            return confirmation.saveFailed ? "Nothing was deleted" : Self.question(confirmation.plan)
        case .finished(let result):
            return result.deleted == 0 ? "Nothing was deleted." : "Deleted \(Self.clips(result.deleted))."
        }
    }

    public var lines: [String] {
        switch state {
        case .choosing:
            return ["Choose what to delete. The next step shows the count and asks before anything is deleted."]
        case .confirming(let confirmation):
            guard !confirmation.saveFailed else {
                return [
                    "The clipboard history could not be saved, so every clip and its files are unchanged. "
                        + "Choose Delete to try again.",
                ]
            }
            return Self.confirmationLines(confirmation.plan)
        case .finished(let result):
            return Self.resultLines(result)
        }
    }

    // MARK: Rows

    public var results: [SearchResult] {
        switch state {
        case .choosing:
            let now = store.now()
            return ClipDeletionScope.allCases.map { choice(store.history.deletionPlan($0, now: now)) }
        case .confirming(let confirmation):
            guard !confirmation.plan.ids.isEmpty else {
                return [Self.option(
                    ClipDeletionCommand.cancel, title: "Back", subtitle: "Nothing is deleted", symbol: "arrow.left"
                )]
            }
            return [
                Self.option(
                    ClipDeletionCommand.cancel, title: "Cancel", subtitle: "Nothing is deleted", symbol: "xmark"
                ),
                Self.option(
                    ClipDeletionCommand.confirm,
                    title: "Delete \(Self.clips(confirmation.plan.ids.count))",
                    subtitle: "Cannot be undone",
                    symbol: "trash"
                ),
            ]
        case .finished:
            return [Self.option(
                ClipDeletionCommand.done, title: "Done", subtitle: "Back to the list", symbol: "checkmark"
            )]
        }
    }

    public var selectedResult: SearchResult? {
        let results = results
        return results.indices.contains(selection) ? results[selection] : nil
    }

    public func moveSelection(by delta: Int) {
        selection = min(max(selection + delta, 0), results.count - 1)
    }

    public func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        selection = index
    }

    // MARK: Commands

    public func perform(command: String) {
        switch command {
        case ClipDeletionCommand.confirm:
            confirm()
        case ClipDeletionCommand.cancel:
            cancel()
        case ClipDeletionCommand.done:
            onClose()
        default:
            guard command.hasPrefix(ClipDeletionCommand.choosePrefix),
                  let scope = ClipDeletionScope(
                      rawValue: String(command.dropFirst(ClipDeletionCommand.choosePrefix.count))
                  ) else { return }
            choose(scope)
        }
    }

    private func choose(_ scope: ClipDeletionScope) {
        let now = store.now()
        state = .confirming(Confirmation(plan: store.history.deletionPlan(scope, now: now), shownAt: now))
        selection = 0
    }

    private func cancel() {
        guard case .confirming(let confirmation) = state else { return }
        state = .choosing
        selection = ClipDeletionScope.allCases.firstIndex(of: confirmation.plan.scope) ?? 0
    }

    private func confirm() {
        guard case .confirming(var confirmation) = state, !confirmation.plan.ids.isEmpty,
              !(0..<Self.confirmHold).contains(store.now().timeIntervalSince(confirmation.shownAt)) else { return }
        let plan = confirmation.plan
        switch store.delete(plan) {
        case .deleted(let count):
            let counted = Set(plan.ids)
            let left = store.history.deletionPlan(plan.scope, now: store.now()).ids.count { !counted.contains($0) }
            state = .finished(Report(plan: plan, deleted: count, left: left))
        case .notSaved:
            confirmation.saveFailed = true
            state = .confirming(confirmation)
        }
        selection = 0
    }

    // MARK: - Private

    /// "1 clip", else the count and "clips".
    static func clips(_ count: Int) -> String {
        count == 1 ? "1 clip" : "\(count.formatted()) clips"
    }

    /// The time range as the texts name it; nil for the choices that are not a time range.
    private static func phrase(_ scope: ClipDeletionScope) -> String? {
        switch scope {
        case .last5Minutes: return "the last 5 minutes"
        case .last15Minutes: return "the last 15 minutes"
        case .lastHour: return "the last hour"
        case .lastDay: return "the last day"
        case .unpinned, .everything: return nil
        }
    }

    private static func question(_ plan: ClipDeletionPlan) -> String {
        let count = clips(plan.ids.count)
        if let phrase = phrase(plan.scope) {
            return plan.ids.isEmpty ? "Nothing to delete from \(phrase)." : "Delete \(count) copied in \(phrase)?"
        }
        if plan.scope == .everything {
            return plan.ids.isEmpty ? "The clipboard history is empty." : "Delete \(count), the whole clipboard history?"
        }
        return plan.ids.isEmpty ? "There are no unpinned clips." : "Delete \(count), every clip that is not pinned?"
    }

    private static func confirmationLines(_ plan: ClipDeletionPlan) -> [String] {
        var notCounted: [String] = []
        if plan.undated > 0 {
            notCounted.append(
                "Not counted: \(clips(plan.undated)) saved by an earlier version of Cut and Run and copied or "
                    + "pasted in that time. The copy time was not kept, so a time range leaves them alone. "
                    + "Cmd D in the list deletes one clip."
            )
        }
        if plan.later > 0 {
            notCounted.append("Not counted: \(clips(plan.later)) dated later than this Mac's clock is now.")
        }
        guard !plan.ids.isEmpty else { return notCounted }

        var lines: [String] = []
        switch plan.scope {
        case .unpinned:
            if plan.pinned > 0 { lines.append("Pinned clips stay: \(plan.pinned.formatted()).") }
        case .everything:
            if plan.pinned > 0 { lines.append("Pinned clips are deleted too: \(plan.pinned.formatted()).") }
        case .last5Minutes, .last15Minutes, .lastHour, .lastDay:
            lines.append("Pinned clips stay.")
        }
        return lines + notCounted + ["This cannot be undone."]
    }

    private static func resultLines(_ result: Report) -> [String] {
        var lines: [String] = []
        let skipped = result.plan.ids.count - result.deleted
        if skipped > 0 {
            lines.append("Counted but not deleted, because gone, pinned or copied again since: \(clips(skipped)).")
        }
        if result.left > 0 {
            lines.append(
                "Not counted when you confirmed, so not deleted: \(clips(result.left)). Choose again to delete."
            )
        }
        if result.deleted > 0 {
            lines.append(
                "The clipboard may still hold a deleted copy. Cut and Run did not clear it, so Cmd V may still paste it."
            )
        }
        return lines
    }

    private func choice(_ plan: ClipDeletionPlan) -> SearchResult {
        let title: String
        if let phrase = Self.phrase(plan.scope) {
            title = "Copied in \(phrase)"
        } else {
            title = plan.scope == .everything ? "Everything, pinned clips too" : "All unpinned clips"
        }
        var subtitle = plan.ids.isEmpty ? "Nothing to delete" : Self.clips(plan.ids.count)
        if plan.scope == .everything, plan.pinned > 0 { subtitle += ", \(plan.pinned.formatted()) pinned" }
        return Self.option(
            ClipDeletionCommand.choosePrefix + plan.scope.rawValue,
            id: plan.scope.rawValue,
            title: title,
            subtitle: subtitle,
            symbol: plan.scope.interval == nil ? "trash" : "clock",
            actionTitle: "Continue"
        )
    }

    private static func option(
        _ command: String,
        id: String? = nil,
        title: String,
        subtitle: String,
        symbol: String,
        actionTitle: String? = nil
    ) -> SearchResult {
        SearchResult(
            id: "clip-deletion:\(id ?? command)",
            title: title,
            subtitle: subtitle,
            kind: .command,
            alias: nil,
            icon: .symbol(name: symbol, tintHex: tintHex),
            actions: [ResultAction(id: command, title: actionTitle ?? title, effect: .screenCommand(command))]
        )
    }
}
