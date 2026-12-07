import Foundation

/// A blocking queue shared between threads. Closing it wakes every waiter.
///
/// A push wakes only as many waiters as it adds elements, and none when nobody is waiting.
final class WorkQueue<Element> {
    private let condition = NSCondition()
    private var items: [Element] = []
    private var closed = false
    private var waiting = 0

    /// Adds one element and wakes one waiter, if any.
    func push(_ element: Element) {
        condition.lock()
        items.append(element)
        let wake = min(1, waiting)
        condition.unlock()
        signal(wake)
    }

    /// Adds several elements under one lock acquisition and wakes one waiter per element, up to the number waiting.
    func push(contentsOf elements: [Element]) {
        guard !elements.isEmpty else { return }
        condition.lock()
        items.append(contentsOf: elements)
        let wake = min(elements.count, waiting)
        condition.unlock()
        signal(wake)
    }

    /// Removes the newest element, blocking until one arrives. Returns nil once the queue is closed and empty.
    func popLast() -> Element? {
        condition.lock()
        defer { condition.unlock() }
        while items.isEmpty && !closed { wait() }
        return items.popLast()
    }

    /// Removes everything queued, blocking until something arrives or `deadline` passes. Empty means timeout or closed.
    func popAll(until deadline: Date) -> [Element] {
        condition.lock()
        defer { condition.unlock() }
        while items.isEmpty && !closed {
            waiting += 1
            let signalled = condition.wait(until: deadline)
            waiting -= 1
            if !signalled { break }
        }
        let taken = items
        items = []
        return taken
    }

    /// Stops the queue: waiters return and later pops see it as empty.
    func close() {
        condition.lock()
        closed = true
        condition.unlock()
        condition.broadcast()
    }

    /// Waits for a signal, counting itself as a waiter. The caller holds the lock.
    private func wait() {
        waiting += 1
        condition.wait()
        waiting -= 1
    }

    /// Wakes `count` waiters, one signal each.
    private func signal(_ count: Int) {
        for _ in 0..<count { condition.signal() }
    }
}
