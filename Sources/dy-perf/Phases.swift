import DYAdvisor
import DYAnalysis
import DYCore
import DYDecide
import DYRender
import Foundation

/// Which thread the app runs a phase on today.
enum Thread_: String { case background = "[bg]", main = "[main]" }

/// One timed phase: a name, the thread tag and the work to repeat.
struct Phase {
    let name: String
    let thread: Thread_
    let run: () -> Void
    /// When set, one run returns its own time in milliseconds (a worst frame or a total) instead of being timed whole.
    var custom: (() -> Double)?

    /// Creates a phase that is timed as a whole.
    init(name: String, thread: Thread_, run: @escaping () -> Void) {
        self.name = name; self.thread = thread; self.run = run; custom = nil
    }

    /// Creates a phase that reports its own time.
    static func reporting(name: String, thread: Thread_, _ custom: @escaping () -> Double) -> Phase {
        var phase = Phase(name: name, thread: thread) {}
        phase.custom = custom
        return phase
    }

    /// The best time of `repeats` runs, in milliseconds.
    func best(repeats: Int) -> Double {
        guard let custom else { return bestMilliseconds(repeats: repeats, run) }
        return (0..<repeats).map { _ in custom() }.min() ?? 0
    }
}

/// Results of earlier phases that later phases take as input, plus the tree they all share.
final class PerfState {
    let tree: FileTree
    let home = "/Users/demo"
    let lens: TreeLens
    let widest: NodeID
    let rules: Result<[ReclaimRule], RulesError>
    var report: ReclaimReport?
    var resolved: ResolvedDecisions?

    /// Prepares the shared lens and finds the widest folder.
    init(tree: FileTree) {
        self.tree = tree
        lens = TreeLens(tree: tree)
        rules = loadRules(home: "/Users/demo")
        widest = PerfState.widestFolder(of: tree)
    }

    /// The directory with the most direct children.
    static func widestFolder(of tree: FileTree) -> NodeID {
        var best: NodeID = 0
        var bestCount: Int32 = -1
        for index in 0..<tree.count where tree.columns.childCount[index] > bestCount {
            bestCount = tree.columns.childCount[index]
            best = NodeID(index)
        }
        return best
    }
}

/// Loads the repo's rule files for the demo home folder, from $DEEPYELLOW_RULES or `rules/` under the current directory.
func loadRules(home: String) -> Result<[ReclaimRule], RulesError> {
    let override = ProcessInfo.processInfo.environment["DEEPYELLOW_RULES"] ?? ""
    let directory = URL(fileURLWithPath: override.isEmpty ? "rules" : override, isDirectory: true)
    do {
        return .success(try RuleFiles.load(directory: directory, home: home).flatMap(\.rules))
    } catch let error as RulesError {
        return .failure(error)
    } catch {
        return .failure(RulesError(problem: "\(error)"))
    }
}

