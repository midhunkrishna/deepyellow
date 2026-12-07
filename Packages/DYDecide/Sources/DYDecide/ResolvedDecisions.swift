import Foundation
import DYCore

/// The decisions that apply to one tree, with inheritance resolved and totals computed.
public struct ResolvedDecisions: Sendable {
    /// `Decision` raw value per node, after inheritance. Empty or `tree.count` elements.
    public var effective: [UInt8]
    /// True for a remove-marked directory that holds a keep or later descendant. Such a directory is split, never trashed.
    public var partial: [Bool]
    /// Paths whose recorded fingerprint no longer matches the tree. A stale remove is not applied.
    public var stalePaths: [String]
    /// Bytes that sit under remove, minus whatever a deeper keep or later protects.
    public var removeBytes: UInt64
    /// Bytes that sit under keep, minus whatever a deeper remove or later takes back.
    public var keepBytes: UInt64
    /// Number of separate things a plan would move, before safety guards.
    public var removeRoots: Int
    /// Number of files with no decision either way.
    public var undecided: Int

    /// Creates a resolution. Used by `DecisionStore` and by tests that need an arbitrary input.
    public init(effective: [UInt8] = [], partial: [Bool] = [], stalePaths: [String] = [], removeBytes: UInt64 = 0,
                keepBytes: UInt64 = 0, removeRoots: Int = 0, undecided: Int = 0) {
        self.effective = effective
        self.partial = partial
        self.stalePaths = stalePaths
        self.removeBytes = removeBytes
        self.keepBytes = keepBytes
        self.removeRoots = removeRoots
        self.undecided = undecided
    }
}

/// One stored verdict: what the user chose, and what the node looked like at that moment.
struct DecisionEntry: Codable, Equatable {
    var decision: Decision
    var fingerprint: Fingerprint
}

/// Turns stored verdicts into per-node effective decisions for a particular tree.
enum DecisionResolver {
    /// Resolves `entries` against `tree`. Entries whose path isn't in the tree are ignored, not stale.
    ///
    /// A stale remove is dropped, so it can't take anything out. A stale keep or later is still honoured, because
    /// ignoring a protective verdict could let a file be removed that the user wanted kept.
    static func resolve(entries: [String: DecisionEntry], tree: FileTree) -> ResolvedDecisions {
        let count = tree.count
        var effective = [UInt8](repeating: 0, count: count)
        var stale: [String] = []
        var hasMarks = false
        for (path, node) in EntryLocator.locate(paths: Array(entries.keys), in: tree) {
            guard let entry = entries[path] else { continue }
            if Fingerprint(tree: tree, node: node) != entry.fingerprint {
                stale.append(path)
                if entry.decision == .remove { continue }
            }
            effective[Int(node)] = entry.decision.rawValue
            if entry.decision != .none { hasMarks = true }
        }
        var resolved = ResolvedDecisions(stalePaths: stale.sorted())
        guard hasMarks else {
            resolved.effective = effective
            resolved.partial = [Bool](repeating: false, count: count)
            resolved.undecided = countFiles(tree: tree)
            return resolved
        }
        let (childTotal, undecided) = inheritAndSumChildren(&effective, tree: tree)
        let partial = markPartial(effective, tree: tree)
        resolved.effective = effective
        resolved.partial = partial
        resolved.undecided = undecided
        (resolved.removeBytes, resolved.keepBytes, resolved.removeRoots) =
            totalsAndRoots(effective: effective, partial: partial, childTotal: childTotal, tree: tree)
        return resolved
    }

    /// Pushes each explicit verdict down to descendants that have none. The deepest explicit verdict wins.
    static func inherit(_ explicit: [UInt8], tree: FileTree) -> [UInt8] {
        var effective = explicit
        for index in 1..<max(1, tree.count) where effective[index] == 0 {
            effective[index] = effective[Int(tree.columns.parent[index])]
        }
        return effective
    }

