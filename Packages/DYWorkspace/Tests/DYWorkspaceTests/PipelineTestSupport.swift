import DYAdvisor
import DYAnalysis
import DYCore
import DYDecide
import DYScan
import Foundation
import XCTest
@testable import DYWorkspace

/// The home folder the test environments use.
let pipelineTestHome = "/Users/demo"

/// The repo's `rules/` folder, found from this file.
var pipelineRepoRules: URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url.appendingPathComponent("rules", isDirectory: true)
}

/// The repo's reclaim rules as a rules source for `WorkspaceEnvironment.reclaimRules`.
func repoReclaimRules() -> @Sendable () -> Result<[ReclaimRule], RulesError> {
    let loaded = Result { try RuleFiles.load(directory: pipelineRepoRules, home: pipelineTestHome).flatMap(\.rules) }
    return { loaded.mapError { RulesError(problem: "\($0)") } }
}

/// An environment on a small synthetic tree whose post-scan chain uses the given rules.
func pipelineEnvironment(_ test: XCTestCase, tree: FileTree, rules: @escaping @Sendable () -> Result<[ReclaimRule], RulesError>) -> WorkspaceEnvironment {
    var environment = plainEnvironment(directory: makeTempDirectory(test), scan: finishedScan(tree))
    environment.savesScanCache = false
    environment.reclaimRules = rules
    return environment
}

/// The pipeline input for a tree, with a stage cache.
func pipelineInput(_ tree: FileTree, query: String = "", rules: IgnoreRuleSet = .defaults, nodeTier: [UInt8]? = nil,
                   store: DecisionStore = DecisionStore(fileURL: nil), cache: StageCache) -> LensInput {
    LensInput(tree: tree, rules: rules, rulesRevision: 0, home: pipelineTestHome, query: Query.parse(query), store: store, nodeTier: nodeTier,
              trashed: [], now: SyntheticTree.referenceNow, wantsDominantKinds: true, cachedIgnore: nil, sqlNodes: nil, stages: cache)
}

/// A flag that one thread sets and another waits on, so a test can hold a background stage still.
final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false

    /// Lets every waiter through.
    func release() { lock.withLock { open = true } }

    /// Blocks the calling thread until the gate is released, or for five seconds at most.
    func wait() {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !lock.withLock({ open }) { Thread.sleep(forTimeInterval: 0.001) }
    }
}
