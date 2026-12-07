import DYCore
import DYAdvisor
import Foundation

guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else { exit(2) }

var tree: FileTree!
let buildMs = milliseconds { tree = ScaleTree.make(ScaleTreeShape(files: options.files, seed: options.seed)) }
let residentAfterBuild = residentBytes()
let state = PerfState(tree: tree)
let only = ProcessInfo.processInfo.environment["DY_PERF_ONLY"] ?? ""
let rows = makePhases(state).filter { only.isEmpty || $0.name.contains(only) || $0.thread.rawValue == only }.map { phase in
    PhaseResult(name: phase.name, thread: phase.thread.rawValue, milliseconds: phase.best(repeats: options.repeats))
}
var notMeasured = ["GPU draw calls (no Metal device in a command-line run)"]
if case .failure(let error) = state.rules { notMeasured.append("ReclaimEngine.analyze, RemovalPlanner tiers (rules failed to load: \(error))") }
let summary = Summary(
    files: options.files, nodes: tree.count, buildSeconds: buildMs / 1000,
    bytesPerNode: Double(residentAfterBuild) / Double(max(tree.count, 1)),
    peakResidentBytes: peakResidentBytes(), repeats: options.repeats, phases: rows, notMeasured: notMeasured)
print(options.json ? summary.json() : summary.text())
