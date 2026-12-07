import DYAnalysis
import DYCore
import DYDecide
import Foundation
import XCTest
@testable import DYWorkspace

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

    /// Mixes a string's UTF-8 bytes, then its length.
    mutating func add(_ text: String) {
        for byte in text.utf8 { add(UInt64(byte)) }
        add(text.utf8.count)
    }
}

/// Pins the lens bundle and the ledger on `SyntheticTree` against digests recorded from today's code.
final class ReferenceOutputTests: XCTestCase {
    /// Recorded digests, keyed by label. A change here means a visible result changed.
    private static let expected: [String: UInt64] = [
        "ledger-1.0": 0x489ac38acea5c4d5, "ledger-4.0": 0xd526d9ad5187a640,
        "bundle-1.0-": 0xce779256c7f80ad7, "bundle-1.0-size>10mb": 0x350c5fa51e5bb335,
        "bundle-1.0-kind:video -is:shared": 0x69ca611d3463f3b9,
        "bundle-4.0-": 0xec02bc3e39e8d258, "bundle-4.0-size>10mb": 0x45fb808af7499f37,
        "bundle-4.0-kind:video -is:shared": 0x35f098e10f54a0b8,
    ]
    private let home = "/Users/demo"
    private let queries = ["", "size>10mb", "kind:video -is:shared"]

    /// Computes the digest twice (building everything fresh each time), checks both agree, then checks the recorded value.
    private func pin(_ label: String, file: StaticString = #filePath, line: UInt = #line, _ compute: () -> UInt64) {
        let first = compute()
        let second = compute()
        XCTAssertEqual(first, second, "\(label) is not stable between runs", file: file, line: line)
        print("digest \(label) 0x" + String(first, radix: 16))
        XCTAssertEqual(first, Self.expected[label], "\(label) changed", file: file, line: line)
    }

    /// A decision store holding a fixed spread of marks: every seventh file of 1 MB or more, cycling remove, keep, later.
    private func markedStore(_ tree: FileTree) -> DecisionStore {
        let store = DecisionStore(fileURL: nil)
        let cycle: [Decision] = [.remove, .keep, .later]
        var picked = 0
        var decisions: [String: Decision] = [:]
        for index in 1..<tree.count where !tree.isDirectory(NodeID(index)) && tree.allocated(NodeID(index)) >= 1_000_000 {
            picked += 1
            guard picked % 7 == 0 else { continue }
            decisions[tree.path(NodeID(index))] = cycle[(picked / 7) % 3]
        }
        store.set(decisions, tree: tree)
        return store
    }

    /// The pipeline input for a query over a tree with marks.
    private func input(_ tree: FileTree, query: String, store: DecisionStore) -> LensInput {
        LensInput(tree: tree, rules: IgnoreRuleSet.defaults, rulesRevision: 0, home: home, query: Query.parse(query), store: store,
                  nodeTier: nil, trashed: [], now: SyntheticTree.referenceNow, wantsDominantKinds: true, cachedIgnore: nil)
    }

    /// Folds a bundle into a hash: lens sizes, dominant kinds, resolved totals, marked files and the removal plan.
    private func fold(_ bundle: LensBundle) -> FNV {
        var hash = FNV()
        for lens in [bundle.baseLens, bundle.lens] {
            hash.add(lens.size.count)
            lens.size.forEach { hash.add($0) }
            lens.files.forEach { hash.add(UInt64($0)) }
        }
        bundle.dominantKinds.forEach { hash.add(Int($0)) }
        let resolved = bundle.resolved
        resolved.effective.forEach { hash.add(Int($0)) }
        resolved.partial.forEach { hash.add($0) }
        hash.add(resolved.stalePaths.count); hash.add(resolved.removeBytes); hash.add(resolved.keepBytes)
        hash.add(resolved.removeRoots); hash.add(resolved.undecided)
        bundle.markedFiles.forEach { hash.add(UInt64($0)) }
        let plan = bundle.plan
        hash.add(plan.items.count)
        for item in plan.items { hash.add(item.id); hash.add(Int(item.node)); hash.add(item.bytes); hash.add(item.reclaimable); hash.add(item.reclaimIsLowerBound) }
        plan.protected.forEach { hash.add($0) }
        hash.add(plan.blocked.count); hash.add(plan.totalBytes); hash.add(plan.totalReclaimable); hash.add(plan.estimateIsLowerBound)
        return hash
    }

