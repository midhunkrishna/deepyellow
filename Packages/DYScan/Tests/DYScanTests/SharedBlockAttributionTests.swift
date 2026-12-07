import Darwin
import DYCore
import Foundation
import XCTest

@testable import DYScan

final class SharedBlockAttributionTests: XCTestCase {
    private var fixture: Fixture!

    override func setUpWithError() throws { fixture = try Fixture() }
    override func tearDown() { fixture.tearDown() }

    /// Writes a 64 MiB file and a clone whose first 8 MiB was overwritten, then scans the folder.
    private func scanClonePair() async throws -> FileTree {
        let mebibyte = 1 << 20
        var bytes = [UInt8](repeating: 0, count: 64 * mebibyte)
        arc4random_buf(&bytes, bytes.count)
        let original = fixture.path("original.bin"), copy = fixture.path("copy.bin")
        try Data(bytes).write(to: URL(fileURLWithPath: original))
        guard clonefile(original, copy, 0) == 0 else { throw XCTSkip("the temporary volume has no clonefile support") }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: copy))
        arc4random_buf(&bytes, 8 * mebibyte)
        try handle.write(contentsOf: Data(bytes[0..<(8 * mebibyte)]))
        try handle.synchronize()
        try handle.close()
        return await runScan(root: fixture.root).tree
    }

    /// The original keeps about 64 MiB, the clone drops to about 8 MiB, and the folder is about 72 MiB.
    func testCloneFamilySumsToItsUniqueBytes() async throws {
        let tree = try await scanClonePair()
        let mebibyte = Double(1 << 20)
        let result = try XCTUnwrap(SharedBlockAttributor.attribute(tree: tree, extents: { ExtentMap().extents(path: $0) }, isCancelled: { false }))
        let sized = tree.replacingSizes(result.attributed, unmapped: result.unmapped)
        XCTAssertEqual(Double(sized.allocated(0)) / mebibyte, 72, accuracy: 2)
        XCTAssertEqual(Double(sized.allocated(sized.node("original.bin"))) / mebibyte, 64, accuracy: 2)
        XCTAssertEqual(Double(sized.allocated(sized.node("copy.bin"))) / mebibyte, 8, accuracy: 2)
        XCTAssertEqual(Double(sized.meta.sharedSavedBytes) / mebibyte, 56, accuracy: 2)
        XCTAssertTrue(sized.meta.sharedBlocksCounted)
        XCTAssertEqual(Double(sized.diskBytes(0)) / mebibyte, 128, accuracy: 2)
        XCTAssertEqual(sized.privateBytes(sized.node("copy.bin")), tree.privateBytes(tree.node("copy.bin")))
        for id in 0..<sized.count where sized.columns.childCount[id] > 1 {
            let kids = sized.children(NodeID(id)).map { sized.diskBytes($0) }
            XCTAssertEqual(kids, kids.sorted(by: >), "children stay sorted by their size at scan time")
        }
    }

    /// A file whose extents can't be read keeps its allocated size and is counted as unmapped.
    func testUnreadableFileKeepsItsSize() async throws {
        let tree = try await scanClonePair()
        let result = try XCTUnwrap(SharedBlockAttributor.attribute(tree: tree, extents: { _ in nil }, isCancelled: { false }))
        XCTAssertEqual(result.unmapped, 2)
        let sized = tree.replacingSizes(result.attributed, unmapped: result.unmapped)
        XCTAssertEqual(sized.allocated(0), tree.allocated(0))
        XCTAssertEqual(sized.meta.sharedSavedBytes, 0)
        XCTAssertEqual(sized.meta.sharedUnmappedFiles, 2)
    }

    /// Cancelling mid-stage yields no result, so the caller keeps allocated sizes and the flag stays false.
    func testCancellationLeavesSizesAlone() async throws {
        let tree = try await scanClonePair()
        var calls = 0
        let result = SharedBlockAttributor.attribute(tree: tree, extents: { ExtentMap().extents(path: $0) }, isCancelled: { calls += 1; return calls > 1 })
        XCTAssertNil(result)
        XCTAssertFalse(tree.meta.sharedBlocksCounted)
    }

    /// The cache round-trips attributed sizes, the original sizes and the flag.
    func testCacheKeepsAttributedSizes() async throws {
        let tree = try await scanClonePair()
        let result = try XCTUnwrap(SharedBlockAttributor.attribute(tree: tree, extents: { ExtentMap().extents(path: $0) }, isCancelled: { false }))
        let sized = tree.replacingSizes(result.attributed, unmapped: 0)
        let url = URL(fileURLWithPath: fixture.path("cache.dyscan"))
        try ScanCache.save(sized, to: url)
        let loaded = try ScanCache.load(from: url)
        XCTAssertEqual(loaded.columns.allocated, sized.columns.allocated)
        XCTAssertEqual(loaded.diskBytes(0), sized.diskBytes(0))
        XCTAssertTrue(loaded.meta.sharedBlocksCounted)
    }
}
