import DYCore
import Foundation
import XCTest
@testable import DYAnalysis

/// Compares the engines with the earlier implementations kept in this test target, on large and small trees.
final class EngineOracleTests: XCTestCase {
    private static let scaleTree = ScaleTree.make(ScaleTreeShape(files: 300_000))
    private static let syntheticTree = SyntheticTree.make(scale: 4)

    /// The trees every comparison runs on, with a label for failure messages.
    private var trees: [(String, FileTree)] { [("scale", Self.scaleTree), ("synthetic", Self.syntheticTree), ("unicode", Self.unicodeTree())] }

    /// A small tree with ASCII, accented, case-folding and invalid-looking names, so the String fallback is exercised.
    private static func unicodeTree() -> FileTree {
        let sketch = TreeSketch(root: "/Users/Zoë")
        let cafe = sketch.dir(0, "Café")
        sketch.file(cafe, "Résumé.PDF", 40, modified: 100, accessed: 50)
        sketch.file(cafe, "İstanbul.txt", 30, modified: 300)
        sketch.file(cafe, "plain.txt", 20)
        let big = sketch.dir(0, "Cache")
        sketch.file(big, "ÄÖÜ cache.bin", 5000)
        sketch.file(big, "CACHE.db", 6000)
        sketch.file(big, "x/y", 1)
        let nested = sketch.dir(big, "Sub Dir")
        sketch.file(nested, "Cafe.png", 70, modified: 10)
        sketch.file(nested, "e\u{301}.png", 80)
        sketch.file(nested, "empty", 0)
        return sketch.tree()
    }

    /// A context that marks every seventh node and tiers every eleventh, so mark and safety terms have something to test.
    private func context(_ tree: FileTree) -> QueryContext {
        let decisions = (0..<tree.count).map { UInt8($0 % 7 == 0 ? 2 : 0) }
        let safety = (0..<tree.count).map { UInt8($0 % 11 == 0 ? 1 : 0) }
        return QueryContext(decisions: decisions, safety: safety, now: Int32(SyntheticTree.referenceNow))
    }

    // MARK: Query

    func testQueryMatchesTheEarlierEvaluator() {
        let texts = [
            "", "name:cache", "name:CACHE", "-name:cache", "cache", "node_modules", "path:node_modules", "path:src/a", "src/", "cache/x",
            "users/zoë/café", "café/rés", "caf\u{e9}/r", "i\u{307}stanbul", "name:é", "name:ä", "name:İ", "x/y", "/", "zoe/",
            "ext:swift,json", "ext:.pdf", "kind:video,image", "kind:code", "kind:other", "-kind:video", "kind:video -kind:image",
            "size>1mb name:a", "size<2kb", "age>1y kind:video", "opened<30d", "is:dir", "is:package", "-is:dir", "is:clone", "is:hardlink",
            "is:dataless", "is:shared", "is:unreadable", "mark:remove", "mark:none cache", "safe:safe", "safe:review kind:code",
            "name:node_modules", "name:-1", "name:.json", "name:ca", "name:zzzz", "name:a-", "name:E", "name:x", "name:file.", "name:abcdefghijklmnopqrstuvwxyz0123456789", "cache is:dir", "path:cache name:a", "path:cache is:package", "-path:cache kind:image", "name:a name:e name:i",
        ]
        for (label, tree) in trees {
            let context = context(tree)
            for text in texts {
                let query = Query.parse(text)
                let old = OldQueryEngine.matches(query, tree: tree, context: context, isCancelled: { false })
                let new = QueryEngine.matches(query, tree: tree, context: context, isCancelled: { false })
                XCTAssertEqual(old, new, "query '\(text)' on \(label) differs")
            }
        }
    }

    func testQueryStopsWhenCancelled() {
        XCTAssertNil(QueryEngine.matches(Query.parse("name:a"), tree: Self.scaleTree, context: QueryContext(), isCancelled: { true }))
    }

    func testQueryMatchesWithoutDecisionArrays() {
        let tree = Self.syntheticTree
        let context = QueryContext(now: Int32(SyntheticTree.referenceNow))
        for text in ["mark:none", "safe:safe", "name:a mark:keep"] {
            let query = Query.parse(text)
            XCTAssertEqual(OldQueryEngine.matches(query, tree: tree, context: context, isCancelled: { false }),
                           QueryEngine.matches(query, tree: tree, context: context, isCancelled: { false }), text)
        }
    }

