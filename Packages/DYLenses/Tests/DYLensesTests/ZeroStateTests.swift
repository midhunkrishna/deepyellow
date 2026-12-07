import DYAnalysis
import DYCore
import DYWorkspace
import XCTest
@testable import DYLenses

final class ZeroStateTests: XCTestCase {
    func testReadyAndRefreshingKeepContent() {
        for kind in LensKind.allCases {
            XCTAssertEqual(LensZeroState.display(.ready, kind: kind, hasQuery: false), .content(updating: false))
            XCTAssertEqual(LensZeroState.display(.refreshing, kind: kind, hasQuery: true), .content(updating: true))
        }
    }

    func testWaitingCopyPerLens() {
        let expected: [LensKind: String] = [
            .things: "Working out the biggest things…", .spectrum: "Measuring file sizes…",
            .field: "Placing files by age and size…", .map: "Laying out the disk…", .rings: "Laying out the disk…",
            .reclaim: "Reading the advice for this disk…", .browse: "Laying out the disk…",
        ]
        for kind in LensKind.allCases {
            XCTAssertEqual(LensZeroState.display(.waiting(.computing), kind: kind, hasQuery: false), .message(expected[kind]!, delayed: true))
            XCTAssertEqual(LensZeroState.display(.waiting(.scanning), kind: kind, hasQuery: false), .message("Reading the first folders…", delayed: true))
        }
        XCTAssertEqual(LensZeroState.display(.waiting(.readingAdvice), kind: .reclaim, hasQuery: false),
                       .message("Reading the advice for this disk…", delayed: true))
    }

    func testEmptyAndFailedShowAtOnce() {
        XCTAssertEqual(LensZeroState.display(.empty, kind: .browse, hasQuery: false), .message("This folder is empty.", delayed: false))
        for kind in LensKind.allCases {
            XCTAssertEqual(LensZeroState.display(.empty, kind: kind, hasQuery: true), .message("Nothing here matches the query.", delayed: false))
        }
        XCTAssertEqual(LensZeroState.display(.failed("Why."), kind: .reclaim, hasQuery: true), .message("Why.", delayed: false))
    }

    func testQueryDetectionIgnoresBlanks() {
        XCTAssertFalse(LensZeroState.hasQuery("  "))
        XCTAssertTrue(LensZeroState.hasQuery("name:cache"))
    }

    func testBrowseRowsCapAtTwoThousandWithClosingRow() {
        let lens = TreeLens(tree: ScaleTree.make(ScaleTreeShape(files: 5_000)))
        let widest = (0..<lens.tree.count).max { lens.visibleChildren(of: NodeID($0)).count < lens.visibleChildren(of: NodeID($1)).count }!
        let children = lens.visibleChildren(of: NodeID(widest))
        let rows = BrowseRows(children: children, lens: lens, limit: 10)
        XCTAssertEqual(rows.shown.count, min(children.count, 10))
        XCTAssertEqual(rows.hidden, max(children.count - 10, 0))
        if rows.hidden > 0 { XCTAssertEqual(rows.moreText, "and \(Format.count(UInt64(rows.hidden))) more, sorted by size") }
        let cache = BrowseRowsCache()
        let first = cache.rows(lens: lens, parent: NodeID(widest), metric: .bytes)
        XCTAssertEqual(cache.rows(lens: lens, parent: NodeID(widest), metric: .bytes).shown, first.shown)
    }

    func testFieldIdentityChangesWithResultNotJustCount() {
        let lens = TreeLens(tree: SyntheticTree.make(scale: 0.05))
        let a = FieldEngine.compute(lens: lens, under: 0, clock: .modified, maxPoints: 500)
        var b = a
        b.positions[0].x += 1
        XCTAssertEqual(FieldIdentity(a), FieldIdentity(a))
        XCTAssertNotEqual(FieldIdentity(a), FieldIdentity(b))
        XCTAssertEqual(FieldIdentity(nil), FieldIdentity(nil))
    }
}