    /// Builds the bundle for a query on the reference tree at a scale.
    private func makeBundle(scale: Double, query: String) -> LensBundle? {
        let tree = SyntheticTree.make(seed: 42, scale: scale)
        return LensPipeline.build(input(tree, query: query, store: markedStore(tree)), isCancelled: { false })
    }

    /// The lens bundle for three queries: plan totals, marked files, resolved totals, lens sizes.
    func testLensBundle() throws {
        for scale in [1.0, 4.0] {
            for query in queries {
                pin("bundle-\(scale)-\(query)") { makeBundle(scale: scale, query: query).map { fold($0).value } ?? 0 }
            }
        }
        let bundle = try XCTUnwrap(makeBundle(scale: 1, query: ""))
        XCTAssertGreaterThan(bundle.resolved.removeBytes, 0)
        XCTAssertGreaterThan(bundle.plan.items.count, 0)
        XCTAssertEqual(bundle.plan.totalBytes, bundle.plan.items.reduce(0) { $0 + $1.bytes })
        XCTAssertGreaterThan(bundle.markedFiles[0], 0)
    }

    /// The numbers the ledger reports after `adopt` and `settle()`, leaving out volume figures that come from the machine.
    @MainActor
    private func ledgerDigest(scale: Double) async throws -> (UInt64, Reconciliation) {
        let tree = SyntheticTree.make(seed: 42, scale: scale)
        let workspace = Workspace(environment: plainEnvironment(directory: makeTempDirectory(self), scan: finishedScan(tree)))
        workspace.adopt(tree)
        await workspace.settle()
        let ledger = try XCTUnwrap(workspace.reconciliation)
        var hash = FNV()
        for number in [ledger.visibleBytes, ledger.visibleFiles, ledger.hiddenBytes, ledger.hiddenFiles, ledger.filteredBytes,
                       ledger.filteredFiles, ledger.removedThisSessionBytes, ledger.hardlinkBytesSaved, ledger.cloneBytesSaved,
                       ledger.sharedBytes, ledger.scannedBytes] { hash.add(number) }
        hash.add(ledger.unreadableDirectories); hash.add(ledger.unreadablePrivacy)
        hash.add(ledger.unreadablePermissions); hash.add(ledger.unreadableOther)
        hash.add(ledger.hiddenByRule.count)
        for line in ledger.hiddenByRule { hash.add(line.pattern); hash.add(line.bytes); hash.add(line.files) }
        return (hash.value, ledger)
    }

    /// Ledger totals for a workspace on the reference tree.
    @MainActor
    func testLedgerTotals() async throws {
        for scale in [1.0, 4.0] {
            let first = try await ledgerDigest(scale: scale)
            let second = try await ledgerDigest(scale: scale)
            XCTAssertEqual(first.0, second.0, "ledger-\(scale) is not stable between runs")
            print("digest ledger-\(scale) 0x" + String(first.0, radix: 16))
            XCTAssertEqual(first.0, Self.expected["ledger-\(scale)"], "ledger-\(scale) changed")
        }
        let ledger = try await ledgerDigest(scale: 1).1
        let tree = SyntheticTree.make(seed: 42, scale: 1)
        XCTAssertEqual(ledger.scannedBytes, tree.allocated(0))
        XCTAssertEqual(ledger.hiddenByRule.reduce(0) { $0 + $1.bytes }, ledger.hiddenBytes)
        XCTAssertEqual(ledger.visibleBytes + ledger.hiddenBytes + ledger.filteredBytes + ledger.removedThisSessionBytes, ledger.scannedBytes)
    }
}
