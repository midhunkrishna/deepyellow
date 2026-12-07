import DYAdvisor
import DYAnalysis
import DYCore
import DYScan
import XCTest
@testable import DYWorkspace

/// `readiness(for:)` says what each lens can show, in every state the contract names.
@MainActor
final class ReadinessTests: XCTestCase {
    private let tree = SyntheticTree.make(scale: 0.2)

    /// A workspace that has scanned the synthetic tree and finished its chain with the given rules.
    private func openWorkspace(rules: @escaping @Sendable () -> Result<[ReclaimRule], RulesError>) async -> Workspace {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: rules))
        workspace.open(.path("/"))
        await workspace.settle()
        return workspace
    }

    /// Before any tree exists, every lens says the scan has not produced anything.
    func testWaitingForTheScan() {
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: { .success([]) }))
        for kind in LensKind.allCases {
            XCTAssertEqual(workspace.readiness(for: kind), .waiting(.scanning), "\(kind)")
        }
    }

    /// With a tree and no result, Things, Spectrum and Field are computing, and ready once they land.
    func testComputingThenReady() async {
        let workspace = await openWorkspace(rules: { .success([]) })
        XCTAssertEqual(workspace.readiness(for: .spectrum), .waiting(.computing))
        XCTAssertEqual(workspace.readiness(for: .field), .waiting(.computing))
        for kind in [LensKind.things, .spectrum, .field] {
            workspace.setLens(kind)
            await workspace.settle()
            XCTAssertEqual(workspace.readiness(for: kind), .ready, "\(kind)")
        }
    }

    /// Typing a query leaves the old result on screen and says it is being refreshed.
    func testRefreshingWhileTheLensIsRecomputed() async {
        let workspace = await openWorkspace(rules: { .success([]) })
        workspace.setLens(.things)
        await workspace.settle()
        workspace.setQuery("size>1kb")
        for kind in [LensKind.things, .map, .rings, .browse] {
            XCTAssertEqual(workspace.readiness(for: kind), .refreshing, "\(kind)")
        }
        await workspace.settle()
        XCTAssertEqual(workspace.readiness(for: .things), .ready)
    }

    /// A result for an older lens is refreshing even when nothing is running.
    func testOlderResultIsRefreshing() async {
        let workspace = await openWorkspace(rules: { .success([]) })
        workspace.setLens(.things)
        await workspace.settle()
        workspace.thingsGeneration = workspace.lensGeneration - 1
        XCTAssertEqual(workspace.readiness(for: .things), .refreshing)
    }

    /// A query that matches nothing leaves every lens empty.
    func testEmptyUnderAQueryWithNoMatches() async {
        let workspace = await openWorkspace(rules: { .success([]) })
        workspace.setQuery("size>900tb")
        for kind in [LensKind.things, .spectrum, .field] {
            workspace.setLens(kind)
            await workspace.settle()
            XCTAssertEqual(workspace.readiness(for: kind), .empty, "\(kind)")
        }
        for kind in [LensKind.map, .rings, .browse] {
            XCTAssertEqual(workspace.readiness(for: kind), .empty, "\(kind)")
        }
    }

    /// Map, Rings and Browse are ready when the focused folder has something to show.
    func testLayoutLensesReady() async {
        let workspace = await openWorkspace(rules: { .success([]) })
        for kind in [LensKind.map, .rings, .browse] {
            XCTAssertEqual(workspace.readiness(for: kind), .ready, "\(kind)")
        }
    }

    /// A folder with no visible children is empty, even when nothing is being computed.
    func testEmptyFolderIsEmpty() async throws {
        let workspace = await openWorkspace(rules: { .success([]) })
        let file = try XCTUnwrap((1..<tree.count).first { !tree.isDirectory(NodeID($0)) })
        workspace.focus = NodeID(file)
        XCTAssertEqual(workspace.readiness(for: .browse), .empty)
    }

    /// Reclaim is ready with advice, and empty when the rules found nothing.
    func testReclaimReadyAndEmpty() async {
        let advised = await openWorkspace(rules: repoReclaimRules())
        XCTAssertEqual(advised.readiness(for: .reclaim), .ready)
        let none = await openWorkspace(rules: { .success([]) })
        XCTAssertEqual(none.readiness(for: .reclaim), .empty)
    }

    /// Reclaim says the rules could not be loaded when they fail.
    func testReclaimFailedWhenRulesFail() async {
        let workspace = await openWorkspace(rules: { .failure(RulesError(problem: "broken")) })
        XCTAssertEqual(workspace.readiness(for: .reclaim), .failed("Rules could not be loaded, so there is no advice."))
    }

    /// Reclaim waits while the stage runs and reports a stop when the analysis was cancelled with no report.
    func testReclaimWaitingThenStopped() async {
        let gate = TestGate()
        var environment = pipelineEnvironment(self, tree: tree, rules: repoReclaimRules())
        environment.extentSource = { _ in gate.wait(); return nil }
        let workspace = Workspace(environment: environment)
        workspace.open(.path("/"))
        await eventually("the tree") { workspace.tree != nil }
        XCTAssertEqual(workspace.readiness(for: .reclaim), .waiting(.readingAdvice))
        workspace.cancelAnalyses()
        gate.release()
        await workspace.settle()
        XCTAssertNil(workspace.reclaimReport)
        XCTAssertEqual(workspace.readiness(for: .reclaim), .failed("The analysis was stopped."))
    }
}
