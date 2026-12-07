import DYCore
import Foundation

/// Which timestamp places a file on the age axis.
public enum FieldClock: Sendable { case modified, accessed }

/// Points for the age-against-size scatter.
public struct FieldData: Sendable {
    /// `x`: log10 of age in days, `y`: log10 of bytes.
    public var positions: [SIMD2<Float>]
    /// `FileKind` raw value per point.
    public var kinds: [UInt8]
    public var nodes: [NodeID]
    public var ageRange: ClosedRange<Float>
    public var sizeRange: ClosedRange<Float>
}

/// Computes scatter data.
public enum FieldEngine {
    /// The youngest age plotted, in days, so brand-new files stay on the log axis.
    private static let minimumAgeDays = 0.1

    /// Plots the visible non-empty files beneath `under`. Keeps every file when there are at most `maxPoints`;
    /// otherwise keeps the largest files and a deterministic sample of the rest.
    ///
    /// `isCancelled` is checked about every 65,536 nodes. When it returns true an empty result is returned, which a caller
    /// that cancels must discard.
    public static func compute(lens: TreeLens, under: NodeID, clock: FieldClock, maxPoints: Int,
                               isCancelled: () -> Bool = { false }) -> FieldData {
        let inside = Subtree.membership(of: under, in: lens.tree)
        var candidates: [Int] = []
        for index in Int(max(under, 0))..<lens.tree.count {
            if index & 0xFFFF == 0, isCancelled() { return build([], lens: lens, clock: clock) }
            guard inside[index], lens.size[index] > 0, Subtree.isVisibleFile(index, lens: lens) else { continue }
            candidates.append(index)
        }
        if isCancelled() { return build([], lens: lens, clock: clock) }
        let kept = select(candidates, sizes: lens.size, limit: max(maxPoints, 0))
        return build(kept, lens: lens, clock: clock)
    }

    /// Chooses which candidates to plot: the largest `limit / 2` files in size order (lowest id first on a tie), then a
    /// repeatable sample of the rest in the same order, trimmed to the room left.
    private static func select(_ candidates: [Int], sizes: [UInt64], limit: Int) -> [Int] {
        guard candidates.count > limit else { return candidates }
        let largeLimit = limit / 2
        let large = largest(largeLimit, of: candidates, sizes: sizes)
        let room = limit - large.count
        let restCount = candidates.count - large.count
        guard room > 0, restCount > 0 else { return large }
        let cutoff = UInt64(Double(room) / Double(restCount) * Double(UInt32.max))
        let boundary = large.last
        var sample = candidates.filter { node in
            if let boundary, ranksBefore(node, boundary, sizes: sizes) { return false }
            return UInt64(hash(node)) <= cutoff
        }
        sample.sort { sizes[$0] != sizes[$1] ? sizes[$0] > sizes[$1] : $0 < $1 }
        if sample.count > room { sample = Array(sample.prefix(room)) }
        return large + sample
    }

    /// Whether `node` is in the top group ending at `boundary`, the last of it: larger, or equal in size with a lower id or the same.
    @inline(__always) private static func ranksBefore(_ node: Int, _ boundary: Int, sizes: [UInt64]) -> Bool {
        sizes[node] != sizes[boundary] ? sizes[node] > sizes[boundary] : node <= boundary
    }

    /// The `count` largest candidates, largest first and lowest id first on a tie.
    ///
    /// A histogram of size buckets (increasing with size) finds the bucket where the running total from the top reaches
    /// `count`. Every candidate at or above that bucket is kept, which is a little more than `count`, and only those are
    /// sorted. No candidate below the bucket can be among the largest, so the answer is the same as sorting everything.
    private static func largest(_ count: Int, of candidates: [Int], sizes: [UInt64]) -> [Int] {
        guard count > 0 else { return [] }
        var buckets = [Int](repeating: 0, count: SizeHistogram.bucketCount)
        for node in candidates { buckets[SizeHistogram.key(sizes[node])] += 1 }
        var seen = 0, thresholdKey = 0
        for key in stride(from: SizeHistogram.bucketCount - 1, through: 0, by: -1) {
            seen += buckets[key]
            if seen >= count { thresholdKey = key; break }
        }
        var pool = candidates.filter { SizeHistogram.key(sizes[$0]) >= thresholdKey }
        pool.sort { sizes[$0] != sizes[$1] ? sizes[$0] > sizes[$1] : $0 < $1 }
        return Array(pool.prefix(count))
    }

    /// A fixed 32-bit mix of a node id, so sampling is repeatable.
    private static func hash(_ value: Int) -> UInt32 {
        var x = UInt64(truncatingIfNeeded: value) &* 0x9E3779B97F4A7C15
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        return UInt32(truncatingIfNeeded: x >> 32)
    }

    /// Converts chosen nodes to plot data.
    private static func build(_ nodes: [Int], lens: TreeLens, clock: FieldClock) -> FieldData {
        let columns = lens.tree.columns
        let now = lens.tree.meta.scannedAt.timeIntervalSince1970
        var positions: [SIMD2<Float>] = []
        positions.reserveCapacity(nodes.count)
        var kinds: [UInt8] = [], ids: [NodeID] = []
        for node in nodes {
            let stamp = clock == .modified ? columns.modified[node] : columns.accessed[node]
            let days = max((now - Double(stamp)) / 86_400, minimumAgeDays)
            positions.append(SIMD2(Float(log10(days)), Float(log10(Double(lens.size[node])))))
            kinds.append(columns.kind[node])
            ids.append(NodeID(node))
        }
        return FieldData(positions: positions, kinds: kinds, nodes: ids,
                         ageRange: range(positions.map(\.x)), sizeRange: range(positions.map(\.y)))
    }

    /// The span of a set of values, or 0...1 when empty.
    private static func range(_ values: [Float]) -> ClosedRange<Float> {
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        return low...high
    }
}
