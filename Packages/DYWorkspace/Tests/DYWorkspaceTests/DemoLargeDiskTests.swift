import DYCore
import DYScan
import XCTest

@testable import DYWorkspace

final class DemoLargeDiskTests: XCTestCase {
    /// Counts the files in a tree.
    private func fileCount(_ tree: FileTree) -> Int {
        (0..<tree.count).filter { !tree.flags(NodeID($0)).contains(.directory) }.count
    }

    /// Collects every event a scan reports.
    private func collect(_ handle: ScanHandle) async -> [ScanEvent] {
        var events: [ScanEvent] = []
        for await event in handle.events { events.append(event) }
        return events
    }

    /// With a file count, the scan reports progress, at least three growing snapshots, then a finished tree of that many files.
    func testDemoFilesScanGrowsThenFinishes() async throws {
        let environment = WorkspaceEnvironment.demo(dataDirectory: makeTempDirectory(self), files: 4_000)
        let events = await collect(environment.startScan("/"))
        var sizes: [Int] = []
        var progress = 0
        var finished: FileTree?
        for event in events {
            switch event {
            case .progress: progress += 1
            case .snapshot(let tree): sizes.append(tree.count)
            case .finished(let tree): finished = tree
            }
        }
        XCTAssertGreaterThan(progress, 0)
        XCTAssertGreaterThanOrEqual(sizes.count, 3)
        XCTAssertEqual(sizes, sizes.sorted())
        XCTAssertEqual(Set(sizes).count, sizes.count)
        let tree = try XCTUnwrap(finished)
        XCTAssertEqual(fileCount(tree), 4_000)
        XCTAssertGreaterThan(tree.count, sizes.last ?? 0)
        XCTAssertEqual(environment.sampleDisk?().count, tree.count)
        XCTAssertFalse(environment.savesScanCache)
        XCTAssertFalse(environment.keepsTrashJournal)
    }

    /// Without a file count the demo environment still serves the sample disk as one finished event.
    func testDemoWithoutFilesIsTheSampleDisk() async throws {
        let environment = WorkspaceEnvironment.demo(dataDirectory: makeTempDirectory(self))
        let events = await collect(environment.startScan("/"))
        XCTAssertEqual(events.count, 1)
        guard case .finished(let tree) = events[0] else { return XCTFail("expected a finished tree") }
        XCTAssertEqual(tree.count, DemoDisk.make().count)
    }
}
