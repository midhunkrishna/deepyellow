import XCTest
@testable import DYCore

/// Compares `TreeLens.dominantKinds` with the earlier whole-tree tally kept here as the oracle.
final class DominantKindsOracleTests: XCTestCase {
    /// The earlier implementation: a per-node, per-kind total table swept from the last node to the first.
    private func oldDominantKinds(_ lens: TreeLens) -> [UInt8] {
        let tree = lens.tree
        let count = tree.count
        let kinds = FileKind.allCases.count
        var totals = [UInt64](repeating: 0, count: count * kinds)
        var result = [UInt8](repeating: FileKind.other.rawValue, count: count)
        let columns = tree.columns
        for index in stride(from: count - 1, through: 0, by: -1) {
            if columns.childCount[index] == 0 {
                result[index] = columns.kind[index]
                totals[index * kinds + Int(columns.kind[index])] = lens.size[index]
            } else {
                var best = 0
                for kind in 0..<kinds where totals[index * kinds + kind] > totals[index * kinds + best] { best = kind }
                result[index] = UInt8(best)
            }
            if index > 0 {
                let parent = Int(columns.parent[index])
                for kind in 0..<kinds { totals[parent * kinds + kind] &+= totals[index * kinds + kind] }
            }
        }
        return result
    }

    /// Lenses over a tree: plain, with every fifth leaf filtered out, and with a hidden subtree.
    private func lenses(_ tree: FileTree) -> [TreeLens] {
        let columns = tree.columns
        let matches = (0..<tree.count).map { columns.kind[$0] % 3 != 0 || $0 % 5 == 0 }
        let hidden = (0..<tree.count).map { $0 % 17 == 3 }
        return [TreeLens(tree: tree), TreeLens(tree: tree, matches: matches), TreeLens(tree: tree, hidden: hidden)]
    }

    func testDominantKindsMatchTheEarlierTally() {
        for tree in [ScaleTree.make(ScaleTreeShape(files: 300_000)), SyntheticTree.make(scale: 4), SyntheticTree.make(scale: 0.2)] {
            for lens in lenses(tree) { XCTAssertEqual(lens.dominantKinds(), oldDominantKinds(lens)) }
        }
    }

    func testDominantKindsOfTinyTrees() {
        let single = TreeBuilder(rootPath: "/one").freeze(meta: ScanMeta(rootPath: "/one"))
        XCTAssertEqual(TreeLens(tree: single).dominantKinds(), oldDominantKinds(TreeLens(tree: single)))
        let builder = TreeBuilder(rootPath: "/two")
        let folder = builder.add(parent: 0, name: "d", record: NodeRecord(allocated: 0, flags: .directory))
        _ = builder.add(parent: folder, name: "a.mp4", record: NodeRecord(allocated: 0, kind: .video))
        let lens = TreeLens(tree: builder.freeze(meta: ScanMeta(rootPath: "/two")))
        XCTAssertEqual(lens.dominantKinds(), oldDominantKinds(lens))
    }

    func testTiesGoToTheLowestKind() {
        let builder = TreeBuilder(rootPath: "/tie")
        _ = builder.add(parent: 0, name: "a.zip", record: NodeRecord(allocated: 10, kind: .archive))
        _ = builder.add(parent: 0, name: "b.mp3", record: NodeRecord(allocated: 10, kind: .audio))
        let lens = TreeLens(tree: builder.freeze(meta: ScanMeta(rootPath: "/tie")))
        XCTAssertEqual(lens.dominantKinds()[0], FileKind.audio.rawValue)
    }
}
