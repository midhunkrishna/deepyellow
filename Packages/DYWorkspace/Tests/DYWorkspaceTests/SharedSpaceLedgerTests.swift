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
