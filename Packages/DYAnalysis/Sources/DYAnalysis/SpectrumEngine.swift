import DYCore
import Foundation

/// Files in one size range.
public struct SpectrumBin: Sendable {
    /// Inclusive lower bound in bytes.
    public var lower: UInt64
    /// Exclusive upper bound in bytes.
    public var upper: UInt64
    public var count: UInt64
    public var bytes: UInt64
    /// Indexed by `FileKind` raw value.
    public var bytesByKind: [UInt64]
    public var countByKind: [UInt64]
}

/// The shape of a subtree's file sizes.
public struct SpectrumResult: Sendable {
    /// Ranges 1-2-5 per decade, from the smallest to the largest occupied one. A leading `0..<1` bin holds empty files.
    public var bins: [SpectrumBin]
    /// Cumulative share of bytes against share of files, largest file first, at most 512 points.
    public var curve: [(itemShare: Double, byteShare: Double)]
    /// How many of the largest files hold at least this share of all bytes.
    public var itemsForShare: @Sendable (Double) -> Int
    public var totalFiles: UInt64
    public var totalBytes: UInt64
}

/// Computes size distributions.
public enum SpectrumEngine {
    private static let powersOfTen: [UInt64] = (0...19).map { exponent in (0..<exponent).reduce(UInt64(1)) { value, _ in value * 10 } }
    private static let kindCount = FileKind.allCases.count

    /// Builds the spectrum of the visible files beneath `under`.
    ///
    /// `isCancelled` is checked about every 65,536 nodes. When it returns true an empty result is returned, which a caller
    /// that cancels must discard.
    public static func compute(lens: TreeLens, under: NodeID, isCancelled: () -> Bool = { false }) -> SpectrumResult {
        let inside = Subtree.membership(of: under, in: lens.tree)
        let columns = lens.tree.columns
        let slots = 64, kinds = kindCount
        var counts = [UInt64](repeating: 0, count: slots), bytes = [UInt64](repeating: 0, count: slots)
        var kindCounts = [UInt64](repeating: 0, count: slots * kinds), kindBytes = [UInt64](repeating: 0, count: slots * kinds)
        let slotOfKey = SizeHistogram.slotOfKey
        var sizes: [UInt64] = []
        var histogram = SizeHistogram()
        var totalBytes: UInt64 = 0
        for index in Int(max(under, 0))..<lens.tree.count {
            if index & 0xFFFF == 0, isCancelled() { return emptyResult }
            guard inside[index], Subtree.isVisibleFile(index, lens: lens) else { continue }
            let size = lens.size[index]
            let key = SizeHistogram.key(size)
            let fine = slotOfKey[key]
            let slot = fine >= 0 ? Int(fine) : binIndex(size)
            let cell = slot * kinds + Int(columns.kind[index])
            counts[slot] += 1
            bytes[slot] &+= size
            kindCounts[cell] += 1
            kindBytes[cell] &+= size
            sizes.append(size)
            histogram.add(size, key: key)
            totalBytes &+= size
        }
        var bins: [SpectrumBin] = []
        if let first = counts.firstIndex(where: { $0 > 0 }), let last = counts.lastIndex(where: { $0 > 0 }) {
            for slot in first...last {
                var bin = emptyBin(slot)
                bin.count = counts[slot]
                bin.bytes = bytes[slot]
                bin.countByKind = Array(kindCounts[(slot * kinds)..<((slot + 1) * kinds)])
                bin.bytesByKind = Array(kindBytes[(slot * kinds)..<((slot + 1) * kinds)])
                bins.append(bin)
            }
        }
        let curve = Curve(count: sizes.count, totalBytes: totalBytes) { ranks in histogram.prefixSums(ranks: ranks, sizes: sizes) }
        return SpectrumResult(bins: bins, curve: curve.points, itemsForShare: curve.itemsForShare,
                              totalFiles: UInt64(sizes.count), totalBytes: totalBytes)
    }

    /// What a cancelled computation returns.
    private static var emptyResult: SpectrumResult {
        SpectrumResult(bins: [], curve: [], itemsForShare: { _ in 0 }, totalFiles: 0, totalBytes: 0)
    }

    /// The slot for a size: 0 for empty files, then three per decade.
    static func binIndex(_ size: UInt64) -> Int {
        guard size > 0 else { return 0 }
        var decade = ((63 - size.leadingZeroBitCount) * 1233) >> 12
        if decade > 19 { decade = 19 }
        if size < powersOfTen[decade] { decade -= 1 }
        if decade < 19, size >= powersOfTen[decade + 1] { decade += 1 }
        let base = powersOfTen[decade]
        // Decade 19 only holds mantissa 1: twice its base would not fit in 64 bits.
        guard decade < 19 else { return 1 + decade * 3 }
        return 1 + decade * 3 + (size >= base * 5 ? 2 : size >= base * 2 ? 1 : 0)
    }

