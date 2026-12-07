import DYAnalysis
import DYCore
import DYDecide
import Foundation

/// A previous ignore evaluation, reused while the tree and the rules are unchanged.
struct CachedIgnore: @unchecked Sendable {
    var tree: FileTree
    var rulesRevision: Int
    var result: IgnoreResult
}

/// Everything a lens recomputation reads, captured on the main actor so the work can run anywhere.
struct LensInput: @unchecked Sendable {
    var tree: FileTree
    var rules: IgnoreRuleSet
    var rulesRevision: Int
    var home: String
    var query: Query
    var store: DecisionStore
    /// `SafetyTier` per node, or nil before the reclaim report exists.
    var nodeTier: [UInt8]?
    var trashed: Set<String>
    var now: Int32
    var wantsDominantKinds: Bool
    var cachedIgnore: CachedIgnore?
    /// The nodes a SQL result names, or nil when no result is narrowing the views.
    var sqlNodes: [NodeID]? = nil
    /// Where each stage keeps its last result so the next build can reuse it. Nil builds every stage afresh.
    var stages: StageCache? = nil
}

/// The outputs of one recomputation, published together or not at all.
struct LensBundle: @unchecked Sendable {
    var tree: FileTree
    var ignore: IgnoreResult
    var rulesRevision: Int
    var resolved: ResolvedDecisions
    /// Rules and Trash applied, no query.
    var baseLens: TreeLens
    /// Rules, Trash and query applied.
    var lens: TreeLens
    var dominantKinds: [UInt8]
    /// Per node, how many visible files at or under it have a mark.
    var markedFiles: [UInt32]
    var plan: RemovalPlan
    /// Topmost nodes of the SQL set, for the filter summary.
}

/// Computes a lens bundle: ignore rules, decisions, query, Trash state and the removal plan.
///
/// Each stage depends only on what it reads, and `StageCache` keeps one result per stage, so a rebuild repeats only the stages
/// whose inputs changed: typing a query repeats the query pass, a Trash change repeats the lens and the plan, a new reclaim
/// report repeats the plan, and a tree with the same structure (sizes or kinds replaced) keeps the ignore result.
enum LensPipeline {
    /// Builds a bundle, or returns nil if `isCancelled` becomes true. Linear in the size of the tree for each stage that runs.
    static func build(_ input: LensInput, isCancelled: () -> Bool) -> LensBundle? {
        let tree = input.tree
        let cache = input.stages ?? StageCache()
        guard let ignore = ignoreStage(input, cache: cache, isCancelled: isCancelled) else { return nil }
        if isCancelled() { return nil }
        let version = input.store.version
        let resolved = cache.resolved(tree: tree, version: version) { input.store.resolve(tree: tree) }
        if isCancelled() { return nil }
        let base = cache.base(tree: tree, rulesRevision: input.rulesRevision, trashed: input.trashed) {
            let removed = removedMask(input.trashed, tree: tree)
            return (TreeLens(tree: tree, hidden: ignore.hidden, matches: nil, removed: removed), removed)
        }
        if isCancelled() { return nil }
        let tiers = padded(input.nodeTier, count: tree.count)
        guard let lens = queryStage(input, base: base, ignore: ignore, resolved: resolved, version: version, tiers: tiers, cache: cache,
                                    isCancelled: isCancelled) else { return nil }
        if isCancelled() { return nil }
        let dominant = input.wantsDominantKinds ? cache.dominantKinds(of: lens) : []
        let plan = cache.plan(base: base.lens, version: version, tiers: tiers, home: input.home) {
            livePlan(tree: tree, resolved: resolved, nodeTier: tiers, home: input.home, lens: base.lens)
        }
        let marked = cache.markedFiles(of: lens, version: version) { markedFiles(lens: lens, effective: resolved.effective) }
        return LensBundle(tree: tree, ignore: ignore, rulesRevision: input.rulesRevision, resolved: resolved, baseLens: base.lens,
                          lens: lens, dominantKinds: dominant, markedFiles: marked, plan: plan)
    }

    /// The ignore result for the input: the cached one, one carried over from a tree of identical structure, or a fresh evaluation.
    ///
    /// Returns nil when cancelled.
    static func ignoreStage(_ input: LensInput, cache: StageCache, isCancelled: () -> Bool) -> IgnoreResult? {
        let tree = input.tree
        if let legacy = input.cachedIgnore, legacy.tree === tree, legacy.rulesRevision == input.rulesRevision { return legacy.result }
        if let held = cache.ignoreEntry, held.rulesRevision == input.rulesRevision, held.home == input.home {
            if held.tree === tree { return held.result }
            if canCarry(held.result, from: held.tree, to: tree) {
                cache.setIgnore(StageCache.IgnoreEntry(tree: tree, rulesRevision: held.rulesRevision, home: held.home, result: held.result), carried: true)
                return held.result
            }
        }
        guard let evaluated = IgnoreEngine.evaluate(input.rules, tree: tree, home: input.home, isCancelled: isCancelled) else { return nil }
        cache.setIgnore(StageCache.IgnoreEntry(tree: tree, rulesRevision: input.rulesRevision, home: input.home, result: evaluated), carried: false)
        return evaluated
    }

