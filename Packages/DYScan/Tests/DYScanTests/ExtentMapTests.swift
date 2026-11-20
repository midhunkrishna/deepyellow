import Darwin
import Foundation
import XCTest

@testable import DYScan

final class ExtentMapTests: XCTestCase {
    private let mebibyte = 1 << 20
    private var directory = ""

    /// Creates a fresh temp directory, skipping when it is not on APFS.
    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "dy-extent-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        var fs = statfs()
        statfs(directory, &fs)
        let type = withUnsafePointer(to: &fs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
        }
        if type != "apfs" { throw XCTSkip("temp volume is \(type), not apfs") }
    }

    /// Removes only the temp directory this test created.
    override func tearDown() {
        if directory.contains("dy-extent-") { try? FileManager.default.removeItem(atPath: directory) }
    }

    /// The path of a file inside the temp directory.
    private func path(_ name: String) -> String { directory + "/" + name }

    /// Writes `count` random bytes to a new file.
    private func writeRandom(_ name: String, count: Int) throws {
        var bytes = [UInt8](repeating: 0, count: count)
        arc4random_buf(&bytes, count)
        try Data(bytes).write(to: URL(fileURLWithPath: path(name)))
    }

    /// Unique bytes over the given files.
    private func unique(_ names: [String]) -> UInt64 {
        var set = ExtentSet()
        for name in names { set.insert(ExtentMap().extents(path: path(name)) ?? []) }
        return set.uniqueBytes
    }

    /// A partly changed clone shares 56 MiB: both files count 72 MiB once, 64 MiB alone, and B adds 8 MiB over A.
    func testPartlyChangedCloneCountsSharedBlocksOnce() throws {
        try writeRandom("a", count: 64 * mebibyte)
        guard clonefile(path("a"), path("b"), 0) == 0 else { throw XCTSkip("no clonefile") }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path("b")))
        var fresh = [UInt8](repeating: 0, count: 8 * mebibyte)
        arc4random_buf(&fresh, fresh.count)
        try handle.write(contentsOf: Data(fresh))
        try handle.synchronize()
        try handle.close()

        let slack = Double(mebibyte)
        XCTAssertEqual(Double(unique(["a", "b"])), Double(72 * mebibyte), accuracy: slack)
        XCTAssertEqual(Double(unique(["a"])), Double(64 * mebibyte), accuracy: slack)
        XCTAssertEqual(Double(unique(["b"])), Double(64 * mebibyte), accuracy: slack)
        var set = ExtentSet()
        set.insert(ExtentMap().extents(path: path("a")) ?? [])
        let added = set.insert(ExtentMap().extents(path: path("b")) ?? [])
        XCTAssertEqual(Double(added), Double(8 * mebibyte), accuracy: slack)
    }

    /// A sparse file counts only the written bytes.
    func testSparseFileCountsOnlyWrittenBytes() throws {
        let fd = open(path("sparse"), O_RDWR | O_CREAT, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, 1 << 30), 0)
        var bytes = [UInt8](repeating: 0, count: 4 * mebibyte)
        arc4random_buf(&bytes, bytes.count)
        XCTAssertEqual(pwrite(fd, bytes, bytes.count, off_t(512 * mebibyte)), bytes.count)
        fsync(fd)
        close(fd)
        XCTAssertEqual(Double(unique(["sparse"])), Double(4 * mebibyte), accuracy: Double(mebibyte))
    }

    /// Two links to one inode count once.
    func testHardLinkPairCountsOnce() throws {
        try writeRandom("one", count: 8 * mebibyte)
        XCTAssertEqual(link(path("one"), path("two")), 0)
        XCTAssertEqual(Double(unique(["one", "two"])), Double(8 * mebibyte), accuracy: Double(mebibyte))
    }

    /// Maps a 512 MiB file written as 4 KiB pieces at random offsets and prints extents per second.
    func testFragmentedFileMappingSpeed() throws {
        let size = 512 * mebibyte, piece = 4096
        let fd = open(path("frag"), O_RDWR | O_CREAT, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, off_t(size)), 0)
        var bytes = [UInt8](repeating: 0, count: piece)
        arc4random_buf(&bytes, piece)
        let start = Date()
        var writes = 0
        while Date().timeIntervalSince(start) < 15, writes < size / piece {
            let slot = Int(arc4random_uniform(UInt32(size / piece)))
            pwrite(fd, bytes, piece, off_t(slot * piece))
            writes += 1
        }
        fsync(fd)
        close(fd)
        let began = Date()
        let extents = ExtentMap().extents(path: path("frag"))
        let seconds = Date().timeIntervalSince(began)
        let count = extents?.count ?? 0
        print("fragmented map: writes=\(writes) extents=\(count) seconds=\(seconds) extents/s=\(Double(count) / max(seconds, 1e-9))")
        XCTAssertNotNil(extents)
        var set = ExtentSet()
        let insertBegan = Date()
        set.insert(extents ?? [])
        print("fragmented insert: seconds=\(Date().timeIntervalSince(insertBegan)) unique=\(set.uniqueBytes)")
    }

    /// Measures `~/.tart` read-only and prints only aggregate numbers.
    func testRealDiskSharedCountedOnce() throws {
        guard ProcessInfo.processInfo.environment["DY_MEASURE_REAL"] == "1" else { throw XCTSkip("set DY_MEASURE_REAL=1") }
        let root = NSHomeDirectory() + "/.tart"
        guard let walker = FileManager.default.enumerator(atPath: root) else { throw XCTSkip("no ~/.tart") }
        var set = ExtentSet(), mapper = ExtentMap(), probe = PrivateSizeProbe()
        var files = 0, allocated: UInt64 = 0, priv: UInt64 = 0, extentTotal = 0, failed = 0
        let began = Date()
        for case let relative as String in walker {
            let full = root + "/" + relative
            var info = stat()
            guard lstat(full, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            files += 1
            allocated += UInt64(info.st_blocks) * 512
            priv += probe.privateBytes(path: full) ?? 0
            guard let found = mapper.extents(path: full) else { failed += 1; continue }
            extentTotal += found.count
            set.insert(found)
        }
        let seconds = Date().timeIntervalSince(began)
        print("real: files=\(files) allocated=\(allocated) unique=\(set.uniqueBytes) private=\(priv) extents=\(extentTotal) seconds=\(seconds) unopened=\(failed)")
        _ = mapper; _ = probe
    }
}
