import DYCore
import Foundation

/// Selection is keyed by path, so it survives snapshots, rescans and kind refinement. Nothing is hidden: the count and
/// bytes are always current, and the scan root can be selected (the planner refuses to remove it).
extension Workspace {
    /// Click semantics: a plain click selects only this node, or clears it when it is the only one selected.
    /// An additive click toggles this node.
    public func click(_ node: NodeID, additive: Bool) {
        guard let tree, node >= 0, Int(node) < tree.count else { return }
        let path = tree.path(node)
        if additive {
            if selectionPaths.contains(path) { selectionPaths.remove(path) } else { selectionPaths.insert(path) }
        } else {
            selectionPaths = (selectionPaths == [path]) ? [] : [path]
        }
        primarySelectionPath = selectionPaths.contains(path) ? path : selectionPaths.sorted().last
        refreshSelection()
    }

    /// Replaces the selection. Ids are kept, so no path is looked up.
    public func select(_ nodes: [NodeID]) {
        guard let tree else { return }
        let valid = nodes.filter { $0 >= 0 && Int($0) < tree.count }
        let rootBytes = Array(tree.name(0).utf8)
        selectionPaths = Set(valid.map { Self.path(of: $0, in: tree, rootBytes: rootBytes) })
        primarySelectionPath = valid.last.map { Self.path(of: $0, in: tree, rootBytes: rootBytes) }
        selectionResolution = SelectionResolution(tree: tree, paths: selectionPaths, nodes: Set(valid).sorted())
        refreshSelection()
    }

    /// Replaces the selection with paths, which need not exist in the current tree yet.
    public func select(paths: [String]) {
        selectionPaths = Set(paths)
        primarySelectionPath = paths.last
        refreshSelection()
    }

    /// Adds nodes to the selection.
    public func addToSelection(_ nodes: [NodeID]) {
        guard let tree else { return }
        let rootBytes = Array(tree.name(0).utf8)
        for node in nodes where node >= 0 && Int(node) < tree.count {
            selectionPaths.insert(Self.path(of: node, in: tree, rootBytes: rootBytes))
        }
        refreshSelection()
    }

    /// Clears the selection.
    public func clearSelection() {
        selectionPaths = []
        primarySelectionPath = nil
        refreshSelection()
    }

    /// Whether a node is selected.
    public func isSelected(_ node: NodeID) -> Bool {
        guard let tree, node >= 0, Int(node) < tree.count else { return false }
        return selectionPaths.contains(tree.path(node))
    }

    /// Resolves the selected paths against the current tree and recomputes the count and bytes.
    ///
    /// Cost is proportional to the selection, never to the tree.
    func refreshSelection() {
        selectionCount = selectionPaths.count
        guard let tree else {
            selectedNodes = []
            selectionBytes = 0
            selectionSharedNote = nil
            return
        }
        let nodes = resolvedNodes(in: tree)
        let chosen = Set(nodes)
        var bytes: UInt64 = 0
        for node in nodes {
            var ancestor = tree.parent(node)
            var covered = false
            while ancestor >= 0 {
                if chosen.contains(ancestor) { covered = true; break }
                ancestor = tree.parent(ancestor)
            }
            if !covered { bytes &+= lens?.size[Int(node)] ?? tree.allocated(node) }
        }
        selectedNodes = nodes
        selectionBytes = bytes
        selectionSharedNote = nodes.count == 1 ? summary(for: nodes[0])?.sharedNote : nil
    }

    /// The selected nodes in `tree`, ascending. Reuses the ids from the last resolution while the paths are unchanged and the
    /// tree is the same object or has the same structure, and otherwise resolves each path.
    private func resolvedNodes(in tree: FileTree) -> [NodeID] {
        if let known = selectionResolution, known.paths == selectionPaths, let old = known.tree,
           old === tree || old.hasSameStructure(as: tree) {
            if old !== tree { selectionResolution = SelectionResolution(tree: tree, paths: selectionPaths, nodes: known.nodes) }
            return known.nodes
        }
        let nodes = selectionPaths.compactMap { tree.find(path: $0) }.sorted()
        selectionResolution = SelectionResolution(tree: tree, paths: selectionPaths, nodes: nodes)
        return nodes
    }

    /// The absolute path of `node`, built in one buffer. Equal to `tree.path(node)`.
    private static func path(of node: NodeID, in tree: FileTree, rootBytes: [UInt8]) -> String {
        guard node > 0 else { return String(decoding: rootBytes, as: UTF8.self) }
        var length = rootBytes.last == UInt8(ascii: "/") ? rootBytes.count : rootBytes.count + 1
        var current = node
        while current > 0 { length += Int(tree.columns.nameLength[Int(current)]) + 1; current = tree.parent(current) }
        length -= 1
        var buffer = [UInt8](repeating: 0, count: length)
        var end = length
        current = node
        while current > 0 {
            let size = Int(tree.columns.nameLength[Int(current)])
            tree.withName(current) { name in
                for index in 0..<size { buffer[end - size + index] = name[index] }
            }
            end -= size
            current = tree.parent(current)
            if end > 0 { end -= 1; buffer[end] = UInt8(ascii: "/") }
        }
        for index in 0..<min(end, rootBytes.count) { buffer[index] = rootBytes[index] }
        return String(decoding: buffer, as: UTF8.self)
    }
}

/// Selected paths and the node ids they resolved to in one tree. The tree is held weakly.
struct SelectionResolution {
    weak var tree: FileTree?
    var paths: Set<String>
    var nodes: [NodeID]

    init(tree: FileTree, paths: Set<String>, nodes: [NodeID]) {
        self.tree = tree
        self.paths = paths
        self.nodes = nodes
    }
}

extension FileTree {
    /// Whether both trees share the same structure and name columns by storage, so node ids mean the same nodes.
    /// Costs a few pointer comparisons, never a pass over the nodes.
    fileprivate func hasSameStructure(as other: FileTree) -> Bool {
        func same<T>(_ a: [T], _ b: [T]) -> Bool {
            a.count == b.count && a.withUnsafeBufferPointer { x in b.withUnsafeBufferPointer { y in x.baseAddress == y.baseAddress } }
        }
        let (a, b) = (columns, other.columns)
        return count == other.count && same(a.parent, b.parent) && same(a.firstChild, b.firstChild)
            && same(a.childCount, b.childCount) && same(a.nameOffset, b.nameOffset) && same(a.nameLength, b.nameLength)
            && same(a.nameBytes, b.nameBytes)
    }
}
