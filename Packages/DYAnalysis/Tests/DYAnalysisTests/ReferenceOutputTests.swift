import DYCore
import Foundation
import XCTest
@testable import DYAnalysis

/// A 64-bit FNV-1a hash, fed values in a fixed order so a digest never depends on iteration order.
private struct FNV {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    /// Mixes one 64-bit integer, byte by byte, little end first.
    mutating func add(_ number: UInt64) {
        var rest = number
        for _ in 0..<8 {
            value = (value ^ (rest & 0xFF)) &* 0x0000_0100_0000_01B3
            rest >>= 8
        }
    }

    /// Mixes a signed integer.
    mutating func add(_ number: Int) { add(UInt64(bitPattern: Int64(number))) }

    /// Mixes a boolean as 0 or 1.
    mutating func add(_ flag: Bool) { add(flag ? 1 : 0) }

    /// Mixes a real number rounded to nine decimals, so the last bit of a library call does not matter.
    mutating func add(rounded number: Double) { add(Int((number * 1e9).rounded())) }
}

/// Pins the visible results of the analysis engines on `SyntheticTree` against digests recorded from today's code.
final class ReferenceOutputTests: XCTestCase {
    /// Recorded digests, keyed by label. A change here means a visible result changed.
    private static let expected: [String: UInt64] = [
        "field-1.0": 0xae7e5d895e12bb50, "field-4.0": 0xa8502a57fe3630de,
        "lens-1.0": 0x86c1e62a4575e606, "lens-4.0": 0xdeb42ff743d5f34a,
        "query-1.0": 0x8a5cfa06305052ee, "query-4.0": 0x343a72c755e45f38,
        "spectrum-1.0": 0xb718993d75c1647b, "spectrum-4.0": 0xf41366a494b4fdea,
        "things-1.0": 0x5c40892ef185b106, "things-4.0": 0x90be205b927982c9,
    ]

    /// Computes the digest twice (building the tree fresh each time), checks both agree, then checks the recorded value.
    private func pin(_ label: String, file: StaticString = #filePath, line: UInt = #line, _ compute: () -> UInt64) {
        let first = compute()
        let second = compute()
        XCTAssertEqual(first, second, "\(label) is not stable between runs", file: file, line: line)
        print("digest \(label) 0x" + String(first, radix: 16))
        XCTAssertEqual(first, Self.expected[label], "\(label) changed", file: file, line: line)
    }

    /// The reference tree at a scale.
    private func reference(_ scale: Double) -> FileTree { SyntheticTree.make(seed: 42, scale: scale) }

    /// The folder with the most direct children, lowest id on a tie.
    private func widestFolder(_ tree: FileTree) -> NodeID {
        var best: NodeID = 0, bestCount = -1
        for id in 0..<NodeID(tree.count) where tree.children(id).count > bestCount {
            best = id
            bestCount = tree.children(id).count
        }
        return best
    }

    /// States the reference tree's size so a digest change can be read against it.
    func testReferenceTreeFacts() {
        let tree = reference(1)
        XCTAssertEqual(tree.count, 48692)
        XCTAssertEqual(tree.allocated(0), 294_082_738_283)
        XCTAssertEqual(tree.fileCount(0), 47653)
        XCTAssertEqual(widestFolder(tree), 7440)
    }

    /// Things lists for four item targets and both metrics: ids and bytes in order.
    func testThingsLists() throws {
        for scale in [1.0, 4.0] {
            pin("things-\(scale)") {
                let tree = reference(scale)
                let lens = TreeLens(tree: tree)
                var hash = FNV()
                for metric in [Metric.bytes, .files] {
                    for target in [12, 48, 200, 1000] {
                        let threshold = ThingsEngine.thresholdForApproximately(items: target, lens: lens, under: 0, metric: metric)
                        let result = ThingsEngine.cut(lens: lens, under: 0, threshold: threshold, metric: metric)
                        hash.add(Int(metric.rawValue)); hash.add(target); hash.add(threshold)
                        hash.add(result.total); hash.add(result.items.count)
                        for item in result.items { hash.add(item.id); hash.add(item.value); hash.add(item.files) }
                    }
                }
                return hash.value
            }
        }
        let lens = TreeLens(tree: reference(1))
        let result = ThingsEngine.cut(lens: lens, under: 0, threshold: ThingsEngine.thresholdForApproximately(items: 48, lens: lens, under: 0, metric: .bytes), metric: .bytes)
        XCTAssertEqual(result.items.reduce(0) { $0 + $1.value }, result.total)
        XCTAssertGreaterThan(result.items.count, 0)
    }

