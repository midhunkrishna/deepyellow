import Foundation
import XCTest

@testable import DYScan

/// Covers the volume inode count that sizes the tree up front, and the queue that hands directories to workers.
final class EnumerationSupportTests: XCTestCase {
    /// Used inodes are total minus free, and never negative.
    func testUsedInodesAreTotalMinusFree() {
        XCTAssertEqual(VolumeInodes.used(total: 1_000, free: 400), 600)
        XCTAssertEqual(VolumeInodes.used(total: 10, free: 20), 0)
        XCTAssertEqual(VolumeInodes.used(total: UInt64.max, free: 0), Int.max)
    }

    /// The reservation is the default when unknown, and otherwise within a floor and a ceiling.
    func testReservationIsBounded() {
        XCTAssertEqual(VolumeInodes.reservation(forExpected: nil), VolumeInodes.defaultReservation)
        XCTAssertEqual(VolumeInodes.reservation(forExpected: 10), 1 << 16)
        XCTAssertGreaterThan(VolumeInodes.reservation(forExpected: 5_000_000), 5_000_000)
        XCTAssertEqual(VolumeInodes.reservation(forExpected: Int.max / 2), VolumeInodes.reservationLimit)
    }

    /// A temp folder is not a volume root, so no total is offered for it; scan progress then carries none.
    func testTempFolderHasNoExpectedTotal() async throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.writeFile("a/one.bin", count: 10)
        XCTAssertNil(VolumeInodes.usedEntries(atVolumeRoot: fixture.root))
        let (_, events) = await runScan(root: fixture.root, interval: 0.01)
        for case .progress(let progress) in events {
            XCTAssertNil(progress.expectedEntries)
            XCTAssertNil(progress.fraction)
        }
    }

    /// The boot volume's root is a volume root and reports a positive count.
    func testBootVolumeRootHasATotal() {
        XCTAssertGreaterThan(VolumeInodes.usedEntries(atVolumeRoot: "/") ?? 0, 0)
    }

    /// Progress turns the total into a fraction that stops at 1.
    func testProgressFraction() {
        var progress = ScanProgress(files: 40, directories: 10, bytes: 0, unreadable: 0, elapsed: 0, currentPath: "", expectedEntries: 100)
        XCTAssertEqual(progress.fraction, 0.5)
        progress.files = 500
        XCTAssertEqual(progress.fraction, 1)
        progress.expectedEntries = nil
        XCTAssertNil(progress.fraction)
    }

    /// 10,000 jobs pushed singly and in groups, taken by eight threads, each run exactly once, then a clean shutdown.
    func testQueueRunsEveryJobExactlyOnce() {
        let queue = WorkQueue<Int>()
        let total = 10_000
        let seen = NSCountedSet()
        let lock = NSLock()
        let workers = DispatchGroup()
        for _ in 0..<8 {
            workers.enter()
            Thread {
                while let job = queue.popLast() {
                    lock.lock(); seen.add(job); lock.unlock()
                }
                workers.leave()
            }.start()
        }
        var next = 0
        while next < total {
            if next % 3 == 0 {
                queue.push(next); next += 1
            } else {
                let group = Array(next..<min(total, next + 7))
                queue.push(contentsOf: group); next += group.count
            }
        }
        // Workers that wake late must still find the queued jobs, so wait until they are all taken, then close.
        let deadline = Date(timeIntervalSinceNow: 20)
        while Date() < deadline {
            lock.lock(); let done = seen.count == total; lock.unlock()
            if done { break }
            usleep(1_000)
        }
        queue.close()
        XCTAssertEqual(workers.wait(timeout: .now() + 10), .success, "workers did not shut down")
        XCTAssertEqual(seen.count, total)
        for job in 0..<total { XCTAssertEqual(seen.count(for: job), 1, "job \\(job)") }
    }

    /// Jobs pushed together before any worker waits are all taken, newest first, by one thread.
    func testQueueKeepsNewestFirstOrder() {
        let queue = WorkQueue<Int>()
        queue.push(1)
        queue.push(contentsOf: [2, 3, 4])
        XCTAssertEqual([queue.popLast(), queue.popLast(), queue.popLast(), queue.popLast()], [4, 3, 2, 1])
        queue.close()
        XCTAssertNil(queue.popLast())
    }

    /// A consumer that drains everything wakes for a push and gets all pushed elements.
    func testPopAllReturnsEverythingPushed() {
        let queue = WorkQueue<Int>()
        queue.push(contentsOf: [1, 2, 3])
        XCTAssertEqual(queue.popAll(until: Date(timeIntervalSinceNow: 1)), [1, 2, 3])
        XCTAssertEqual(queue.popAll(until: Date(timeIntervalSinceNow: 0.05)), [])
    }
}
