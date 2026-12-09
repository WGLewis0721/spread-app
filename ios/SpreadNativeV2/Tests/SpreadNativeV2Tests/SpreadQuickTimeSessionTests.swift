#if canImport(Darwin)
import Foundation
import XCTest
@testable import SpreadNativeV2

final class SpreadQuickTimeSessionTests: XCTestCase {
    func testPauseExcludesBreakAndRetryKeepsTheSameCapture() throws {
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-08T00:00:00Z"))
        func clock(_ offset: TimeInterval) -> SpreadQuickTimeSession.Clock {
            .init(wall: midnight.addingTimeInterval(offset), uptime: 10_000 + offset)
        }
        var session = SpreadQuickTimeSession(id: UUID(), profile: "profile", generation: UUID(),
            area: "work", timeZone: "UTC", started: clock(-20))
        session.pause(at: clock(10))
        session.pause(at: clock(400))
        XCTAssertEqual(session.revision, 1)
        session.resume(at: clock(900))
        session.resume(at: clock(950))
        try session.prepareSave(at: clock(961), acceptingClosedTime: false)
        let first = try XCTUnwrap(session.pending)
        XCTAssertEqual(first.payload, .trackedTime(days: [
            .init(day: "2026-12-07", seconds: 20), .init(day: "2026-12-08", seconds: 71),
        ]))
        try session.prepareSave(at: clock(5_000), acceptingClosedTime: false)
        XCTAssertEqual(session.pending, first)
        XCTAssertEqual(session.closedSeconds, 91)
        let bytes = try JSONEncoder().encode(session)
        XCTAssertEqual(try JSONDecoder().decode(SpreadQuickTimeSession.self, from: bytes), session)
    }

    func testClockChangePreservesClosedTimeAndRequiresReview() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var session = SpreadQuickTimeSession(id: UUID(), profile: "profile", generation: UUID(), area: "work",
            timeZone: "UTC", started: .init(wall: date, uptime: 100))
        session.pause(at: .init(wall: date.addingTimeInterval(35), uptime: 135))
        session.resume(at: .init(wall: date.addingTimeInterval(80), uptime: 180))
        let afterReboot = SpreadQuickTimeSession.Clock(wall: date.addingTimeInterval(115), uptime: 5)
        XCTAssertThrowsError(try session.prepareSave(at: afterReboot, acceptingClosedTime: false))
        XCTAssertEqual(session.phase, .review)
        XCTAssertEqual(session.closedSeconds, 35)
        XCTAssertNil(session.pending)
        try session.prepareSave(at: afterReboot, acceptingClosedTime: true)
        XCTAssertEqual(session.phase, .pending)
        XCTAssertEqual(session.closedSeconds, 35)
    }

    func testSessionStoreRejectsStaleActionAcrossReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = SpreadPendingCaptureInbox(directory: directory)
        let store = SpreadQuickTimeSessionStore(inbox: inbox)
        let area = SpreadCaptureDestinationSnapshot.Destination(id: "work", name: "Work", actualSeconds: 0,
            budgetSeconds: 8 * 3600, placedSeconds: 0)
        let context = SpreadCaptureDestinationSnapshot(profileId: "profile", generation: UUID(), destinations: [area])
        let running = try store.start(area, in: context)
        XCTAssertThrowsError(try store.start(area, in: context))
        let reopened = SpreadQuickTimeSessionStore(inbox: inbox)
        XCTAssertEqual(try reopened.read("profile"), running)
        XCTAssertNil(try reopened.read("different"))
        let paused = try XCTUnwrap(reopened.change(.pause, matching: running))
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertThrowsError(try reopened.change(.discard, matching: running))
        _ = try reopened.change(.discard, matching: paused)
        XCTAssertNil(try store.read("profile"))
    }
}
#endif
