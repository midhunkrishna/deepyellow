import DYAdvisor
import DYCore
import DYScan
import Foundation
import XCTest
@testable import DYWorkspace

/// The longest the main thread may be blocked, in milliseconds. The stall probe itself reads about 10 ms on an idle machine.
private let budgetMs: Double = 50

/// Measures how long each user action blocks the main thread on a large synthetic tree.
@MainActor
final class MainThreadBudgetTests: XCTestCase {
    /// One measured step: the synchronous cost of the call, the longest main-thread stall, and the time to settle.
    private struct Measurement {
        var syncMs: Double
        var stallMs: Double
        var settleMs: Double
    }

    /// Milliseconds since `start`.
    private func elapsedMs(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    /// Runs `action` on the main actor, waits for `settle()`, and reports the three timings. Prints one line and checks the budget.
    private func measure(_ step: String, _ workspace: Workspace, _ action: () -> Void) async {
        let probe = MainThreadStallProbe()
        probe.start()
        let begin = DispatchTime.now().uptimeNanoseconds
        action()
        let sync = elapsedMs(since: begin)
        await workspace.settle()
        let settle = elapsedMs(since: begin)
        let stall = probe.stop().longestStallMs
        report(step, Measurement(syncMs: sync, stallMs: stall, settleMs: settle))
    }

    /// Prints the step's line and asserts the loose budget.
    private func report(_ step: String, _ m: Measurement) {
        print(String(format: "budget %@ sync=%.1f stall=%.1f settle=%.1f", step, m.syncMs, m.stallMs, m.settleMs))
        XCTAssertLessThan(m.syncMs, budgetMs, "\(step) sync")
        XCTAssertLessThan(m.stallMs, budgetMs, "\(step) stall")
    }

    /// The directory with the most direct children, found by scanning the tree.
    private func widestFolder(_ tree: FileTree) -> NodeID {
        var best: NodeID = 0
        var bestCount = -1
        for index in 0..<tree.count {
            let id = NodeID(index)
            guard tree.isDirectory(id) else { continue }
            let width = tree.children(id).count
            if width > bestCount { best = id; bestCount = width }
        }
        return best
    }

    /// The number of files to build, from `DY_BUDGET_FILES` (default 300,000).
    private func fileCount() -> Int {
        ProcessInfo.processInfo.environment["DY_BUDGET_FILES"].flatMap { Int($0) } ?? 300_000
    }

    /// Runs every step in order and records the baseline.
    func testMainThreadBudgetPerStep() async throws {
        #if DEBUG
        throw XCTSkip("Budgets are measured in release builds")
        #else
        let tree = ScaleTree.make(ScaleTreeShape(files: fileCount()))
        let workspace = Workspace(environment: plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(tree)))
        await measure("open", workspace) { workspace.open(.path("/")) }
        XCTAssertNotNil(workspace.tree)
        await runLensSteps(workspace)
        await runQuerySteps(workspace)
        await runThingsSweep(workspace)
        await runSelectionAndFocus(workspace, tree: tree)
        #endif
    }

    /// Switches to every lens in turn.
    private func runLensSteps(_ workspace: Workspace) async {
        for kind in LensKind.allCases {
            await measure("lens-\(kind.rawValue)", workspace) { workspace.setLens(kind) }
        }
        await measure("lens-map-again", workspace) { workspace.setLens(.map) }
    }

    /// Types the query one character at a time.
    private func runQuerySteps(_ workspace: Workspace) async {
        let text = "size>100mb kind:video"
        for end in text.indices {
            let typed = String(text[...end])
            await measure("query-\(typed.count)", workspace) { workspace.setQuery(typed) }
        }
        await measure("query-clear", workspace) { workspace.setQuery("") }
    }

    /// Sweeps the Things item target from 12 to 1000 in 20 steps.
    private func runThingsSweep(_ workspace: Workspace) async {
        workspace.setLens(.things)
        await workspace.settle()
        for step in 0..<20 {
            let target = 12 + (1000 - 12) * step / 19
            await measure("things-\(target)", workspace) { workspace.setThingsItemTarget(target) }
        }
    }

