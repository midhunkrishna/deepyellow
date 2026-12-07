import DYCore
import Foundation

@testable import DYScan

/// The insert-based extent set used before the sweep, kept as the reference answer for the randomised comparison.
struct OldExtentSet {
    private var ranges: [Int32: [UInt64: UInt64]] = [:]
    private var sortedStarts: [Int32: [UInt64]] = [:]
    private(set) var uniqueBytes: UInt64 = 0

    /// Adds `extent` and returns how many of its bytes were not already present.
    @discardableResult
    mutating func insert(_ extent: PhysicalExtent) -> UInt64 {
        guard extent.length > 0 else { return 0 }
        var start = extent.offset
        var end = extent.offset + extent.length
        var map = ranges.removeValue(forKey: extent.device) ?? [:]
        var starts = sortedStarts.removeValue(forKey: extent.device) ?? []
        var covered: UInt64 = 0
        var index = Self.lowerBound(starts, start)
        if index > 0, let previousEnd = map[starts[index - 1]], previousEnd > start { index -= 1 }
        var removeFrom = index
        var removeCount = 0
        while index < starts.count, starts[index] < end {
            let s = starts[index], e = map[s]!
            if e > start {
                covered += min(e, end) - max(s, start)
                start = min(start, s)
                end = max(end, e)
                map[s] = nil
                removeCount += 1
            } else {
                removeFrom += 1
            }
            index += 1
        }
        starts.removeSubrange(removeFrom..<(removeFrom + removeCount))
        starts.insert(start, at: Self.lowerBound(starts, start))
        map[start] = end
        ranges[extent.device] = map
        sortedStarts[extent.device] = starts
        let added = extent.length - covered
        uniqueBytes += added
        return added
    }

    /// Adds every extent and returns the number of new bytes.
    @discardableResult
    mutating func insert(_ extents: [PhysicalExtent]) -> UInt64 {
        extents.reduce(0) { $0 + insert($1) }
    }

    /// The first index whose value is not less than `value`.
    private static func lowerBound(_ array: [UInt64], _ value: UInt64) -> Int {
        var low = 0, high = array.count
        while low < high {
            let mid = (low + high) / 2
            if array[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// The attribution loop as it was before the sweep: one file at a time, in candidate order, over `OldExtentSet`.
func oldAttribute(tree: FileTree, extents: (String) -> [PhysicalExtent]?) -> SharedBlockAttribution {
    var held = OldExtentSet()
    var result = SharedBlockAttribution(attributed: [:], unmapped: 0)
    for node in SharedBlockAttributor.candidates(in: tree) {
        if let map = extents(tree.path(node)) {
            let length = map.reduce(UInt64(0)) { $0 + $1.length }
            let fresh = held.insert(map)
            let overlap = length > fresh ? length - fresh : 0
            if overlap > 0 { result.attributed[node] = tree.allocated(node) > overlap ? tree.allocated(node) - overlap : 0 }
        } else {
            result.unmapped += 1
        }
    }
    return result
}

/// A small deterministic generator so a failing seed can be replayed.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    /// The next 64 random bits (splitmix64).
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
