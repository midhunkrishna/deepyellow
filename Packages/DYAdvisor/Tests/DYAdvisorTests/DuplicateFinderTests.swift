import CryptoKit
import DYCore
import Foundation
import XCTest
@testable import DYAdvisor

final class DuplicateFinderTests: XCTestCase {
    private func run(_ tree: FileTree, _ reader: FakeReader, minimum: UInt64 = 1,
                     isCancelled: @escaping @Sendable () -> Bool = { false }) async -> DuplicateReport {
        await DuplicateFinder.find(lens: TreeLens(tree: tree), minimumSize: minimum, reader: reader,
                                   progress: { _ in }, isCancelled: isCancelled)
    }

    private func bytes(_ text: String, count: Int) -> Data { Data(repeating: text.utf8.first!, count: count) }

    func testFindsDuplicatesAndWastedBytes() async {
        let tree = makeTree([file("/a", 100), file("/b", 100), file("/c", 100), file("/d", 100)])
        let reader = FakeReader(["/a": bytes("x", count: 100), "/b": bytes("x", count: 100), "/c": bytes("x", count: 100), "/d": bytes("y", count: 100)])
        let report = await run(tree, reader)
        XCTAssertEqual(report.sets.count, 1)
        XCTAssertEqual(report.sets[0].nodes.count, 3)
        XCTAssertEqual(report.sets[0].wastedBytes, 200)
        XCTAssertEqual(report.sets[0].id.count, 64)
        XCTAssertGreaterThan(report.bytesHashed, 0)
    }

    func testSameSizeDifferentContentIsNotReported() async {
        let tree = makeTree([file("/a", 100), file("/b", 100)])
        var other = bytes("x", count: 100)
        other[50] = 0x7a
        let report = await run(tree, FakeReader(["/a": bytes("x", count: 100), "/b": other]))
        XCTAssertTrue(report.sets.isEmpty)
    }

    func testHeadAndTailMatchButMiddleDiffers() async {
        let size = 300_000
        let tree = makeTree([file("/a", UInt64(size)), file("/b", UInt64(size))])
        var different = bytes("x", count: size)
        different[150_000] = 0x01
        let report = await run(tree, FakeReader(["/a": bytes("x", count: size), "/b": different]))
        XCTAssertTrue(report.sets.isEmpty)
    }

    func testExcludesHardlinkCloneDatalessRestrictedPackageAndSymlinks() async {
        let tree = makeTree([
            file("/orig", 100), file("/hard", 100, .hardlinkDuplicate), file("/clone", 100, .cloneDuplicate),
            file("/cloud", 100, .dataless), file("/sip", 100, .restricted), file("/link", 100, .symlink),
            dir("/App.app", .package), file("/App.app/inner", 100),
        ])
        let content = bytes("x", count: 100)
        let reader = FakeReader(["/orig": content, "/hard": content, "/clone": content, "/cloud": content,
                                 "/sip": content, "/link": content, "/App.app/inner": content])
        let report = await run(tree, reader)
        XCTAssertTrue(report.sets.isEmpty)
        XCTAssertEqual(report.skippedDataless, 1)
        XCTAssertFalse(reader.reads.contains("/cloud"), "dataless files are never read")
        XCTAssertTrue(reader.reads.isEmpty, "nothing eligible shares a size")
    }

    func testTwoMembersOfOneCloneFamilyAreNotDuplicates() async {
        let tree = makeTree([file("/photo.png", 100, .mayShareBlocks), file("/photo copy.png", 100, .cloneDuplicate)])
        let content = bytes("x", count: 100)
        let report = await run(tree, FakeReader(["/photo.png": content, "/photo copy.png": content]))
        XCTAssertTrue(report.sets.isEmpty)
    }

    func testRespectsMinimumSizeAndSortsByWaste() async {
        let tree = makeTree([file("/s1", 10), file("/s2", 10), file("/b1", 5000), file("/b2", 5000), file("/m1", 800), file("/m2", 800), file("/m3", 800)])
        var contents: [String: Data] = [:]
        for (path, size, tag) in [("/s1", 10, "a"), ("/s2", 10, "a"), ("/b1", 5000, "b"), ("/b2", 5000, "b"), ("/m1", 800, "m"), ("/m2", 800, "m"), ("/m3", 800, "m")] {
            contents[path] = bytes(tag, count: size)
        }
        let report = await run(tree, FakeReader(contents), minimum: 100)
        XCTAssertEqual(report.sets.map(\.size), [5000, 800])
        XCTAssertEqual(report.sets.map(\.wastedBytes), [5000, 1600].sorted(by: >).map { $0 })
    }

