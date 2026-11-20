import XCTest
@testable import DeepYellowKit

final class ScanNoticeTextTests: XCTestCase {
    /// Folders blocked by privacy settings point at Full Disk Access.
    func testAllPrivacy() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 6, permissions: 0, other: 0),
                       "Partial: 6 folders could not be read. All 6 are blocked by macOS privacy settings; Full Disk Access lets DeepYellow read them.")
    }

    /// Folders refused by ownership never mention Full Disk Access.
    func testAllPermissions() throws {
        let text = try XCTUnwrap(ScanNoticeText.unreadable(privacy: 0, permissions: 4, other: 0))
        XCTAssertEqual(text, "Partial: 4 folders could not be read. All 4 are owned by the system or another user. No setting changes that.")
        XCTAssertFalse(text.contains("Full Disk Access"))
    }

    /// A mix gives each reason its own count.
    func testMixed() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 6, permissions: 160, other: 0),
                       "Partial: 166 folders could not be read. 160 are owned by the system or another user. 6 are blocked by macOS privacy settings; Full Disk Access lets DeepYellow read them.")
    }

    /// No failures, no notice.
    func testZero() {
        XCTAssertNil(ScanNoticeText.unreadable(privacy: 0, permissions: 0, other: 0))
    }

    /// One folder uses the singular.
    func testSingularAndPlural() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 1, permissions: 0, other: 0),
                       "Partial: 1 folder could not be read. It is blocked by macOS privacy settings; Full Disk Access lets DeepYellow read it.")
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 1, permissions: 2, other: 1),
                       "Partial: 4 folders could not be read. 2 are owned by the system or another user. 1 is blocked by macOS privacy settings; Full Disk Access lets DeepYellow read it. 1 is unreadable for another reason.")
    }

    /// The settings button shows only when privacy blocks something.
    func testSettingsButtonOnlyForPrivacy() {
        XCTAssertTrue(ScanNoticeText.offersFullDiskAccess(privacy: 1))
        XCTAssertFalse(ScanNoticeText.offersFullDiskAccess(privacy: 0))
    }
}
