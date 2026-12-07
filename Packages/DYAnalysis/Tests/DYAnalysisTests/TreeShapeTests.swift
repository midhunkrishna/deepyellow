import DYCore
import XCTest
@testable import DYAnalysis

final class TreeShapeTests: XCTestCase {
    let tree = SyntheticTree.make(seed: 42, scale: 1)

    /// Files plus directories cover every node.
    func testCountsAddUp() {
        let report = TreeShape.measure(tree)
        XCTAssertEqual(report.files + report.directories, tree.count)
        XCTAssertEqual(report.depthHistogram.reduce(0, +), tree.count)
        XCTAssertEqual(report.depthHistogram.count, report.maxDepth + 1)
        XCTAssertEqual(report.totalBytes, tree.allocated(tree.root))
        XCTAssertEqual(report.nameBytes, tree.columns.nameBytes.count)
    }

    /// The size histogram holds each file once.
    func testHistogramSumsToFileCount() {
        let report = TreeShape.measure(tree)
        XCTAssertEqual(report.fileSizeHistogram.reduce(0, +), report.files)
        XCTAssertEqual(report.fileSizeHistogram.count, TreeShapeReport.sizeBucketLabels.count)
    }

    /// Percentiles never decrease and the widest folder matches the tree.
    func testFolderWidths() {
        let report = TreeShape.measure(tree)
        var widest = 0
        for id in 0..<tree.count where tree.isDirectory(NodeID(id)) { widest = max(widest, tree.children(NodeID(id)).count) }
        XCTAssertEqual(report.folderWidthMax, widest)
        XCTAssertLessThanOrEqual(report.folderWidthP50, report.folderWidthP90)
        XCTAssertLessThanOrEqual(report.folderWidthP90, report.folderWidthP99)
        XCTAssertLessThanOrEqual(report.folderWidthP99, report.folderWidthMax)
    }

    /// Bucket edges fall on powers of ten.
    func testSizeBuckets() {
        XCTAssertEqual(TreeShape.sizeBucket(0), 0)
        XCTAssertEqual(TreeShape.sizeBucket(999), 1)
        XCTAssertEqual(TreeShape.sizeBucket(1_000), 2)
        XCTAssertEqual(TreeShape.sizeBucket(9_999_999_999), 8)
        XCTAssertEqual(TreeShape.sizeBucket(10_000_000_000), 9)
    }

    /// Flag counts match a direct count.
    func testFlagCounts() {
        let report = TreeShape.measure(tree)
        var hard = 0, clone = 0
        for id in 0..<tree.count {
            let flags = tree.flags(NodeID(id))
            if flags.contains(.hardlinkDuplicate) { hard += 1 }
            if flags.contains(.cloneDuplicate) { clone += 1 }
        }
        XCTAssertEqual(report.hardlinkDuplicates, hard)
        XCTAssertEqual(report.cloneDuplicates, clone)
        XCTAssertTrue((0...1).contains(report.mayShareBlocksShare))
    }
}
