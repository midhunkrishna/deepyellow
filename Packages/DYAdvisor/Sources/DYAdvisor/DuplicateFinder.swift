import CryptoKit
import DYCore
import Foundation

/// Files with identical content.
public struct DuplicateSet: Identifiable, Sendable {
    /// The SHA-256 of the content, in hex.
    public let id: String
    public let nodes: [NodeID]
    /// Size of each member in bytes.
    public let size: UInt64
    /// Bytes freed by keeping one member and removing the rest.
    public var wastedBytes: UInt64 { size &* UInt64(max(nodes.count - 1, 0)) }

    /// Creates a set.
    public init(id: String, nodes: [NodeID], size: UInt64) {
        self.id = id
        self.nodes = nodes
        self.size = size
    }
}

/// The outcome of a duplicate search.
public struct DuplicateReport: Sendable {
    /// Ordered by wasted bytes, largest first.
    public let sets: [DuplicateSet]
    /// Bytes actually read while comparing.
    public let bytesHashed: UInt64
    /// Placeholder files that were left alone because reading them would download them.
    public let skippedDataless: Int

    /// Creates a report.
    public init(sets: [DuplicateSet], bytesHashed: UInt64, skippedDataless: Int) {
        self.sets = sets
        self.bytesHashed = bytesHashed
        self.skippedDataless = skippedDataless
    }
}

/// Reads bytes from a file. A seam so tests never touch real files.
public protocol FileReading: Sendable {
    /// Reads up to `length` bytes starting at `offset`. Returns fewer at the end of the file.
    func read(path: String, offset: UInt64, length: Int) throws -> Data

    /// Reads a file from the start in successive chunks of at most `chunkSize` bytes, opening it once.
    ///
    /// Calls `body` with each non-empty chunk and stops at the end of the file or when `body` returns false.
    /// Throws if the file can't be opened or read.
    func readChunks(path: String, chunkSize: Int, _ body: (Data) -> Bool) throws
}

extension FileReading {
    /// Default: successive ranged reads until an empty read or `body` returns false.
    public func readChunks(path: String, chunkSize: Int, _ body: (Data) -> Bool) throws {
        var offset: UInt64 = 0
        while true {
            let data = try read(path: path, offset: offset, length: chunkSize)
            if data.isEmpty || !body(data) { return }
            offset += UInt64(data.count)
        }
    }
}

/// Finds files with identical content: group by size, then by head and tail hash, then by full SHA-256.
public enum DuplicateFinder {
    /// The most that is read in one call.
    static let chunk = 1 << 20
    /// Bytes sampled from each end for the cheap comparison.
    static let sample = 64 << 10

    /// What the cheap pass learned about one file.
    struct EndsResult: Sendable {
        /// Fingerprint of the head and tail samples.
        let key: String
        /// The full SHA-256 when the two samples already cover every byte of the file, else nil.
        let full: String?
        /// Bytes read for this file.
        let bytes: UInt64
    }

    /// Searches `lens` for duplicate files of at least `minimumSize` bytes.
    ///
    /// Skips placeholders (`dataless`), later hard links and clones, protected files, symlinks and anything inside a
    /// package, so a set never counts the same blocks twice. Files sharing an inode count once. `progress` runs from 0
    /// to 1. If cancelled, returns a report with no sets, because an unfinished comparison proves nothing.
    /// Up to `readers` files are read at once; the report does not depend on that number.
    public static func find(lens: TreeLens, minimumSize: UInt64, reader: FileReading, readers: Int = 1,
                            progress: @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool) async -> DuplicateReport {
        let (candidates, dataless) = candidateGroups(lens: lens, minimumSize: minimumSize)
        var hashed: UInt64 = 0
        let planned = max(candidates.values.reduce(UInt64(0)) { $0 + $1.size * UInt64($1.nodes.count) }, 1)
        var done: UInt64 = 0
        var sets: [DuplicateSet] = []
        let cancelledReport = { DuplicateReport(sets: [], bytesHashed: hashed, skippedDataless: dataless) }

        for size in candidates.keys.sorted() {
            guard let group = candidates[size] else { continue }
            let paths = group.nodes.map { lens.tree.path($0) }
            guard let ends = await mapBounded(count: paths.count, readers: readers, isCancelled: isCancelled, work: {
                endsResult(path: paths[$0], size: size, reader: reader)
            }) else { return cancelledReport() }
            var byEnds: [String: [Int]] = [:]
            for (slot, result) in ends.enumerated() {
                guard let result else { continue }
                hashed &+= result.bytes
                byEnds[result.key, default: []].append(slot)
            }
            for (_, similar) in byEnds where similar.count > 1 {
                guard let digests = await mapBounded(count: similar.count, readers: readers, isCancelled: isCancelled, work: { position in
                    let slot = similar[position]
                    if let full = ends[slot]?.full { return (digest: full, bytes: UInt64(0)) as (digest: String, bytes: UInt64)? }
                    return fullHash(path: paths[slot], size: size, reader: reader, isCancelled: isCancelled)
                }) else { return cancelledReport() }
                var byContent: [String: [NodeID]] = [:]
                for (position, found) in digests.enumerated() {
                    guard let found else { continue }
                    hashed &+= found.bytes
                    byContent[found.digest, default: []].append(group.nodes[similar[position]])
                }
                for (digest, nodes) in byContent where nodes.count > 1 {
                    sets.append(DuplicateSet(id: digest, nodes: nodes.sorted(), size: size))
                }
            }
            done += size * UInt64(group.nodes.count)
            progress(min(Double(done) / Double(planned), 1))
        }
        if isCancelled() { return cancelledReport() }
        sets.sort { $0.wastedBytes != $1.wastedBytes ? $0.wastedBytes > $1.wastedBytes : $0.id < $1.id }
        progress(1)
        return DuplicateReport(sets: sets, bytesHashed: hashed, skippedDataless: dataless)
    }

