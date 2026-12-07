import XCTest
import DYCore
@testable import DYDecide

/// The resolver as it was before the single-pass rewrite, kept as the oracle for `ResolverOracleTests`.
enum OldDecisionResolver {
    /// The original resolve, unchanged.
    static func resolve(entries: [String: DecisionEntry], tree: FileTree) -> ResolvedDecisions {
        let count = tree.count
        var explicit = [UInt8](repeating: 0, count: count)
        var stale: [String] = []
        for (path, entry) in entries {
            guard let node = tree.find(path: path) else { continue }
            if Fingerprint(tree: tree, node: node) != entry.fingerprint {
                stale.append(path)
                if entry.decision == .remove { continue }
            }
            explicit[Int(node)] = entry.decision.rawValue
        }
        var effective = explicit
        for index in 1..<max(1, tree.count) where effective[index] == 0 {
            effective[index] = effective[Int(tree.columns.parent[index])]
        }
        var partial = [Bool](repeating: false, count: tree.count)
        let remove = Decision.remove.rawValue
        for index in stride(from: tree.count - 1, to: 0, by: -1) {
            let parent = Int(tree.columns.parent[index])
            guard effective[parent] == remove else { continue }
            if effective[index] != remove || partial[index] { partial[parent] = true }
        }
        var resolved = ResolvedDecisions(effective: effective, partial: partial, stalePaths: stale.sorted())
        resolved.removeBytes = bytes(under: .remove, effective: effective, tree: tree)
        resolved.keepBytes = bytes(under: .keep, effective: effective, tree: tree)
        var roots = 0
        for index in 0..<tree.count where effective[index] == remove && !partial[index] {
            if index == 0 { roots += 1; continue }
            let parent = Int(tree.columns.parent[index])
            if effective[parent] != remove || partial[parent] { roots += 1 }
        }
        resolved.removeRoots = roots
        var undecided = 0
        for index in 0..<tree.count where effective[index] == 0 && !tree.isDirectory(NodeID(index)) { undecided += 1 }
        resolved.undecided = undecided
        return resolved
    }

    /// The original bytes-under-a-decision total.
    static func bytes(under decision: Decision, effective: [UInt8], tree: FileTree) -> UInt64 {
        var childTotal = [UInt64](repeating: 0, count: tree.count)
        for index in 1..<max(1, tree.count) {
            childTotal[Int(tree.columns.parent[index])] &+= tree.allocated(NodeID(index))
        }
        var accumulated = [UInt64](repeating: 0, count: tree.count)
        for index in stride(from: tree.count - 1, through: 0, by: -1) {
            if effective[index] == decision.rawValue {
                let total = tree.allocated(NodeID(index))
                accumulated[index] &+= total > childTotal[index] ? total - childTotal[index] : 0
            }
            if index > 0 { accumulated[Int(tree.columns.parent[index])] &+= accumulated[index] }
        }
        return tree.count == 0 ? 0 : accumulated[0]
    }
}

/// Small deterministic generator, so a failing seed can be replayed.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    /// Next value of a splitmix64 sequence.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class ResolverOracleTests: XCTestCase {
    /// Random verdicts over random nodes, some stale, some on paths that are gone, some on the root.
    private func randomEntries(tree: FileTree, marks: Int, seed: UInt64) -> [String: DecisionEntry] {
        var rng = SeededGenerator(state: seed)
        let decisions: [Decision] = [.keep, .remove, .later, .remove, .none]
        var entries: [String: DecisionEntry] = [:]
        for _ in 0..<marks {
            let node = NodeID(Int.random(in: 0..<tree.count, using: &rng))
            var fingerprint = Fingerprint(tree: tree, node: node)
            if Int.random(in: 0..<8, using: &rng) == 0 { fingerprint.modified &+= 1 }
            entries[tree.path(node)] = DecisionEntry(decision: decisions.randomElement(using: &rng)!, fingerprint: fingerprint)
        }
        for index in 0..<(marks / 10 + 1) {
            entries["/gone/\(index)/file"] = DecisionEntry(decision: .remove, fingerprint: Fingerprint(size: 1, modified: 1, inode: 1))
        }
        return entries
    }

    /// Asserts every field of two resolutions matches.
    private func assertSame(_ new: ResolvedDecisions, _ old: ResolvedDecisions, _ note: String) {
        XCTAssertEqual(new.effective, old.effective, note)
        XCTAssertEqual(new.partial, old.partial, note)
        XCTAssertEqual(new.stalePaths, old.stalePaths, note)
        XCTAssertEqual(new.removeBytes, old.removeBytes, note)
        XCTAssertEqual(new.keepBytes, old.keepBytes, note)
        XCTAssertEqual(new.removeRoots, old.removeRoots, note)
        XCTAssertEqual(new.undecided, old.undecided, note)
    }

    func testNewResolverMatchesOldOnRandomMarks() {
        let trees = [SyntheticTree.make(scale: 4), ScaleTree.make(ScaleTreeShape(files: 60_000))]
        for (treeIndex, tree) in trees.enumerated() {
            for (seed, marks) in [(1, 0), (2, 1), (3, 40), (4, 500), (5, 5_000), (6, 5_000)] {
                let entries = randomEntries(tree: tree, marks: marks, seed: UInt64(seed))
                assertSame(DecisionResolver.resolve(entries: entries, tree: tree),
                           OldDecisionResolver.resolve(entries: entries, tree: tree), "tree \(treeIndex) seed \(seed) marks \(marks)")
            }
        }
    }

    func testNewResolverMatchesOldOnTinyAndEmptyStores() {
        let tree = makeTree([("/a/b/c.txt", file(10)), ("/a/d.txt", file(20))])
        var entries: [String: DecisionEntry] = [:]
        assertSame(DecisionResolver.resolve(entries: entries, tree: tree), OldDecisionResolver.resolve(entries: entries, tree: tree), "empty")
        for path in ["/", "/a", "/a/b", "/a/b/c.txt"] {
            for decision in [Decision.keep, .remove, .later] {
                entries = [path: DecisionEntry(decision: decision, fingerprint: Fingerprint(tree: tree, node: tree.find(path: path)!))]
                assertSame(DecisionResolver.resolve(entries: entries, tree: tree), OldDecisionResolver.resolve(entries: entries, tree: tree), "\(path) \(decision)")
            }
        }
    }

    /// Release-only budget from the contract: 10,000 marks on a large tree.
    func testTenThousandMarksBudget() throws {
        #if DEBUG
        throw XCTSkip("Budgets are measured in release builds")
        #else
        let tree = ScaleTree.make(ScaleTreeShape(files: 5_000_000))
        func best(_ entries: [String: DecisionEntry]) -> Double {
            var best = Double.infinity
            for _ in 0..<3 {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = DecisionResolver.resolve(entries: entries, tree: tree)
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            return best
        }
        let empty = best([:])
        let marked = best(randomEntries(tree: tree, marks: 10_000, seed: 9))
        print("PERF decisions nodes=\(tree.count) empty_ms=\(empty) marks10000_ms=\(marked)")
        XCTAssertLessThan(empty, 40)
        XCTAssertLessThan(marked, 100, "contract target is 60 ms on an idle machine")
        #endif
    }
}