    /// Selects 5,000 nodes, then focuses the widest folder and returns to the root.
    private func runSelectionAndFocus(_ workspace: Workspace, tree: FileTree) async {
        let nodes = (1..<min(tree.count, 5_001)).map { NodeID($0) }
        await measure("select-5000", workspace) { workspace.select(nodes) }
        let widest = widestFolder(tree)
        await measure("focus-widest", workspace) { workspace.setFocus(widest) }
        await measure("focus-root", workspace) { workspace.setFocus(0) }
    }

    // MARK: - Post-scan chain

    /// The repo's `rules/` folder, found from this file.
    private var repoRules: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("rules", isDirectory: true)
    }

    /// A fake extent reader: one unique extent per path, derived from the path text. It never touches the disk.
    private static let fakeExtents: @Sendable (String) -> [PhysicalExtent]? = { path in
        let hash = path.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return [PhysicalExtent(device: 1, offset: (hash >> 8) << 12, length: 4096)]
    }

    /// An environment whose scan finishes at once and whose post-scan chain (shared blocks, reclaim, ownership, kinds) runs in full.
    ///
    /// The reclaim rules are injected from the repo's `rules/` folder, so no process-wide state is read.
    private func chainEnvironment(tree: FileTree) -> WorkspaceEnvironment {
        var environment = plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(tree))
        environment.extentSource = Self.fakeExtents
        environment.savesScanCache = false
        let loaded = Result { try RuleFiles.load(directory: repoRules, home: environment.homePath).flatMap(\.rules) }
        environment.reclaimRules = { loaded.mapError { RulesError(problem: "\($0)") } }
        return environment
    }

    /// Whether the lens `kind` has something to show for the tree currently on screen.
    private func isReady(_ kind: LensKind, _ workspace: Workspace) -> Bool {
        guard let tree = workspace.tree, workspace.lens?.tree === tree else { return false }
        switch kind {
        case .things: return workspace.things != nil
        case .spectrum: return workspace.spectrum != nil
        case .field: return workspace.field != nil
        case .reclaim: return workspace.reclaimReport != nil
        default: return true
        }
    }

    /// Polls the main actor until `kind` is ready, counting each new lens object seen. Returns the elapsed milliseconds.
    private func waitUntilReady(_ kind: LensKind, _ workspace: Workspace, since start: UInt64, seen: inout Set<ObjectIdentifier>) async -> Double {
        while !isReady(kind, workspace), elapsedMs(since: start) < 600_000 {
            if let lens = workspace.lens { seen.insert(ObjectIdentifier(lens)) }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        if let lens = workspace.lens { seen.insert(ObjectIdentifier(lens)) }
        return elapsedMs(since: start)
    }

    /// Opens the tree without waiting, switches through every lens while the chain runs, then waits for the chain to finish.
    func testLensSwitchDuringPostScanChain() async throws {
        #if DEBUG
        throw XCTSkip("Budgets are measured in release builds")
        #else
        let tree = ScaleTree.make(ScaleTreeShape(files: fileCount()))
        let workspace = Workspace(environment: chainEnvironment(tree: tree))
        var seen = Set<ObjectIdentifier>()
        let begin = DispatchTime.now().uptimeNanoseconds
        workspace.open(.path("/"))
        for kind in LensKind.allCases {
            let probe = MainThreadStallProbe()
            probe.start()
            let stepStart = DispatchTime.now().uptimeNanoseconds
            workspace.setLens(kind)
            let sync = elapsedMs(since: stepStart)
            let ready = await waitUntilReady(kind, workspace, since: stepStart, seen: &seen)
            let stall = probe.stop().longestStallMs
            print(String(format: "chain %@ sync=%.1f stall=%.1f ready=%.1f", kind.rawValue, sync, stall, ready))
            XCTAssertLessThan(sync, budgetMs, "\(kind) sync")
            XCTAssertLessThan(stall, budgetMs, "\(kind) stall")
        }
        await workspace.settle()
        print(String(format: "chain total settle=%.1f", elapsedMs(since: begin)))
        print("chain distinct lens objects seen by 1 ms polling=\(seen.count) (lower bound on republishes)")
        print("chain stages=\(workspace.analysis.map { "\($0.key.rawValue):\($0.value)" }.sorted().joined(separator: " "))")
        #endif
    }
}
