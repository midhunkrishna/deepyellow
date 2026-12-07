import DYAnalysis
import DYCore
import DYDecide
import Foundation

/// The last result of each lens pipeline stage, with the inputs it was built from.
///
/// One entry per stage. A stage reads its entry, reuses it when its own inputs are unchanged and otherwise computes a new one
/// and replaces the entry. Safe to share between the main actor and background builds.
final class StageCache: @unchecked Sendable {
    /// The ignore stage: depends on the tree's structure and names, the rules and the home folder.
    struct IgnoreEntry {
        var tree: FileTree
        var rulesRevision: Int
        var home: String
        var result: IgnoreResult
    }

    /// The decisions stage: depends on the tree and the decision store's version.
    private struct ResolveEntry {
        var tree: FileTree
        var version: Int
        var resolved: ResolvedDecisions
    }

    /// The lens without the query: depends on the tree, the rules and the paths moved to the Trash.
    struct BaseEntry {
        var tree: FileTree
        var rulesRevision: Int
        var trashed: Set<String>
        var lens: TreeLens
        var removed: [Bool]?
    }

    /// What the query pass reads.
    struct QueryKey {
        var base: TreeLens
        var query: Query
        var version: Int
        var tiers: [UInt8]
        var now: Int32
        var sqlNodes: [NodeID]?

        /// Whether `other` would give the same lens.
        func matches(_ other: QueryKey) -> Bool {
            base === other.base && version == other.version && now == other.now && query == other.query
                && tiers == other.tiers && sqlNodes == other.sqlNodes
        }
    }

    private struct PlanEntry {
        var base: TreeLens
        var version: Int
        var tiers: [UInt8]
        var home: String
        var plan: RemovalPlan
    }

    private struct MarkedEntry {
        var lens: TreeLens
        var version: Int
        var counts: [UInt32]
    }

    private struct DominantEntry {
        var lens: TreeLens
        var kinds: [UInt8]
    }

    private let lock = NSLock()
    private var ignore: IgnoreEntry?
    private var resolve: ResolveEntry?
    private var base: BaseEntry?
    private var query: (key: QueryKey, lens: TreeLens)?
    private var plan: PlanEntry?
    private var marked: MarkedEntry?
    private var dominant: DominantEntry?
    private var runs: [String: Int] = [:]

    /// How many times each stage actually computed (not reused) since this cache was created. For tests.
    var computeCounts: [String: Int] { lock.withLock { runs } }

    /// Counts one computation of `stage`. Caller holds no lock.
    private func record(_ stage: String) { lock.withLock { runs[stage, default: 0] += 1 } }

    /// The held ignore entry.
    var ignoreEntry: IgnoreEntry? { lock.withLock { ignore } }

    /// Replaces the ignore entry. `carried` is true when the result came from a tree of the same structure instead of a new evaluation.
    func setIgnore(_ entry: IgnoreEntry, carried: Bool) {
        lock.withLock {
            runs[carried ? "ignoreCarried" : "ignore", default: 0] += 1
            ignore = entry
        }
    }

    /// The decisions for `tree`, from the entry when the tree and the store version match, else from `compute`.
    func resolved(tree: FileTree, version: Int, compute: () -> ResolvedDecisions) -> ResolvedDecisions {
        if let held = lock.withLock({ resolve }), held.tree === tree, held.version == version { return held.resolved }
        let value = compute()
        record("resolve")
        lock.withLock { resolve = ResolveEntry(tree: tree, version: version, resolved: value) }
        return value
    }

    /// The lens without the query, from the entry when tree, rules and Trash state match, else from `compute`.
    func base(tree: FileTree, rulesRevision: Int, trashed: Set<String>, compute: () -> (TreeLens, [Bool]?)) -> BaseEntry {
        if let held = lock.withLock({ base }), held.tree === tree, held.rulesRevision == rulesRevision, held.trashed == trashed { return held }
        let (lens, removed) = compute()
        record("base")
        let entry = BaseEntry(tree: tree, rulesRevision: rulesRevision, trashed: trashed, lens: lens, removed: removed)
        lock.withLock { base = entry }
        return entry
    }

    /// The query lens built for `key`, if the entry holds it.
    func queryLens(for key: QueryKey) -> TreeLens? {
        lock.withLock {
            guard let held = query, held.key.matches(key) else { return nil }
            return held.lens
        }
    }

    /// Replaces the query entry.
    func setQueryLens(_ lens: TreeLens, for key: QueryKey) {
        lock.withLock {
            runs["query", default: 0] += 1
            query = (key, lens)
        }
    }

    /// The removal plan, from the entry when the base lens, decisions and tiers match, else from `compute`.
    func plan(base lens: TreeLens, version: Int, tiers: [UInt8], home: String, compute: () -> RemovalPlan) -> RemovalPlan {
        if let held = lock.withLock({ plan }), held.base === lens, held.version == version, held.home == home, held.tiers == tiers { return held.plan }
        let value = compute()
        record("plan")
        lock.withLock { plan = PlanEntry(base: lens, version: version, tiers: tiers, home: home, plan: value) }
        return value
    }

    /// The marked-file counts for `lens`, from the entry when lens and decisions match, else from `compute`.
    func markedFiles(of lens: TreeLens, version: Int, compute: () -> [UInt32]) -> [UInt32] {
        if let held = lock.withLock({ marked }), held.lens === lens, held.version == version { return held.counts }
        let value = compute()
        record("marked")
        lock.withLock { marked = MarkedEntry(lens: lens, version: version, counts: value) }
        return value
    }

    /// The dominant kind of every directory under `lens`, from the entry when it is for this lens.
    func dominantKinds(of lens: TreeLens) -> [UInt8] {
        if let held = lock.withLock({ dominant }), held.lens === lens { return held.kinds }
        let value = lens.dominantKinds()
        record("dominant")
        lock.withLock { dominant = DominantEntry(lens: lens, kinds: value) }
        return value
    }

    /// Forgets every entry, so the next build starts from nothing.
    func removeAll() {
        lock.withLock {
            ignore = nil; resolve = nil; base = nil; query = nil; plan = nil; marked = nil; dominant = nil
        }
    }
}
