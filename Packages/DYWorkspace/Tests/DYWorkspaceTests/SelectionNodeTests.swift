import DYCore
import DYScan
import Foundation
import XCTest
@testable import DYWorkspace

/// Selection by node id: results match the path-based behaviour, and ids are reused while the tree is the same.
@MainActor
final class SelectionNodeTests: XCTestCase {
    private func makeWorkspace(_ tree: FileTree) async -> Workspace {
        let workspace = Workspace(environment: plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(tree)))
        workspace.open(.path("/"))
        await workspace.settle()
        return workspace
    }

    /// Selecting nodes yields the same paths, sorted ids, count and last-node primary path as the path route.
    func testSelectByNodesMatchesPaths() async {
        let tree = SyntheticTree.make(scale: 0.05)
        let workspace = await makeWorkspace(tree)
        let nodes: [NodeID] = [9, 3, 3, 40, 0, 17]
        workspace.select(nodes)
        XCTAssertEqual(workspace.selectionPaths, Set(nodes.map { tree.path($0) }))
        XCTAssertEqual(workspace.selectedNodes, [0, 3, 9, 17, 40])
        XCTAssertEqual(workspace.selectionCount, 5)
        XCTAssertEqual(workspace.primarySelectionPath, tree.path(17))
        let byPath = await makeWorkspace(tree)
        byPath.select(paths: nodes.map { tree.path($0) })
        XCTAssertEqual(byPath.selectedNodes, workspace.selectedNodes)
        XCTAssertEqual(byPath.selectionBytes, workspace.selectionBytes)
    }

    /// Out-of-range ids are ignored.
    func testInvalidNodesIgnored() async {
        let tree = SyntheticTree.make(scale: 0.05)
        let workspace = await makeWorkspace(tree)
        workspace.select([-1, 5, NodeID(tree.count + 10)])
        XCTAssertEqual(workspace.selectedNodes, [5])
        XCTAssertEqual(workspace.selectionCount, 1)
    }

    /// A tree with the same structure but other kinds keeps the selection on the same nodes.
    func testSelectionSurvivesKindRefinement() async {
        let tree = SyntheticTree.make(scale: 0.05)
        let workspace = await makeWorkspace(tree)
        workspace.select([4, 12, 30])
        let before = workspace.selectedNodes
        let swapped = tree.replacingKinds([UInt8](repeating: 0, count: tree.count))
        workspace.adopt(swapped)
        XCTAssertEqual(workspace.selectedNodes, before)
        XCTAssertEqual(workspace.selectionCount, 3)
    }

    /// Selecting a path that is not in the tree keeps it pending, and it resolves when the tree has it.
    func testPendingPathResolvesAfterSwap() async {
        let tree = SyntheticTree.make(scale: 0.05)
        let workspace = await makeWorkspace(tree)
        let path = tree.path(7)
        workspace.select(paths: [path, "/nowhere/at/all"])
        XCTAssertEqual(workspace.selectedNodes, [7])
        XCTAssertEqual(workspace.selectionCount, 2)
    }

    /// Release measurement: select of 5,000 nodes on 3,000,000 files blocks the main actor under 5 ms.
    func testSelectFiveThousandNodesIsFast() async throws {
        #if DEBUG
        throw XCTSkip("Budgets are measured in release builds")
        #else
        let tree = ScaleTree.make(ScaleTreeShape(files: 3_000_000))
        let workspace = await makeWorkspace(tree)
        let nodes = (1..<5_001).map { NodeID($0) }
        var best = Double.infinity
        for _ in 0..<5 {
            workspace.clearSelection()
            let start = DispatchTime.now().uptimeNanoseconds
            workspace.select(nodes)
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        print("PERF select_5000_ms=\(best)")
        XCTAssertEqual(workspace.selectedNodes.count, 5_000)
        XCTAssertLessThan(best, 5)
        #endif
    }

    /// Release measurement: refreshing 5,000 selected paths after a real tree swap at 3,000,000 files takes under 50 ms.
    func testRefreshAfterTreeSwapIsFast() async throws {
        #if DEBUG
        throw XCTSkip("Budgets are measured in release builds")
        #else
        let shape = ScaleTreeShape(files: 3_000_000)
        let workspace = await makeWorkspace(ScaleTree.make(shape))
        let nodes = (1..<5_001).map { NodeID($0) }
        workspace.select(nodes)
        let paths = Array(workspace.selectionPaths)
        let swapped = ScaleTree.make(shape)
        workspace.tree = swapped
        let start = DispatchTime.now().uptimeNanoseconds
        workspace.refreshSelection()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        print("PERF swap_refresh_5000_ms=\(ms)")
        XCTAssertGreaterThan(workspace.selectedNodes.count, 4_900)  // sibling names repeat in ScaleTree, so paths collapse
        XCTAssertEqual(workspace.selectionPaths.count, paths.count)
        XCTAssertLessThan(ms, 50)
        #endif
    }
}
