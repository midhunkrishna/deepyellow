import XCTest
@testable import DeepYellowKit

final class LedgerBarLayoutTests: XCTestCase {
    /// A scan larger than the volume still fits in the bar and never yields a negative width.
    func testScannedAboveVolumeStaysInsideBar() {
        let layout = LedgerBarLayout(width: 230, total: 100, visible: 150, hidden: 30, remainder: -80, staged: 40)
        XCTAssertLessThanOrEqual(layout.filled, 230 + 1e-9)
        for width in [layout.visible, layout.hidden, layout.remainder, layout.staged] { XCTAssertGreaterThanOrEqual(width, 0) }
        XCTAssertLessThanOrEqual(layout.staged, layout.visible)
    }

    /// Shares that already fit are drawn at their true proportions.
    func testSharesThatFitAreNotScaled() {
        let layout = LedgerBarLayout(width: 200, total: 100, visible: 50, hidden: 10, remainder: 20, staged: 25)
        XCTAssertEqual(layout.visible, 100, accuracy: 1e-9)
        XCTAssertEqual(layout.hidden, 20, accuracy: 1e-9)
        XCTAssertEqual(layout.remainder, 40, accuracy: 1e-9)
        XCTAssertEqual(layout.staged, 50, accuracy: 1e-9)
    }

    /// A zero total and a missing remainder produce an empty bar rather than a crash.
    func testEmptyInputs() {
        let layout = LedgerBarLayout(width: 230, total: 0, visible: 0, hidden: 0, remainder: nil, staged: 0)
        XCTAssertEqual(layout.filled, 0)
    }
}
