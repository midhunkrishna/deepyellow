import XCTest
@testable import DYCore

/// Checks that the builder's name storage is never shared with a snapshot, that it reserves once, and that name
/// offsets keep working past 4 GiB.
final class TreeBuilderMemoryTests: XCTestCase {
    /// Adds `count` files named `f<n>` under the root.
    private func addFiles(_ builder: TreeBuilder, count: Int, from start: Int = 0) {
        for index in start..<(start + count) {
            builder.add(parent: 0, name: "f\(index)", record: NodeRecord(allocated: UInt64(index % 97), logical: 1))
        }
    }

    /// Appending after a snapshot must not copy or move the builder's name heap while it has room.
    func testAppendAfterSnapshotKeepsHeap() {
        let builder = TreeBuilder(rootPath: "/", reserving: 300_000)
        addFiles(builder, count: 1_000)
        _ = builder.snapshot(maxNodes: 500)
        let before = builder.nameHeapBaseAddress
        addFiles(builder, count: 100_000, from: 1_000)
        XCTAssertEqual(builder.nameHeapBaseAddress, before)
        _ = builder.snapshot(maxNodes: 500)
        addFiles(builder, count: 100_000, from: 101_000)
        XCTAssertEqual(builder.nameHeapBaseAddress, before)
    }

    /// A snapshot carries only the names of its own nodes, packed from offset zero.
    func testSnapshotNamesAreCompact() {
        let builder = TreeBuilder(rootPath: "/root")
        let dir = builder.add(parent: 0, name: "big", record: NodeRecord(allocated: 1_000, flags: .directory))
        for index in 0..<2_000 { builder.add(parent: dir, name: "file-\(index)", record: NodeRecord(allocated: 1)) }
        builder.add(parent: 0, name: "small", record: NodeRecord(allocated: 5, flags: .directory))
        builder.add(parent: 0, name: "tiny", record: NodeRecord(allocated: 2))
        let snapshot = builder.snapshot(maxNodes: 4)
        let expectedBytes = (0..<NodeID(snapshot.count)).reduce(0) { $0 + Int(snapshot.columns.nameLength[Int($1)]) }
        XCTAssertEqual(snapshot.columns.nameBytes.count, expectedBytes)
        XCTAssertLessThan(snapshot.count, 10)
        XCTAssertEqual(snapshot.name(0), "/root")
        XCTAssertEqual(snapshot.path(snapshot.children(0).lowerBound), "/root/big")
        XCTAssertNotNil(snapshot.find(path: "/root/tiny"))
    }

    /// A snapshot that expands everything names and sizes every node the same as the frozen tree.
    func testFullSnapshotMatchesFreeze() {
        let builder = TreeBuilder(rootPath: "/")
        for folder in 0..<20 {
            let dir = builder.add(parent: 0, name: "d\(folder)", record: NodeRecord(allocated: UInt64(folder), flags: .directory))
            for file in 0..<30 { builder.add(parent: dir, name: "n\(folder)-\(file)", record: NodeRecord(allocated: UInt64(file), logical: 3)) }
        }
        let snapshot = builder.snapshot(maxNodes: 1_000_000)
        let frozen = builder.freeze()
        XCTAssertEqual(snapshot.count, frozen.count)
        for id in 0..<NodeID(frozen.count) {
            XCTAssertEqual(snapshot.path(id), frozen.path(id))
            XCTAssertEqual(snapshot.allocated(id), frozen.allocated(id))
            XCTAssertEqual(snapshot.parent(id), frozen.parent(id))
        }
    }

    /// Taking a snapshot every 100,000 nodes costs at most 1.5 times a build with no snapshots.
    func testSnapshotLoopStaysLinear() {
        let nodes = 2_000_000
        func run(snapshotEvery: Int?) -> TimeInterval {
            let builder = TreeBuilder(rootPath: "/", reserving: 1 << 12)
            var folder = builder.add(parent: 0, name: "d0", record: NodeRecord(flags: .directory))
            let start = Date()
            for index in 0..<nodes {
                if index % 100 == 0 { folder = builder.add(parent: 0, name: "d\(index)", record: NodeRecord(flags: .directory)) }
                builder.add(parent: folder, name: "node-\(index)", record: NodeRecord(allocated: UInt64(index % 31), logical: 1))
                if let every = snapshotEvery, index % every == every - 1 { _ = builder.snapshot(maxNodes: 50) }
            }
            return Date().timeIntervalSince(start)
        }
        _ = run(snapshotEvery: nil)
        let plain = run(snapshotEvery: nil)
        let snapshotted = run(snapshotEvery: 100_000)
        XCTAssertLessThan(snapshotted, plain * 1.5 + 0.05)
    }

    /// A builder told how many nodes to expect never moves its columns or name heap while it stays within that.
    func testReservesOnce() {
        let builder = TreeBuilder(rootPath: "/", reserving: 50_000)
        let before = builder.nameHeapBaseAddress
        addFiles(builder, count: 49_000)
        XCTAssertEqual(builder.nameHeapBaseAddress, before)
        XCTAssertEqual(builder.count, 49_001)
    }

    /// Freezing hands the name heap over without leaving the builder a copy, and the tree reads back correctly.
    func testFreezeKeepsNames() {
        let builder = TreeBuilder(rootPath: "/r")
        addFiles(builder, count: 100)
        let tree = builder.freeze()
        XCTAssertEqual(tree.count, 101)
        XCTAssertNotNil(tree.find(path: "/r/f57"))
        XCTAssertEqual(tree.columns.nameOffset.count, 101)
    }

    /// Below 4 GiB the epoch table stays empty and offsets pass through.
    func testEpochsEmptyBelowFourGiB() {
        var epochs = NameEpochs()
        XCTAssertEqual(epochs.record(position: 0, node: 0), 0)
        XCTAssertEqual(epochs.record(position: 0xFFFF_FFFF, node: 1), 0xFFFF_FFFF)
        XCTAssertTrue(epochs.crossings.isEmpty)
        XCTAssertEqual(epochs.fullOffset(low: 0xFFFF_FFFF, node: 1), 0xFFFF_FFFF)
    }

    /// Positions past 4 GiB and 8 GiB are recovered exactly, without allocating a heap that large.
    func testEpochsRecoverOffsetsPastFourGiB() {
        var epochs = NameEpochs()
        let four = 1 << 32
        let positions = [0, four - 10, four, four + 5, 2 * four - 1, 2 * four, 3 * four + 7]
        let lows = positions.enumerated().map { epochs.record(position: $1, node: $0) }
        XCTAssertEqual(epochs.crossings, [2, 5, 6])
        for (node, position) in positions.enumerated() {
            XCTAssertEqual(epochs.fullOffset(low: lows[node], node: node), position)
        }
    }

    /// A gap that skips a whole boundary (a very long run of names with no node between) still counts every crossing.
    func testEpochsSkippedBoundary() {
        var epochs = NameEpochs()
        let low = epochs.record(position: 2 * (1 << 32) + 3, node: 4)
        XCTAssertEqual(epochs.crossings, [4, 4])
        XCTAssertEqual(epochs.fullOffset(low: low, node: 4), 2 * (1 << 32) + 3)
        XCTAssertEqual(epochs.fullOffset(low: 9, node: 3), 9)
    }
}