    /// An empty bin with the bounds of `slot`.
    private static func emptyBin(_ slot: Int) -> SpectrumBin {
        let zeros = [UInt64](repeating: 0, count: kindCount)
        guard slot > 0 else { return SpectrumBin(lower: 0, upper: 1, count: 0, bytes: 0, bytesByKind: zeros, countByKind: zeros) }
        return SpectrumBin(lower: bound(slot - 1), upper: bound(slot), count: 0, bytes: 0, bytesByKind: zeros, countByKind: zeros)
    }

    /// The lower bound of the slot after `index`: 1, 2, 5, 10, 20, 50, ...
    private static func bound(_ index: Int) -> UInt64 {
        let decade = index / 3
        guard decade <= 19 else { return UInt64.max }
        let (product, overflow) = powersOfTen[decade].multipliedReportingOverflow(by: [1, 2, 5][index % 3])
        return overflow ? UInt64.max : product
    }

    /// Cumulative statistics over files sorted largest first.
    private struct Curve {
        var points: [(itemShare: Double, byteShare: Double)] = []
        var itemsForShare: @Sendable (Double) -> Int = { _ in 0 }

        /// Samples the cumulative sum at selected ranks and builds the lookup. `prefixSums` returns, for ascending ranks, the
        /// bytes held by that many of the largest files.
        init(count: Int, totalBytes: UInt64, prefixSums: ([Int]) -> [UInt64]) {
            guard count > 0, totalBytes > 0 else {
                if count > 0 { points = [(1, 1)] }
                return
            }
            let curveRanks = Curve.geometricRanks(count: count, points: 512)
            let anchorRanks = Curve.anchorRanks(count: count)
            let ranks = Array(Set(curveRanks + anchorRanks)).sorted()
            var sums: [Int: UInt64] = [:]
            for (rank, sum) in zip(ranks, prefixSums(ranks)) { sums[rank] = sum }
            let total = Double(totalBytes)
            points = curveRanks.map { (Double($0) / Double(count), Double(sums[$0] ?? 0) / total) }
            let anchors = anchorRanks.map { (rank: $0, sum: sums[$0] ?? 0) }
            itemsForShare = { share in
                Curve.lookup(share: share, anchors: anchors, totalBytes: totalBytes)
            }
        }

        /// At most `points` ranks, dense at the top, always ending at `count`.
        static func geometricRanks(count: Int, points: Int) -> [Int] {
            if count <= points { return Array(1...count) }
            var ranks = Set<Int>([1, count])
            for step in 0..<points { ranks.insert(max(1, min(count, Int(pow(Double(count), Double(step) / Double(points - 1)).rounded())))) }
            return ranks.sorted().suffix(points).sorted()
        }

        /// Exact for the first 4096 ranks, then 0.5 percent steps.
        static func anchorRanks(count: Int) -> [Int] {
            var ranks = Array(1...min(count, 4096))
            var rank = 4096
            while rank < count {
                rank = max(rank + 1, Int(Double(rank) * 1.005))
                ranks.append(min(rank, count))
            }
            return ranks
        }

        /// Smallest number of files whose bytes reach `share`, interpolating between anchors.
        static func lookup(share: Double, anchors: [(rank: Int, sum: UInt64)], totalBytes: UInt64) -> Int {
            guard share > 0, let last = anchors.last else { return 0 }
            let target = min(share, 1) * Double(totalBytes)
            if target >= Double(last.sum) { return last.rank }
            var low = 0, high = anchors.count - 1
            while low < high {
                let middle = (low + high) / 2
                if Double(anchors[middle].sum) >= target { high = middle } else { low = middle + 1 }
            }
            guard low > 0 else { return anchors[0].rank }
            let before = anchors[low - 1], after = anchors[low]
            let fraction = (target - Double(before.sum)) / max(Double(after.sum - before.sum), 1)
            return before.rank + max(1, Int((fraction * Double(after.rank - before.rank)).rounded(.up)))
        }
    }
}

/// File sizes counted into about sixteen thousand buckets, each a fixed share of a power of two wide, so the sum of the
/// largest N sizes can be found exactly without sorting every size.
struct SizeHistogram {
    /// What one bucket holds.
    struct Bucket {
        var count = 0
        var sum: UInt64 = 0
        var smallest = UInt64.max
        var largest: UInt64 = 0
    }

    /// Zero, then 256 buckets for each power of two.
    static let bucketCount = 1 + 64 * 256
    private(set) var buckets = [Bucket](repeating: Bucket(), count: bucketCount)

