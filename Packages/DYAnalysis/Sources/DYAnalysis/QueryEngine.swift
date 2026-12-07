import DYCore
import Foundation

/// Evaluates a `Query` over every node of a tree.
public enum QueryEngine {
    /// For each node, whether it passes the query. Only leaves are set; directories with children are false, because
    /// `TreeLens` consults leaves only. Path-like terms and `is:dir` / `is:package` also match everything beneath a
    /// matching directory. Returns nil if cancelled.
    public static func matches(_ query: Query, tree: FileTree, context: QueryContext, isCancelled: () -> Bool) -> [Bool]? {
        let count = tree.count
        var result = [Bool](repeating: false, count: count)
        guard count > 0 else { return result }
        let terms = CompiledTerms(query.terms.sorted { cost($0.test) < cost($1.test) })
        let inheriting = terms.inheritingPositions
        var bitOf = [Int](repeating: -1, count: terms.count)
        for (bit, term) in inheriting.enumerated() { bitOf[term] = bit }
        var masks = [UInt32](repeating: 0, count: inheriting.isEmpty ? 0 : count)
        let columns = tree.columns
        var evaluator = NodeEvaluator(tree: tree, columns: columns, context: context)

        let cancelled: Bool = NameReader.with(tree) { names in
            terms.withTerms { compiled in
                columns.childCount.withUnsafeBufferPointer { childCount in
                    columns.parent.withUnsafeBufferPointer { parent in
                        result.withUnsafeMutableBufferPointer { output in
                            masks.withUnsafeMutableBufferPointer { masks in
                                for index in 0..<count {
                                    if index & 0xFFFF == 0, isCancelled() { return true }
                                    let parentMask: UInt32 = index > 0 && !masks.isEmpty ? masks[Int(parent[index])] : 0
                                    if childCount[index] > 0 {
                                        guard !inheriting.isEmpty else { continue }
                                        var mask = parentMask
                                        for term in inheriting where mask & (1 << UInt32(bitOf[term])) == 0 {
                                            if evaluator.test(compiled.baseAddress! + term, node: index, names: names) { mask |= 1 << UInt32(bitOf[term]) }
                                        }
                                        masks[index] = mask
                                        continue
                                    }
                                    var passes = true
                                    for position in 0..<compiled.count {
                                        let bit = bitOf[position]
                                        let term = compiled.baseAddress! + position
                                        let value = bit >= 0 && parentMask & (1 << UInt32(bit)) != 0
                                            || (term.pointee.operation == .name
                                                ? contains(names.name(index), term, slack: names.slack(after: names.name(index)))
                                                : evaluator.test(term, node: index, names: names))
                                        if value == term.pointee.negated { passes = false; break }
                                    }
                                    output[index] = passes
                                }
                                return false
                            }
                        }
                    }
                }
            }
        }
        if cancelled { return nil }
        return result
    }

    /// Rough evaluation cost, so cheap terms run first.
    private static func cost(_ test: Query.Test) -> Int {
        switch test {
        case .size, .age, .opened, .kind, .mark, .safe, .flag: 0
        case .ext, .name: 1
        case .path: 2
        case .pathSlash: 3
        }
    }

    /// Compares an age in seconds with a limit.
    @inline(__always) fileprivate static func compare(_ age: Int64, greater: Bool, _ limit: Int64) -> Bool {
        greater ? age > limit : age < limit
    }

    /// Whether the last extension of `name` equals one of `list`, ignoring ASCII case.
    fileprivate static func hasExtension(_ name: UnsafeBufferPointer<UInt8>, _ list: UnsafeBufferPointer<UnsafeBufferPointer<UInt8>>) -> Bool {
        guard let dot = name.lastIndex(of: 46), dot > 0, dot < name.count - 1 else { return false }
        let suffix = UnsafeBufferPointer(rebasing: name[(dot + 1)...])
        for candidate in list where equalsIgnoringCase(suffix, candidate) { return true }
        return false
    }

    /// Whether `haystack` equals `lowerNeedle` ignoring ASCII case.
    private static func equalsIgnoringCase(_ haystack: UnsafeBufferPointer<UInt8>, _ lowerNeedle: UnsafeBufferPointer<UInt8>) -> Bool {
        guard haystack.count == lowerNeedle.count else { return false }
        for index in 0..<haystack.count where Glob.lower(haystack[index]) != lowerNeedle[index] { return false }
        return true
    }

