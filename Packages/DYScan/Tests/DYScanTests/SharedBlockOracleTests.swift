import DYCore
import Foundation
import XCTest

@testable import DYScan

/// Compares the attribution with the pre-sweep implementation over many random overlapping extent sets.
final class SharedBlockOracleTests: XCTestCase {
    /// A tree of `count` files with inodes in a shuffled order, all marked as possibly sharing blocks.
    private func makeTree(count: Int, generator: inout SeededGenerator) -> FileTree {
        let builder = TreeBuilder(rootPath: "/oracle")
        var inodes = Array(1...UInt64(count))
        inodes.shuffle(using: &generator)
        for index in 0..<count {
            let allocated = UInt64.random(in: 1...400, using: &generator) * 4096
            builder.add(parent: 0, name: "f\(index)", record: NodeRecord(allocated: allocated, privateBytes: 0, flags: .mayShareBlocks, inode: inodes[index]))
        }
        return builder.freeze()
    }

    /// Random extents on a few devices over a small address space so ranges collide often: identical, nested, adjacent and partial.
    private func randomExtents(generator: inout SeededGenerator) -> [PhysicalExtent]? {
        if UInt64.random(in: 0..<12, using: &generator) == 0 { return nil }
        let count = Int.random(in: 0...4, using: &generator)
        return (0..<count).map { _ in
            let device = Int32.random(in: 1...2, using: &generator)
            let offset = UInt64.random(in: 0..<40, using: &generator) * 512
            let length = UInt64.random(in: 0...12, using: &generator) * 512
            return PhysicalExtent(device: device, offset: offset, length: length)
        }
    }

    /// Runs the new code and the old loop over thousands of random sets and requires identical results.
    func testSweepMatchesInsertBasedAttribution() throws {
        var generator = SeededGenerator(state: 20260101)
        for round in 0..<3000 {
            let tree = makeTree(count: Int.random(in: 1...14, using: &generator), generator: &generator)
            var table: [String: [PhysicalExtent]?] = [:]
            for id in 1..<tree.count { table[tree.path(NodeID(id))] = randomExtents(generator: &generator) }
            let lookup: (String) -> [PhysicalExtent]? = { table[$0] ?? nil }
            let expected = oldAttribute(tree: tree, extents: lookup)
            let actual = try XCTUnwrap(SharedBlockAttributor.attribute(tree: tree, extents: lookup, isCancelled: { false }))
            XCTAssertEqual(actual.attributed, expected.attributed, "round \(round)")
            XCTAssertEqual(actual.unmapped, expected.unmapped, "round \(round)")
            if actual.attributed != expected.attributed { return }
        }
    }

    /// The sweep alone gives each file the same fresh bytes as inserting its extents into the old set in rank order.
    func testSweepFreshBytesMatchOldSet() {
        var generator = SeededGenerator(state: 77)
        for round in 0..<3000 {
            let files = (0..<Int.random(in: 1...10, using: &generator)).map { _ in randomExtents(generator: &generator) }
            var held = OldExtentSet()
            let expected = files.map { held.insert($0 ?? []) }
            XCTAssertEqual(ExtentSweep.freshBytes(files: files), expected, "round \(round)")
        }
    }

    /// One reader and eight readers give the same answer as each other and as the old loop, including on cancellation behaviour.
    func testResultDoesNotDependOnReaderCount() throws {
        var generator = SeededGenerator(state: 5)
        for _ in 0..<200 {
            let tree = makeTree(count: Int.random(in: 1...40, using: &generator), generator: &generator)
            var table: [String: [PhysicalExtent]?] = [:]
            for id in 1..<tree.count { table[tree.path(NodeID(id))] = randomExtents(generator: &generator) }
            let lookup: (String) -> [PhysicalExtent]? = { table[$0] ?? nil }
            let candidates = SharedBlockAttributor.candidates(in: tree)
            let expected = oldAttribute(tree: tree, extents: lookup)
            for readers in [1, 8] {
                let actual = try XCTUnwrap(SharedBlockAttributor.attribute(tree: tree, candidates: candidates, extents: lookup, readers: readers, isCancelled: { false }))
                XCTAssertEqual(actual.attributed, expected.attributed, "readers \(readers)")
                XCTAssertEqual(actual.unmapped, expected.unmapped, "readers \(readers)")
            }
        }
    }

    /// Cancelling during a concurrent read returns nil.
    func testCancellationWithManyReaders() {
        var generator = SeededGenerator(state: 9)
        let tree = makeTree(count: 50, generator: &generator)
        let result = SharedBlockAttributor.attribute(tree: tree, candidates: SharedBlockAttributor.candidates(in: tree), extents: { _ in [] }, readers: 8, isCancelled: { true })
        XCTAssertNil(result)
    }

    /// The drive check returns one of the three allowed reader counts for the temp volume.
    func testDriveKindReaderCountIsAllowed() {
        let count = DriveKind.readerCount(forPath: NSTemporaryDirectory())
        XCTAssertTrue([DriveKind.rotationalReaders, DriveKind.solidStateReaders, DriveKind.unknownReaders].contains(count))
        XCTAssertEqual(DriveKind.readerCount(forPath: "/no/such/folder/here"), DriveKind.unknownReaders)
        print("DRIVE readers=\(count)")
    }

    /// Release only: builds the shared-block answer for 200,000 synthetic extents and prints old and new milliseconds.
    func testTimingTwoHundredThousandExtents() throws {
        #if DEBUG
        throw XCTSkip("Timing is measured in release builds")
        #else
        var generator = SeededGenerator(state: 1)
        let files = (0..<50_000).map { _ in
            (0..<4).map { _ in
                PhysicalExtent(device: 1, offset: UInt64.random(in: 0..<(1 << 34), using: &generator) & ~4095, length: UInt64.random(in: 1...64, using: &generator) * 4096)
            } as [PhysicalExtent]?
        }
        let oldBegan = DispatchTime.now().uptimeNanoseconds
        var held = OldExtentSet()
        let expected = files.map { held.insert($0 ?? []) }
        let oldMs = Double(DispatchTime.now().uptimeNanoseconds - oldBegan) / 1e6
        let newBegan = DispatchTime.now().uptimeNanoseconds
        let actual = ExtentSweep.freshBytes(files: files)
        let newMs = Double(DispatchTime.now().uptimeNanoseconds - newBegan) / 1e6
        print("PERF extents=200000 old_ms=\(oldMs) new_ms=\(newMs)")
        XCTAssertEqual(actual, expected)
        #endif
    }
}
