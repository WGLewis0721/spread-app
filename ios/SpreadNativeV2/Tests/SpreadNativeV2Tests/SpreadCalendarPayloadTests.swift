import Foundation
import XCTest
@testable import SpreadNativeV2

final class SpreadCalendarPayloadTests: XCTestCase {
    func testOneLineSummaryAndExistingNotesPayloadPreserveExactDurationAndDetails() throws {
        let events = try parse(event([
            "UID:rehearsal@example.test",
            "SUMMARY:Design\\nreview\\, rehearsal",
            "DTSTART;TZID=America/Chicago:20261208T130000",
            "DTEND;TZID=America/Chicago:20261208T135000",
            "LOCATION:Room 12\\; North",
            "DESCRIPTION:Bring the fir",
            " st draft.\\nSecond line.",
            "URL:https://example.test/meeting"
        ]))
        let result = try XCTUnwrap(events.first)
        XCTAssertEqual(result.summary, "Design review, rehearsal")
        XCTAssertEqual(result.uid, "rehearsal@example.test")
        XCTAssertEqual(result.notes, """
            Starts: 2026-12-08 13:00:00
            Ends: 2026-12-08 13:50:00
            Time zone: America/Chicago
            Duration: 50 min
            Location: Room 12; North
            Event link: https://example.test/meeting

            Bring the first draft.
            Second line.
            """)
    }

    func testMultipleItemsAllDayExclusiveEndAndUnsetSummary() throws {
        let results = try parse(
            event(["UID:first", "DTSTART;VALUE=DATE:20261208", "DTEND;VALUE=DATE:20261210"]) +
            event(["UID:second", "SUMMARY:Check draft", "DTSTART:20261208T100000Z"])
        )
        XCTAssertEqual(results.map(\.summary), ["Untitled event", "Check draft"])
        XCTAssertEqual(results[0].timing, .allDay(start: "2026-12-08", exclusiveEnd: "2026-12-10"))
        XCTAssertEqual(results[1].timing, .timed(start: "2026-12-08 10:00:00", end: nil, zone: "UTC", seconds: nil))
    }

    func testFloatingAndDSTDurationsRespectOriginalTiming() throws {
        let floating = try parse(event(["UID:f", "DTSTART:20260308T013000", "DTEND:20260308T033000"]))
        let zoned = try parse(event(["UID:z", "DTSTART;TZID=America/Chicago:20260308T013000",
                                    "DTEND;TZID=America/Chicago:20260308T033000"]))
        XCTAssertTrue(floating[0].notes.contains("Time zone: Not specified (local time)"))
        XCTAssertTrue(floating[0].notes.contains("Duration: 120 min"))
        XCTAssertTrue(zoned[0].notes.contains("Duration: 60 min"))
        XCTAssertThrowsError(try parse(event(["UID:gap", "DTSTART;TZID=America/Chicago:20260308T023000"]))) {
            XCTAssertEqual($0 as? SpreadCalendarPayloadError, .unsupportedTiming)
        }
    }

    func testUnfoldBeforeUTF8Decode() throws {
        let content = "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:art\nDTSTART:20261208T100000Z\nSUMMARY:Caf"
        let bytes = Data(content.utf8) + Data([0xc3, 13, 10, 32, 0xa9]) + Data("\nEND:VEVENT\nEND:VCALENDAR\n".utf8)
        XCTAssertEqual(try SpreadCalendarPayload.parse(bytes).first?.summary, "Café")
    }

    func testRejectsMalformedUnsupportedAndOversizedInputs() {
        let base = ["UID:demo", "DTSTART:20261208T130000Z"]
        let cases: [([String], SpreadCalendarPayloadError)] = [
            ([], .missingIdentity),
            (["UID:demo"], .malformed),
            (base + ["SUMMARY:first", "SUMMARY:second"], .malformed),
            (base + ["RRULE:FREQ=WEEKLY"], .unsupportedRecurrence),
            (base + ["RECURRENCE-ID:20261208T130000Z"], .unsupportedRecurrence),
            (base + ["DURATION:PT50M"], .unsupportedTiming),
            (base + ["STATUS:CANCELLED"], .cancelledEvent),
            (base + ["DTEND:20261208T125900Z"], .unsupportedTiming),
            (base + ["SUMMARY:" + String(repeating: "a", count: 8_192)], .tooLarge),
            (["UID:demo", "DTSTART;TZID=Madeup/Town:20261208T130000"], .unsupportedTiming),
        ]
        for (fields, expected) in cases {
            XCTAssertThrowsError(try parse(event(fields))) {
                XCTAssertEqual($0 as? SpreadCalendarPayloadError, expected)
            }
        }
        XCTAssertThrowsError(try parse(event(base) + event(base))) {
            XCTAssertEqual($0 as? SpreadCalendarPayloadError, .duplicateIdentity)
        }
        XCTAssertThrowsError(try parse((1...13).flatMap { event(["UID:\($0)", base[1]]) })) {
            XCTAssertEqual($0 as? SpreadCalendarPayloadError, .tooLarge)
        }
        XCTAssertThrowsError(try SpreadCalendarPayload.parse(Data("https://example.test/event".utf8))) {
            XCTAssertEqual($0 as? SpreadCalendarPayloadError, .unsupported)
        }
        XCTAssertThrowsError(try SpreadCalendarPayload.parse(Data(repeating: 65, count: SpreadCalendarPayload.byteLimit + 1))) {
            XCTAssertEqual($0 as? SpreadCalendarPayloadError, .tooLarge)
        }
    }

    private func event(_ fields: [String]) -> [String] { ["BEGIN:VEVENT"] + fields + ["END:VEVENT"] }

    private func parse(_ lines: [String]) throws -> [SpreadCalendarEvent] {
        let body = ["BEGIN:VCALENDAR", "VERSION:2.0"] + lines + ["END:VCALENDAR", ""]
        return try SpreadCalendarPayload.parse(Data(body.joined(separator: "\r\n").utf8))
    }
}