    /// Whether `haystack` contains the term's lowercase needle, ignoring ASCII case, without allocating.
    ///
    /// Sixteen start positions at a time are tested for the needle's first and last byte, each in either case; only a
    /// position passing both checks the whole needle. `slack` is how many bytes after the end of `haystack` can be read
    /// safely, as when it is a name inside the shared name buffer; they are looked at but never counted as part of a match.
    @inline(__always) fileprivate static func contains(_ haystack: UnsafeBufferPointer<UInt8>, _ term: UnsafePointer<CompiledTerm>,
                                                       slack: Int = 0) -> Bool {
        let needle = term.pointee.needle
        let length = needle.count
        if length == 0 { return true }
        guard haystack.count >= length, let base = haystack.baseAddress else { return false }
        let last = haystack.count - length
        let firstLower = SIMD16<UInt8>(repeating: term.pointee.firstLower), firstUpper = SIMD16<UInt8>(repeating: term.pointee.firstUpper)
        let endLower = SIMD16<UInt8>(repeating: term.pointee.lastLower), endUpper = SIMD16<UInt8>(repeating: term.pointee.lastUpper)
        var start = 0
        while start <= last {
            if start + length - 1 + 16 <= haystack.count + slack {
                let head = UnsafeRawPointer(base + start).loadUnaligned(as: SIMD16<UInt8>.self)
                let tail = UnsafeRawPointer(base + start + length - 1).loadUnaligned(as: SIMD16<UInt8>.self)
                if any(((head .== firstLower) .| (head .== firstUpper)) .& ((tail .== endLower) .| (tail .== endUpper))) {
                    let stop = min(start + 16, last + 1)
                    for position in start..<stop {
                        let byte = haystack[position]
                        if byte == term.pointee.firstLower || byte == term.pointee.firstUpper, matches(haystack, at: position, needle) { return true }
                    }
                }
                start += 16
            } else {
                if matches(haystack, at: start, needle) { return true }
                start += 1
            }
        }
        return false
    }

    /// Whether the needle sits in `haystack` at `position`, ignoring ASCII case. The caller guarantees it fits.
    @inline(__always) private static func matches(_ haystack: UnsafeBufferPointer<UInt8>, at position: Int, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
        var offset = 0
        while offset < needle.count, Glob.lower(haystack[position + offset]) == needle[offset] { offset += 1 }
        return offset == needle.count
    }
}

/// A set of 256 bits, one per possible `UInt8`, for membership tests that need no hashing.
struct ByteMask: Sendable {
    private var low: UInt64 = 0, lowMiddle: UInt64 = 0, highMiddle: UInt64 = 0, high: UInt64 = 0

    /// Builds the mask holding every value of `values`.
    init(_ values: Set<UInt8>) {
        for value in values {
            let bit = UInt64(1) << UInt64(value & 63)
            switch value >> 6 {
            case 0: low |= bit
            case 1: lowMiddle |= bit
            case 2: highMiddle |= bit
            default: high |= bit
            }
        }
    }

    /// Whether `value` is in the mask.
    @inline(__always) func contains(_ value: UInt8) -> Bool {
        let word: UInt64
        switch value >> 6 {
        case 0: word = low
        case 1: word = lowMiddle
        case 2: word = highMiddle
        default: word = high
        }
        return word & (UInt64(1) << UInt64(value & 63)) != 0
    }
}

/// What a compiled term tests.
private enum TermOperation {
    case size, age, opened, kind, ext, name, path, pathSlash, flag, mark, safe
}

/// A query term reduced to plain values, so evaluating it per node copies nothing and retains nothing.
private struct CompiledTerm {
    var operation: TermOperation
    var negated: Bool
    /// For size, age and opened: whether the comparison is "greater".
    var greater = false
    /// For age and opened: the limit in seconds. For mark and safe: the raw value.
    var limit: Int64 = 0
    /// For size: the limit in bytes.
    var sizeLimit: UInt64 = 0
    var kinds = ByteMask([])
    var flag: Query.Flag = .directory
    /// The needle for name and path terms, lowercase, owned by the `CompiledTerms` that made it.
    var needle = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    /// The first needle byte and its uppercase form, for a quick scan.
    var firstLower: UInt8 = 0
    var firstUpper: UInt8 = 0
    /// The last needle byte and its uppercase form.
    var lastLower: UInt8 = 0
    var lastUpper: UInt8 = 0
    /// For ext: the extensions, owned by the `CompiledTerms` that made it.
    var extensions = UnsafeBufferPointer<UnsafeBufferPointer<UInt8>>(start: nil, count: 0)
}

/// The compiled form of a query's terms. Owns the byte storage the terms point into.
private final class CompiledTerms {
    private var terms: [CompiledTerm] = []
    private var owned: [UnsafeMutableBufferPointer<UInt8>] = []
    private var ownedLists: [UnsafeMutableBufferPointer<UnsafeBufferPointer<UInt8>>] = []
    /// Positions of the terms whose truth carries from a directory to its contents.
    private(set) var inheritingPositions: [Int] = []
    var count: Int { terms.count }

