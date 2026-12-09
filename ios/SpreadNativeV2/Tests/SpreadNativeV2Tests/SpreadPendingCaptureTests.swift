#if canImport(Darwin)
import Darwin
import Foundation
import XCTest
@testable import SpreadNativeV2

final class SpreadPendingCaptureTests: XCTestCase {
    func testReplayAcrossInboxInstancesAndIdentityCollision() throws {
        try withInbox { first in
            let original = request()
            XCTAssertEqual(try first.capture(original), .captured)
            let reopened = SpreadPendingCaptureInbox(directory: first.directory)
            XCTAssertEqual(try reopened.capture(original), .alreadyCaptured)
            let otherProfile = request(id: original.id, profile: "other")
            XCTAssertThrowsError(try reopened.capture(otherProfile)) {
                XCTAssertEqual($0 as? SpreadPendingCaptureInbox.Failure, .identityConflict)
            }
            let urls = try FileManager.default.contentsOfDirectory(at: first.directory, includingPropertiesForKeys: nil)
            let record = try XCTUnwrap(urls.first { $0.pathExtension == "json" })
            XCTAssertEqual(try JSONDecoder().decode(SpreadPendingCapture.self, from: Data(contentsOf: record)), original)
        }
    }

    func testWriterContentionReturnsRetryableFailureWithoutPublishing() throws {
        try withInbox { inbox in
            try FileManager.default.createDirectory(at: inbox.directory, withIntermediateDirectories: true)
            let lock = inbox.directory.appendingPathComponent(".capture-lock")
            let writer = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
            XCTAssertGreaterThanOrEqual(writer, 0)
            defer { _ = close(writer) }
            XCTAssertEqual(flock(writer, LOCK_EX), 0)
            let command = request()
            XCTAssertThrowsError(try inbox.capture(command)) {
                XCTAssertEqual($0 as? SpreadPendingCaptureInbox.Failure, .unavailable)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.directory.path), [".capture-lock"])
            XCTAssertEqual(flock(writer, LOCK_UN), 0)
            XCTAssertEqual(try inbox.capture(command), .captured)
        }
    }

    func testCapacityStillAllowsReplayAndInvalidCommandsLeaveNoFile() throws {
        try withInbox { inbox in
            let invalid = request(payload: .calendarTask(summary: "First\nSecond", notes: "Details", estimateMinutes: 50))
            XCTAssertThrowsError(try inbox.capture(invalid)) {
                XCTAssertEqual($0 as? SpreadPendingCaptureInbox.Failure, .invalid)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.directory.path))
            let original = request()
            XCTAssertEqual(try inbox.capture(original), .captured)
            for _ in 1..<32 { XCTAssertEqual(try inbox.capture(request()), .captured) }
            XCTAssertEqual(try inbox.capture(original), .alreadyCaptured)
            XCTAssertThrowsError(try inbox.capture(request())) {
                XCTAssertEqual($0 as? SpreadPendingCaptureInbox.Failure, .full)
            }
        }
    }

    private func request(id: UUID = UUID(), profile: String = "synthetic",
                         payload: SpreadPendingCapture.Payload = .fixedTime(minutes: 15)) -> SpreadPendingCapture {
        SpreadPendingCapture(id: id, profileID: profile, destinationID: "planning", generation: UUID(),
                             capturedAt: Date(timeIntervalSince1970: 1_800_000_000), payload: payload)
    }

    private func withInbox(_ check: (SpreadPendingCaptureInbox) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try check(SpreadPendingCaptureInbox(directory: directory))
    }
}
#endif
