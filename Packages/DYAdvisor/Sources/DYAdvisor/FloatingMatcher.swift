import DYCore

/// Direct, allocation-free access to node names and parents for tight loops, valid only inside `NameColumns.with`.
struct NameColumns {
    let bytes: UnsafeBufferPointer<UInt8>
    let offsets: UnsafeBufferPointer<UInt32>
    let lengths: UnsafeBufferPointer<UInt16>
    let parents: UnsafeBufferPointer<Int32>

    /// Pins the name and parent columns of `tree` for the duration of `body`.
    static func with<R>(_ tree: FileTree, _ body: (NameColumns) -> R) -> R {
        tree.columns.nameBytes.withUnsafeBufferPointer { bytes in
            tree.columns.nameOffset.withUnsafeBufferPointer { offsets in
                tree.columns.nameLength.withUnsafeBufferPointer { lengths in
                    tree.columns.parent.withUnsafeBufferPointer { parents in
                        body(NameColumns(bytes: bytes, offsets: offsets, lengths: lengths, parents: parents))
                    }
                }
            }
        }
    }

    /// The raw UTF-8 name of a node.
    @inline(__always) func name(_ index: Int) -> UnsafeBufferPointer<UInt8> {
        let start = Int(offsets[index])
        return UnsafeBufferPointer(rebasing: bytes[start..<(start + Int(lengths[index]))])
    }

    /// The parent of a node.
    @inline(__always) func parent(_ index: Int) -> Int { Int(parents[index]) }
}

/// One segment spec such as `*.sqlite&!*cache*|*.db`, compiled to lowercased byte patterns.
struct ByteSpec {
    /// One `|` alternative: the name must match `include` and none of `excludes`.
    struct Alternative {
        let include: [UInt8]
        let excludes: [[UInt8]]
    }

    let alternatives: [Alternative]

    /// Splits `spec` on `|` and `&!` exactly as `PatternMatcher.matches(spec:name:)` does.
    init(spec: String) {
        alternatives = spec.split(separator: "|").map { alternative in
            let parts = alternative.components(separatedBy: "&!")
            return Alternative(include: Array(parts[0].utf8), excludes: parts.dropFirst().map { Array($0.utf8) })
        }
    }

    /// Whether `text`, which is already lowercased apart from ASCII letters, satisfies the spec.
    @inline(__always) func matches(lowered text: UnsafeBufferPointer<UInt8>) -> Bool {
        for alternative in alternatives {
            guard ByteGlob.matches(alternative.include, text) else { continue }
            var excluded = false
            for exclusion in alternative.excludes where ByteGlob.matches(exclusion, text) { excluded = true; break }
            if !excluded { return true }
        }
        return false
    }

    /// Whether the raw name satisfies the spec, case-insensitively. ASCII names are matched in place and any other
    /// name is lowercased as a `String` first, which keeps Unicode case rules identical to `String.lowercased()`.
    func matches(name: UnsafeBufferPointer<UInt8>) -> Bool {
        if ByteGlob.isASCII(name) { return matches(lowered: name) }
        return ByteGlob.withLowercased(name) { matches(lowered: $0) }
    }
}

/// Byte-level glob and case helpers shared by the floating matcher.
enum ByteGlob {
    /// Whether every byte is below 0x80.
    @inline(__always) static func isASCII(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
        var accumulated: UInt8 = 0
        for byte in name { accumulated |= byte }
        return accumulated < 0x80
    }

    /// Lowercases an ASCII letter and leaves every other byte alone.
    @inline(__always) static func lower(_ byte: UInt8) -> UInt8 { byte &- 65 < 26 ? byte | 0x20 : byte }

    /// Runs `body` on the bytes of the name after Swift's `lowercased()`, the way the String path always has.
    static func withLowercased<R>(_ name: UnsafeBufferPointer<UInt8>, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        let lowered = Array(String(decoding: name, as: UTF8.self).lowercased().utf8)
        return lowered.withUnsafeBufferPointer(body)
    }

    /// Glob match where `*` matches any run of bytes. ASCII upper case in `text` compares as lower case.
    @inline(__always) static func matches(_ pattern: [UInt8], _ text: UnsafeBufferPointer<UInt8>) -> Bool {
        pattern.withUnsafeBufferPointer { matches($0, text) }
    }

    /// Glob match over raw buffers; the same algorithm as `PatternMatcher.glob`.
    static func matches(_ pattern: UnsafeBufferPointer<UInt8>, _ text: UnsafeBufferPointer<UInt8>) -> Bool {
        let star = UInt8(ascii: "*")
        var p = 0, t = 0, starAt = -1, mark = 0
        let patternCount = pattern.count, textCount = text.count
        while t < textCount {
            if p < patternCount, pattern[p] == star {
                starAt = p; mark = t; p += 1
            } else if p < patternCount, pattern[p] == lower(text[t]) {
                p += 1; t += 1
            } else if starAt >= 0 {
                p = starAt + 1; mark += 1; t = mark
            } else {
                return false
            }
        }
        while p < patternCount, pattern[p] == star { p += 1 }
        return p == patternCount
    }
}