    func testReadsAreBoundedToOneMebibyte() async {
        let size = 3 << 20
        let tree = makeTree([file("/a", UInt64(size)), file("/b", UInt64(size))])
        let reader = FakeReader(["/a": bytes("x", count: size), "/b": bytes("x", count: size)])
        let report = await run(tree, reader)
        XCTAssertEqual(report.sets.count, 1)
        XCTAssertLessThanOrEqual(reader.maxLength, 1 << 20)
    }

    /// The full hash opens each file once, however many chunks it reads.
    func testFullHashOpensEachFileOnce() async {
        let size = 3 << 20
        let tree = makeTree([file("/a", UInt64(size)), file("/b", UInt64(size))])
        let reader = FakeReader(["/a": bytes("x", count: size), "/b": bytes("x", count: size)])
        let report = await run(tree, reader)
        XCTAssertEqual(report.sets.count, 1)
        XCTAssertEqual(reader.opens["/a"], 1)
        XCTAssertEqual(reader.opens["/b"], 1)
    }

    func testUnreadableFileIsSkippedNotFatal() async {
        let tree = makeTree([file("/a", 100), file("/b", 100), file("/c", 100)])
        let content = bytes("x", count: 100)
        let report = await run(tree, FakeReader(["/a": content, "/c": content]))
        XCTAssertEqual(report.sets.count, 1)
        XCTAssertEqual(report.sets[0].nodes.count, 2)
    }

    func testCancellationStopsReadingAndReportsNothing() async {
        let tree = makeTree([file("/a", 100), file("/b", 100), file("/c", 100), file("/d", 100)])
        let content = bytes("x", count: 100)
        let reader = FakeReader(["/a": content, "/b": content, "/c": content, "/d": content])
        let counter = Counter()
        reader.onRead = { counter.bump() }
        let report = await run(tree, reader, isCancelled: { counter.value >= 2 })
        XCTAssertTrue(report.sets.isEmpty)
        XCTAssertLessThanOrEqual(reader.reads.count, 4)
    }

    func testCancelledBeforeStartReadsNothing() async {
        let tree = makeTree([file("/a", 100), file("/b", 100)])
        let reader = FakeReader(["/a": bytes("x", count: 100), "/b": bytes("x", count: 100)])
        let report = await run(tree, reader, isCancelled: { true })
        XCTAssertTrue(report.sets.isEmpty)
        XCTAssertTrue(reader.reads.isEmpty)
    }

    // MARK: concurrent readers and sample coverage

