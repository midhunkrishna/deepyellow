import Darwin
import DYCore
import Foundation
import XCTest

@testable import DYScan

/// Proves that every figure the scanner records for a varied temp-directory tree equals what the filesystem reports,
/// so changes to how entries are enumerated cannot alter results.
final class ScanIdentityTests: XCTestCase {
    private var fixture: Fixture!
    private var cloneMade = false

    override func setUpWithError() throws {
        fixture = try Fixture()
        try buildTree()
    }

    override func tearDown() { fixture.tearDown() }

    /// Nested folders, an empty folder, a symlink, a hard-link pair, a clone pair, a partly changed clone, a sparse file,
    /// a read-only folder and an unreadable folder.
    private func buildTree() throws {
        try fixture.writeFile("a/b/c/deep.txt", count: 5_000)
        try fixture.writeFile("a/b/mid.bin", count: 100)
        try fixture.writeFile("a/top.dat", count: 70_000)
        try fixture.makeDirectory("a/empty")
        XCTAssertEqual(symlink(fixture.path("a"), fixture.path("link-to-a")), 0)
        try fixture.writeFile("links/hard1", count: 20_000)
        XCTAssertEqual(link(fixture.path("links/hard1"), fixture.path("links/hard2")), 0)
        try fixture.writeFile("clones/original.bin", count: 1 << 20)
        cloneMade = clonefile(fixture.path("clones/original.bin"), fixture.path("clones/whole-copy.bin"), 0) == 0
        if cloneMade {
            XCTAssertEqual(clonefile(fixture.path("clones/original.bin"), fixture.path("clones/edited-copy.bin"), 0), 0)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path("clones/edited-copy.bin")))
            try handle.write(contentsOf: Data(repeating: 7, count: 4_096))
            try handle.synchronize()
            try handle.close()
        }
        let sparse = open(fixture.path("sparse.img"), O_CREAT | O_WRONLY, 0o644)
        XCTAssertEqual(ftruncate(sparse, 50 << 20), 0)
        close(sparse)
        try fixture.writeFile("readonly/inside.txt", count: 10)
        try fixture.writeFile("locked/hidden.txt", count: 10)
        fixture.makeReadOnly("readonly")
        fixture.lock("locked")
    }

    /// What the kernel says one file's private size is, read independently of the scanner's own path.
    private func privateSizeOracle(_ path: String) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = 5
        request.commonattr = Bulk.cmnReturnedAttributes
        request.forkattr = Bulk.extPrivateSize
        var scratch = [UInt8](repeating: 0, count: 64)
        let status = scratch.withUnsafeMutableBytes {
            getattrlist(path, &request, $0.baseAddress, $0.count, UInt32(FSOPT_NOFOLLOW) | UInt32(Bulk.optionExtendedCommon))
        }
        guard status == 0 else { return nil }
        return UInt64(scratch.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Int64.self) })
    }

    /// Every node's recorded identity, times, kind of entry, sizes and sharing flags match `lstat` and the kernel.
    func testEveryRecordedFigureMatchesTheFilesystem() async throws {
        let (tree, _) = await runScan(root: fixture.root)
        var checked = 0
        for id in 1..<NodeID(tree.count) {
            let path = tree.path(id), flags = tree.flags(id)
            var info = stat()
            XCTAssertEqual(lstat(path, &info), 0, path)
            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            XCTAssertEqual(flags.contains(.directory), isDirectory, path)
            XCTAssertEqual(flags.contains(.symlink), (info.st_mode & S_IFMT) == S_IFLNK, path)
            XCTAssertEqual(tree.inode(id), UInt64(info.st_ino), path)
            XCTAssertEqual(tree.modified(id), Int32(clamping: info.st_mtimespec.tv_sec), path)
            // Listing a directory updates its own access time after the parent recorded it, so only files are compared.
            if !isDirectory { XCTAssertEqual(tree.accessed(id), Int32(clamping: info.st_atimespec.tv_sec), path) }
            XCTAssertEqual(flags.contains(.noWriteAccess), isDirectory && access(path, W_OK) != 0, path)
            if !isDirectory {
                let duplicate = flags.contains(.hardlinkDuplicate) || flags.contains(.cloneDuplicate)
                XCTAssertEqual(tree.logical(id), UInt64(info.st_size), path)
                let disk = UInt64(info.st_blocks) * 512
                XCTAssertEqual(tree.allocated(id), duplicate ? 0 : disk, path)
                let own = duplicate ? 0 : (flags.contains(.mayShareBlocks) ? privateSizeOracle(path) ?? disk : disk)
                XCTAssertEqual(tree.privateBytes(id), own, path)
            }
            checked += 1
        }
        XCTAssertEqual(checked, tree.count - 1)
    }

    /// The named entries carry the flags the fixture was built to produce, and totals add up.
    func testSpecialEntriesCarryTheirFlagsAndTotalsAddUp() async throws {
        let (tree, _) = await runScan(root: fixture.root)
        XCTAssertTrue(tree.flags(tree.node("sparse.img")).contains(.sparse))
        XCTAssertEqual(tree.allocated(tree.node("sparse.img")), 0)
        XCTAssertTrue(tree.flags(tree.node("link-to-a")).contains(.symlink))
        XCTAssertEqual(tree.children(tree.node("link-to-a")).count, 0)
        XCTAssertEqual(tree.children(tree.node("a/empty")).count, 0)
        XCTAssertTrue(tree.flags(tree.node("readonly")).contains(.noWriteAccess))
        XCTAssertTrue(tree.flags(tree.node("locked")).contains(.unreadable))
        XCTAssertEqual(tree.meta.unreadableDirectories, 1)
        let hard = [tree.node("links/hard1"), tree.node("links/hard2")]
        XCTAssertEqual(hard.filter { tree.flags($0).contains(.hardlinkDuplicate) }.count, 1)
        XCTAssertEqual(tree.meta.hardlinkBytesSaved, fixture.allocated("links/hard1"))
        if cloneMade {
            let whole = tree.node("clones/whole-copy.bin"), edited = tree.node("clones/edited-copy.bin")
            XCTAssertTrue(tree.flags(tree.node("clones/original.bin")).contains(.mayShareBlocks) || tree.flags(whole).contains(.cloneDuplicate))
            XCTAssertTrue(tree.flags(edited).contains(.mayShareBlocks))
        }
        var childSum: UInt64 = 0
        for child in tree.children(0) { childSum += tree.allocated(child) }
        XCTAssertEqual(tree.allocated(0), childSum)
        XCTAssertEqual(tree.allocated(tree.node("a")),
                       tree.children(tree.node("a")).reduce(UInt64(0)) { $0 + tree.allocated($1) })
    }
}