    /// Number of non-directory nodes. Used when nothing is marked, so every file is undecided.
    static func countFiles(tree: FileTree) -> Int {
        var files = 0
        let flags = tree.columns.flags
        let directory = NodeFlags.directory.rawValue
        flags.withUnsafeBufferPointer { buffer in
            for flag in buffer where flag & directory == 0 { files += 1 }
        }
        return files
    }

    /// One ascending pass. Pushes each explicit verdict (already in `effective`) down to descendants that have none, the
    /// deepest winning, counts undecided files, and sums the sizes of children under every keep or remove parent.
    ///
    /// Children sums are kept only for parents with a keep or remove verdict, so the returned array's other pages stay untouched.
    static func inheritAndSumChildren(_ effective: inout [UInt8], tree: FileTree) -> (childTotal: [UInt64], undecided: Int) {
        let count = tree.count
        var childTotal = [UInt64](repeating: 0, count: count)
        var undecided = 0
        let directory = NodeFlags.directory.rawValue
        let remove = Decision.remove.rawValue
        let keep = Decision.keep.rawValue
        tree.columns.parent.withUnsafeBufferPointer { parent in
            tree.columns.allocated.withUnsafeBufferPointer { allocated in
                tree.columns.flags.withUnsafeBufferPointer { flags in
                    effective.withUnsafeMutableBufferPointer { eff in
                        childTotal.withUnsafeMutableBufferPointer { sums in
                            if count > 0, eff[0] == 0, flags[0] & directory == 0 { undecided += 1 }
                            for index in stride(from: 1, to: count, by: 1) {
                                let up = Int(parent[index])
                                let above = eff[up]
                                if eff[index] == 0 { eff[index] = above }
                                if above == remove || above == keep { sums[up] &+= allocated[index] }
                                if eff[index] == 0, flags[index] & directory == 0 { undecided += 1 }
                            }
                        }
                    }
                }
            }
        }
        return (childTotal, undecided)
    }

    /// Flags remove-effective directories that contain anything not removed.
    static func markPartial(_ effective: [UInt8], tree: FileTree) -> [Bool] {
        var partial = [Bool](repeating: false, count: tree.count)
        let remove = Decision.remove.rawValue
        tree.columns.parent.withUnsafeBufferPointer { parent in
            effective.withUnsafeBufferPointer { eff in
                partial.withUnsafeMutableBufferPointer { part in
                    for index in stride(from: tree.count - 1, to: 0, by: -1) {
                        let up = Int(parent[index])
                        guard eff[up] == remove else { continue }
                        if eff[index] != remove || part[index] { part[up] = true }
                    }
                }
            }
        }
        return partial
    }

    /// Bytes under remove and under keep, and the number of separate things a plan would move, in one ascending pass.
    ///
    /// A node's own bytes are what is left after its children (never below zero). Roots are remove-effective, unsplit
    /// nodes whose parent is not itself a whole remove.
    static func totalsAndRoots(effective: [UInt8], partial: [Bool], childTotal: [UInt64],
                               tree: FileTree) -> (removeBytes: UInt64, keepBytes: UInt64, roots: Int) {
        let remove = Decision.remove.rawValue
        let keep = Decision.keep.rawValue
        var removeBytes: UInt64 = 0
        var keepBytes: UInt64 = 0
        var roots = 0
        tree.columns.parent.withUnsafeBufferPointer { parent in
            tree.columns.allocated.withUnsafeBufferPointer { allocated in
                effective.withUnsafeBufferPointer { eff in
                    partial.withUnsafeBufferPointer { part in
                        childTotal.withUnsafeBufferPointer { sums in
                            for index in 0..<tree.count {
                                let verdict = eff[index]
                                guard verdict != 0 else { continue }
                                if verdict == remove || verdict == keep {
                                    let total = allocated[index]
                                    let own = total > sums[index] ? total - sums[index] : 0
                                    if verdict == remove { removeBytes &+= own } else { keepBytes &+= own }
                                }
                                guard verdict == remove, !part[index] else { continue }
                                if index == 0 { roots += 1; continue }
                                let up = Int(parent[index])
                                if eff[up] != remove || part[up] { roots += 1 }
                            }
                        }
                    }
                }
            }
        }
        return (removeBytes, keepBytes, roots)
    }
}