    /// Compiles `source`, keeping their order.
    init(_ source: [Query.Term]) {
        for (position, term) in source.enumerated() {
            terms.append(compile(term))
            if CompiledTerms.isInheriting(term.test) { inheritingPositions.append(position) }
        }
    }

    deinit {
        for buffer in owned { buffer.deallocate() }
        for list in ownedLists { list.deallocate() }
    }

    /// Runs `body` with the terms; they are valid only inside it.
    func withTerms<R>(_ body: (UnsafeBufferPointer<CompiledTerm>) -> R) -> R {
        withExtendedLifetime(self) { terms.withUnsafeBufferPointer(body) }
    }

    /// Whether a term's truth carries down from a directory to its contents.
    private static func isInheriting(_ test: Query.Test) -> Bool {
        switch test {
        case .path, .flag(.directory), .flag(.package): true
        default: false
        }
    }

    /// Copies bytes into storage this object owns and returns a view of them.
    private func keep(_ bytes: [UInt8]) -> UnsafeBufferPointer<UInt8> {
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(bytes.count, 1))
        _ = buffer.initialize(from: bytes)
        owned.append(buffer)
        return UnsafeBufferPointer(start: buffer.baseAddress, count: bytes.count)
    }

    /// Reduces one term to plain values.
    private func compile(_ term: Query.Term) -> CompiledTerm {
        switch term.test {
        case .size(let comparison, let limit):
            var result = CompiledTerm(operation: .size, negated: term.negated)
            result.greater = comparison == .greater
            result.sizeLimit = limit
            return result
        case .age(let comparison, let seconds):
            return timed(.age, term, comparison, seconds)
        case .opened(let comparison, let seconds):
            return timed(.opened, term, comparison, seconds)
        case .kind(let kinds):
            var result = CompiledTerm(operation: .kind, negated: term.negated)
            result.kinds = ByteMask(kinds)
            return result
        case .ext(let list):
            var result = CompiledTerm(operation: .ext, negated: term.negated)
            let views = list.map { keep($0) }
            let buffer = UnsafeMutableBufferPointer<UnsafeBufferPointer<UInt8>>.allocate(capacity: max(views.count, 1))
            _ = buffer.initialize(from: views)
            ownedLists.append(buffer)
            result.extensions = UnsafeBufferPointer(start: buffer.baseAddress, count: views.count)
            return result
        case .name(let needle): return searching(.name, term, needle)
        case .path(let needle): return searching(.path, term, needle)
        case .pathSlash(let needle): return searching(.pathSlash, term, needle)
        case .flag(let flag):
            var result = CompiledTerm(operation: .flag, negated: term.negated)
            result.flag = flag
            return result
        case .mark(let value):
            var result = CompiledTerm(operation: .mark, negated: term.negated)
            result.limit = Int64(value)
            return result
        case .safe(let value):
            var result = CompiledTerm(operation: .safe, negated: term.negated)
            result.limit = Int64(value)
            return result
        }
    }

    /// A term comparing an age in seconds.
    private func timed(_ operation: TermOperation, _ term: Query.Term, _ comparison: Query.Comparison, _ seconds: Int64) -> CompiledTerm {
        var result = CompiledTerm(operation: operation, negated: term.negated)
        result.greater = comparison == .greater
        result.limit = seconds
        return result
    }

    /// A term looking for a needle, with the two forms of its first and last bytes.
    private func searching(_ operation: TermOperation, _ term: Query.Term, _ needle: [UInt8]) -> CompiledTerm {
        var result = CompiledTerm(operation: operation, negated: term.negated)
        result.needle = keep(needle)
        if let first = needle.first, let last = needle.last {
            result.firstLower = first
            result.firstUpper = first >= 97 && first <= 122 ? first - 32 : first
            result.lastLower = last
            result.lastUpper = last >= 97 && last <= 122 ? last - 32 : last
        }
        return result
    }
}

/// Evaluates compiled terms against single nodes, reusing one buffer for the paths of path terms.
private struct NodeEvaluator {
    let tree: FileTree
    let columns: FileTreeColumns
    let context: QueryContext
    /// The lowercase bytes of the last path built, reused between nodes.
    private var pathBytes: [UInt8] = []
    /// The ancestors of the node whose path is being built, reused between nodes.
    private var ancestors: [Int] = []
    /// The lowercase root path as bytes, and whether every byte is ASCII.
    private let rootBytes: [UInt8]
    private let rootIsASCII: Bool

