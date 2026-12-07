import DYCore
import Darwin
import Foundation
import os

/// Fills in the exact private size of every file the scan flagged as possibly sharing blocks.
///
/// The scan records such a file's private size as its allocated size, which is right unless blocks are shared. This pass asks the
/// kernel for the real figure, one directory at a time, and returns a tree with the same nodes and the directory totals re-summed.
public enum PrivateSizeResolver {
    /// Marks a file whose private size could not be read, so it keeps its provisional value.
    private static let unresolved = UInt64.max

    /// The files whose private size the scan left provisional, in ascending node order, so siblings are adjacent.
    ///
    /// Directories, symlinks, placeholders and the later copies of hard links and clones are left out, as the scan always did.
    public static func candidates(in tree: FileTree) -> [NodeID] {
        let skipped: NodeFlags = [.directory, .symlink, .dataless, .hardlinkDuplicate, .cloneDuplicate]
        var found: [NodeID] = []
        for index in 0..<tree.count {
            let flags = NodeFlags(rawValue: tree.columns.flags[index])
            if flags.contains(.mayShareBlocks) && flags.isDisjoint(with: skipped) { found.append(NodeID(index)) }
        }
        return found
    }

    /// Returns `tree` with exact private sizes, or nil when `isCancelled` turned true first.
    ///
    /// - Parameters:
    ///   - readers: Directories read at once. Defaults to the count `DriveKind` picks for the volume holding the root.
    ///   - progress: Called with a fraction from 0 to 1 as files are measured, from any thread, at most a few hundred times.
    /// A tree whose sizes already count shared blocks once is returned as it is.
    public static func resolve(tree: FileTree, readers: Int? = nil, isCancelled: @escaping @Sendable () -> Bool = { false },
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) -> FileTree? {
        guard tree.count > 0, !tree.meta.sharedBlocksCounted else { return tree }
        let nodes = candidates(in: tree)
        guard !nodes.isEmpty else { return tree }
        let groups = groupStarts(of: nodes, in: tree)
        let readerCount = max(1, readers ?? DriveKind.readerCount(forPath: tree.name(0)))
        let values = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: nodes.count)
        values.initialize(repeating: unresolved)
        defer { values.deallocate() }
        let cursor = OSAllocatedUnfairLock(initialState: 0)
        let done = OSAllocatedUnfairLock(initialState: 0)
        let step = max(1, nodes.count / 200)
        nonisolated(unsafe) let output = values.baseAddress!
        let measure = { @Sendable (group: Int) in
            let range = groups[group]..<(group + 1 < groups.count ? groups[group + 1] : nodes.count)
            measureGroup(range, nodes: nodes, tree: tree, into: output)
            let total = done.withLock { state -> Int in state += range.count; return state }
            if total / step != (total - range.count) / step { progress(Double(total) / Double(nodes.count)) }
        }
        DispatchQueue.concurrentPerform(iterations: min(readerCount, groups.count)) { _ in
            while !isCancelled() {
                let next = cursor.withLock { state -> Int in defer { state += 1 }; return state }
                guard next < groups.count else { return }
                measure(next)
            }
        }
        if isCancelled() { return nil }
        return applying(values: Array(values), to: nodes, tree: tree)
    }

    /// The index in `nodes` where each run of siblings starts.
    private static func groupStarts(of nodes: [NodeID], in tree: FileTree) -> [Int] {
        var starts: [Int] = []
        var previous = noNode
        for (position, node) in nodes.enumerated() {
            let parent = tree.columns.parent[Int(node)]
            if position == 0 || parent != previous { starts.append(position) }
            previous = parent
        }
        return starts
    }

    /// Opens one directory and reads the private size of each flagged child in `range`, writing results by position.
    private static func measureGroup(_ range: Range<Int>, nodes: [NodeID], tree: FileTree, into values: UnsafeMutablePointer<UInt64>) {
        let parent = tree.columns.parent[Int(nodes[range.lowerBound])]
        let descriptor = DirectoryOpener.open(path: Array(tree.path(parent).utf8) + [0], followSymlink: parent == 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var request = Bulk.makePrivateSizeRequest()
        var scratch = [UInt8](repeating: 0, count: 64)
        var name: [UInt8] = []
        for position in range {
            name.removeAll(keepingCapacity: true)
            tree.withName(nodes[position]) { name.append(contentsOf: $0) }
            name.append(0)
            if let size = privateSize(of: name, in: descriptor, request: &request, scratch: &scratch) { values[position] = size }
        }
    }

    /// One file's private size from `getattrlistat`, or nil when the call fails or returns too little.
    private static func privateSize(of name: [UInt8], in descriptor: Int32, request: inout attrlist, scratch: inout [UInt8]) -> UInt64? {
        let status = scratch.withUnsafeMutableBytes { buffer in
            name.withUnsafeBufferPointer { pointer in
                pointer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: name.count) {
                    getattrlistat(descriptor, $0, &request, buffer.baseAddress, buffer.count,
                                  UInt(Bulk.optionExtendedCommon) | UInt(FSOPT_NOFOLLOW))
                }
            }
        }
        // Layout: length, the 20-byte returned set, then the single off_t.
        guard status == 0, scratch.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }) >= 32 else { return nil }
        return UInt64(clamping: scratch.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Int64.self) })
    }

    /// A tree with each measured file's private size set and every ancestor re-summed, and the shared-bytes total refreshed.
    private static func applying(values: [UInt64], to nodes: [NodeID], tree: FileTree) -> FileTree {
        var columns = tree.columns
        var changed = false
        for (position, node) in nodes.enumerated() where values[position] != unresolved {
            let old = columns.privateBytes[Int(node)], new = values[position]
            guard old != new else { continue }
            changed = true
            var current = node
            while current >= 0 {
                columns.privateBytes[Int(current)] = columns.privateBytes[Int(current)] &- old &+ new
                current = columns.parent[Int(current)]
            }
        }
        guard changed else { return tree }
        var meta = tree.meta
        let total = columns.diskBytes.isEmpty ? columns.allocated[0] : columns.diskBytes[0]
        meta.sharedBytes = total > columns.privateBytes[0] ? total - columns.privateBytes[0] : 0
        return FileTree(columns: columns, meta: meta)
    }
}
