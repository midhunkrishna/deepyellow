import XCTest
@testable import DYCore

/// Checks the shape guarantees of the large synthetic tree generator.
final class ScaleTreeTests: XCTestCase {
    private static let files = 200_000
    private let shape = ScaleTreeShape(files: ScaleTreeTests.files)
    private lazy var tree = ScaleTree.make(shape)

    /// Lists the ids of file nodes.
    private func fileIDs(_ tree: FileTree) -> [NodeID] {
        (0..<NodeID(tree.count)).filter { !tree.isDirectory($0) }
    }

    /// Folds every node name into a 64-bit digest.
    private func nameDigest(_ tree: FileTree) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in tree.columns.nameBytes { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }

    /// The same shape and seed must give the same tree; a different seed must not.
    func testDeterministic() {
        let again = ScaleTree.make(shape)
        XCTAssertEqual(again.count, tree.count)
        XCTAssertEqual(again.allocated(0), tree.allocated(0))
        XCTAssertEqual(nameDigest(again), nameDigest(tree))
        let other = ScaleTree.make(ScaleTreeShape(files: ScaleTreeTests.files, seed: 99))
        XCTAssertNotEqual(nameDigest(other), nameDigest(tree))
    }

    /// The number of file nodes equals the requested count, and directories are extra.
    func testFileCount() {
        XCTAssertEqual(fileIDs(tree).count, shape.files)
        XCTAssertEqual(Int(tree.fileCount(0)), shape.files)
        XCTAssertGreaterThan(tree.count, shape.files)
    }

    /// Exactly one folder holds the widest count of files; no other folder is wider.
    func testWidestFolder() {
        var perFolder = [NodeID: Int]()
        for id in fileIDs(tree) { perFolder[tree.parent(id), default: 0] += 1 }
        let sorted = perFolder.values.sorted(by: >)
        XCTAssertEqual(sorted[0], shape.widestFolderFiles)
        XCTAssertLessThan(sorted[1], shape.widestFolderFiles)
        let narrow = sorted.filter { $0 < 30 }.count
        XCTAssertGreaterThan(Double(narrow) / Double(sorted.count), 0.5)
        XCTAssertGreaterThan(sorted.filter { $0 >= 1_000 }.count, 0)
    }

    /// The share of files flagged as maybe sharing blocks is near the requested share.
    func testCloneShare() {
        let flagged = fileIDs(tree).filter { tree.flags($0).contains(.mayShareBlocks) }.count
        let share = Double(flagged) / Double(shape.files)
        XCTAssertEqual(share, shape.cloneShare, accuracy: shape.cloneShare * 0.1)
    }

    /// File sizes are log-normal with a small median and a long tail.
    func testSizeDistribution() {
        let sizes = fileIDs(tree).map { tree.logical($0) }.sorted()
        let median = sizes[sizes.count / 2]
        XCTAssertGreaterThan(median, 1_000)
        XCTAssertLessThan(median, 16_000)
        XCTAssertGreaterThan(sizes.last!, 1_000_000_000)
    }

    /// The deepest file sits exactly `maxDepth` levels below the root.
    func testMaxDepth() {
        let deepest = fileIDs(tree).map { tree.depth($0) }.max()
        XCTAssertEqual(deepest, shape.maxDepth)
        let shallow = ScaleTree.make(ScaleTreeShape(files: 5_000, maxDepth: 9))
        XCTAssertEqual((0..<NodeID(shallow.count)).map { shallow.depth($0) }.max(), 9)
    }

    /// Duplicates exist with zero allocated bytes, dates stay within ten years, and names vary in kind.
    func testDuplicatesDatesAndKinds() {
        let ids = fileIDs(tree)
        XCTAssertTrue(ids.contains { tree.flags($0).contains(.hardlinkDuplicate) && tree.allocated($0) == 0 })
        XCTAssertTrue(ids.contains { tree.flags($0).contains(.cloneDuplicate) && tree.allocated($0) == 0 })
        let now = SyntheticTree.referenceNow
        let tenYears = Int32(10 * 366 * 86_400)
        XCTAssertTrue(ids.allSatisfy { tree.modified($0) <= now && tree.modified($0) >= now - tenYears })
        XCTAssertGreaterThanOrEqual(Set(ids.prefix(20_000).map { tree.kind($0) }).count, 5)
        XCTAssertNotNil(tree.find(path: "/Users/demo/Library/Caches"))
        XCTAssertNotNil(tree.find(path: "/Users/demo/Library/Developer/Xcode/DerivedData"))
        XCTAssertNotNil(tree.find(path: "/Applications"))
    }
}
