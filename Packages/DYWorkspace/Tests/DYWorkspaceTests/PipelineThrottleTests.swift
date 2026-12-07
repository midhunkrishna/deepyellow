import DYAdvisor
import DYAnalysis
import DYCore
import DYScan
import XCTest
@testable import DYWorkspace

/// Fast typing and sliders fold into a few builds, the newest value always wins, and results are reused.
@MainActor
final class PipelineThrottleTests: XCTestCase {
    /// A workspace with no reclaim rules on a large tree, so the post-scan chain stays cheap.
    private func largeWorkspace(files: Int) async -> Workspace {
        let tree = ScaleTree.make(ScaleTreeShape(files: files))
        let workspace = Workspace(environment: pipelineEnvironment(self, tree: tree, rules: { .success([]) }))
        workspace.open(.path("/"))
        await workspace.settle()
        return workspace
    }

    /// Typing 21 characters one at a time at 1,000,000 files starts far fewer than 21 builds and ends on the final text.
    func testTypingAQueryFoldsIntoFewBuilds() async throws {
        let workspace = await largeWorkspace(files: 1_000_000)
        let tree = try XCTUnwrap(workspace.tree)
        let started = workspace.lensBuildsStarted
        let text = "size>100mb kind:video"
        XCTAssertEqual(text.count, 21)
        for end in text.indices { workspace.setQuery(String(text[...end])) }
        XCTAssertEqual(workspace.queryText, text, "the text field never lags")
        await workspace.settle()
        XCTAssertLessThanOrEqual(workspace.lensBuildsStarted - started, 5, "builds started for 21 keystrokes")
        XCTAssertEqual(workspace.query, Query.parse(text))
        let context = QueryContext(decisions: workspace.resolved?.effective ?? [], safety: [], now: workspace.now)
        let matches = try XCTUnwrap(QueryEngine.matches(Query.parse(text), tree: tree, context: context, isCancelled: { false }))
        let expected = TreeLens(tree: tree, hidden: workspace.ignoreResult?.hidden, matches: matches)
        XCTAssertEqual(workspace.lens?.size.first, expected.size.first, "the lens on screen is for the final text")
        XCTAssertEqual(workspace.lens?.files.first, expected.files.first)
    }

    /// With nothing running, a query starts its build at once.
    func testIdleQueryRunsAtOnce() async {
        let workspace = await largeWorkspace(files: 20_000)
        workspace.lensThrottle?.lastDurationMs = 0
        let started = workspace.lensBuildsStarted
        workspace.setQuery("size>1mb")
        XCTAssertEqual(workspace.lensBuildsStarted, started + 1)
        await workspace.settle()
    }

    /// While a build runs, later values wait, and the last one runs after the interval.
    func testNewestValueRunsLast() async {
        let workspace = await largeWorkspace(files: 20_000)
        workspace.lensThrottle?.lastDurationMs = 0
        let started = workspace.lensBuildsStarted
        workspace.setQuery("size>1mb")
        workspace.setQuery("size>2mb")
        workspace.setQuery("size>3mb")
        XCTAssertEqual(workspace.lensBuildsStarted, started + 1, "the second and third wait")
        await workspace.settle()
        XCTAssertEqual(workspace.lensBuildsStarted - started, 2)
        XCTAssertEqual(workspace.query, Query.parse("size>3mb"))
        XCTAssertEqual(workspace.lens?.tree === workspace.tree, true)
        XCTAssertLessThanOrEqual(workspace.lens?.size.first ?? .max, workspace.baseLens?.size.first ?? 0)
    }

    /// Sweeping the Things item target computes a few results and ends on the last target.
    func testItemTargetSweepFolds() async throws {
        let workspace = await largeWorkspace(files: 200_000)
        workspace.setLens(.things)
        await workspace.settle()
        let started = workspace.viewComputesStarted
        for step in 0..<20 { workspace.setThingsItemTarget(12 + (1000 - 12) * step / 19) }
        await workspace.settle()
        XCTAssertLessThanOrEqual(workspace.viewComputesStarted - started, 5)
        XCTAssertEqual(workspace.thingsItemTarget, 1000)
        let lens = try XCTUnwrap(workspace.lens)
        let threshold = ThingsEngine.thresholdForApproximately(items: 1000, lens: lens, under: workspace.focus, metric: workspace.metric)
        XCTAssertEqual(workspace.thingsThreshold, threshold)
        XCTAssertEqual(workspace.things?.items.count, ThingsEngine.cut(lens: lens, under: workspace.focus, threshold: threshold, metric: workspace.metric).items.count)
    }

    /// Going back to an option already computed for the same lens reuses the result.
    func testSwitchingBackReusesTheResult() async {
        let workspace = await largeWorkspace(files: 20_000)
        workspace.setLens(.spectrum)
        await workspace.settle()
        workspace.setLens(.field)
        await workspace.settle()
        let computes = workspace.viewComputesStarted
        let spectrum = workspace.spectrum
        workspace.setLens(.spectrum)
        XCTAssertEqual(workspace.viewComputesStarted, computes, "no new computation")
        XCTAssertEqual(workspace.spectrum?.totalFiles, spectrum?.totalFiles)
        XCTAssertEqual(workspace.spectrumGeneration, workspace.lensGeneration)
        await workspace.settle()
    }
}
