import XCTest
@testable import DYCore

final class FileTreeTests: XCTestCase {

    /// Resizing so that sibling order would reverse leaves every id on the same path, parent, name and child range.
    func testReplacingSizesKeepsNodeIds() throws {
        let tree = sampleTree()
        let big = try XCTUnwrap((0..<tree.count).first { tree.name(NodeID($0)) == "big.mov" })
        let sized = tree.replacingSizes([NodeID(big): 10], unmapped: 0)
        XCTAssertEqual(sized.count, tree.count)
        for id in 0..<tree.count {
            let node = NodeID(id)
            XCTAssertEqual(sized.path(node), tree.path(node))
            XCTAssertEqual(sized.parent(node), tree.parent(node))
            XCTAssertEqual(sized.name(node), tree.name(node))
            XCTAssertEqual(sized.children(node), tree.children(node))
            let kids = sized.children(node)
            if !kids.isEmpty { XCTAssertEqual(sized.allocated(node), kids.map { sized.allocated($0) }.reduce(0, +)) }
        }
        XCTAssertEqual(sized.allocated(NodeID(big)), 10)
        XCTAssertEqual(sized.diskBytes(NodeID(big)), 300)
        let small = try XCTUnwrap((0..<tree.count).first { tree.name(NodeID($0)) == "small.txt" })
        XCTAssertGreaterThan(sized.allocated(NodeID(small)), sized.allocated(NodeID(big)), "sizes now out of sibling order")
    }
    /// Builds `/a/{big.mov 300, small.txt 50}` and `/b/c/deep.zip 100` with zero-size directories.
    private func sampleTree() -> FileTree {
        let builder = TreeBuilder(rootPath: "/")
        let a = builder.add(parent: 0, name: "a", record: NodeRecord(flags: .directory))
        builder.add(parent: a, name: "big.mov", record: NodeRecord(allocated: 300, logical: 300, kind: .video))
        builder.add(parent: a, name: "small.txt", record: NodeRecord(allocated: 50, logical: 50, kind: .document))
        let b = builder.add(parent: 0, name: "b", record: NodeRecord(flags: .directory))
        let c = builder.add(parent: b, name: "c", record: NodeRecord(flags: .directory))
        builder.add(parent: c, name: "deep.zip", record: NodeRecord(allocated: 100, logical: 100, kind: .archive))
        return builder.freeze()
    }

    func testFreezeUpholdsLayoutInvariants() {
        let tree = SyntheticTree.make(scale: 0.05)
        for index in 1..<tree.count { XCTAssertLessThan(tree.columns.parent[index], Int32(index)) }
        for node in 0..<NodeID(tree.count) {
            let sizes = tree.children(node).map { tree.allocated($0) }
            XCTAssertEqual(sizes, sizes.sorted(by: >))
            for child in tree.children(node) { XCTAssertEqual(tree.parent(child), node) }
        }
    }

    func testRollupsAndPathsAreCorrect() throws {
        let tree = sampleTree()
        XCTAssertEqual(tree.allocated(0), 450)
        XCTAssertEqual(tree.fileCount(0), 3)
        let deep = try XCTUnwrap(tree.find(path: "/b/c/deep.zip"))
        XCTAssertEqual(tree.path(deep), "/b/c/deep.zip")
        XCTAssertEqual(tree.depth(deep), 3)
        XCTAssertEqual(tree.name(tree.parent(deep)), "c")
        XCTAssertTrue(tree.isAncestor(0, of: deep))
        XCTAssertNil(tree.find(path: "/nope"))
    }

    func testSyntheticTreeIsDeterministic() {
        let first = SyntheticTree.make(seed: 7, scale: 0.05), second = SyntheticTree.make(seed: 7, scale: 0.05)
        XCTAssertEqual(first.count, second.count)
        XCTAssertEqual(first.allocated(0), second.allocated(0))
        XCTAssertEqual(first.columns.nameBytes, second.columns.nameBytes)
    }

