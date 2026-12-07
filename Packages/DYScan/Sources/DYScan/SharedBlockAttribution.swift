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
    /// Convenience for callers that have not computed the candidates; the reader count follows the drive holding the tree's root.
    public static func attribute(tree: FileTree, extents: (String) -> [PhysicalExtent]?, progress: (Double) -> Void = { _ in },
                                 isCancelled: () -> Bool) -> SharedBlockAttribution? {
        attribute(tree: tree, candidates: candidates(in: tree), extents: extents, progress: progress, isCancelled: isCancelled)
    }

    /// Counts shared blocks once across `candidates`, or returns nil when cancelled.
    ///
    /// `candidates` is `candidates(in: tree)`, passed in so the caller's pass is not repeated. A file's new size is its allocated
    /// size minus the bytes of its extents that an earlier candidate already held. A file whose extents can't be read keeps its
    /// size and is counted in `unmapped`. `readers` bounds the concurrent extent reads (nil picks by drive type); the result does
    /// not depend on it. `progress` receives the fraction of bytes read.
    public static func attribute(tree: FileTree, candidates nodes: [NodeID], extents: (String) -> [PhysicalExtent]?, readers: Int? = nil,
                                 progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool) -> SharedBlockAttribution? {
        let readerCount = max(1, readers ?? DriveKind.readerCount(forPath: tree.path(0)))
        guard let maps = readExtents(tree: tree, nodes: nodes, extents: extents, readers: readerCount, progress: progress, isCancelled: isCancelled) else {
            return nil
        }
        let fresh = ExtentSweep.freshBytes(files: maps)
        var result = SharedBlockAttribution(attributed: [:], unmapped: 0)
        for (index, node) in nodes.enumerated() {
            guard let map = maps[index] else { result.unmapped += 1; continue }
            let length = map.reduce(UInt64(0)) { $0 + $1.length }
            let overlap = length > fresh[index] ? length - fresh[index] : 0
            if overlap > 0 { result.attributed[node] = tree.allocated(node) > overlap ? tree.allocated(node) - overlap : 0 }
        }
        return result
    }

    /// Reads every node's extents with at most `readers` reads in flight, or returns nil when cancelled.
    ///
    /// The result is indexed like `nodes`. Cancellation is checked before each read, and progress is reported under a lock.
    private static func readExtents(tree: FileTree, nodes: [NodeID], extents: (String) -> [PhysicalExtent]?, readers: Int,
                                    progress: (Double) -> Void, isCancelled: () -> Bool) -> [[PhysicalExtent]?]? {
        let totalBytes = max(1, nodes.reduce(UInt64(0)) { $0 + tree.allocated($1) })
        var maps = [[PhysicalExtent]?](repeating: nil, count: nodes.count)
        let lock = NSLock()
        var nextIndex = 0, done: UInt64 = 0, cancelled = false
        withoutActuallyEscaping(extents) { extents in
            withoutActuallyEscaping(isCancelled) { isCancelled in
                withoutActuallyEscaping(progress) { progress in
                    maps.withUnsafeMutableBufferPointer { slots in
                        let slots = slots
                        DispatchQueue.concurrentPerform(iterations: min(readers, max(1, nodes.count))) { _ in
                            while true {
                                lock.lock()
                                if !cancelled, isCancelled() { cancelled = true }
                                let index = nextIndex
                                if cancelled || index >= nodes.count { lock.unlock(); return }
                                nextIndex += 1
                                lock.unlock()
                                let map = extents(tree.path(nodes[index]))
                                lock.lock()
                                slots[index] = map
                                done += tree.allocated(nodes[index])
                                progress(Double(done) / Double(totalBytes))
                                lock.unlock()
                            }
                        }
                    }
                }
            }
        }
        return cancelled ? nil : maps
    }
}
