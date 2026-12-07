import DYCore
import Foundation

/// The outcome of counting shared blocks once.
public struct SharedBlockAttribution: Sendable {
    /// The new size of each file whose size changed, keyed by node id.
    public var attributed: [NodeID: UInt64]
    /// Files that could not be mapped and keep their allocated size.
    public var unmapped: Int
}

/// Gives each shared block to the first file that holds it, so sizes add up to the bytes really on disk.
public enum SharedBlockAttributor {
    /// Files worth mapping: regular files that may share blocks and still carry bytes, oldest file id first.
    ///
    /// Hard-link and whole-clone duplicates already have no bytes. File ids grow as files are created, so an original
    /// comes before its clones.
    public static func candidates(in tree: FileTree) -> [NodeID] {
        let skipped: NodeFlags = [.directory, .symlink, .hardlinkDuplicate, .cloneDuplicate, .dataless]
        var nodes: [NodeID] = []
        for index in 0..<tree.count {
            let id = NodeID(index)
            let flags = tree.flags(id)
            if flags.contains(.mayShareBlocks), flags.isDisjoint(with: skipped), tree.allocated(id) > 0 { nodes.append(id) }
        }
        return nodes.sorted { tree.inode($0) != tree.inode($1) ? tree.inode($0) < tree.inode($1) : $0 < $1 }
    }

    /// Counts shared blocks once across `candidates(in:)`, or returns nil when cancelled.
    ///
    /// A file's new size is its allocated size minus the bytes of its extents that an earlier file already held. A file whose
    /// extents can't be read keeps its size and is counted in `unmapped`. `progress` receives the fraction of bytes done.
    public static func attribute(tree: FileTree, extents: (String) -> [PhysicalExtent]?, progress: (Double) -> Void = { _ in },
                                 isCancelled: () -> Bool) -> SharedBlockAttribution? {
        let nodes = candidates(in: tree)
        let totalBytes = max(1, nodes.reduce(UInt64(0)) { $0 + tree.allocated($1) })
        var held = ExtentSet()
        var result = SharedBlockAttribution(attributed: [:], unmapped: 0)
        var done: UInt64 = 0
        for node in nodes {
            if isCancelled() { return nil }
            if let map = extents(tree.path(node)) {
                let length = map.reduce(UInt64(0)) { $0 + $1.length }
                let fresh = held.insert(map)
                let overlap = length > fresh ? length - fresh : 0
                if overlap > 0 { result.attributed[node] = tree.allocated(node) > overlap ? tree.allocated(node) - overlap : 0 }
            } else {
                result.unmapped += 1
            }
            done += tree.allocated(node)
            progress(Double(done) / Double(totalBytes))
        }
        return result
    }
}
