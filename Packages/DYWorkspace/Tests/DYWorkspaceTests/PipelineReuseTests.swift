import DYAnalysis
import DYCore
import DYDecide
import XCTest
@testable import DYWorkspace

/// Each pipeline stage is rebuilt only when its own inputs change.
final class PipelineReuseTests: XCTestCase {
    private let tree = SyntheticTree.make(scale: 0.2)

    /// Builds a bundle and fails the test if the build returns nil.
    private func build(_ input: LensInput, file: StaticString = #filePath, line: UInt = #line) throws -> LensBundle {
        try XCTUnwrap(LensPipeline.build(input, isCancelled: { false }), file: file, line: line)
    }

    /// Typing a query repeats the query pass and nothing before it.
    func testQueryChangeRepeatsOnlyTheQueryPass() throws {
        let cache = StageCache()
        let first = try build(pipelineInput(tree, cache: cache))
        let second = try build(pipelineInput(tree, query: "size>1mb", cache: cache))
        let third = try build(pipelineInput(tree, query: "size>10mb", cache: cache))
        let counts = cache.computeCounts
        XCTAssertEqual(counts["ignore"], 1)
        XCTAssertEqual(counts["resolve"], 1)
        XCTAssertEqual(counts["base"], 1)
        XCTAssertEqual(counts["plan"], 1)
        XCTAssertEqual(counts["query"], 2)
        XCTAssertTrue(first.baseLens === second.baseLens && second.baseLens === third.baseLens)
        XCTAssertTrue(first.lens === first.baseLens, "no query: the lens is the base lens")
        XCTAssertFalse(second.lens === first.lens)
    }

    /// The same input twice gives the same lens object, which is what lets view results be reused.
    func testSameInputReusesEveryStage() throws {
        let cache = StageCache()
        let first = try build(pipelineInput(tree, query: "size>1mb", cache: cache))
        let before = cache.computeCounts
        let second = try build(pipelineInput(tree, query: "size>1mb", cache: cache))
        XCTAssertEqual(cache.computeCounts, before)
        XCTAssertTrue(first.lens === second.lens)
        XCTAssertEqual(first.markedFiles, second.markedFiles)
    }

    /// A new reclaim report changes the plan and leaves the lens object alone, so Things, Spectrum and Field stay valid.
    func testTierChangeKeepsTheLensAndRebuildsThePlan() throws {
        let cache = StageCache()
        let first = try build(pipelineInput(tree, cache: cache))
        let tiers = [UInt8](repeating: 1, count: tree.count)
        let second = try build(pipelineInput(tree, nodeTier: tiers, cache: cache))
        XCTAssertTrue(first.lens === second.lens)
        XCTAssertEqual(cache.computeCounts["plan"], 2)
        XCTAssertEqual(cache.computeCounts["base"], 1)
        XCTAssertEqual(cache.computeCounts["ignore"], 1)
    }

    /// A tree with new kinds and the same structure keeps the ignore result, and the lens sizes equal a fresh build.
    func testIgnoreCarriedAcrossKindSwap() throws {
        let cache = StageCache()
        _ = try build(pipelineInput(tree, cache: cache))
        let swapped = tree.replacingKinds([UInt8](tree.columns.kind.reversed()))
        let carried = try build(pipelineInput(swapped, cache: cache))
        XCTAssertEqual(cache.computeCounts["ignore"], 1)
        XCTAssertEqual(cache.computeCounts["ignoreCarried"], 1)
        let fresh = try build(pipelineInput(swapped, cache: StageCache()))
        XCTAssertEqual(carried.ignore.hidden, fresh.ignore.hidden)
        XCTAssertEqual(carried.lens.size, fresh.lens.size)
        XCTAssertEqual(carried.dominantKinds, fresh.dominantKinds)
    }

    /// The first file under `tree` for which `where` holds, other than the root.
    private func firstFile(in tree: FileTree, where condition: (Int) -> Bool) -> Int? {
        (1..<tree.count).first { !tree.isDirectory(NodeID($0)) && tree.allocated(NodeID($0)) > 4096 && condition($0) }
    }

    /// Resized files that no rule hides leave the ignore result valid, so it is carried over unchanged.
    func testIgnoreCarriedWhenOnlyVisibleSizesChange() throws {
        let rules = IgnoreRuleSet(rules: [IgnoreRule(pattern: "node_modules")])
        let cache = StageCache()
        let first = try build(pipelineInput(tree, rules: rules, cache: cache))
        let visible = try XCTUnwrap(firstFile(in: tree) { !first.ignore.hidden[$0] })
        let resized = tree.replacingSizes([NodeID(visible): tree.allocated(NodeID(visible)) / 2], unmapped: 0)
        let second = try build(pipelineInput(resized, rules: rules, cache: cache))
        XCTAssertEqual(cache.computeCounts["ignoreCarried"], 1)
        let fresh = try build(pipelineInput(resized, rules: rules, cache: StageCache()))
        XCTAssertEqual(second.ignore.hidden, fresh.ignore.hidden)
        XCTAssertEqual(second.ignore.perRule.mapValues(\.bytes), fresh.ignore.perRule.mapValues(\.bytes))
    }

    /// A hidden node whose bytes change makes the per-rule totals stale, so the rules run again.
    func testIgnoreRecomputedWhenAHiddenNodeChangesSize() throws {
        let probe = try XCTUnwrap(firstFile(in: tree) { _ in true })
        let rules = IgnoreRuleSet(rules: [IgnoreRule(pattern: tree.name(NodeID(probe)))])
        let cache = StageCache()
        let first = try build(pipelineInput(tree, rules: rules, cache: cache))
        let topmost = try XCTUnwrap(firstFile(in: tree) { first.ignore.hidden[$0] && !first.ignore.hidden[Int(tree.parent(NodeID($0)))] })
        let resized = tree.replacingSizes([NodeID(topmost): tree.allocated(NodeID(topmost)) / 2], unmapped: 0)
        let second = try build(pipelineInput(resized, rules: rules, cache: cache))
        XCTAssertEqual(cache.computeCounts["ignore"], 2)
        XCTAssertNil(cache.computeCounts["ignoreCarried"])
        let fresh = try build(pipelineInput(resized, rules: rules, cache: StageCache()))
        XCTAssertEqual(second.ignore.perRule.mapValues(\.bytes), fresh.ignore.perRule.mapValues(\.bytes))
    }

    /// A different tree structure never reuses the ignore result.
    func testIgnoreRecomputedForADifferentTree() throws {
        let cache = StageCache()
        _ = try build(pipelineInput(tree, cache: cache))
        _ = try build(pipelineInput(SyntheticTree.make(seed: 7, scale: 0.2), cache: cache))
        XCTAssertEqual(cache.computeCounts["ignore"], 2)
    }

    /// A cancelled build returns nil and leaves nothing half-built behind.
    func testCancelledBuildReturnsNil() {
        XCTAssertNil(LensPipeline.build(pipelineInput(tree, cache: StageCache()), isCancelled: { true }))
    }
}