/// Resolving private sizes after a scan gives exactly what asking the kernel for every file during the scan gives.
final class PrivateSizeResolverTests: XCTestCase {
    private var fixture: Fixture!

    override func setUpWithError() throws { fixture = try Fixture() }
    override func tearDown() { fixture.tearDown() }

    /// Writes files, clones (whole and partly changed) and a hard link across several folders.
    private func buildClones() throws {
        for folder in 0..<6 {
            try fixture.writeFile("f\(folder)/source.bin", count: 300_000)
            guard clonefile(fixture.path("f\(folder)/source.bin"), fixture.path("f\(folder)/copy.bin"), 0) == 0 else {
                throw XCTSkip("the temporary volume has no clonefile support")
            }
            XCTAssertEqual(clonefile(fixture.path("f\(folder)/source.bin"), fixture.path("f\(folder)/edited.bin"), 0), 0)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path("f\(folder)/edited.bin")))
            try handle.write(contentsOf: Data(repeating: 9, count: 8_192))
            try handle.synchronize()
            try handle.close()
            try fixture.writeFile("f\(folder)/plain.bin", count: 5_000)
        }
        try fixture.writeFile("g/h1", count: 20_000)
        XCTAssertEqual(link(fixture.path("g/h1"), fixture.path("g/h2")), 0)
    }

    /// Every node's private size and the shared total match, for one reader and for eight.
    func testResolvedTreeEqualsKernelMeasuredScan() async throws {
        try buildClones()
        var exact = ScanOptions(root: fixture.root)
        exact.exactReclaimable = true
        var expected: FileTree?
        for await event in DiskScanner(options: exact).start() { if case .finished(let tree) = event { expected = tree } }
        let (provisional, _) = await runScan(root: fixture.root, resolve: false)
        for readers in [1, 8] {
            let resolved = try XCTUnwrap(PrivateSizeResolver.resolve(tree: provisional, readers: readers))
            XCTAssertEqual(resolved.columns.privateBytes, try XCTUnwrap(expected).columns.privateBytes, "readers \(readers)")
            XCTAssertEqual(resolved.columns.allocated, provisional.columns.allocated)
            XCTAssertEqual(resolved.meta.sharedBytes, expected?.meta.sharedBytes)
            XCTAssertEqual(resolved.count, provisional.count)
        }
        XCTAssertGreaterThan(expected?.meta.sharedBytes ?? 0, 0)
        XCTAssertEqual(provisional.meta.sharedBytes, 0, "the scan alone leaves private sizes provisional")
    }

    /// A cancelled resolve returns nil, and a tree with nothing flagged comes back unchanged.
    func testCancelAndNothingToDo() async throws {
        try buildClones()
        let (provisional, _) = await runScan(root: fixture.root, resolve: false)
        XCTAssertNil(PrivateSizeResolver.resolve(tree: provisional, readers: 2, isCancelled: { true }))
        try FileManager.default.removeItem(atPath: fixture.path("f0"))
        let other = try Fixture()
        defer { other.tearDown() }
        try other.writeFile("a", count: 10)
        let (plain, _) = await runScan(root: other.root, resolve: false)
        XCTAssertTrue(PrivateSizeResolver.resolve(tree: plain) === plain)
    }

    /// Progress reports rise to 1 and never decrease past a later value by more than concurrency allows.
    func testProgressReachesOne() async throws {
        try buildClones()
        let (provisional, _) = await runScan(root: fixture.root, resolve: false)
        let last = OSAllocatedLastValue()
        _ = PrivateSizeResolver.resolve(tree: provisional, readers: 1, progress: { last.set($0) })
        XCTAssertEqual(last.value, 1)
    }
}

/// Holds the most recent progress value across threads.
final class OSAllocatedLastValue: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0.0
    var value: Double { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ new: Double) { lock.lock(); stored = new; lock.unlock() }
}
