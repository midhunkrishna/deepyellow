import DYCore
import Foundation

/// Matches reclaim rules against a scan and resolves what applies to every node. Advice only: nothing is marked,
/// moved or deleted, and cleanup commands are data for display.
public enum ReclaimEngine {
    /// Every rule in the `rules` folder the app reads (see `RuleFiles.defaultDirectory()`), loaded once.
    /// A failure is kept so callers can report it; there is no fallback list.
    public static let rules: Result<[ReclaimRule], RulesError> = loadRules()

    /// Loads the rules from the default folder, relative to the user's home folder.
    private static func loadRules() -> Result<[ReclaimRule], RulesError> {
        do {
            return .success(try RuleFiles.load(directory: RuleFiles.defaultDirectory(), home: NSHomeDirectory()).flatMap(\.rules))
        } catch let error as RulesError {
            return .failure(error)
        } catch {
            return .failure(RulesError(problem: "\(error)"))
        }
    }

    /// Resolves the governing rule for every node and totals each rule's families.
    ///
    /// A rule applies to the node it matches and everything beneath it. The deepest (most specific) match wins, except
    /// that a `never` ancestor always wins over anything nested in it. SIP-protected nodes (`.restricted`) are `never`.
    /// A node that would start a rule is `never` instead when it is a folder the user cannot write to (`.noWriteAccess`)
    /// or sits directly inside one, because it cannot be moved. A read-only folder that only inherits a rule keeps that
    /// rule. Returns nil if `isCancelled` becomes true.
    public static func analyze(lens: TreeLens, home: String, rules: [ReclaimRule], isCancelled: () -> Bool) -> ReclaimReport? {
        let tree = lens.tree
        let compiled = compilePatterns(rules: rules, home: home)
        guard let own = ownMatches(lens: lens, compiled: compiled, rules: rules, isCancelled: isCancelled) else { return nil }
        let leaves = floatingLeaves(compiled: compiled, ruleCount: rules.count)
        guard let resolved = resolve(tree: tree, rules: rules, leaves: leaves, own: own, isCancelled: isCancelled) else { return nil }
        let families = buildFamilies(lens: lens, rules: rules, resolved: resolved)
        return ReclaimReport(families: families, nodeTier: resolved.tier, nodeRule: resolved.rule, rules: rules)
    }

    /// Compiles every rule's patterns. A rule may list several full paths separated by ` || `.
    private static func compilePatterns(rules: [ReclaimRule], home: String) -> [(Int, CompiledPattern)] {
        rules.enumerated().flatMap { index, rule in
            rule.pattern.components(separatedBy: " || ").compactMap { part in
                CompiledPattern(pattern: part, home: home).map { (index, $0) }
            }
        }
    }

    /// For each rule, the lowercased last segment of its floating pattern, or "" when it has none.
    private static func floatingLeaves(compiled: [(Int, CompiledPattern)], ruleCount: Int) -> [String] {
        var leaves = [String](repeating: "", count: ruleCount)
        for (index, pattern) in compiled where pattern.floating { leaves[index] = pattern.leaf }
        return leaves
    }

    /// For each node, the index of the most specific rule matching that node itself, or -1.
    private static func ownMatches(lens: TreeLens, compiled: [(Int, CompiledPattern)], rules: [ReclaimRule],
                                   isCancelled: () -> Bool) -> [Int32]? {
        let tree = lens.tree
        var best = [Int32](repeating: -1, count: tree.count)
        var bestScore = [Int](repeating: -1, count: tree.count)

        func offer(_ ruleIndex: Int, to node: Int, score: Int) {
            let current = Int(best[node])
            let wins = score > bestScore[node]
                || (score == bestScore[node] && current >= 0 && rules[ruleIndex].tier.rawValue > rules[current].tier.rawValue)
            if wins { best[node] = Int32(ruleIndex); bestScore[node] = score }
        }

        for (index, pattern) in compiled where !pattern.floating {
            if isCancelled() { return nil }
            for node in PatternMatcher.anchoredMatches(pattern, lens: lens) { offer(index, to: Int(node), score: pattern.specificity) }
        }
        let matcher = FloatingMatcher(compiled: compiled)
        guard !matcher.isEmpty else { return best }
        let included = lens.included
        let cancelled: Bool = NameColumns.with(tree) { columns in
            for node in 1..<max(tree.count, 1) {
                if node & 4095 == 0, isCancelled() { return true }
                guard included[node] else { continue }
                matcher.forEachMatch(node: node, columns: columns, tree: tree) { position in
                    offer(matcher.ruleIndex(at: position), to: node, score: matcher.specificity(at: position))
                }
            }
            return false
        }
        return cancelled ? nil : best
    }

    /// Per-node effective tier and rule after inheritance, `never` ancestors and protected nodes are applied.
    private struct Resolved {
        var tier: [UInt8]
        var rule: [Int32]
        /// Whether the node itself started a rule (as opposed to inheriting one).
        var isRoot: [Bool]
    }

