import DYCore
import DYScan
import XCTest
@testable import DYWorkspace

final class SharedSpaceLedgerTests: XCTestCase {
    /// A scan that holds more than the volume uses reports the excess, not just a clamped zero.
    func testExcessIsReportedWhenScanExceedsVolume() {
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: -5_000), 5_000)
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: 5_000), 0)
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: nil), 0)
    }
}

final class UnreadableSplitTests: XCTestCase {
    /// Reasons are normalised so they always add up to the total.
    func testSplitAddsUpToTotal() {
        let split = Reconciliation.normalizedSplit(total: 166, privacy: 50, permissions: 100, other: 0)
        XCTAssertEqual(split.privacy + split.permissions + split.other, 166)
        XCTAssertEqual(split.other, 16)
        let over = Reconciliation.normalizedSplit(total: 10, privacy: 50, permissions: 116, other: 0)
        XCTAssertEqual(over.privacy + over.permissions + over.other, 166)
    }
}

@MainActor
final class SharedBlocksStageTests: XCTestCase {
    /// Two 100 MB files over the same physical bytes, so the second adds nothing.
    private func pairTree() -> FileTree {
        let builder = TreeBuilder(rootPath: "/pair")
        for (index, name) in ["a.bin", "b.bin"].enumerated() {
            builder.add(parent: 0, name: name, record: NodeRecord(allocated: 100_000_000, privateBytes: 1_000_000, flags: .mayShareBlocks,
                                                                  inode: UInt64(index + 1)))
        }
        return builder.freeze()
    }

    private func workspace(extents: @escaping @Sendable (String) -> [PhysicalExtent]?) -> Workspace {
        var environment = plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(pairTree()))
        environment.savesScanCache = false
        environment.extentSource = extents
        return Workspace(environment: environment)
    }

    /// After the stage the folder counts the shared bytes once and the Ledger knows it.
    func testStageCountsSharedBlocksOnce() async {
        let workspace = workspace { _ in [PhysicalExtent(device: 1, offset: 0, length: 100_000_000)] }
        workspace.open(.path("/pair"))
        await workspace.settle()
        let tree = try! XCTUnwrap(workspace.tree)
        XCTAssertEqual(workspace.analysis[.sharedBlocks], .done)
        XCTAssertEqual(tree.allocated(0), 100_000_000)
        XCTAssertEqual(tree.diskBytes(0), 200_000_000)
        XCTAssertEqual(workspace.reconciliation?.sharedSavedBytes, 100_000_000)
        XCTAssertEqual(workspace.reconciliation?.sharedBlocksCounted, true)
    }

    /// Ids taken before the stage swaps the tree still name the same files afterwards.
    func testStageKeepsNodeIds() async throws {
        let workspace = workspace { _ in Thread.sleep(forTimeInterval: 0.3); return [PhysicalExtent(device: 1, offset: 0, length: 100_000_000)] }
        workspace.open(.path("/pair"))
        await eventually("stage to start") { if case .running? = workspace.analysis[.sharedBlocks] { true } else { false } }
        let before = try XCTUnwrap(workspace.tree)
        let ids = Array(before.children(before.root))
        let paths = ids.map { before.path($0) }
        workspace.select(ids)
        await workspace.settle()
        let after = try XCTUnwrap(workspace.tree)
        XCTAssertEqual(workspace.analysis[.sharedBlocks], .done)
        XCTAssertNotEqual(after.allocated(ids[0]) + after.allocated(ids[1]), before.allocated(ids[0]) + before.allocated(ids[1]))
        XCTAssertEqual(ids.map { after.path($0) }, paths)
        XCTAssertEqual(workspace.selectedNodes.map { after.path($0) }.sorted(), paths.sorted())
    }

    /// Cancelling mid-stage leaves allocated sizes and the flag false.
    func testCancelledStageKeepsAllocatedSizes() async {
        let workspace = workspace { _ in Thread.sleep(forTimeInterval: 0.3); return [PhysicalExtent(device: 1, offset: 0, length: 100_000_000)] }
        workspace.open(.path("/pair"))
        await eventually("stage to start") { if case .running? = workspace.analysis[.sharedBlocks] { true } else { false } }
        workspace.cancelAnalyses()
        await workspace.settle()
        let tree = try! XCTUnwrap(workspace.tree)
        XCTAssertEqual(tree.allocated(0), 200_000_000)
        XCTAssertFalse(tree.meta.sharedBlocksCounted)
        XCTAssertEqual(workspace.reconciliation?.sharedBlocksCounted, false)
    }
}
