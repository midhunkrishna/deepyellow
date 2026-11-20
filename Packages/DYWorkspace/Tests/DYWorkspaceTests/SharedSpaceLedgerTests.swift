import DYCore
import XCTest
@testable import DYWorkspace

final class SharedSpaceLedgerTests: XCTestCase {
    /// A scan that holds more than the volume uses reports the excess, not just a clamped zero.
    func testExcessIsReportedWhenScanExceedsVolume() {
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: -5_000), 5_000)
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: 5_000), 0)
        XCTAssertEqual(Reconciliation.countedMoreThanOnce(remainder: nil), 0)
    }
}

final class UnreadableSplitTests: XCTestCase {
    /// Reasons are normalised so they always add up to the total.
    func testSplitAddsUpToTotal() {
        let split = Reconciliation.normalizedSplit(total: 166, privacy: 50, permissions: 100, other: 0)
        XCTAssertEqual(split.privacy + split.permissions + split.other, 166)
        XCTAssertEqual(split.other, 16)
        let over = Reconciliation.normalizedSplit(total: 10, privacy: 50, permissions: 116, other: 0)
        XCTAssertEqual(over.privacy + over.permissions + over.other, 166)
    }
}