    /// Walks parents before children, applying the precedence rules.
    private static func resolve(tree: FileTree, rules: [ReclaimRule], leaves: [String], own: [Int32],
                                isCancelled: () -> Bool) -> Resolved? {
        var result = Resolved(tier: [UInt8](repeating: 0, count: tree.count),
                              rule: [Int32](repeating: -1, count: tree.count),
                              isRoot: [Bool](repeating: false, count: tree.count))
        for index in 0..<tree.count {
            if index & 4095 == 0, isCancelled() { return nil }
            let parent = index == 0 ? -1 : Int(tree.parent(NodeID(index)))
            let inheritedTier = parent >= 0 ? result.tier[parent] : 0
            let inheritedRule = parent >= 0 ? result.rule[parent] : -1
            result.tier[index] = inheritedTier
            result.rule[index] = inheritedRule
            if inheritedTier == SafetyTier.never.rawValue { continue }
            if tree.flags(NodeID(index)).contains(.restricted) {
                result.tier[index] = SafetyTier.never.rawValue
                result.rule[index] = -1
                continue
            }
            let mine = Int(own[index])
            guard mine >= 0 else { continue }
            if inheritedRule >= 0, !leaves[mine].isEmpty, leaves[mine] == leaves[Int(inheritedRule)] { continue }
            let parentReadOnly = parent >= 0 && tree.flags(NodeID(parent)).contains(.noWriteAccess)
            if tree.flags(NodeID(index)).contains(.noWriteAccess) || parentReadOnly {
                result.tier[index] = SafetyTier.never.rawValue
                result.rule[index] = -1
                continue
            }
            result.tier[index] = rules[mine].tier.rawValue
            result.rule[index] = Int32(mine)
            result.isRoot[index] = true
        }
        return result
    }

    /// Groups rule roots into families, carving nested roots out of their enclosing root's totals.
    private static func buildFamilies(lens: TreeLens, rules: [ReclaimRule], resolved: Resolved) -> [ReclaimFamily] {
        let tree = lens.tree
        let count = tree.count
        var rootOf = [Int32](repeating: -1, count: count)
        var carvedBytes = [UInt64](repeating: 0, count: count)
        var carvedFiles = [UInt64](repeating: 0, count: count)
        var carvedPrivate = [UInt64](repeating: 0, count: count)
        var newest = [Int32](repeating: 0, count: count)

        for index in 0..<count {
            let parent = index == 0 ? -1 : Int(tree.parent(NodeID(index)))
            let enclosing = parent >= 0 ? rootOf[parent] : -1
            if resolved.isRoot[index] {
                rootOf[index] = Int32(index)
                if enclosing >= 0 {
                    carvedBytes[Int(enclosing)] &+= lens.size[index]
                    carvedFiles[Int(enclosing)] &+= UInt64(lens.files[index])
                    carvedPrivate[Int(enclosing)] &+= tree.privateBytes(NodeID(index))
                }
            } else {
                rootOf[index] = enclosing
            }
        }
        for index in stride(from: count - 1, through: 0, by: -1) {
            newest[index] = max(newest[index], tree.modified(NodeID(index)))
            if index > 0 {
                let parent = Int(tree.parent(NodeID(index)))
                newest[parent] = max(newest[parent], newest[index])
            }
        }

        var grouped: [Int32: [NodeID]] = [:]
        for index in 0..<count where resolved.isRoot[index] && lens.included[index] {
            grouped[resolved.rule[index], default: []].append(NodeID(index))
        }
        var families: [ReclaimFamily] = []
        for (ruleIndex, nodes) in grouped {
            let rule = rules[Int(ruleIndex)]
            var bytes: UInt64 = 0, files: UInt64 = 0, reclaimable: UInt64 = 0, latest: Int32 = 0
            for node in nodes {
                let slot = Int(node)
                let netBytes = lens.size[slot] &- min(lens.size[slot], carvedBytes[slot])
                bytes &+= netBytes
                files &+= UInt64(lens.files[slot]) &- min(UInt64(lens.files[slot]), carvedFiles[slot])
                let netPrivate = tree.privateBytes(node) &- min(tree.privateBytes(node), carvedPrivate[slot])
                reclaimable &+= min(netPrivate, netBytes)
                latest = max(latest, newest[slot])
            }
            if rule.tier == .never { reclaimable = 0 }
            families.append(ReclaimFamily(rule: rule, nodes: nodes.sorted { lens.size[Int($0)] > lens.size[Int($1)] },
                                          bytes: bytes, reclaimable: reclaimable, files: files, newestModified: latest))
        }
        families.sort { a, b in
            if a.rule.tier != b.rule.tier { return a.rule.tier.rawValue < b.rule.tier.rawValue }
            return a.bytes != b.bytes ? a.bytes > b.bytes : a.rule.id < b.rule.id
        }
        return families
    }
}
