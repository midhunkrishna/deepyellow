import DYAnalysis
import DYCore
import DYScan
import XCTest

/// The view engines stop when asked, and give the same answer as before when not asked.
final class PipelineEngineCancellationTests: XCTestCase {
    private let tree = ScaleTree.make(ScaleTreeShape(files: 200_000))

    /// A cancelled Things cut visits fewer nodes than a full one, and the default argument changes nothing.
    func testThingsCutStopsWhenCancelled() {
        let lens = TreeLens(tree: tree)
        let full = ThingsEngine.cut(lens: lens, under: 0, threshold: 1, metric: .bytes)
        XCTAssertEqual(ThingsEngine.cut(lens: lens, under: 0, threshold: 1, metric: .bytes, isCancelled: { false }).items.count, full.items.count)
        let stopped = ThingsEngine.cut(lens: lens, under: 0, threshold: 1, metric: .bytes, isCancelled: { true })
        XCTAssertLessThan(stopped.items.count, full.items.count)
    }

    /// The bisection stops after the first cut when cancelled.
    func testThresholdSearchStopsWhenCancelled() {
        let lens = TreeLens(tree: tree)
        var calls = 0
        _ = ThingsEngine.thresholdForApproximately(items: 48, lens: lens, under: 0, metric: .bytes, isCancelled: { calls += 1; return true })
        XCTAssertLessThan(calls, 100)
        let free = ThingsEngine.thresholdForApproximately(items: 48, lens: lens, under: 0, metric: .bytes)
        XCTAssertEqual(free, ThingsEngine.thresholdForApproximately(items: 48, lens: lens, under: 0, metric: .bytes, isCancelled: { false }))
    }

    /// A cancelled Spectrum or Field is empty, and an uncancelled one matches the default.
    func testSpectrumAndFieldStopWhenCancelled() {
        let lens = TreeLens(tree: tree)
        XCTAssertEqual(SpectrumEngine.compute(lens: lens, under: 0, isCancelled: { true }).totalFiles, 0)
        XCTAssertEqual(SpectrumEngine.compute(lens: lens, under: 0, isCancelled: { false }).totalFiles, SpectrumEngine.compute(lens: lens, under: 0).totalFiles)
        XCTAssertTrue(FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 1000, isCancelled: { true }).nodes.isEmpty)
        let free = FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 1000)
        XCTAssertEqual(FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 1000, isCancelled: { false }).nodes, free.nodes)
    }
}