/// Every floating rule pattern compiled to byte patterns and bucketed by the first byte of its leaf, so a node is
/// tested only against the few patterns that could match its name.
struct FloatingMatcher {
    /// One floating pattern: the folder segments above the leaf, the leaf, and the sibling condition.
    private struct Entry {
        let ruleIndex: Int
        let specificity: Int
        /// Segments from the outermost folder down to the leaf, which is last.
        let segments: [ByteSpec]
        let siblings: [String]
    }

    private let entries: [Entry]
    /// For each lowercased first byte of a name, the entries that could match it, in pattern order.
    private let byFirstByte: [[Int32]]
    /// The entries whose leaf can match a name that is empty.
    private let forEmptyName: [Int32]

    /// Compiles the floating patterns in `compiled`, keeping their order. Patterns with `**` in the middle never match,
    /// as before, and are dropped.
    init(compiled: [(Int, CompiledPattern)]) {
        var entries: [Entry] = []
        var firstBytes: [Set<UInt8>] = []
        var generic: [Bool] = []
        for (ruleIndex, pattern) in compiled where pattern.floating {
            let specs = pattern.segments.compactMap { segment -> ByteSpec? in
                if case .name(let spec) = segment { return ByteSpec(spec: spec) }
                return nil
            }
            guard specs.count == pattern.segments.count, let leaf = specs.last else { continue }
            var bytes = Set<UInt8>()
            var isGeneric = false
            for alternative in leaf.alternatives {
                if let first = alternative.include.first, first != UInt8(ascii: "*") { bytes.insert(first) } else { isGeneric = true }
            }
            entries.append(Entry(ruleIndex: ruleIndex, specificity: pattern.specificity, segments: specs, siblings: pattern.siblings))
            firstBytes.append(bytes)
            generic.append(isGeneric)
        }
        self.entries = entries
        var buckets = [[Int32]](repeating: [], count: 256)
        for index in entries.indices {
            for byte in 0..<256 where generic[index] || firstBytes[index].contains(UInt8(byte)) { buckets[byte].append(Int32(index)) }
        }
        self.byFirstByte = buckets
        self.forEmptyName = entries.indices.filter { generic[$0] }.map { Int32($0) }
    }

    /// Whether there is no floating pattern to test.
    var isEmpty: Bool { entries.isEmpty }

    /// The rule index of the pattern at `position`.
    func ruleIndex(at position: Int) -> Int { entries[position].ruleIndex }

    /// The specificity of the pattern at `position`.
    func specificity(at position: Int) -> Int { entries[position].specificity }

    /// Calls `body` with the position of every pattern that ends at `node`, in pattern order.
    func forEachMatch(node: Int, columns: NameColumns, tree: FileTree, _ body: (Int) -> Void) {
        let name = columns.name(node)
        if ByteGlob.isASCII(name) {
            visit(candidates: name.isEmpty ? forEmptyName : byFirstByte[Int(ByteGlob.lower(name[0]))],
                  node: node, text: name, columns: columns, tree: tree, body)
        } else {
            ByteGlob.withLowercased(name) { lowered in
                visit(candidates: lowered.isEmpty ? forEmptyName : byFirstByte[Int(lowered[0])],
                      node: node, text: lowered, columns: columns, tree: tree, body)
            }
        }
    }

    /// Tests each candidate against the lowercased leaf text first, then its folders and siblings.
    private func visit(candidates: [Int32], node: Int, text: UnsafeBufferPointer<UInt8>, columns: NameColumns, tree: FileTree,
                       _ body: (Int) -> Void) {
        for position in candidates {
            let entry = entries[Int(position)]
            guard entry.segments[entry.segments.count - 1].matches(lowered: text),
                  foldersMatch(entry, node: node, columns: columns),
                  PatternMatcher.siblingsSatisfied(entry.siblings, node: NodeID(node), tree: tree) else { continue }
            body(Int(position))
        }
    }

    /// Whether the folders above `node` match the entry's segments before its leaf, walking upward.
    private func foldersMatch(_ entry: Entry, node: Int, columns: NameColumns) -> Bool {
        var current = columns.parent(node)
        var index = entry.segments.count - 2
        while index >= 0 {
            guard current > 0, entry.segments[index].matches(name: columns.name(current)) else { return false }
            current = columns.parent(current)
            index -= 1
        }
        return true
    }

    /// The positions of every pattern that ends at `node`. Allocates, so it is meant for tests and one-off checks.
    func matchingPositions(node: NodeID, tree: FileTree) -> [Int] {
        guard node > 0 else { return [] }
        return NameColumns.with(tree) { columns in
            var found: [Int] = []
            forEachMatch(node: Int(node), columns: columns, tree: tree) { found.append($0) }
            return found
        }
    }
}