    /// Prepares an evaluator for `tree`.
    init(tree: FileTree, columns: FileTreeColumns, context: QueryContext) {
        self.tree = tree
        self.columns = columns
        self.context = context
        let root = tree.withName(0) { Array($0) }
        rootIsASCII = root.allSatisfy { $0 < 0x80 }
        rootBytes = root.map(Glob.lower)
    }

    /// Evaluates a term against one node alone, ignoring ancestors.
    mutating func test(_ term: UnsafePointer<CompiledTerm>, node: Int, names: NameReader) -> Bool {
        switch term.pointee.operation {
        case .name, .path:
            return QueryEngine.contains(names.name(node), term, slack: names.slack(after: names.name(node)))
        case .size:
            return term.pointee.greater ? columns.allocated[node] > term.pointee.sizeLimit : columns.allocated[node] < term.pointee.sizeLimit
        case .age:
            return QueryEngine.compare(Int64(context.now) - Int64(columns.modified[node]), greater: term.pointee.greater, term.pointee.limit)
        case .opened:
            return QueryEngine.compare(Int64(context.now) - Int64(columns.accessed[node]), greater: term.pointee.greater, term.pointee.limit)
        case .kind:
            return term.pointee.kinds.contains(columns.kind[node])
        case .ext:
            return QueryEngine.hasExtension(names.name(node), term.pointee.extensions)
        case .pathSlash:
            return containsInPath(node, term, names: names)
        case .flag:
            return flagTest(term.pointee.flag, node: node)
        case .mark:
            return Int64(context.decisions.isEmpty ? 0 : context.decisions[node]) == term.pointee.limit
        case .safe:
            return Int64(context.safety.isEmpty ? 0 : context.safety[node]) == term.pointee.limit
        }
    }

    /// Whether a node's full path contains the term's needle, ignoring case.
    ///
    /// Paths made only of ASCII are built as lowercase bytes in a reused buffer. A path with any other byte goes through
    /// `String.lowercased()`, which folds more than ASCII.
    private mutating func containsInPath(_ node: Int, _ term: UnsafePointer<CompiledTerm>, names: NameReader) -> Bool {
        if buildASCIIPath(node, names: names) {
            return pathBytes.withUnsafeBufferPointer { QueryEngine.contains($0, term) }
        }
        let folded = Array(tree.path(NodeID(node)).lowercased().utf8)
        return folded.withUnsafeBufferPointer { QueryEngine.contains($0, term) }
    }

    /// Fills `pathBytes` with the lowercase path of `node` and returns true, or returns false when any byte is not ASCII.
    private mutating func buildASCIIPath(_ node: Int, names: NameReader) -> Bool {
        guard rootIsASCII else { return false }
        pathBytes.removeAll(keepingCapacity: true)
        pathBytes.append(contentsOf: rootBytes)
        guard node > 0 else { return true }
        if pathBytes.last != 47 { pathBytes.append(47) }
        ancestors.removeAll(keepingCapacity: true)
        var current = node
        while current > 0 {
            ancestors.append(current)
            current = Int(columns.parent[current])
        }
        var ascii = true
        for position in stride(from: ancestors.count - 1, through: 0, by: -1) {
            for byte in names.name(ancestors[position]) {
                if byte >= 0x80 { ascii = false }
                pathBytes.append(Glob.lower(byte))
            }
            if position > 0 { pathBytes.append(47) }
        }
        return ascii
    }

    /// The flag tests, from a node's flag bits.
    private func flagTest(_ flag: Query.Flag, node: Int) -> Bool {
        let flags = columns.flags[node]
        switch flag {
        case .directory: return flags & NodeFlags.directory.rawValue != 0
        case .package: return flags & NodeFlags.package.rawValue != 0
        case .clone: return flags & (NodeFlags.cloneDuplicate.rawValue | NodeFlags.mayShareBlocks.rawValue) != 0
        case .hardlink: return flags & NodeFlags.hardlinkDuplicate.rawValue != 0
        case .dataless: return flags & NodeFlags.dataless.rawValue != 0
        case .shared:
            return flags & NodeFlags.directory.rawValue == 0
                && (columns.diskBytes.isEmpty ? columns.allocated[node] : columns.diskBytes[node]) > columns.privateBytes[node]
        case .unreadable: return flags & NodeFlags.unreadable.rawValue != 0
        }
    }
}

extension NameReader {
    /// How many bytes follow `name` in the shared name buffer, so a scan may read past its end without leaving the buffer.
    @inline(__always) fileprivate func slack(after name: UnsafeBufferPointer<UInt8>) -> Int {
        guard let end = bytes.baseAddress.map({ $0 + bytes.count }), let nameEnd = name.baseAddress.map({ $0 + name.count }) else { return 0 }
        return end - nameEnd
    }
}