    /// A reader over real files that opens a handle per call, as the app's reader does.
    private struct DiskReader: FileReading {
        func read(path: String, offset: UInt64, length: Int) throws -> Data {
            guard let handle = FileHandle(forReadingAtPath: path) else { throw CocoaError(.fileReadNoSuchFile) }
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: length) ?? Data()
        }
    }

    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Pseudo-random content of `count` bytes from `seed`.
    private func noise(_ count: Int, seed: UInt64) -> Data {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        return Data((0..<count).map { _ in state = state &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: state >> 33) })
    }

    func testSamplesCoverEverySizeUpToTwiceTheSampleAndSkipTheSecondRead() async {
        let s = DuplicateFinder.sample
        for size in [1, s - 1, s, s + 1, 2 * s - 1, 2 * s] {
            let base = noise(size, seed: UInt64(size))
            var contents: [String: Data] = ["/a": base, "/b": base]
            // Flip every byte position that a sample boundary could hide: first, last, around each boundary.
            for (n, position) in Set([0, size - 1, size / 2, max(s - 1, 0), min(s, size - 1), max(size - s - 1, 0), max(size - s, 0)].map { min($0, size - 1) }).sorted().enumerated() {
                var changed = base
                changed[position] ^= 0xff
                contents["/c\(n)"] = changed
            }
            let tree = makeTree(contents.keys.sorted().map { file($0, UInt64(size)) })
            let reader = FakeReader(contents)
            let report = await run(tree, reader)
            XCTAssertEqual(report.sets.count, 1, "size \(size)")
            XCTAssertEqual(report.sets.first?.id, sha(base), "size \(size)")
            XCTAssertEqual(report.sets.first?.nodes.count, 2, "size \(size)")
            XCTAssertTrue(reader.opens.isEmpty, "size \(size) needs no full read")
        }
        // One byte past twice the sample is not covered, so it keeps the full read.
        let size = 2 * s + 1
        let base = noise(size, seed: 9)
        let reader = FakeReader(["/a": base, "/b": base])
        let report = await run(makeTree([file("/a", UInt64(size)), file("/b", UInt64(size))]), reader)
        XCTAssertEqual(report.sets.first?.id, sha(base))
        XCTAssertEqual(reader.opens["/a"], 1)
        // A middle byte beyond both samples is still caught.
        var other = base
        other[size / 2] ^= 1
        let miss = await run(makeTree([file("/a", UInt64(size)), file("/b", UInt64(size))]), FakeReader(["/a": base, "/b": other]))
        XCTAssertTrue(miss.sets.isEmpty)
    }

    func testShortReadsFallBackToTheFullRead() async {
        let tree = makeTree([file("/a", 100), file("/b", 100)])
        let report = await run(tree, FakeReader(["/a": bytes("x", count: 60), "/b": bytes("x", count: 60)]))
        XCTAssertTrue(report.sets.isEmpty, "files shorter than scanned are not reported")
    }

    private func mixedFixture(files: Int) throws -> (URL, [String: Data]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dy-dup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sizes = [10, 2_000, 70_000, 130_000, 140_000, 400_000]
        var contents: [String: Data] = [:]
        for index in 0..<files {
            let size = sizes[index % sizes.count]
            // Every third file repeats an earlier body, so each size has duplicates and near-duplicates.
            let seed = UInt64(index % 3 == 0 ? index % 7 : index)
            var data = noise(size, seed: seed &+ UInt64(size))
            if index % 5 == 0 { data[size / 2] ^= 1 }
            let path = dir.appendingPathComponent("f\(index)").path
            try data.write(to: URL(fileURLWithPath: path))
            contents[path] = data
        }
        return (dir, contents)
    }

    func testResultsDoNotDependOnReaderCountOnRealFiles() async throws {
        let (dir, contents) = try mixedFixture(files: 300)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = makeTree(contents.keys.sorted().map { file($0, UInt64(contents[$0]!.count)) })
        var outcomes: [[String]] = []
        for readers in [1, 4, 8] {
            let report = await DuplicateFinder.find(lens: TreeLens(tree: tree), minimumSize: 1, reader: DiskReader(), readers: readers,
                                                    progress: { _ in }, isCancelled: { false })
            outcomes.append(report.sets.map { "\($0.id) \($0.size) \($0.nodes.map(\.self))" } + ["\(report.bytesHashed)"])
        }
        XCTAssertGreaterThan(outcomes[0].count, 1)
        XCTAssertEqual(outcomes[0], outcomes[1])
        XCTAssertEqual(outcomes[0], outcomes[2])
    }

    func testResultsDoNotDependOnReaderCountWithFakeReader() async {
        var contents: [String: Data] = [:]
        for index in 0..<60 { contents["/f\(index)"] = noise(150_000 + (index % 2), seed: UInt64(index % 5)) }
        let tree = makeTree(contents.keys.sorted().map { file($0, UInt64(contents[$0]!.count)) })
        var outcomes: [[String]] = []
        for readers in [1, 4, 8] {
            let report = await DuplicateFinder.find(lens: TreeLens(tree: tree), minimumSize: 1, reader: FakeReader(contents), readers: readers,
                                                    progress: { _ in }, isCancelled: { false })
            outcomes.append(report.sets.map { "\($0.id) \($0.nodes.map(\.self))" } + ["\(report.bytesHashed)"])
        }
        XCTAssertEqual(outcomes[0], outcomes[1])
        XCTAssertEqual(outcomes[0], outcomes[2])
    }

    func testCancellationStopsConcurrentReaders() async {
        var contents: [String: Data] = [:]
        for index in 0..<200 { contents["/f\(index)"] = noise(1_000, seed: 1) }
        let tree = makeTree(contents.keys.sorted().map { file($0, 1_000) })
        let reader = FakeReader(contents)
        let counter = NSLock()
        nonisolated(unsafe) var calls = 0
        reader.onRead = { counter.withLock { calls += 1 } }
        let report = await DuplicateFinder.find(lens: TreeLens(tree: tree), minimumSize: 1, reader: reader, readers: 8,
                                                progress: { _ in }, isCancelled: { counter.withLock { calls } >= 10 })
        XCTAssertTrue(report.sets.isEmpty)
        XCTAssertLessThan(counter.withLock { calls }, 10 + 8 * 2 + 2)
    }

    /// Prints files per second for 2,000 mixed files with 1 and 8 readers (OS cache warm; informational).
    func testThroughputOnTwoThousandFiles() async throws {
        let (dir, contents) = try mixedFixture(files: 2_000)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = makeTree(contents.keys.sorted().map { file($0, UInt64(contents[$0]!.count)) })
        for readers in [1, 8, 1, 8] {
            let start = Date()
            _ = await DuplicateFinder.find(lens: TreeLens(tree: tree), minimumSize: 1, reader: DiskReader(), readers: readers,
                                           progress: { _ in }, isCancelled: { false })
            print("dup-throughput readers=\(readers) files/s=\(Int(2_000 / Date().timeIntervalSince(start)))")
        }
    }
}

/// A thread-safe counter for cancellation tests.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    /// Adds one.
    func bump() { lock.lock(); count += 1; lock.unlock() }
    /// The current count.
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