    func testSnapshotStaysWithinBudgetAndKeepsTotals() {
        let builder = TreeBuilder(rootPath: "/")
        for dirIndex in 0..<50 {
            let dir = builder.add(parent: 0, name: "d\(dirIndex)", record: NodeRecord(flags: .directory))
            for fileIndex in 0..<100 {
                builder.add(parent: dir, name: "f\(fileIndex)", record: NodeRecord(allocated: UInt64(dirIndex + 1) * 10, logical: 10))
            }
        }
        let snapshot = builder.snapshot(maxNodes: 1_000)
        XCTAssertLessThanOrEqual(snapshot.count, 1_200)
        XCTAssertEqual(snapshot.allocated(0), builder.totalAllocated)
        XCTAssertEqual(snapshot.name(snapshot.children(0).lowerBound), "d49")
        XCTAssertGreaterThan(snapshot.childCount(of: snapshot.children(0).lowerBound), 0)
    }
}

final class TreeLensTests: XCTestCase {
    private func sampleTree() -> FileTree {
        let builder = TreeBuilder(rootPath: "/")
        let a = builder.add(parent: 0, name: "a", record: NodeRecord(flags: .directory))
        builder.add(parent: a, name: "big.mov", record: NodeRecord(allocated: 300, logical: 300, kind: .video))
        builder.add(parent: a, name: "small.txt", record: NodeRecord(allocated: 50, logical: 50, kind: .document))
        let b = builder.add(parent: 0, name: "b", record: NodeRecord(flags: .directory))
        builder.add(parent: b, name: "deep.zip", record: NodeRecord(allocated: 100, logical: 100, kind: .archive))
        return builder.freeze()
    }

    func testPlainLensMatchesTree() {
        let tree = sampleTree()
        let lens = TreeLens(tree: tree)
        XCTAssertEqual(lens.size, tree.columns.allocated)
        XCTAssertEqual(lens.hiddenBytes, 0)
        XCTAssertEqual(lens.filteredBytes, 0)
    }

    func testHidingADirectoryAccountsForItsBytesOnce() throws {
        let tree = sampleTree()
        var hidden = [Bool](repeating: false, count: tree.count)
        hidden[Int(try XCTUnwrap(tree.find(path: "/a")))] = true
        let lens = TreeLens(tree: tree, hidden: hidden)
        XCTAssertEqual(lens.size[0], 100)
        XCTAssertEqual(lens.hiddenBytes, 350)
        XCTAssertEqual(lens.hiddenFiles, 2)
        XCTAssertEqual(lens.size[0] + lens.hiddenBytes, tree.allocated(0))
    }

    func testQueryKeepsOnlyMatchingFilesAndTheirAncestors() throws {
        let tree = sampleTree()
        let movie = try XCTUnwrap(tree.find(path: "/a/big.mov"))
        var matches = [Bool](repeating: false, count: tree.count)
        matches[Int(movie)] = true
        let lens = TreeLens(tree: tree, matches: matches)
        XCTAssertEqual(lens.size[0], 300)
        XCTAssertEqual(lens.files[0], 1)
        XCTAssertEqual(lens.filteredBytes, 150)
        XCTAssertFalse(lens.included[Int(try XCTUnwrap(tree.find(path: "/b")))])
        XCTAssertEqual(lens.visibleChildren(of: 0), [try XCTUnwrap(tree.find(path: "/a"))])
    }

    func testRemovedBytesAreNotReportedAsHidden() throws {
        let tree = sampleTree()
        var removed = [Bool](repeating: false, count: tree.count)
        removed[Int(try XCTUnwrap(tree.find(path: "/b")))] = true
        let lens = TreeLens(tree: tree, removed: removed)
        XCTAssertEqual(lens.removedBytes, 100)
        XCTAssertEqual(lens.hiddenBytes, 0)
        XCTAssertEqual(lens.filteredBytes, 0)
        XCTAssertEqual(lens.size[0], 350)
    }

    func testDominantKindFollowsBytes() throws {
        let tree = sampleTree()
        let kinds = TreeLens(tree: tree).dominantKinds()
        XCTAssertEqual(kinds[Int(try XCTUnwrap(tree.find(path: "/a")))], FileKind.video.rawValue)
        XCTAssertEqual(kinds[0], FileKind.video.rawValue)
    }