    // MARK: Spectrum

    /// The same bins, curve, totals and share lookups.
    private func assertSpectrumEqual(_ old: SpectrumResult, _ new: SpectrumResult, _ label: String) {
        XCTAssertEqual(old.totalFiles, new.totalFiles, label)
        XCTAssertEqual(old.totalBytes, new.totalBytes, label)
        XCTAssertEqual(old.bins.count, new.bins.count, label)
        for (a, b) in zip(old.bins, new.bins) {
            XCTAssertEqual([a.lower, a.upper, a.count, a.bytes], [b.lower, b.upper, b.count, b.bytes], label)
            XCTAssertEqual(a.bytesByKind, b.bytesByKind, label)
            XCTAssertEqual(a.countByKind, b.countByKind, label)
        }
        XCTAssertEqual(old.curve.count, new.curve.count, label)
        for (a, b) in zip(old.curve, new.curve) {
            XCTAssertEqual(a.itemShare, b.itemShare, label)
            XCTAssertEqual(a.byteShare, b.byteShare, label)
        }
        for percent in 0...200 {
            let share = Double(percent) / 200
            XCTAssertEqual(old.itemsForShare(share), new.itemsForShare(share), "\(label) share \(share)")
        }
        for share in [0.0001, 0.001, 0.9999, 1.5, -1] { XCTAssertEqual(old.itemsForShare(share), new.itemsForShare(share), "\(label) share \(share)") }
    }

    /// The lenses a tree is compared under: plain, with a query hiding most files, and with a hidden subtree.
    private func lenses(_ tree: FileTree) -> [(String, TreeLens)] {
        let matches = QueryEngine.matches(Query.parse("kind:video,image,code"), tree: tree, context: context(tree), isCancelled: { false })
        let hidden = (0..<tree.count).map { $0 % 13 == 5 }
        return [("plain", TreeLens(tree: tree)), ("query", TreeLens(tree: tree, matches: matches)), ("hidden", TreeLens(tree: tree, hidden: hidden))]
    }

    /// A few subtrees to compute under: the root, the first folder, and the widest one.
    private func roots(_ tree: FileTree) -> [NodeID] {
        var widest: NodeID = 0
        for id in 0..<NodeID(tree.count) where tree.children(id).count > tree.children(widest).count { widest = id }
        return Array(Set([0, 1, widest, NodeID(tree.count - 1)])).sorted()
    }

    func testSpectrumMatchesTheEarlierEngine() {
        for (label, tree) in trees {
            for (lensLabel, lens) in lenses(tree) {
                for root in roots(tree) {
                    assertSpectrumEqual(OldSpectrumEngine.compute(lens: lens, under: root), SpectrumEngine.compute(lens: lens, under: root),
                                        "\(label) \(lensLabel) under \(root)")
                }
            }
        }
    }

