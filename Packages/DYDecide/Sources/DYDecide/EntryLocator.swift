import Foundation
import DYCore

/// Finds the tree node for many paths at once.
///
/// Paths are merged into a trie of their parts, so a folder holding many marked paths is scanned once for all of them
/// instead of once per path. The answer for each path is the one `FileTree.find(path:)` gives.
enum EntryLocator {
    /// One trie node: the paths that end here and the parts that continue below it.
    private struct TrieNode {
        var paths: [String] = []
        var next: [[UInt8]: Int] = [:]
    }

    /// Returns the node of every path that exists in `tree`. Paths that don't exist are left out.
    static func locate(paths: [String], in tree: FileTree) -> [(path: String, node: NodeID)] {
        var found: [(path: String, node: NodeID)] = []
        var trie = [TrieNode()]
        let rootPath = tree.name(0)
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        for path in paths {
            if path == rootPath { found.append((path, 0)); continue }
            guard path.hasPrefix(prefix) else { continue }
            insert(path, prefixLength: prefix.utf8.count, into: &trie)
        }
        var stack: [(trie: Int, node: NodeID)] = [(0, 0)]
        while let (index, node) = stack.popLast() {
            for path in trie[index].paths { found.append((path, node)) }
            guard !trie[index].next.isEmpty else { continue }
            for (trieIndex, child) in match(trie[index].next, under: node, in: tree) { stack.append((trieIndex, child)) }
        }
        return found
    }

    /// Adds the parts of `path` after its first `prefixLength` bytes to the trie, skipping empty parts.
    private static func insert(_ path: String, prefixLength: Int, into trie: inout [TrieNode]) {
        var current = 0
        var text = path
        text.withUTF8 { bytes in
            var start = prefixLength
            while start <= bytes.count {
                var end = start
                while end < bytes.count && bytes[end] != UInt8(ascii: "/") { end += 1 }
                if end > start {
                    let part = Array(UnsafeBufferPointer(rebasing: bytes[start..<end]))
                    if let existing = trie[current].next[part] {
                        current = existing
                    } else {
                        trie.append(TrieNode())
                        trie[current].next[part] = trie.count - 1
                        current = trie.count - 1
                    }
                }
                start = end + 1
            }
        }
        trie[current].paths.append(path)
    }

    /// The parts wanted below one folder, with a cheap length filter for the scan.
    private struct Wanted {
        var parts: [(part: [UInt8], trie: Int, length: UInt16)] = []
        var taken: [Bool] = []
        /// A bit per hash of (length, first two bytes) of each wanted part, so most children are rejected with one lookup.
        var filter = [UInt64](repeating: 0, count: 64)
        /// Bit `length & 63` for every wanted length. Checked first, because it needs no read of the name bytes.
        var lengthMask: UInt64 = 0
        var remaining = 0

        /// Builds the set from the trie's next parts.
        init(_ wanted: [[UInt8]: Int]) {
            for (part, trieIndex) in wanted where part.count <= Int(UInt16.max) {
                parts.append((part, trieIndex, UInt16(part.count)))
                let slot = Self.slot(length: part.count, first: part[0], second: part[min(1, part.count - 1)])
                lengthMask |= 1 << UInt64(part.count & 63)
                filter[slot >> 6] |= 1 << UInt64(slot & 63)
            }
            taken = [Bool](repeating: false, count: parts.count)
            remaining = parts.count
        }

        /// The filter bit for a name with this length and these leading bytes.
        @inline(__always) static func slot(length: Int, first: UInt8, second: UInt8) -> Int {
            (length &* 131 &+ Int(first) &* 7 &+ Int(second)) & 4095
        }

        /// Whether a name could be wanted. False means it certainly isn't.
        @inline(__always) func mightWant(_ name: UnsafePointer<UInt8>, length: UInt16) -> Bool {
            let slot = Self.slot(length: Int(length), first: name[0], second: name[length > 1 ? 1 : 0])
            return filter.withUnsafeBufferPointer { $0[slot >> 6] >> UInt64(slot & 63) & 1 != 0 }
        }

        /// Returns the trie index of the untaken part equal to `name`, marking it taken.
        mutating func claim(_ name: UnsafeRawPointer, length: UInt16) -> Int? {
            for index in parts.indices where !taken[index] && parts[index].length == length {
                let equal = parts[index].part.withUnsafeBytes { length == 0 || memcmp(name, $0.baseAddress!, Int(length)) == 0 }
                guard equal else { continue }
                taken[index] = true
                remaining -= 1
                return parts[index].trie
            }
            return nil
        }
    }

    /// Scans the children of `parent` once and returns the first child named like each wanted part.
    private static func match(_ wanted: [[UInt8]: Int], under parent: NodeID, in tree: FileTree) -> [(trie: Int, node: NodeID)] {
        var set = Wanted(wanted)
        var results: [(trie: Int, node: NodeID)] = []
        let columns = tree.columns
        let range = tree.children(parent)
        columns.nameBytes.withUnsafeBufferPointer { names in
            columns.nameLength.withUnsafeBufferPointer { lengths in
                columns.nameOffset.withUnsafeBufferPointer { offsets in
                    var child = Int(range.lowerBound)
                    let end = Int(range.upperBound)
                    while child < end, set.remaining > 0 {
                        let length = lengths[child]
                        guard set.lengthMask >> UInt64(length & 63) & 1 != 0, length > 0 else { child += 1; continue }
                        let name = names.baseAddress! + Int(offsets[child])
                        if set.mightWant(name, length: length), let trie = set.claim(UnsafeRawPointer(name), length: length) {
                            results.append((trie, NodeID(child)))
                        }
                        child += 1
                    }
                }
            }
        }
        return results
    }
}
