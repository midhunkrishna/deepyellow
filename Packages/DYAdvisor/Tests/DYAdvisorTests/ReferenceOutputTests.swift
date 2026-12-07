import DYAnalysis
import DYCore
import Foundation
import XCTest
@testable import DYAdvisor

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

    /// Mixes a string's UTF-8 bytes, then its length.
    mutating func add(_ text: String) {
        for byte in text.utf8 { add(UInt64(byte)) }
        add(text.utf8.count)
    }
}

/// Pins the visible results of the advisor and ignore engines on `SyntheticTree` against digests recorded from today's code.
final class ReferenceOutputTests: XCTestCase {
    /// Recorded digests, keyed by label. A change here means a visible result changed.
    private static let expected: [String: UInt64] = [
        "ignore-1.0": 0x498b51e4f241b07d, "ignore-4.0": 0x4cf1586fb0544fdf,
        "reclaim-1.0": 0xe964aead9eaa3d7, "reclaim-4.0": 0x47fb3da2bd71aa98,
        "worklists-1.0": 0x38e586fd9d9b8f44, "worklists-4.0": 0x979a712ad57c912e,
    ]
    private let home = "/Users/demo"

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

    /// The repo rules, or a failed test.
    private func rules() throws -> [ReclaimRule] {
        XCTAssertFalse(repoRules.isEmpty)
        return repoRules
    }

    /// The reclaim report for a tree, from the repo rules.
    private func reclaimReport(_ tree: FileTree) throws -> ReclaimReport {
        try XCTUnwrap(ReclaimEngine.analyze(lens: TreeLens(tree: tree), home: home, rules: try rules(), isCancelled: { false }))
    }

    /// Folds a reclaim report into a hash: families in order with rule, tier, node ids and byte totals, then every node's tier.
    private func fold(_ report: ReclaimReport) -> FNV {
        var hash = FNV()
        hash.add(report.families.count)
        for family in report.families {
            hash.add(family.rule.id); hash.add(Int(family.rule.tier.rawValue))
            hash.add(family.nodes.count)
            family.nodes.forEach { hash.add(Int($0)) }
            hash.add(family.bytes); hash.add(family.reclaimable); hash.add(family.files); hash.add(Int(family.newestModified))
        }
        report.nodeTier.forEach { hash.add(Int($0)) }
        return hash
    }

    /// Counts that explain a digest change.
    func testFacts() throws {
        let tree = reference(1)
        let report = try reclaimReport(tree)
        let hidden = IgnoreEngine.evaluate(IgnoreRuleSet.defaults, tree: tree, home: home, isCancelled: { false })!.hidden.filter { $0 }.count
        XCTAssertEqual(report.families.count, 14)
        XCTAssertEqual(report.families.reduce(0) { $0 + $1.bytes }, 48_113_543_828)
        XCTAssertEqual(hidden, 2)
    }

    /// Every family of the repo rules: rule id, tier, node ids, bytes, and the tier of every node.
    func testReclaimReport() throws {
        for scale in [1.0, 4.0] {
            pin("reclaim-\(scale)") { (try? reclaimReport(reference(scale))).map { fold($0).value } ?? 0 }
        }
        let report = try reclaimReport(reference(1))
        XCTAssertGreaterThan(report.families.count, 0)
        XCTAssertEqual(report.nodeTier.count, reference(1).count)
    }

    /// The worklists, from the reclaim report, an ownership pass against an empty app catalog, and no duplicate search.
    func testWorklists() throws {
        for scale in [1.0, 4.0] {
            pin("worklists-\(scale)") {
                guard let tree = Optional(reference(scale)), let report = try? reclaimReport(tree) else { return 0 }
                let lens = TreeLens(tree: tree)
                guard let ownership = OwnershipEngine.analyze(lens: lens, home: home, catalog: FakeCatalog(), isCancelled: { false }) else { return 0 }
                var hash = FNV()
                hash.add(ownership.folders.count)
                for folder in ownership.folders { hash.add(Int(folder.node)); hash.add(String(describing: folder.ownership)); hash.add(folder.bytes); hash.add(Int(folder.newestModified)) }
                let lists = WorklistEngine.compute(lens: lens, report: report, ownership: ownership, duplicates: nil,
                                                   decisions: [], now: SyntheticTree.referenceNow)
                hash.add(lists.count)
                for list in lists {
                    hash.add(String(describing: list.kind)); hash.add(list.title); hash.add(list.bytes); hash.add(list.files)
                    list.nodes.forEach { hash.add(Int($0)) }
                }
                return hash.value
            }
        }
        let tree = reference(1)
        let lists = WorklistEngine.compute(lens: TreeLens(tree: tree), report: try reclaimReport(tree),
                                           ownership: OwnershipReport(folders: []), duplicates: nil, decisions: [], now: SyntheticTree.referenceNow)
        XCTAssertGreaterThan(lists.count, 0)
    }

    /// The default ignore rules: the hidden flag of every node and each rule's totals, in rule order.
    func testIgnoreEngine() throws {
        for scale in [1.0, 4.0] {
            pin("ignore-\(scale)") {
                let tree = reference(scale)
                let rules = IgnoreRuleSet.defaults
                guard let result = IgnoreEngine.evaluate(rules, tree: tree, home: home, isCancelled: { false }) else { return 0 }
                var hash = FNV()
                for (index, flag) in result.hidden.enumerated() where flag { hash.add(index) }
                for rule in rules.rules {
                    let totals = result.perRule[rule.id]
                    hash.add(rule.pattern); hash.add(totals?.bytes ?? 0); hash.add(totals?.files ?? 0)
                }
                return hash.value
            }
        }
        let tree = reference(1)
        let result = IgnoreEngine.evaluate(IgnoreRuleSet.defaults, tree: tree, home: home, isCancelled: { false })
        XCTAssertEqual(result?.hidden.count, tree.count)
    }
}
