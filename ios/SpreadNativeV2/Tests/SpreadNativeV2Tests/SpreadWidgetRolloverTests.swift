import Foundation
import XCTest
@testable import SpreadNativeV2

final class SpreadWidgetRolloverTests: XCTestCase {
    func testSpringForwardUsesLocalMidnightAndKeepsFocusDeadline() throws {
        let format = ISO8601DateFormatter()
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let now = try XCTUnwrap(format.date(from: "2026-03-08T06:00:00Z"))
        let midnight = try XCTUnwrap(format.date(from: "2026-03-09T05:00:00Z"))
        let deadline = try XCTUnwrap(format.date(from: "2026-03-09T05:15:00Z"))

        XCTAssertEqual(SpreadWidgetDates.nextDay(after: now, in: zone), midnight)
        XCTAssertEqual(midnight.timeIntervalSince(now), 23 * 3600)
        XCTAssertEqual(SpreadWidgetDates.dailyTimeline([deadline, now], from: now, in: zone),
                       [now, midnight, deadline])
        XCTAssertEqual(SpreadWidgetDates.dayISO(midnight, in: zone), "2026-03-09")
        XCTAssertEqual(SpreadWidgetDates.weekKey(for: midnight, in: zone), "2026-03-09")
    }

    func testSameInstantHasDifferentMidnightAndDayInDifferentZones() throws {
        let format = ISO8601DateFormatter()
        let chicago = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let now = try XCTUnwrap(format.date(from: "2026-11-01T20:00:00Z"))
        let chicagoMidnight = try XCTUnwrap(format.date(from: "2026-11-02T06:00:00Z"))
        let tokyoMidnight = try XCTUnwrap(format.date(from: "2026-11-02T15:00:00Z"))

        XCTAssertEqual(SpreadWidgetDates.dayISO(now, in: chicago), "2026-11-01")
        XCTAssertEqual(SpreadWidgetDates.dayISO(now, in: tokyo), "2026-11-02")
        XCTAssertEqual(SpreadWidgetDates.dailyTimeline([chicagoMidnight], from: now, in: chicago),
                       [now, chicagoMidnight])
        XCTAssertEqual(SpreadWidgetDates.dailyTimeline([], from: now, in: tokyo), [now, tokyoMidnight])
    }
}