/// Builds the ordered phase list for `state`. Phases that need an earlier result compute it once beforehand.
func makePhases(_ state: PerfState) -> [Phase] {
    let tree = state.tree, lens = state.lens
    let context = QueryContext(now: SyntheticTree.referenceNow)
    let store = DecisionStore(fileURL: nil)
    state.resolved = store.resolve(tree: tree)
    if case .success(let rules) = state.rules {
        state.report = ReclaimEngine.analyze(lens: lens, home: state.home, rules: rules, isCancelled: { false })
    }
    let tiers = state.report?.nodeTier ?? []
    var phases: [Phase] = [
        Phase(name: "TreeLens.init", thread: .background) { _ = TreeLens(tree: tree) },
        Phase(name: "TreeLens.dominantKinds", thread: .background) { _ = lens.dominantKinds() },
        Phase(name: "IgnoreEngine.evaluate (defaults)", thread: .background) {
            _ = IgnoreEngine.evaluate(IgnoreRuleSet.defaults, tree: tree, home: state.home, isCancelled: { false })
        },
        Phase(name: "DecisionStore.resolve", thread: .background) { _ = DecisionStore(fileURL: nil).resolve(tree: tree) },
    ]
    for (label, text) in [("size>100mb age>1y kind:video", "size>100mb age>1y kind:video"), ("name:cache", "name:cache"), ("empty query", "")] {
        let query = Query.parse(text)
        phases.append(Phase(name: "QueryEngine.matches \(label)", thread: .background) {
            _ = QueryEngine.matches(query, tree: tree, context: context, isCancelled: { false })
        })
    }
    phases += [
        Phase(name: "RemovalPlanner.plan", thread: .background) {
            if let resolved = state.resolved { _ = RemovalPlanner.plan(tree: tree, resolved: resolved, nodeTier: tiers, home: state.home) }
        },
        Phase(name: "ReclaimEngine.analyze", thread: .background) {
            if case .success(let rules) = state.rules { _ = ReclaimEngine.analyze(lens: lens, home: state.home, rules: rules, isCancelled: { false }) }
        },
        Phase(name: "ThingsEngine threshold(48) + cut", thread: .background) {
            let threshold = ThingsEngine.thresholdForApproximately(items: 48, lens: lens, under: 0, metric: .bytes)
            _ = ThingsEngine.cut(lens: lens, under: 0, threshold: threshold, metric: .bytes)
        },
        Phase(name: "SpectrumEngine.compute", thread: .background) { _ = SpectrumEngine.compute(lens: lens, under: 0) },
        Phase(name: "FieldEngine.compute (150000 points)", thread: .background) {
            _ = FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 150_000)
        },
        Phase(name: "TreeLens.visibleChildren (widest folder)", thread: .main) { _ = lens.visibleChildren(of: state.widest, metric: .bytes) },
        Phase(name: "RingsLayout.arcs (root)", thread: .main) { _ = RingsLayout.arcs(lens: lens, metric: .bytes, root: 0) },
        Phase(name: "TileColoring.approximateDominantKinds", thread: .main) { _ = TileColoring.approximateDominantKinds(tree) },
    ]
    let dominant = TileColoring.approximateDominantKinds(tree)
    phases.append(Phase(name: "MapLayout.init + root layout (aspect 1.6)", thread: .main) { mapFrame(lens: lens, aspect: 1.6, dominant: dominant) })
    phases.append(Phase(name: "MapLayout.init + root layout, resize (aspect 1.2)", thread: .main) { mapFrame(lens: lens, aspect: 1.2, dominant: dominant) })
    phases += renderPhases(state, dominant: dominant)
    return phases
}

/// The map and rings drawing phases, all on the main thread. `dominant` is the per-directory kind list a model would hold.
func renderPhases(_ state: PerfState, dominant: [UInt8]) -> [Phase] {
    let tree = state.tree
    let ageStyle = NodeStyle(colorMode: .age, now: SyntheticTree.referenceNow)
    let ringsKinds = DominantKindCache()
    _ = ringsKinds.kinds(for: tree)
    return [
        Phase(name: "Map scene build 1600x1000, overview", thread: .main) { RenderPhases.coldScene(state, dominant: dominant, zoomed: false) },
        Phase(name: "Map scene build 1600x1000, widest folder", thread: .main) { RenderPhases.coldScene(state, dominant: dominant, zoomed: true) },
        Phase.reporting(name: "Map resize, 30 frames total", thread: .main) {
            RenderPhases.sweepFrameTimes(state, dominant: dominant).reduce(0, +)
        },
        Phase.reporting(name: "Map resize, worst frame of 30", thread: .main) {
            RenderPhases.sweepFrameTimes(state, dominant: dominant).max() ?? 0
        },
        Phase(name: "Rings colour prep per frame", thread: .main) { _ = ringsKinds.coloring(tree: tree, style: ageStyle) },
        Phase.reporting(name: "Map hover change", thread: .main) { RenderPhases.hoverChangeMs(state, dominant: dominant) },
    ]
}

/// Creates a map layout at `aspect` and lays out the root's first container, the part of a frame that needs no `SceneInput`.
func mapFrame(lens: TreeLens, aspect: Double, dominant: [UInt8]) {
    let layout = MapLayout(lens: lens, metric: .bytes, worldAspect: aspect, dominantKind: dominant)
    _ = layout.layout(parent: 0, start: 0, in: layout.worldRect)
}
