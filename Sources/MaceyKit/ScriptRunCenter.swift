import Foundation
import MaceyCore
import Observation

enum ScriptRunState: Equatable, Sendable {
    case running
    /// `text` is the output as shown for the script's mode.
    case finished(ScriptOutput, text: String)
    /// The run could not start; holds the message to show.
    case failed(String)

    var summary: String {
        switch self {
        case .running: return "Running\u{2026}"
        case .finished(let output, _): return output.end.summary
        case .failed: return "Could not run"
        }
    }
}

extension ScriptOutput.End {
    var summary: String {
        switch self {
        case .exited(0): return "Completed"
        case .exited(let code): return "Failed with exit code \(code)"
        case .signaled(let signal): return "Stopped by signal \(signal)"
        case .timedOut: return "Timed out after 30 seconds"
        }
    }
}

/// Owns every script run and the last outcome of each script, in memory only.
/// Arguments may be secrets, so they are only passed into the run and never kept here.
@MainActor
@Observable
final class ScriptRunCenter {
    private struct Run {
        let identity: UUID
        /// Whether the script had metadata when the run started; its file may change during the run.
        let background: Bool
        let task: Task<Void, Never>
    }

    @ObservationIgnored private let runner: any ScriptRunning
    @ObservationIgnored private var runs: [String: Run] = [:]
    /// Stopped runs whose process may still be ending, by run identity.
    @ObservationIgnored private var stopping: [UUID: Task<Void, Never>] = [:]
    /// Keyed by `ScriptEntry.id`.
    private(set) var states: [String: ScriptRunState] = [:]

    init(runner: any ScriptRunning) {
        self.runner = runner
    }

    var isRunning: Bool { states.values.contains(.running) }

    /// Also true after `stop` until the process has ended.
    var hasUnendedRuns: Bool { !runs.isEmpty || !stopping.isEmpty }

    /// Returns false, and starts nothing, while that script is already running. `onEnd` is called once,
    /// after the state is set, unless the run was stopped.
    @discardableResult
    func start(
        _ entry: ScriptEntry, in directory: URL, arguments: [String], onEnd: (@MainActor () -> Void)? = nil
    ) -> Bool {
        guard states[entry.id] != .running else { return false }
        states[entry.id] = .running
        let runner = self.runner
        let identity = UUID()
        let task = Task { [weak self] in
            let state: ScriptRunState
            do {
                let output = try await runner.run(entry, in: directory, arguments: arguments)
                let text = entry.metadata.map { ScriptOutputText.display(output.text, mode: $0.mode) }
                state = .finished(output, text: text ?? output.text)
            } catch {
                state = .failed(
                    "Could not run the script. Check the file and folder permissions. \(error.localizedDescription)"
                )
            }
            self?.stopping[identity] = nil
            guard let self, self.runs[entry.id]?.identity == identity else { return }
            self.states[entry.id] = state
            self.runs[entry.id] = nil
            onEnd?()
        }
        runs[entry.id] = Run(identity: identity, background: entry.metadata != nil, task: task)
        return true
    }

    /// nil unless that script is running.
    func task(for id: String) -> Task<Void, Never>? {
        runs[id]?.task
    }

    /// Whether that script is running and its run continues after the panel hides.
    func continuesInBackground(_ id: String) -> Bool {
        runs[id]?.background == true
    }

    /// Cancels a run in flight and forgets the record, at once.
    func stop(_ id: String) {
        if let run = runs.removeValue(forKey: id) {
            run.task.cancel()
            stopping[run.identity] = run.task
        }
        states[id] = nil
    }

    /// Forgets the record only when the run could not start.
    func clearFailure(_ id: String) {
        guard case .failed = states[id] else { return }
        states[id] = nil
    }

    /// Forgets the outcomes of scripts that are not in `ids`. Runs in flight stay.
    func prune(keeping ids: Set<String>) {
        for (id, state) in states where state != .running && !ids.contains(id) {
            states[id] = nil
        }
    }

    /// Stops every run in flight and returns when their tasks, and those of runs stopped before, have ended.
    func stopAll() async {
        for id in Array(runs.keys) {
            stop(id)
        }
        for task in Array(stopping.values) {
            await task.value
        }
    }
}
