@testable import DYAdvisor
import DYCore
import Foundation

/// The rule matching as it was before the byte-pattern rewrite, kept as the reference the new matcher is compared to.
enum LegacyPatternMatcher {
    /// Whether `name` satisfies a segment spec such as `*.dmg|*.pkg` or `*.sqlite&!*cache*`. Case-insensitive.
    static func matches(spec: String, name: String) -> Bool {
        let lowered = Array(name.lowercased().utf8)
        for alternative in spec.split(separator: "|") {
            let parts = alternative.components(separatedBy: "&!")
            guard glob(Array(parts[0].utf8), lowered) else { continue }
            if !parts.dropFirst().contains(where: { glob(Array($0.utf8), lowered) }) { return true }
        }
        return false
    }

    /// Glob match where `*` matches any run of bytes.
    static func glob(_ pattern: [UInt8], _ text: [UInt8]) -> Bool {
        var p = 0, t = 0, star = -1, mark = 0
        while t < text.count {
            if p < pattern.count, pattern[p] == UInt8(ascii: "*") {
                star = p; mark = t; p += 1
            } else if p < pattern.count, pattern[p] == text[t] {
                p += 1; t += 1
            } else if star >= 0 {
                p = star + 1; mark += 1; t = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == UInt8(ascii: "*") { p += 1 }
        return p == pattern.count
    }

    /// Whether the floating pattern ends at `node`: the name and any preceding folders match.
    static func floatingMatches(_ pattern: CompiledPattern, node: NodeID, tree: FileTree) -> Bool {
        var current = node
        for segment in pattern.segments.reversed() {
            guard current > 0, case .name(let spec) = segment, matches(spec: spec, name: tree.name(current)) else { return false }
            current = tree.parent(current)
        }
        return siblingsSatisfied(pattern.siblings, node: node, tree: tree)
    }

    /// Whether the node has a sibling with one of the required names (or none are required).
    static func siblingsSatisfied(_ names: [String], node: NodeID, tree: FileTree) -> Bool {
        guard !names.isEmpty else { return true }
        guard node > 0 else { return false }
        return tree.children(tree.parent(node)).contains { sibling in
            sibling != node && names.contains(tree.name(sibling).lowercased())
        }
    }

    /// Finds every node in `lens` that an anchored pattern selects.
    static func anchoredMatches(_ pattern: CompiledPattern, lens: TreeLens) -> [NodeID] {
        let tree = lens.tree
        let (prefix, rest) = pattern.literalPrefix
        guard let start = tree.find(path: prefix), lens.included[Int(start)] else { return [] }
        var found: [NodeID] = []
        expand(node: start, segments: Array(rest), index: 0, lens: lens, into: &found)
        return found.filter { siblingsSatisfied(pattern.siblings, node: $0, tree: tree) }
    }

    /// Walks the tree matching `segments` from `index`, collecting nodes where all segments are consumed.
    private static func expand(node: NodeID, segments: [PatternSegment], index: Int, lens: TreeLens, into found: inout [NodeID]) {
        if index == segments.count { found.append(node); return }
        let tree = lens.tree
        switch segments[index] {
        case .anyDepth:
            expand(node: node, segments: segments, index: index + 1, lens: lens, into: &found)
            for child in tree.children(node) where lens.included[Int(child)] && tree.isDirectory(child) {
                expand(node: child, segments: segments, index: index, lens: lens, into: &found)
            }
        case .name(let spec):
            for child in tree.children(node) where lens.included[Int(child)] && matches(spec: spec, name: tree.name(child)) {
                expand(node: child, segments: segments, index: index + 1, lens: lens, into: &found)
            }
        }
    }
}
