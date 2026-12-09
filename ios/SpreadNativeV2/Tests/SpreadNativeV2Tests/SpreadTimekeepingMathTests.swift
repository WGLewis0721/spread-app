import Foundation
import XCTest
@testable import SpreadNativeV2

final class SpreadTimekeepingMathTests: XCTestCase {
    func testPlacementAndActualStaySeparateAndOverrunIsVisible() {
        let hour: TimeInterval = 3_600
        let result = SpreadTimekeepingMath.balance(budgetSeconds: 8 * hour, placedSeconds: 6 * hour,
                                                  actualSeconds: 2 * hour)
        XCTAssertEqual(result.secondsLeftToPlace, 2 * hour)
        XCTAssertEqual(result.secondsLeftToSpend, 6 * hour)
        XCTAssertEqual(SpreadTimekeepingMath.balance(budgetSeconds: 8 * hour, placedSeconds: 6 * hour,
                                                      actualSeconds: 9 * hour).secondsLeftToSpend, -hour)
    }

    func testActiveSegmentsCrossMidnightAndExcludePause() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let iso = ISO8601DateFormatter()
        let midnight = try XCTUnwrap(iso.date(from: "2026-12-07T06:00:00Z"))
        let first = DateInterval(start: midnight.addingTimeInterval(-17), duration: 27)
        let second = DateInterval(start: midnight.addingTimeInterval(50), duration: 11)
        let actual = try SpreadTimekeepingMath.actualByDay(active: [first, second], calendar: calendar)
        XCTAssertEqual(actual[calendar.startOfDay(for: first.start)], 17)
        XCTAssertEqual(actual[midnight], 21)
        XCTAssertThrowsError(try SpreadTimekeepingMath.actualByDay(active: [first, first], calendar: calendar))
    }

    func testSpringForwardDayKeepsElapsedSeconds() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let iso = ISO8601DateFormatter()
        let start = try XCTUnwrap(iso.date(from: "2026-03-08T06:00:00Z"))
        let end = try XCTUnwrap(iso.date(from: "2026-03-09T05:00:03Z"))
        let actual = try SpreadTimekeepingMath.actualByDay(active: [DateInterval(start: start, end: end)], calendar: calendar)
        XCTAssertEqual(actual[start], 23 * 3_600)
        XCTAssertEqual(actual[calendar.startOfDay(for: end)], 3)
    }
}
