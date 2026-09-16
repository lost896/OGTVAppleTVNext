import XCTest
@testable import OGTVModels

final class ReleasePolicyTests: XCTestCase {
    private var today: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 9, day: 16))!
    }
    func testPastAndReleaseDayAreIncluded() {
        XCTAssertTrue(CollectionReleasePolicy.includes(date: "1981-06-05", today: today))
        XCTAssertTrue(CollectionReleasePolicy.includes(date: "2026-09-16", today: today))
    }
    func testFutureDatesAreExcludedEvenIfStatusSaysReleased() {
        XCTAssertFalse(CollectionReleasePolicy.includes(date: "2026-09-17", status: "released", today: today))
        XCTAssertFalse(CollectionReleasePolicy.includes(date: "2028-01-01T00:00:00Z", today: today))
    }
    func testUpcomingStatusIsExcludedWithoutAUsableDate() {
        for status in ["upcoming", "unreleased", "Post Production", "in_production", "planned"] {
            XCTAssertFalse(CollectionReleasePolicy.includes(date: "", status: status, today: today))
        }
    }
    func testLegacyReleasedEntriesWithoutDatesArePreserved() {
        XCTAssertTrue(CollectionReleasePolicy.includes(date: "", status: "released", today: today))
        XCTAssertTrue(CollectionReleasePolicy.includes(date: "", today: today))
    }
}