    /// Whether `result`, computed for `old`, is exactly what the engine would compute for `new`.
    ///
    /// True when both trees have the same structure and names (so the same nodes match the same rules) and no topmost hidden node
    /// changed its bytes or file count (the figures the per-rule totals add up).
    static func canCarry(_ result: IgnoreResult, from old: FileTree, to new: FileTree) -> Bool {
        guard old.count == new.count, old.count == result.hidden.count else { return false }
        let (a, b) = (old.columns, new.columns)
        guard a.parent == b.parent, a.childCount == b.childCount, a.firstChild == b.firstChild, a.flags == b.flags,
              a.nameOffset == b.nameOffset, a.nameLength == b.nameLength, a.nameBytes == b.nameBytes else { return false }
        if a.allocated == b.allocated, a.fileCount == b.fileCount { return true }
        for index in 1..<max(old.count, 1) where result.hidden[index] && !result.hidden[Int(a.parent[index])] {
            if a.allocated[index] != b.allocated[index] || a.fileCount[index] != b.fileCount[index] { return false }
        }
        return true
    }

    /// The lens with the query and the SQL set applied. It is `base.lens` itself when neither narrows the views.
    ///
    /// Returns nil when cancelled.
    static func queryStage(_ input: LensInput, base: StageCache.BaseEntry, ignore: IgnoreResult, resolved: ResolvedDecisions, version: Int,
                           tiers: [UInt8], cache: StageCache, isCancelled: () -> Bool) -> TreeLens? {
        let narrowing = !input.query.isEmpty || input.sqlNodes != nil
        guard narrowing else { return base.lens }
        let key = StageCache.QueryKey(base: base.lens, query: input.query, version: version, tiers: input.query.isEmpty ? [] : tiers,
                                      now: input.query.isEmpty ? 0 : input.now, sqlNodes: input.sqlNodes)
        if let lens = cache.queryLens(for: key) { return lens }
        let tree = input.tree
        var matches: [Bool]?
        if !input.query.isEmpty {
            let context = QueryContext(decisions: resolved.effective, safety: tiers, now: input.now)
            guard let found = QueryEngine.matches(input.query, tree: tree, context: context, isCancelled: isCancelled) else { return nil }
            matches = found
        }
        if let nodes = input.sqlNodes {
            let mask = sqlMask(nodes, tree: tree)
            matches = matches.map { query in zip(query, mask).map { $0 && $1 } } ?? mask
        }
        let lens = TreeLens(tree: tree, hidden: ignore.hidden, matches: matches, removed: base.removed)
        cache.setQueryLens(lens, for: key)
        return lens
    }

    /// Counts, per node, the visible files at or under it that have any mark. One pass from the leaves up.
    static func markedFiles(lens: TreeLens, effective: [UInt8]) -> [UInt32] {
        let tree = lens.tree
        var counts = [UInt32](repeating: 0, count: tree.count)
        guard effective.count == tree.count else { return counts }
        for index in stride(from: tree.count - 1, through: 0, by: -1) {
            if effective[index] != 0, lens.included[index], !tree.isDirectory(NodeID(index)) { counts[index] += 1 }
            if index > 0 { counts[Int(tree.columns.parent[index])] &+= counts[index] }
        }
        return counts
    }

    /// A per-node mask that is true for `nodes` and everything beneath them, with the number of topmost nodes.
    ///
    /// One pass in breadth-first order: a parent is final before its children are visited. Ids outside the tree are ignored.
    static func sqlMask(_ nodes: [NodeID], tree: FileTree) -> [Bool] {
        let count = tree.count
        var mask = [Bool](repeating: false, count: count)
        for node in nodes where node >= 0 && Int(node) < count { mask[Int(node)] = true }
        let parent = tree.columns.parent
        for index in 1..<max(count, 1) where mask[Int(parent[index])] { mask[index] = true }
        return mask
    }

    /// A per-node mask of the paths already moved to the Trash, or nil when there are none.
    static func removedMask(_ trashed: Set<String>, tree: FileTree) -> [Bool]? {
        guard !trashed.isEmpty else { return nil }
        var mask = [Bool](repeating: false, count: tree.count)
        for path in trashed { if let node = tree.find(path: path) { mask[Int(node)] = true } }
        return mask
    }

    /// `tiers` with exactly `count` elements, padding with "no advice".
    static func padded(_ tiers: [UInt8]?, count: Int) -> [UInt8] {
        guard let tiers, tiers.count == count else { return [UInt8](repeating: 0, count: count) }
        return tiers
    }

    /// The removal plan, minus anything already in the Trash or hidden from the views.
    static func livePlan(tree: FileTree, resolved: ResolvedDecisions, nodeTier: [UInt8], home: String, lens: TreeLens) -> RemovalPlan {
        let plan = RemovalPlanner.plan(tree: tree, resolved: resolved, nodeTier: nodeTier, home: home)
        let kept = plan.items.filter { lens.included[Int($0.node)] }
        guard kept.count != plan.items.count else { return plan }
        return RemovalPlan(items: kept, protected: plan.protected, blocked: plan.blocked)
    }
}
