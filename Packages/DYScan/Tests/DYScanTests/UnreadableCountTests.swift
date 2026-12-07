import Darwin
import DYCore
import Foundation
import XCTest

@testable import DYScan

final class UnreadableCountTests: XCTestCase {
    private let single = ScanPhase(path: "/t", policy: ScanPolicy(skipFirmlinks: false), recordsOverlay: false, usesOverlay: false)

    /// Builds a batch for the root that failed to open with `code`.
    private func failedBatch(_ code: Int32) -> DirectoryBatch {
        var batch = DirectoryBatch(token: .root, path: Array("/t".utf8) + [0], context: PhaseContext(rootDevice: nil, policy: single.policy))
        batch.openError = code
        return batch
    }

    /// Repeated failures on one directory count once, and the reasons add up to the total.
    func testRepeatedFailuresOnOneDirectoryCountOnce() {
        let assembler = TreeAssembler(rootPath: "/t", phase: single, workers: 1, reserving: 16)
        for code in [EPERM, EACCES, EACCES, EIO] { _ = assembler.apply(failedBatch(code)) }
        // All four fail on the root node, so only the first counts.
        let meta = assembler.makeMeta(rootPath: "/t", duration: 0)
        XCTAssertEqual(meta.unreadablePrivacy + meta.unreadablePermissions + meta.unreadableOther, meta.unreadableDirectories)
        XCTAssertEqual(meta.unreadableDirectories, 1)
    }

    /// Reasons counted on different directories sum to the total.
    func testDistinctDirectoriesAreEachCountedUnderOneReason() throws {
        var dir = DirectoryBatch(token: .root, path: Array("/t".utf8) + [0], context: PhaseContext(rootDevice: nil, policy: single.policy))
        dir.firstSubdirectoryToken = DirectoryToken(worker: 0, sequence: 0)
        let names = ["a", "b", "c", "d"]
        for name in names {
            var entry = ScannedEntry(nameOffset: Int32(dir.names.count), nameLength: 1, flags: .directory, kind: .other, dedupe: .none,
                                     subdirectoryIndex: Int32(dir.subdirectoryPaths.count), entryCount: 0, allocated: 0, logical: 0,
                                     privateBytes: 0, modified: 0, accessed: 0, fileID: 0, cloneID: 0, device: 0)
            entry.subdirectoryIndex = Int32(dir.subdirectoryPaths.count)
            dir.names.append(contentsOf: Array(name.utf8))
            dir.subdirectoryPaths.append(Array("/t/\(name)".utf8) + [0])
            dir.entries.append(entry)
        }
        let assembler = TreeAssembler(rootPath: "/t", phase: single, workers: 1, reserving: 16)
        XCTAssertEqual(assembler.apply(dir), 4)
        for (index, code) in [EPERM, EACCES, EACCES, EIO].enumerated() {
            var batch = failedBatch(code)
            batch.token = DirectoryToken(worker: 0, sequence: UInt64(index))
            _ = assembler.apply(batch)
        }
        let meta = assembler.makeMeta(rootPath: "/t", duration: 0)
        XCTAssertEqual(meta.unreadablePrivacy, 1)
        XCTAssertEqual(meta.unreadablePermissions, 2)
        XCTAssertEqual(meta.unreadableOther, 1)
        XCTAssertEqual(meta.unreadableDirectories, 4)
    }

    /// A directory that fails in both passes of a merged scan is counted once, and the sum still matches.
    func testMergedPassesCountEachDirectoryOnce() {
        let first = ScanPhase(path: "/t", policy: single.policy, recordsOverlay: true, usesOverlay: false)
        let second = ScanPhase(path: "/t2", policy: single.policy, recordsOverlay: false, usesOverlay: true)
        let assembler = TreeAssembler(rootPath: "/t", phase: first, workers: 1, reserving: 16)
        _ = assembler.apply(failedBatch(EACCES))
        assembler.begin(phase: second)
        _ = assembler.apply(failedBatch(EACCES))
        let meta = assembler.makeMeta(rootPath: "/t", duration: 0)
        XCTAssertEqual(meta.unreadableDirectories, 1)
        XCTAssertEqual(meta.unreadablePrivacy + meta.unreadablePermissions + meta.unreadableOther, meta.unreadableDirectories)
    }
}
