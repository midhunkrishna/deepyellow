import DYCore
import DYAdvisor
import Foundation

guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else { exit(2) }

var tree: FileTree!
let buildMs = milliseconds { tree = ScaleTree.make(ScaleTreeShape(files: options.files, seed: options.seed)) }
let residentAfterBuild = residentBytes()
let state = PerfState(tree: tree)
let rows = makePhases(state).map { phase in
    PhaseResult(name: phase.name, thread: phase.thread.rawValue, milliseconds: bestMilliseconds(repeats: options.repeats, phase.run))
}
var notMeasured = ["MapSceneBuilder.build (SceneInput initializer is internal)"]
if case .failure(let error) = state.rules { notMeasured.append("ReclaimEngine.analyze, RemovalPlanner tiers (rules failed to load: \(error))") }
let summary = Summary(
    files: options.files, nodes: tree.count, buildSeconds: buildMs / 1000,
    bytesPerNode: Double(residentAfterBuild) / Double(max(tree.count, 1)),
    peakResidentBytes: peakResidentBytes(), repeats: options.repeats, phases: rows, notMeasured: notMeasured)
print(options.json ? summary.json() : summary.text())
