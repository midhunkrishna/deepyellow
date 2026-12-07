import Darwin
import Foundation

/// One run of physical bytes on a device.
public struct PhysicalExtent: Sendable, Equatable {
    /// The device the bytes live on (`st_dev`).
    public var device: Int32
    /// Byte offset on the device.
    public var offset: UInt64
    /// Length in bytes.
    public var length: UInt64

    /// Creates an extent.
    public init(device: Int32, offset: UInt64, length: UInt64) {
        self.device = device
        self.offset = offset
        self.length = length
    }
}

/// Reads a file's physical extents from the kernel. Read-only.
public struct ExtentMap: Sendable {
    /// Creates a mapper.
    public init() {}

    /// The physical extents of the regular file at `path`, or nil when it can't be opened or mapped.
    public func extents(path: String) -> [PhysicalExtent]? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return walk(descriptor: descriptor, device: info.st_dev, size: Int64(info.st_size))
    }

    /// Walks data regions with SEEK_DATA / SEEK_HOLE and maps each one.
    private func walk(descriptor: Int32, device: Int32, size: Int64) -> [PhysicalExtent]? {
        var result: [PhysicalExtent] = []
        var position: Int64 = 0
        while position < size {
            let dataStart = lseek(descriptor, off_t(position), SEEK_DATA)
            if dataStart < 0 { if errno == ENXIO { break }; return nil }
            var dataEnd = lseek(descriptor, dataStart, SEEK_HOLE)
            if dataEnd < 0 { dataEnd = off_t(size) }
            guard mapRegion(descriptor, device: device, from: Int64(dataStart), to: Int64(dataEnd), into: &result) else { return nil }
            position = Int64(dataEnd)
        }
        return result
    }

    /// Maps one data region `[start, end)` into extents. A region the kernel reports as unallocated is skipped.
    private func mapRegion(_ descriptor: Int32, device: Int32, from start: Int64, to end: Int64, into result: inout [PhysicalExtent]) -> Bool {
        var offset = start
        while offset < end {
            var map = log2phys()
            map.l2p_flags = 0
            map.l2p_devoffset = off_t(offset)
            map.l2p_contigbytes = off_t(end - offset)
            if fcntl(descriptor, F_LOG2PHYS_EXT, &map) != 0 {
                if errno == ERANGE || errno == ENOENT { return true }
                return false
            }
            let length = Int64(map.l2p_contigbytes)
            guard length > 0 else { return false }
            result.append(PhysicalExtent(device: device, offset: UInt64(map.l2p_devoffset), length: UInt64(length)))
            offset += length
        }
        return true
    }
}

/// A set of physical byte ranges per device, counting each byte once.
public struct ExtentSet: Sendable {
    /// Disjoint, sorted ranges per device, as start to end.
    private var ranges: [Int32: [UInt64: UInt64]] = [:]
    private var sortedStarts: [Int32: [UInt64]] = [:]

    /// Total distinct bytes held.
    public private(set) var uniqueBytes: UInt64 = 0

    /// Creates an empty set.
    public init() {}

    /// Adds `extent` and returns how many of its bytes were not already present.
    @discardableResult
    public mutating func insert(_ extent: PhysicalExtent) -> UInt64 {
        guard extent.length > 0 else { return 0 }
        var start = extent.offset
        var end = extent.offset + extent.length
        // Take the storage out of the dictionaries so mutating it does not copy it.
        var map = ranges.removeValue(forKey: extent.device) ?? [:]
        var starts = sortedStarts.removeValue(forKey: extent.device) ?? []
        var covered: UInt64 = 0
        // First candidate: the last range starting at or before `start`.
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
    public mutating func insert(_ extents: [PhysicalExtent]) -> UInt64 {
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

/// Gives every physical byte to the lowest-ranked file that holds it, with one sort and one sweep.
public enum ExtentSweep {
    /// One extent tagged with the rank of the file it belongs to.
    private struct Tagged {
        var device: Int32
        var start: UInt64
        var end: UInt64
        var rank: Int
    }

    /// For each file, the bytes of its extents (their union) that no lower-ranked file holds.
    ///
    /// `files[rank]` is that file's extents, or nil when unreadable (it owns nothing). The result has one entry per file.
    public static func freshBytes(files: [[PhysicalExtent]?]) -> [UInt64] {
        var tagged: [Tagged] = []
        tagged.reserveCapacity(files.reduce(0) { $0 + ($1?.count ?? 0) })
        for (rank, extents) in files.enumerated() {
            for extent in extents ?? [] where extent.length > 0 {
                tagged.append(Tagged(device: extent.device, start: extent.offset, end: extent.offset + extent.length, rank: rank))
            }
        }
        tagged.sort { $0.device != $1.device ? $0.device < $1.device : $0.start < $1.start }
        var fresh = [UInt64](repeating: 0, count: files.count)
        var from = 0
        while from < tagged.count {
            var to = from + 1
            while to < tagged.count, tagged[to].device == tagged[from].device { to += 1 }
            sweep(tagged[from..<to], into: &fresh)
            from = to
        }
        return fresh
    }

    /// Sweeps one device's extents, sorted by start, crediting each stretch of bytes to the lowest rank covering it.
    private static func sweep(_ extents: ArraySlice<Tagged>, into fresh: inout [UInt64]) {
        var active = RankHeap()
        var next = extents.startIndex
        var position: UInt64 = 0
        while next < extents.endIndex || !active.isEmpty {
            if active.isEmpty { position = extents[next].start }
            while next < extents.endIndex, extents[next].start <= position {
                active.push(rank: extents[next].rank, end: extents[next].end)
                next += 1
            }
            while let top = active.top, top.end <= position { active.pop() }
            guard let top = active.top else { continue }
            var stop = top.end
            if next < extents.endIndex { stop = min(stop, extents[next].start) }
            fresh[top.rank] += stop - position
            position = stop
        }
    }

    /// A binary min-heap on rank holding each active extent's end.
    private struct RankHeap {
        private var items: [(rank: Int, end: UInt64)] = []

        /// Whether nothing is active.
        var isEmpty: Bool { items.isEmpty }
        /// The lowest-ranked active extent.
        var top: (rank: Int, end: UInt64)? { items.first }

        /// Adds an extent.
        mutating func push(rank: Int, end: UInt64) {
            items.append((rank, end))
            var child = items.count - 1
            while child > 0, items[(child - 1) / 2].rank > items[child].rank {
                items.swapAt(child, (child - 1) / 2)
                child = (child - 1) / 2
            }
        }

        /// Removes the lowest-ranked extent.
        mutating func pop() {
            items.swapAt(0, items.count - 1)
            items.removeLast()
            var parent = 0
            while true {
                var smallest = parent
                for child in [2 * parent + 1, 2 * parent + 2] where child < items.count && items[child].rank < items[smallest].rank { smallest = child }
                if smallest == parent { return }
                items.swapAt(parent, smallest)
                parent = smallest
            }
        }
    }
}
