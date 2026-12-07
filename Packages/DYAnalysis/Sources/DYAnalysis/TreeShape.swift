import DYCore
import Foundation

/// Aggregate facts about the shape of a scanned tree. It holds counts only, never a name or a path.
public struct TreeShapeReport: Sendable, Codable, Equatable {
    /// Nodes that are not directories.
    public var files: Int
    /// Directories, the root included.
    public var directories: Int
    /// Bytes on disk under the root.
    public var totalBytes: UInt64
    /// Bytes held by all names together.
    public var nameBytes: Int
    /// Depth of the deepest node below the root.
    public var maxDepth: Int
    /// Nodes at each depth, index 0 being the root.
    public var depthHistogram: [Int]
    /// Entries in the median folder.
    public var folderWidthP50: Int
    public var folderWidthP90: Int
    public var folderWidthP99: Int
    /// Entries in the widest folder.
    public var folderWidthMax: Int
    /// Folders holding more than 10,000 entries.
    public var foldersOverTenThousand: Int
    /// Files by logical size: index 0 is empty files, then under 1K, under 10K and so on up to 10G and above.
    public var fileSizeHistogram: [Int]
    /// Share of files flagged as possibly sharing blocks, 0...1.
    public var mayShareBlocksShare: Double
    public var hardlinkDuplicates: Int
    public var cloneDuplicates: Int
    /// Directories the scanner could not read.
    public var unreadable: Int

    /// Labels for `fileSizeHistogram`, in order.
    public static let sizeBucketLabels = ["empty", "<1K", "<10K", "<100K", "<1M", "<10M", "<100M", "<1G", "<10G", ">=10G"]
}

/// Measures a tree in one pass.
public enum TreeShape {
    /// Computes the report for `tree`. No names are kept.
    public static func measure(_ tree: FileTree) -> TreeShapeReport {
        var files = 0, directories = 0, share = 0, hardlinks = 0, clones = 0, unreadable = 0, over = 0
        var sizes = [Int](repeating: 0, count: TreeShapeReport.sizeBucketLabels.count)
        var depths = [Int32](repeating: 0, count: tree.count)
        var depthHistogram: [Int] = []
        var widths: [Int] = []
        let columns = tree.columns
        for index in 0..<tree.count {
            let flags = NodeFlags(rawValue: columns.flags[index])
            let parent = Int(columns.parent[index])
            let depth: Int32 = parent < 0 ? 0 : (parent < index ? depths[parent] + 1 : Int32(tree.depth(NodeID(index))))
            depths[index] = depth
            if Int(depth) >= depthHistogram.count { depthHistogram += [Int](repeating: 0, count: Int(depth) + 1 - depthHistogram.count) }
            depthHistogram[Int(depth)] += 1
            if flags.contains(.unreadable) { unreadable += 1 }
            if flags.contains(.directory) {
                directories += 1
                let width = Int(columns.childCount[index])
                widths.append(width)
                if width > 10_000 { over += 1 }
                continue
            }
            files += 1
            sizes[sizeBucket(columns.logical[index])] += 1
            if flags.contains(.mayShareBlocks) { share += 1 }
            if flags.contains(.hardlinkDuplicate) { hardlinks += 1 }
            if flags.contains(.cloneDuplicate) { clones += 1 }
        }
        widths.sort()
        return TreeShapeReport(
            files: files, directories: directories, totalBytes: tree.count > 0 ? tree.allocated(tree.root) : 0,
            nameBytes: columns.nameBytes.count, maxDepth: max(0, depthHistogram.count - 1), depthHistogram: depthHistogram,
            folderWidthP50: percentile(widths, 0.5), folderWidthP90: percentile(widths, 0.9), folderWidthP99: percentile(widths, 0.99),
            folderWidthMax: widths.last ?? 0, foldersOverTenThousand: over, fileSizeHistogram: sizes,
            mayShareBlocksShare: files > 0 ? Double(share) / Double(files) : 0,
            hardlinkDuplicates: hardlinks, cloneDuplicates: clones, unreadable: unreadable)
    }

    /// The histogram index for a file of `bytes`: 0 for empty, then one per power of ten from under 1K to 10G and above.
    static func sizeBucket(_ bytes: UInt64) -> Int {
        if bytes == 0 { return 0 }
        var limit: UInt64 = 1_000
        for bucket in 1..<(TreeShapeReport.sizeBucketLabels.count - 1) {  // limits 1e3 ... 1e10
            if bytes < limit { return bucket }
            limit *= 10
        }
        return TreeShapeReport.sizeBucketLabels.count - 1
    }

    /// The value at fraction `p` of an ascending list; 0 when empty.
    static func percentile(_ sorted: [Int], _ p: Double) -> Int {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }
}
