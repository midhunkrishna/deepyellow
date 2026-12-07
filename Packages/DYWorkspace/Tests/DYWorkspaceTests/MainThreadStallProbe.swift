import Foundation

/// Measures how long the main thread goes without serving work. A background thread asks the main queue
/// for a hop every 5 ms and records the longest time between two served hops.
final class MainThreadStallProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var lastServed = DispatchTime.now().uptimeNanoseconds
    private var hopOutstanding = false
    private var longestGapNanos: UInt64 = 0
    private var served = 0
    private let finished = DispatchSemaphore(value: 0)

    /// Starts the background sampler. Call from any thread.
    func start() {
        lock.lock()
        running = true
        lastServed = DispatchTime.now().uptimeNanoseconds
        longestGapNanos = 0
        served = 0
        hopOutstanding = false
        lock.unlock()
        let thread = Thread { [self] in sampleLoop() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Stops the sampler and returns the longest stall in milliseconds and the number of hops served.
    /// A hop still waiting at this moment counts toward the stall.
    func stop() -> (longestStallMs: Double, samples: Int) {
        lock.lock()
        running = false
        lock.unlock()
        finished.wait()
        lock.lock()
        defer { lock.unlock() }
        var longest = longestGapNanos
        if hopOutstanding { longest = max(longest, DispatchTime.now().uptimeNanoseconds - lastServed) }
        return (Double(longest) / 1e6, served)
    }

    /// Runs on the background thread: posts a hop to the main queue every 5 ms until stopped.
    private func sampleLoop() {
        while isRunning() {
            markOutstanding()
            DispatchQueue.main.async { [self] in recordServed() }
            waitForServe()
            Thread.sleep(forTimeInterval: 0.005)
        }
        finished.signal()
    }

    /// Whether the probe has not been stopped.
    private func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Notes that a hop has been posted and not yet served.
    private func markOutstanding() {
        lock.lock()
        hopOutstanding = true
        lock.unlock()
    }

    /// Runs on the main thread when a hop is served: records the gap since the previous served hop.
    private func recordServed() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        longestGapNanos = max(longestGapNanos, now - lastServed)
        lastServed = now
        served += 1
        hopOutstanding = false
        lock.unlock()
    }

    /// Blocks the sampler until its hop is served, checking for a stop request every 10 ms.
    private func waitForServe() {
        while isRunning() {
            lock.lock()
            let waiting = hopOutstanding
            lock.unlock()
            if !waiting { return }
            Thread.sleep(forTimeInterval: 0.001)
        }
    }
}