    /// Spectrum bins and curve points, for the whole tree.
    func testSpectrum() throws {
        for scale in [1.0, 4.0] {
            pin("spectrum-\(scale)") {
                let lens = TreeLens(tree: reference(scale))
                let spectrum = SpectrumEngine.compute(lens: lens, under: 0)
                var hash = FNV()
                hash.add(spectrum.totalFiles); hash.add(spectrum.totalBytes); hash.add(spectrum.bins.count)
                for bin in spectrum.bins {
                    hash.add(bin.lower); hash.add(bin.upper); hash.add(bin.count); hash.add(bin.bytes)
                    bin.bytesByKind.forEach { hash.add($0) }
                    bin.countByKind.forEach { hash.add($0) }
                }
                hash.add(spectrum.curve.count)
                for point in spectrum.curve { hash.add(rounded: point.itemShare); hash.add(rounded: point.byteShare) }
                for share in [0.5, 0.9, 0.99] { hash.add(spectrum.itemsForShare(share)) }
                return hash.value
            }
        }
        let spectrum = SpectrumEngine.compute(lens: TreeLens(tree: reference(1)), under: 0)
        XCTAssertEqual(spectrum.bins.reduce(0) { $0 + $1.count }, spectrum.totalFiles)
        XCTAssertEqual(spectrum.bins.reduce(0) { $0 + $1.bytes }, spectrum.totalBytes)
    }

    /// Field point count and the ids and positions of every point, for both clocks and a point cap that forces sampling.
    func testField() throws {
        for scale in [1.0, 4.0] {
            pin("field-\(scale)") {
                let lens = TreeLens(tree: reference(scale))
                var hash = FNV()
                for (clock, cap) in [(FieldClock.modified, 150_000), (.accessed, 150_000), (.modified, 500)] {
                    let field = FieldEngine.compute(lens: lens, under: 0, clock: clock, maxPoints: cap)
                    hash.add(field.nodes.count)
                    for index in field.nodes.indices {
                        hash.add(Int(field.nodes[index])); hash.add(Int(field.kinds[index]))
                        hash.add(rounded: Double(field.positions[index].x)); hash.add(rounded: Double(field.positions[index].y))
                    }
                    hash.add(rounded: Double(field.ageRange.lowerBound)); hash.add(rounded: Double(field.ageRange.upperBound))
                    hash.add(rounded: Double(field.sizeRange.lowerBound)); hash.add(rounded: Double(field.sizeRange.upperBound))
                }
                return hash.value
            }
        }
        let field = FieldEngine.compute(lens: TreeLens(tree: reference(1)), under: 0, clock: .modified, maxPoints: 150_000)
        XCTAssertEqual(field.nodes.count, field.positions.count)
        XCTAssertEqual(FieldEngine.compute(lens: TreeLens(tree: reference(1)), under: 0, clock: .modified, maxPoints: 500).nodes.count, 500)
    }

    /// Eight queries covering size, age, kind, name, is:shared, is:unreadable, a negation and a path term.
    func testQueryMatches() throws {
        let queries = ["size>100mb", "age>1y size>1mb", "kind:video", "name:cache", "is:shared", "is:unreadable",
                       "-kind:video size>10mb", "path:node_modules"]
        for scale in [1.0, 4.0] {
            pin("query-\(scale)") {
                let tree = reference(scale)
                let context = QueryContext(now: SyntheticTree.referenceNow)
                var hash = FNV()
                for text in queries {
                    let query = Query.parse(text)
                    hash.add(query.errors.count)
                    let matches = QueryEngine.matches(query, tree: tree, context: context, isCancelled: { false })!
                    var count = 0
                    for (index, value) in matches.enumerated() where value { hash.add(index); count += 1 }
                    hash.add(count)
                }
                return hash.value
            }
        }
        let tree = reference(1)
        for text in queries { XCTAssertTrue(Query.parse(text).errors.isEmpty, text) }
        let size = QueryEngine.matches(Query.parse("size>100mb"), tree: tree, context: QueryContext(now: SyntheticTree.referenceNow), isCancelled: { false })!
        XCTAssertGreaterThan(size.filter { $0 }.count, 0)
    }

    /// Visible-children order for the root and the widest folder under both metrics, with and without a query, plus dominant kinds.
    func testLensOrderAndKinds() throws {
        for scale in [1.0, 4.0] {
            pin("lens-\(scale)") {
                let tree = reference(scale)
                let context = QueryContext(now: SyntheticTree.referenceNow)
                let matches = QueryEngine.matches(Query.parse("size>1mb"), tree: tree, context: context, isCancelled: { false })
                var hash = FNV()
                for lens in [TreeLens(tree: tree), TreeLens(tree: tree, matches: matches)] {
                    hash.add(lens.size[0]); hash.add(UInt64(lens.files[0]))
                    for folder in [0, widestFolder(tree)] {
                        for metric in [Metric.bytes, .files] {
                            let children = lens.visibleChildren(of: folder, metric: metric)
                            hash.add(Int(folder)); hash.add(children.count)
                            children.forEach { hash.add(Int($0)) }
                        }
                    }
                    lens.dominantKinds().forEach { hash.add(Int($0)) }
                }
                return hash.value
            }
        }
        let tree = reference(1)
        let lens = TreeLens(tree: tree)
        XCTAssertEqual(lens.dominantKinds().count, tree.count)
        XCTAssertEqual(lens.visibleChildren(of: 0).count, lens.visibleChildren(of: 0).filter { lens.size[Int($0)] > 0 }.count)
    }
}