    func testMetricCanRankByFileCount() {
        let builder = TreeBuilder(rootPath: "/")
        let swarm = builder.add(parent: 0, name: "swarm", record: NodeRecord(flags: .directory))
        for index in 0..<10 { builder.add(parent: swarm, name: "f\(index)", record: NodeRecord(allocated: 1)) }
        builder.add(parent: 0, name: "giant", record: NodeRecord(allocated: 1_000))
        let tree = builder.freeze()
        let lens = TreeLens(tree: tree)
        XCTAssertEqual(tree.name(lens.visibleChildren(of: 0, metric: .bytes)[0]), "giant")
        XCTAssertEqual(tree.name(lens.visibleChildren(of: 0, metric: .files)[0]), "swarm")
    }
}

final class FormatTests: XCTestCase {
    func testBytesMatchFinderUnits() {
        XCTAssertEqual(Format.bytes(0), "0 B")
        XCTAssertEqual(Format.bytes(999), "999 B")
        XCTAssertEqual(Format.bytes(400_000_000), "400 MB")
        XCTAssertEqual(Format.bytes(4_210_000_000), "4.21 GB")
    }

    func testPercentNeverRoundsAwayANonZeroShare() {
        XCTAssertEqual(Format.percent(1, of: 1_000_000), "<0.1%")
        XCTAssertEqual(Format.percent(0, of: 10), "0%")
        XCTAssertEqual(Format.percent(1, of: 2), "50%")
    }
}

final class FileKindClassifierTests: XCTestCase {
    func testClassification() {
        XCTAssertEqual(FileKindClassifier.classify("Wedding.MOV"), .video)
        XCTAssertEqual(FileKindClassifier.classify("photo.heic"), .image)
        XCTAssertEqual(FileKindClassifier.classify("Xcode_15.2.xip"), .archive)
        XCTAssertEqual(FileKindClassifier.classify("index.ts"), .code)
        XCTAssertEqual(FileKindClassifier.classify(".DS_Store"), .other)
        XCTAssertEqual(FileKindClassifier.classify("noextension"), .other)
    }
}

private extension FileTree {
    func childCount(of id: NodeID) -> Int { children(id).count }
}

final class SharedSpaceTests: XCTestCase {
    /// Shared bytes are allocated minus private, summed up the tree.
    func testSharedBytesRollUp() {
        let builder = TreeBuilder(rootPath: "/t")
        let dir = builder.add(parent: 0, name: "d", record: NodeRecord(flags: .directory))
        let file = builder.add(parent: dir, name: "f", record: NodeRecord(allocated: 1000, privateBytes: 300, flags: .mayShareBlocks))
        builder.add(parent: dir, name: "g", record: NodeRecord(allocated: 500))
        let tree = builder.freeze()
        XCTAssertEqual(tree.sharedBytes(0), 700)
        XCTAssertEqual(tree.sharedBytes(tree.find(path: "/t/d")!), 700)
        XCTAssertEqual(tree.sharedBytes(tree.find(path: "/t/d/f")!), 700)
        XCTAssertEqual(tree.sharedBytes(tree.find(path: "/t/d/g")!), 0)
        _ = file
    }

    /// Notes follow the stage: nothing before it, a warning while it runs, plain sentences once it is done.
    func testNoteWordingByState() {
        let gb: UInt64 = 1_000_000_000
        XCTAssertNil(SharedSpaceNote.text(size: gb, diskBytes: gb, privateBytes: gb - 50_000_000, isFolder: false, state: .counted))
        XCTAssertNil(SharedSpaceNote.text(size: gb, diskBytes: 2 * gb, privateBytes: gb, isFolder: true, state: .unavailable))
        XCTAssertEqual(SharedSpaceNote.text(size: gb, diskBytes: 2 * gb, privateBytes: gb, isFolder: true, state: .counting),
                       "Sizes here may count shared blocks more than once. Counting them once now.")
        XCTAssertEqual(SharedSpaceNote.text(size: gb, diskBytes: 2 * gb, privateBytes: gb, isFolder: true, state: .counted),
                       "\(Format.bytes(gb)) on disk. Finder shows \(Format.bytes(2 * gb)) because files in here share blocks.")
        let file = SharedSpaceNote.text(size: gb / 4, diskBytes: gb, privateBytes: gb / 4, isFolder: false, state: .counted)
        XCTAssertEqual(file, "\(Format.bytes(gb)) file. \(Format.bytes(gb / 4)) is counted here; the rest is shared with other files and counted once. Removing this file alone frees \(Format.bytes(gb / 4)).")
    }
}