    /// The bucket for a size. Increasing with size; sizes below 256 get one bucket each.
    @inline(__always) static func key(_ size: UInt64) -> Int {
        guard size > 0 else { return 0 }
        let exponent = 63 - size.leadingZeroBitCount
        let fraction = exponent >= 8 ? (size >> UInt64(exponent - 8)) & 255 : (size << UInt64(8 - exponent)) & 255
        return 1 + exponent * 256 + Int(fraction)
    }

    /// For each bucket, the spectrum slot shared by every size in it, or -1 when a 1-2-5 boundary falls inside the bucket.
    static let slotOfKey: [Int16] = (0..<bucketCount).map { key in
        let (low, high) = sizeRange(of: key)
        let slot = SpectrumEngine.binIndex(low)
        return slot == SpectrumEngine.binIndex(high) ? Int16(slot) : -1
    }

    /// The smallest and largest size that land in a bucket.
    private static func sizeRange(of key: Int) -> (UInt64, UInt64) {
        guard key > 0 else { return (0, 0) }
        let exponent = (key - 1) / 256, fraction = UInt64((key - 1) % 256)
        guard exponent >= 8 else {
            let size = (UInt64(1) << UInt64(exponent)) | (fraction >> UInt64(8 - exponent))
            return (size, size)
        }
        let step = UInt64(1) << UInt64(exponent - 8)
        let low = (UInt64(1) << UInt64(exponent)) | (fraction << UInt64(exponent - 8))
        return (low, low + (step - 1))
    }

    /// Counts one size in the bucket `key`.
    @inline(__always) mutating func add(_ size: UInt64, key: Int) {
        buckets[key].count += 1
        buckets[key].sum &+= size
        if size < buckets[key].smallest { buckets[key].smallest = size }
        if size > buckets[key].largest { buckets[key].largest = size }
    }

    /// For ascending `ranks`, the bytes held by that many of the largest sizes.
    ///
    /// A rank that ends a bucket, or falls in a bucket of equal sizes, is answered from the counts. A rank inside a bucket of
    /// differing sizes is answered from that bucket's sizes, which are collected from `sizes` and sorted on their own.
    func prefixSums(ranks: [Int], sizes: [UInt64]) -> [UInt64] {
        var answers = [UInt64](repeating: 0, count: ranks.count)
        var inexact: [(bucket: Int, rankIndex: Int, inside: Int, before: UInt64)] = []
        var seen = 0, bytesBefore: UInt64 = 0, next = 0
        for key in stride(from: SizeHistogram.bucketCount - 1, through: 0, by: -1) where buckets[key].count > 0 {
            let bucket = buckets[key]
            while next < ranks.count, ranks[next] <= seen + bucket.count {
                let inside = ranks[next] - seen
                if inside == bucket.count {
                    answers[next] = bytesBefore &+ bucket.sum
                } else if bucket.smallest == bucket.largest {
                    answers[next] = bytesBefore &+ UInt64(inside) &* bucket.smallest
                } else {
                    inexact.append((key, next, inside, bytesBefore))
                }
                next += 1
            }
            seen += bucket.count
            bytesBefore &+= bucket.sum
            if next == ranks.count { break }
        }
        resolve(inexact, into: &answers, sizes: sizes)
        return answers
    }

    /// Fills in the ranks that fall inside a bucket of differing sizes, from the sorted sizes of just those buckets.
    private func resolve(_ inexact: [(bucket: Int, rankIndex: Int, inside: Int, before: UInt64)], into answers: inout [UInt64], sizes: [UInt64]) {
        guard !inexact.isEmpty else { return }
        var slotOf = [Int32](repeating: -1, count: SizeHistogram.bucketCount)
        var members: [[UInt64]] = []
        for entry in inexact where slotOf[entry.bucket] < 0 {
            slotOf[entry.bucket] = Int32(members.count)
            members.append([])
            members[members.count - 1].reserveCapacity(buckets[entry.bucket].count)
        }
        for size in sizes {
            let slot = slotOf[SizeHistogram.key(size)]
            if slot >= 0 { members[Int(slot)].append(size) }
        }
        for slot in members.indices { members[slot].sort(by: >) }
        var running: [UInt64] = Array(repeating: 0, count: members.count)
        var taken = [Int](repeating: 0, count: members.count)
        for entry in inexact {
            let slot = Int(slotOf[entry.bucket])
            while taken[slot] < entry.inside {
                running[slot] &+= members[slot][taken[slot]]
                taken[slot] += 1
            }
            answers[entry.rankIndex] = entry.before &+ running[slot]
        }
    }
}
