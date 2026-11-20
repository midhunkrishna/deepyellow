import Foundation

extension FileTree {
    /// A tree whose files in `attributed` carry the given sizes, with every ancestor re-summed.
    ///
    /// The old sizes stay available as `diskBytes`. Node ids, parents, child ranges and names are unchanged, so an id taken
    /// from this tree before the swap still names the same file afterwards. Siblings are therefore not re-sorted: they stay
    /// in `diskBytes` order, and `allocated` may no longer be in that order.
    /// `attributed` maps a file's node id to its new size; a file not in it keeps its size.
    /// The returned tree's metadata records the bytes saved, the number of files that couldn't be mapped, and that sizes now
    /// count shared blocks once.
    public func replacingSizes(_ attributed: [NodeID: UInt64], unmapped: Int) -> FileTree {
        var sizes = columns.allocated
        for (node, size) in attributed where Int(node) < count && size < sizes[Int(node)] {
            let delta = sizes[Int(node)] - size
            var current = node
            while current >= 0 { sizes[Int(current)] -= delta; current = columns.parent[Int(current)] }
        }
        var meta = self.meta
        meta.sharedBlocksCounted = true
        meta.sharedUnmappedFiles = unmapped
        meta.sharedSavedBytes = (columns.allocated.first ?? 0) &- (sizes.first ?? 0)
        var result = columns
        result.diskBytes = columns.diskBytes.isEmpty ? columns.allocated : columns.diskBytes
        result.allocated = sizes
        return FileTree(columns: result, meta: meta)
    }
}
