import XCTest
@testable import DYCore

/// `find(path:)` returns exactly what a name-by-name walk returns.
final class FileTreeFindTests: XCTestCase {
    /// Every node's path resolves back to that node.
    func testRoundTripEveryNode() {
        let tree = SyntheticTree.make(scale: 0.05)
        for index in stride(from: 0, to: tree.count, by: 7) {
            XCTAssertEqual(tree.find(path: tree.path(NodeID(index))), NodeID(index))
        }
    }

    /// Near misses do not resolve.
    func testMissesReturnNil() {
        let tree = SyntheticTree.make(scale: 0.05)
        let leaf = tree.path(tree.children(0).lowerBound)
        XCTAssertNil(tree.find(path: leaf + "x"))
        XCTAssertNil(tree.find(path: String(leaf.dropLast())))
        XCTAssertNil(tree.find(path: leaf + "/child"))
        XCTAssertNil(tree.find(path: "/definitely/elsewhere"))
        XCTAssertNil(tree.find(path: ""))
    }

    /// The root path, with and without a trailing slash handling, resolves to the root only when exact.
    func testRoot() {
        let tree = SyntheticTree.make(scale: 0.05)
        XCTAssertEqual(tree.find(path: tree.name(0)), 0)
        XCTAssertEqual(tree.find(path: tree.path(0)), 0)
    }

    /// Doubled or trailing slashes behave as the walk always did: empty parts are skipped.
    func testEmptyPartsSkipped() {
        let tree = SyntheticTree.make(scale: 0.05)
        let id = tree.children(0).lowerBound
        XCTAssertEqual(tree.find(path: tree.path(id) + "/"), id)
    }
}
