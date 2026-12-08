import XCTest
@testable import SpreadNativeV2

final class SpreadAlertQueueTests: XCTestCase {
    @MainActor
    func testDisableWhileAddIsSuspendedClearsTheRecreatedRequest() async {
        let queue = SpreadAlertQueue()
        let started = expectation(description: "add started")
        var finishAdd: CheckedContinuation<Void, Never>?
        var pending = false

        let enable = queue.submit { isLatest in
            await withCheckedContinuation { continuation in
                finishAdd = continuation
                started.fulfill()
            }
            pending = true
            return isLatest() ? .scheduled : .stale
        }
        await fulfillment(of: [started], timeout: 2)
        guard let finishAdd else { return XCTFail("Add did not start") }

        let disable = queue.submit { _ in
            pending = false
            return .inactive
        }
        finishAdd.resume()
        let enabled = await enable.value
        let disabled = await disable.value
        XCTAssertEqual(enabled, .stale)
        XCTAssertEqual(disabled, .inactive)
        XCTAssertFalse(pending)
    }

    @MainActor
    func testNewestTimeRunsAfterStaleCleanupAndSkipsIntermediateRequest() async {
        let queue = SpreadAlertQueue()
        let started = expectation(description: "first add started")
        var finishAdd: CheckedContinuation<Void, Never>?
        var pendingHour: Int?

        let first = queue.submit { isLatest in
            await withCheckedContinuation { continuation in
                finishAdd = continuation
                started.fulfill()
            }
            pendingHour = 8
            if !isLatest() {
                pendingHour = nil
                return .stale
            }
            return .scheduled
        }
        await fulfillment(of: [started], timeout: 2)
        guard let finishAdd else { return XCTFail("Add did not start") }

        let intermediate = queue.submit { _ in
            XCTFail("Superseded time should never schedule")
            return .failed
        }
        let latest = queue.submit { _ in
            pendingHour = 10
            return .scheduled
        }
        finishAdd.resume()
        _ = await first.value
        let skipped = await intermediate.value
        let scheduled = await latest.value
        XCTAssertEqual(skipped, .stale)
        XCTAssertEqual(scheduled, .scheduled)
        XCTAssertEqual(pendingHour, 10)
    }
}

final class SpreadDailyRitualTests: XCTestCase {
    func testDefaultTimesAndUpgradePreserveAnExistingMorningTime() throws {
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        let morning = SpreadDailyRitual.morning
        let evening = SpreadDailyRitual.evening
        XCTAssertFalse(defaults.bool(forKey: SpreadDailyRitual.enabledKey))
        XCTAssertEqual(morning.id, "spread.daily.planning")
        XCTAssertNotEqual(evening.id, morning.id)
        XCTAssertEqual(morning.time(in: defaults), DateComponents(hour: 9, minute: 0))
        XCTAssertEqual(evening.time(in: defaults), DateComponents(hour: 21, minute: 0))

        defaults.set(7, forKey: "native.reminder.hour")
        defaults.set(30, forKey: "native.reminder.minute")
        defaults.set(20, forKey: evening.hourKey)
        defaults.set(15, forKey: evening.minuteKey)
        XCTAssertEqual(morning.time(in: defaults), DateComponents(hour: 7, minute: 30))
        XCTAssertEqual(evening.time(in: defaults), DateComponents(hour: 20, minute: 15))
    }
}