    func testSpectrumMatchesWithManyEqualAndHugeSizes() {
        let sketch = TreeSketch(root: "/s")
        var state: UInt64 = 99
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 11 }
        for index in 0..<30_000 {
            let size: UInt64
            switch next() % 6 {
            case 0: size = 4096
            case 1: size = 0
            case 2: size = next() % 300
            case 3: size = next() >> UInt64(next() % 40)
            case 4: size = UInt64.max - next() % 5
            default: size = 4096 * (1 + next() % 9)
            }
            sketch.file(0, "f\(index)", size)
        }
        let lens = TreeLens(tree: sketch.tree())
        assertSpectrumEqual(OldSpectrumEngine.compute(lens: lens, under: 0), SpectrumEngine.compute(lens: lens, under: 0), "mixed sizes")
    }

    func testSpectrumOfNothingAndOfOneFile() {
        let empty = TreeSketch(root: "/e")
        let one = TreeSketch(root: "/o")
        one.file(0, "a", 77)
        for sketch in [empty, one] {
            let lens = TreeLens(tree: sketch.tree())
            assertSpectrumEqual(OldSpectrumEngine.compute(lens: lens, under: 0), SpectrumEngine.compute(lens: lens, under: 0), "tiny")
        }
    }

    func testBinIndexMatchesTheEarlierFunctionAroundEveryBoundary() {
        var sizes: [UInt64] = [0, 1, UInt64.max, UInt64.max - 1, UInt64(Int64.max)]
        var power: UInt64 = 1
        for _ in 0..<20 {
            for mantissa: UInt64 in [1, 2, 5] {
                let (bound, overflow) = power.multipliedReportingOverflow(by: mantissa)
                if !overflow { sizes += [bound - 1, bound, bound + 1] }
            }
            let (next, overflow) = power.multipliedReportingOverflow(by: 10)
            if overflow { break }
            power = next
        }
        for size in sizes where size < UInt64.max { XCTAssertEqual(SpectrumEngine.binIndex(size), OldSpectrumEngine.binIndex(size), "\(size)") }
        XCTAssertEqual(SpectrumEngine.binIndex(UInt64.max), OldSpectrumEngine.binIndex(UInt64.max))
    }

    func testBucketTableAgreesWithTheEarlierBinForEverySizeItHolds() {
        var state: UInt64 = 5
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
        var sizes: [UInt64] = Array(0..<2_000)
        for _ in 0..<400_000 { sizes.append(next() >> UInt64(next() % 64)) }
        for decade in 0..<20 { for mantissa: UInt64 in [1, 2, 5] {
            let (bound, overflow) = UInt64(pow(10.0, Double(decade))).multipliedReportingOverflow(by: mantissa)
            if !overflow { sizes += [bound &- 1, bound, bound &+ 1] }
        } }
        let table = SizeHistogram.slotOfKey
        for size in sizes {
            let slot = table[SizeHistogram.key(size)]
            if slot >= 0 { XCTAssertEqual(Int(slot), OldSpectrumEngine.binIndex(size), "\(size)") }
        }
        XCTAssertGreaterThan(table.filter { $0 >= 0 }.count, SizeHistogram.bucketCount - 200)
    }

    func testSpectrumStopsWhenCancelled() {
        let lens = TreeLens(tree: Self.scaleTree)
        let result = SpectrumEngine.compute(lens: lens, under: 0, isCancelled: { true })
        XCTAssertTrue(result.bins.isEmpty)
        XCTAssertEqual(result.totalFiles, 0)
    }

    // MARK: Field

    func testFieldMatchesTheEarlierEngine() {
        for (label, tree) in trees {
            for (lensLabel, lens) in lenses(tree) {
                for root in roots(tree) {
                    for limit in [0, 1, 7, 100, 5_000, 20_001, 150_000] {
                        for clock in [FieldClock.modified, .accessed] {
                            let old = OldFieldEngine.compute(lens: lens, under: root, clock: clock, maxPoints: limit)
                            let new = FieldEngine.compute(lens: lens, under: root, clock: clock, maxPoints: limit)
                            let message = "\(label) \(lensLabel) under \(root) limit \(limit)"
                            XCTAssertEqual(old.nodes, new.nodes, message)
                            XCTAssertEqual(old.kinds, new.kinds, message)
                            XCTAssertEqual(old.positions, new.positions, message)
                            XCTAssertEqual(old.ageRange, new.ageRange, message)
                            XCTAssertEqual(old.sizeRange, new.sizeRange, message)
                        }
                    }
                }
            }
        }
    }

    func testFieldMatchesWhenManyFilesShareASize() {
        let sketch = TreeSketch(root: "/s")
        for index in 0..<20_000 { sketch.file(0, "f\(index)", index % 5 == 0 ? 4096 : UInt64(1 + index % 50), modified: Int32(index)) }
        let lens = TreeLens(tree: sketch.tree())
        for limit in [10, 1_000, 4_000, 4_001, 19_999] {
            let old = OldFieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: limit)
            let new = FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: limit)
            XCTAssertEqual(old.nodes, new.nodes, "limit \(limit)")
            XCTAssertEqual(old.positions, new.positions, "limit \(limit)")
        }
    }

    func testFieldStopsWhenCancelled() {
        let lens = TreeLens(tree: Self.scaleTree)
        XCTAssertTrue(FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 100, isCancelled: { true }).nodes.isEmpty)
    }
}
