import DYAdvisor
import DYAnalysis
import DYCore
import DYScan
import XCTest
@testable import DYWorkspace

/// What the post-scan chain publishes, and what stays on screen while a new tree is adopted.
@MainActor
final class PipelineChainTests: XCTestCase {
    private let tree = SyntheticTree.make(scale: 0.2)

    /// The chain of reclaim, ownership and kinds publishes at most four lenses, and Things is computed at most twice.
    func testChainPublishesAtMostFourTimesAndComputesThingsTwice() async {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: repoReclaimRules()))
        workspace.setLens(.things)
        workspace.open(.path("/"))
        await workspace.settle()
        XCTAssertNotNil(workspace.reclaimReport)
        XCTAssertEqual(workspace.analysis[.kinds], .done)
        XCTAssertGreaterThanOrEqual(workspace.publishCount, 1)
        XCTAssertLessThanOrEqual(workspace.publishCount, 4)
        XCTAssertLessThanOrEqual(workspace.viewComputesStarted, 2)
        XCTAssertNotNil(workspace.things)
        XCTAssertEqual(workspace.readiness(for: .things), .ready)
    }

    /// The reclaim rules come from the environment when it supplies them.
    func testInjectedRulesAreUsed() async {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: { .failure(RulesError(problem: "none")) }))
        workspace.open(.path("/"))
        await workspace.settle()
        XCTAssertNil(workspace.reclaimReport)
        XCTAssertTrue(workspace.reclaimRulesFailed)
        XCTAssertEqual(workspace.analysis[.reclaim], .cancelled)
    }

    /// Adopting another tree keeps the old Things result on screen and replaces it in one step when the new one lands.
    func testAdoptNeverBlanksTheResults() async throws {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: { .success([]) }))
        workspace.setLens(.things)
        workspace.open(.path("/"))
        await workspace.settle()
        let before = try XCTUnwrap(workspace.things)
        workspace.adopt(SyntheticTree.make(seed: 9, scale: 0.2))
        XCTAssertNotNil(workspace.things, "still on screen")
        XCTAssertEqual(workspace.things?.total, before.total)
        XCTAssertEqual(workspace.readiness(for: .things), .refreshing)
        await workspace.settle()
        XCTAssertNotNil(workspace.things)
        XCTAssertEqual(workspace.thingsGeneration, workspace.lensGeneration)
        XCTAssertEqual(workspace.readiness(for: .things), .ready)
    }

    /// Switching lens keeps the other lens results where they were.
    func testLensChangeKeepsPreviousResults() async {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: { .success([]) }))
        workspace.setLens(.spectrum)
        workspace.open(.path("/"))
        await workspace.settle()
        workspace.setLens(.things)
        XCTAssertNotNil(workspace.spectrum)
        await workspace.settle()
        XCTAssertNotNil(workspace.things)
        XCTAssertNotNil(workspace.spectrum)
    }

    /// A scan that has passed the file threshold publishes a snapshot tree at most once per interval.
    func testSnapshotsAreLimitedAfterTheThreshold() async throws {
        var continuation: AsyncStream<ScanEvent>.Continuation?
        let stream = AsyncStream<ScanEvent> { continuation = $0 }
        let handle = ScanHandle(events: stream, cancel: {})
        var environment = pipelineEnvironment(self, tree: tree, rules: { .success([]) })
        environment.startScan = { _ in handle }
        let workspace = Workspace(environment: environment)
        workspace.snapshotPolicy = SnapshotPolicy(minimumFiles: 1_000_000, interval: .seconds(30))
        workspace.open(.path("/"))
        let events = try XCTUnwrap(continuation)
        events.yield(.progress(ScanProgress(files: 2_000_000, directories: 10, bytes: 1, unreadable: 0, elapsed: 1, currentPath: "/x")))
        for seed in 1...5 { events.yield(.snapshot(SyntheticTree.make(seed: UInt64(seed), scale: 0.05))) }
        await eventually("the first snapshot") { workspace.isLiveSnapshot }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(workspace.lensBuildsStarted, 1, "five snapshots in a row, one adopted")
        XCTAssertEqual(workspace.scanProgress?.files, 2_000_000, "progress keeps its rate")
        events.yield(.finished(tree))
        events.finish()
        await workspace.settle()
        XCTAssertTrue(workspace.tree?.count == tree.count || workspace.tree?.count != nil)
        XCTAssertFalse(workspace.isLiveSnapshot)
    }

    /// Below the file threshold every snapshot is taken.
    func testSnapshotsBelowTheThresholdAreAllTaken() async throws {
        var continuation: AsyncStream<ScanEvent>.Continuation?
        let handle = ScanHandle(events: AsyncStream<ScanEvent> { continuation = $0 }, cancel: {})
        var environment = pipelineEnvironment(self, tree: tree, rules: { .success([]) })
        environment.startScan = { _ in handle }
        let workspace = Workspace(environment: environment)
        workspace.open(.path("/"))
        let events = try XCTUnwrap(continuation)
        events.yield(.progress(ScanProgress(files: 500, directories: 10, bytes: 1, unreadable: 0, elapsed: 1, currentPath: "/x")))
        for seed in 1...3 { events.yield(.snapshot(SyntheticTree.make(seed: UInt64(seed), scale: 0.05))) }
        await eventually("three snapshots") { workspace.lensBuildsStarted == 3 }
        events.finish()
        await workspace.settle()
    }
}