    /// Runs `work` for indices `0..<count` with at most `readers` in flight and returns results in index order.
    ///
    /// Returns nil if the search was cancelled; each reader notices that before starting its next file.
    /// With one reader the work runs in order, yielding between files.
    private static func mapBounded<T: Sendable>(count: Int, readers: Int, isCancelled: @escaping @Sendable () -> Bool,
                                                 work: @escaping @Sendable (Int) -> T) async -> [T]? {
        var results = [T?](repeating: nil, count: count)
        if readers <= 1 {
            for index in 0..<count {
                if isCancelled() { return nil }
                await Task.yield()
                results[index] = work(index)
            }
            return results.map { $0! }
        }
        let ok: Bool = await withTaskGroup(of: (Int, T?).self) { group in
            var next = 0
            var running = 0
            var stopped = false
            while true {
                while !stopped, next < count, running < readers {
                    let index = next
                    next += 1
                    running += 1
                    group.addTask { isCancelled() ? (index, nil) : (index, work(index)) }
                }
                guard running > 0, let (index, value) = await group.next() else { break }
                running -= 1
                if let value { results[index] = value } else { stopped = true }
            }
            return !stopped
        }
        return ok ? results.map { $0! } : nil
    }

    /// Eligible files grouped by content size, keeping only sizes that more than one distinct file has.
    private static func candidateGroups(lens: TreeLens, minimumSize: UInt64) -> ([UInt64: (size: UInt64, nodes: [NodeID])], Int) {
        let tree = lens.tree
        var inPackage = [Bool](repeating: false, count: tree.count)
        var bySize: [UInt64: [NodeID]] = [:]
        var seenInodes = Set<UInt64>()
        var dataless = 0
        for index in 0..<tree.count {
            let id = NodeID(index)
            let flags = tree.flags(id)
            if index > 0 {
                inPackage[index] = inPackage[Int(tree.parent(id))] || tree.flags(tree.parent(id)).contains(.package)
            }
            guard lens.included[index], !flags.contains(.directory), !flags.contains(.symlink) else { continue }
            let size = tree.logical(id)
            guard size >= max(minimumSize, 1) else { continue }
            if flags.contains(.dataless) { dataless += 1; continue }
            if !flags.isDisjoint(with: [.hardlinkDuplicate, .cloneDuplicate, .restricted]) || inPackage[index] { continue }
            let inode = tree.inode(id)
            if inode != 0, !seenInodes.insert(inode).inserted { continue }
            bySize[size, default: []].append(id)
        }
        var groups: [UInt64: (size: UInt64, nodes: [NodeID])] = [:]
        for (size, nodes) in bySize where nodes.count > 1 { groups[size] = (size, nodes) }
        return (groups, dataless)
    }

    /// A cheap fingerprint from the start and end of a file, or nil if it can't be read.
    ///
    /// When the file is at most twice the sample size the head and tail together cover every byte, so the full SHA-256
    /// is produced from them and no second read is needed. If either read came back short the full digest is left nil
    /// and the caller reads the whole file.
    static func endsResult(path: String, size: UInt64, reader: FileReading) -> EndsResult? {
        let length = Int(min(UInt64(sample), size))
        guard let head = try? reader.read(path: path, offset: 0, length: length),
              let tail = try? reader.read(path: path, offset: size - UInt64(length), length: length) else { return nil }
        var hasher = SHA256()
        hasher.update(data: head)
        hasher.update(data: tail)
        let key = hex(hasher.finalize())
        var full: String?
        if size <= 2 * UInt64(sample), head.count == length, tail.count == length {
            var whole = SHA256()
            whole.update(data: head)
            whole.update(data: tail.suffix(Int(size) - length))
            full = hex(whole.finalize())
        }
        return EndsResult(key: key, full: full, bytes: UInt64(head.count + tail.count))
    }

    /// The SHA-256 of a whole file, read in chunks, and the bytes read; nil if it can't be read or the search is cancelled.
    private static func fullHash(path: String, size: UInt64, reader: FileReading,
                                 isCancelled: @Sendable () -> Bool) -> (digest: String, bytes: UInt64)? {
        var hasher = SHA256()
        var offset: UInt64 = 0
        var cancelled = false
        let finished: Void? = try? reader.readChunks(path: path, chunkSize: chunk) { data in
            autoreleasepool {
                if isCancelled() { cancelled = true; return false }
                // Hash exactly `size` bytes, as scanned, even if the file has grown since.
                let wanted = data.prefix(Int(min(UInt64(data.count), size - offset)))
                hasher.update(data: wanted)
                offset += UInt64(wanted.count)
                return offset < size
            }
        }
        guard finished != nil, !cancelled, offset >= size else { return nil }
        return (hex(hasher.finalize()), offset)
    }

    /// Lowercase hex of a digest.
    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
