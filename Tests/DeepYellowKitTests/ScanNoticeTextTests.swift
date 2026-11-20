import XCTest
@testable import DeepYellowKit

final class ScanNoticeTextTests: XCTestCase {
    /// Folders blocked by privacy settings point at Full Disk Access.
    func testAllPrivacy() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 6, permissions: 0, other: 0, fullDiskAccessGranted: false),
                       "Partial: 6 folders could not be read. All 6 are blocked by macOS privacy settings; Full Disk Access lets DeepYellow read them.")
    }

    /// Folders refused by ownership never mention Full Disk Access.
    func testAllPermissions() throws {
        let text = try XCTUnwrap(ScanNoticeText.unreadable(privacy: 0, permissions: 4, other: 0, fullDiskAccessGranted: false))
        XCTAssertEqual(text, "Partial: 4 folders could not be read. All 4 are owned by the system or another user. No setting changes that.")
        XCTAssertFalse(text.contains("Full Disk Access"))
    }

    /// A mix gives each reason its own count.
    func testMixed() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 6, permissions: 160, other: 0, fullDiskAccessGranted: false),
                       "Partial: 166 folders could not be read. 160 are owned by the system or another user. 6 are blocked by macOS privacy settings; Full Disk Access lets DeepYellow read them.")
    }

    /// No failures, no notice.
    func testZero() {
        XCTAssertNil(ScanNoticeText.unreadable(privacy: 0, permissions: 0, other: 0, fullDiskAccessGranted: false))
    }

    /// One folder uses the singular.
    func testSingularAndPlural() {
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 1, permissions: 0, other: 0, fullDiskAccessGranted: false),
                       "Partial: 1 folder could not be read. It is blocked by macOS privacy settings; Full Disk Access lets DeepYellow read it.")
        XCTAssertEqual(ScanNoticeText.unreadable(privacy: 1, permissions: 2, other: 1, fullDiskAccessGranted: false),
                       "Partial: 4 folders could not be read. 2 are owned by the system or another user. 1 is blocked by macOS privacy settings; Full Disk Access lets DeepYellow read it. 1 is unreadable for another reason.")
    }

    /// The settings button shows only when privacy blocks something.
    func testSettingsButtonOnlyForPrivacy() {
        XCTAssertTrue(ScanNoticeText.offersFullDiskAccess(privacy: 1, fullDiskAccessGranted: false))
        XCTAssertFalse(ScanNoticeText.offersFullDiskAccess(privacy: 0, fullDiskAccessGranted: false))
    }

    /// With access already granted, privacy-blocked folders are described as protected and no settings button shows.
    func testGrantedAccessDoesNotPromiseAFix() throws {
        let text = try XCTUnwrap(ScanNoticeText.unreadable(privacy: 50, permissions: 116, other: 0, fullDiskAccessGranted: true))
        XCTAssertEqual(text, "Partial: 166 folders could not be read. 116 are owned by the system or another user. 50 are protected by macOS itself, even with Full Disk Access. No setting changes that.")
        XCTAssertFalse(ScanNoticeText.offersFullDiskAccess(privacy: 50, fullDiskAccessGranted: true))
        XCTAssertEqual(ScanNoticeText.privacyRowLabel(fullDiskAccessGranted: true), "Protected by macOS itself")
        XCTAssertEqual(ScanNoticeText.privacyRowLabel(fullDiskAccessGranted: false), "Blocked by macOS privacy settings")
    }

    /// Not granted: the fix is offered.
    func testNotGrantedOffersTheFix() throws {
        let text = try XCTUnwrap(ScanNoticeText.unreadable(privacy: 50, permissions: 116, other: 0, fullDiskAccessGranted: false))
        XCTAssertTrue(text.contains("Full Disk Access lets DeepYellow read them."))
        XCTAssertTrue(ScanNoticeText.offersFullDiskAccess(privacy: 50, fullDiskAccessGranted: false))
    }

    /// The headline total is the sum of the three reasons.
    func testNumbersSumToTotal() throws {
        for granted in [true, false] {
            let text = try XCTUnwrap(ScanNoticeText.unreadable(privacy: 3, permissions: 7, other: 2, fullDiskAccessGranted: granted))
            XCTAssertTrue(text.hasPrefix("Partial: 12 folders"))
            XCTAssertTrue(text.contains("7 are owned") && text.contains("3 are") && text.contains("2 are unreadable"))
        }
    }
}
