import Darwin
import DYCore
import Foundation
import XCTest

@testable import DYScan

final class SharedSpaceTests: XCTestCase {
    private var fixture: Fixture!

    override func setUpWithError() throws { fixture = try Fixture() }
    override func tearDown() { fixture.tearDown() }

    /// A clone whose first 8 MiB was overwritten shares the other 56 MiB with the original, and both files report it.
    func testPartlyChangedCloneReportsSharedBytesInEachFile() async throws {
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

        let (tree, _) = await runScan(root: fixture.root)
        let a = tree.node("original.bin"), b = tree.node("copy.bin")
        let expected = UInt64(56 * mebibyte), slack = UInt64(2 * mebibyte)
        XCTAssertEqual(Double(tree.allocated(0)), Double(128 * mebibyte), accuracy: Double(slack))
        for node in [a, b] {
            XCTAssertEqual(Double(tree.sharedBytes(node)), Double(expected), accuracy: Double(slack))
            XCTAssertTrue(tree.flags(node).contains(.mayShareBlocks))
        }
        XCTAssertEqual(Double(tree.sharedBytes(0)), Double(2 * expected), accuracy: Double(2 * slack))
        XCTAssertEqual(tree.meta.sharedBytes, tree.sharedBytes(0))
        print("clone finding: \(describeClone(original)) | \(describeClone(copy))")
    }

    /// Files that share nothing report no shared bytes.
    func testPlainFilesShareNothing() async throws {
        try fixture.writeFile("a/one.bin", count: 100_000)
        let (tree, _) = await runScan(root: fixture.root)
        XCTAssertEqual(tree.sharedBytes(0), 0)
        XCTAssertEqual(tree.meta.sharedBytes, 0)
    }

    /// A directory locked by mode bits is counted under permissions, not privacy.
    func testLockedDirectoryIsCountedAsPermissions() async throws {
        try fixture.writeFile("secret/hidden.bin", count: 10)
        fixture.lock("secret")
        let (tree, _) = await runScan(root: fixture.root)
        XCTAssertEqual(tree.meta.unreadablePermissions, 1)
        XCTAssertEqual(tree.meta.unreadablePrivacy, 0)
        XCTAssertEqual(tree.meta.unreadableOther, 0)
        XCTAssertEqual(tree.meta.unreadableDirectories, 1)
        XCTAssertTrue(tree.flags(tree.node("secret")).contains(.unreadable))
    }

    /// `errno` values map to the three reasons.
    func testReasonClassification() {
        XCTAssertEqual(UnreadableReason(errno: EPERM), .privacy)
        XCTAssertEqual(UnreadableReason(errno: EACCES), .permissions)
        XCTAssertEqual(UnreadableReason(errno: EIO), .other)
    }

    /// Reads a file's clone id and extended flags straight from the kernel, for the test log.
    private func describeClone(_ path: String) -> String {
        var request = attrlist()
        request.bitmapcount = 5
        request.commonattr = Bulk.cmnReturnedAttributes
        request.forkattr = Bulk.extCloneID | Bulk.extFlags
        var buffer = [UInt8](repeating: 0, count: 64)
        let status = buffer.withUnsafeMutableBytes { getattrlist(path, &request, $0.baseAddress, 64, UInt32(Bulk.optionExtendedCommon)) }
        guard status == 0 else { return "getattrlist failed" }
        let clone = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt64.self) }
        let flags = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: UInt64.self) }
        return "cloneID=\(clone) extFlags=0x\(String(flags, radix: 16))"
    }
}
