import Foundation

/// Runs an action at once when nothing is going on, and otherwise folds a burst of requests into a few runs.
///
/// The action reads the newest values when it runs, so the newest request always wins and always runs last. While the work the
/// action starts is still running, or the last run took longer than `slowMs`, requests wait and the action runs at most once per
/// `interval`.
@MainActor
final class RequestThrottle {
    /// The shortest time between two runs while requests are being folded.
    let interval: Duration
    /// A run longer than this makes the next requests wait.
    let slowMs: Double
    /// How long the last piece of work took, in milliseconds. The owner sets it when the work finishes.
    var lastDurationMs: Double = 0
    private let action: @MainActor () -> Void
    private let isBusy: @MainActor () -> Bool
    private let onSchedule: @MainActor () -> Void
    private var lastRun: ContinuousClock.Instant?
    private var pending = false
    private(set) var task: Task<Void, Never>?

    /// Creates a throttle. `isBusy` says whether earlier work is still running, and `onSchedule` is told when a waiting task starts.
    init(interval: Duration = .milliseconds(150), slowMs: Double = 16, isBusy: @escaping @MainActor () -> Bool,
         onSchedule: @escaping @MainActor () -> Void, action: @escaping @MainActor () -> Void) {
        self.interval = interval
        self.slowMs = slowMs
        self.isBusy = isBusy
        self.onSchedule = onSchedule
        self.action = action
    }

    /// True while a request is waiting for its run.
    var isWaiting: Bool { pending }

    /// Asks for a run: now when idle and the last run was quick, else after the wait.
    func request() {
        if task != nil {
            pending = true
            return
        }
        if !isBusy(), lastDurationMs <= slowMs {
            run()
            return
        }
        pending = true
        onSchedule()
        task = Task { @MainActor [weak self] in await self?.drain() }
    }

    /// Drops a waiting request, as when the source it was for has gone.
    func cancelPending() { pending = false }

    /// Runs the action now and notes when.
    private func run() {
        lastRun = .now
        action()
    }

    /// Waits out the interval, runs once for everything requested so far, and repeats while more requests arrive.
    private func drain() async {
        while pending {
            if let lastRun, lastRun + interval > .now { try? await Task.sleep(until: lastRun + interval, clock: .continuous) }
            guard pending else { break }
            pending = false
            run()
        }
        task = nil
    }
}
