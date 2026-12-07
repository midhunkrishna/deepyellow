import DYCore
import DYScan
import XCTest
@testable import DYWorkspace

/// The post-scan step that replaces provisional private sizes runs inside the shared-blocks stage and publishes once.
@MainActor
final class PrivateSizeResolutionTests: XCTestCase {
    /// Two 100 MB files whose private sizes the scan left equal to their allocated size.
    private func provisionalTree() -> FileTree {
        let builder = TreeBuilder(rootPath: "/pair")
        for (index, name) in ["a.bin", "b.bin"].enumerated() {
            builder.add(parent: 0, name: name, record: NodeRecord(allocated: 100_000_000, privateBytes: 100_000_000, flags: .mayShareBlocks,
                                                                  inode: UInt64(index + 1)))
        }
        return builder.freeze()
    }

    /// A resolver that sets every file's private size to 1 MB, as a stand-in for the disk measurement.
    private let fixedResolver: PrivateSizeResolution = { tree, isCancelled, progress in
        guard !isCancelled() else { return nil }
        progress(1)
        var columns = tree.columns
        columns.privateBytes = columns.privateBytes.map { $0 == 0 ? 0 : 1_000_000 }
        columns.privateBytes[0] = 2_000_000
        return FileTree(columns: columns, meta: tree.meta)
    }

    private func workspace(extents: (@Sendable (String) -> [PhysicalExtent]?)?, resolver: PrivateSizeResolution?) -> Workspace {
        var environment = plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(provisionalTree()))
        environment.savesScanCache = false
        environment.extentSource = extents
        environment.privateSizeResolver = resolver
        return Workspace(environment: environment)
    }

    /// The resolved sizes are on screen after the stage, together with the shared-block counts.
    func testResolvedSizesAndSharedBlocksArePublishedTogether() async throws {
        let workspace = workspace(extents: { _ in [PhysicalExtent(device: 1, offset: 0, length: 100_000_000)] }, resolver: fixedResolver)
        workspace.open(.path("/pair"))
        await workspace.settle()
        let tree = try XCTUnwrap(workspace.tree)
        XCTAssertEqual(workspace.analysis[.sharedBlocks], .done)
        XCTAssertEqual(tree.privateBytes(tree.node("a.bin")), 1_000_000)
        XCTAssertEqual(tree.allocated(0), 100_000_000)
        XCTAssertTrue(tree.meta.sharedBlocksCounted)
    }

    /// Without extents the resolved tree is still published, and the stage ends idle.
    func testResolveAloneIsPublished() async throws {
        let workspace = workspace(extents: nil, resolver: fixedResolver)
        workspace.open(.path("/pair"))
        await workspace.settle()
        let tree = try XCTUnwrap(workspace.tree)
        XCTAssertEqual(tree.privateBytes(tree.node("b.bin")), 1_000_000)
        XCTAssertEqual(workspace.analysis[.sharedBlocks], .idle)
        XCTAssertFalse(tree.meta.sharedBlocksCounted)
    }

    /// While the resolver runs the stage reads as running, so the UI says sizes are being refined; cancelling keeps the scan's tree.
    func testStageIsRunningWhileResolvingAndCancelKeepsScanTree() async throws {
        let slow: PrivateSizeResolution = { tree, isCancelled, _ in
            for _ in 0..<100 where !isCancelled() { Thread.sleep(forTimeInterval: 0.01) }
            return isCancelled() ? nil : tree
        }
        let workspace = workspace(extents: nil, resolver: slow)
        workspace.open(.path("/pair"))
        await eventually("stage to start") { if case .running? = workspace.analysis[.sharedBlocks] { true } else { false } }
        XCTAssertEqual(workspace.sharingState, .counting)
        let before = try XCTUnwrap(workspace.tree)
        workspace.cancelAnalyses()
        await workspace.settle()
        XCTAssertTrue(workspace.tree === before)
    }

    /// With no resolver (the sample disk) the stage never runs and the tree is untouched.
    func testNoResolverSkipsTheStep() async throws {
        let workspace = workspace(extents: nil, resolver: nil)
        workspace.open(.path("/pair"))
        await workspace.settle()
        XCTAssertEqual(workspace.analysis[.sharedBlocks], .idle)
        let tree = try XCTUnwrap(workspace.tree)
        XCTAssertEqual(tree.privateBytes(tree.node("a.bin")), 100_000_000)
    }
}

private extension FileTree {
    /// The node of a direct child by name.
    func node(_ name: String) -> NodeID { find(path: path(0) + "/" + name) ?? 0 }
}
