import XCTest
import UIKit

/// On-device and simulator observations are separate. These tests use the real app/bridge,
/// not the browser demo, and preserve screenshots as XCTest attachments.
final class LifeUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.graymatter.spread")

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func startLife(showWhatsNew: Bool = false, ritualFixture: Bool = false, withCapacity: Bool = true,
                           captureProbe: Bool = false, v2Audit: Bool = false, quickTimeAudit: Bool = false,
                           resetFirstWeekGuide: Bool = false) {
        if app.state != .notRunning { app.terminate() }
        let seen = showWhatsNew ? "test-previous-release" :
            (v2Audit ? "notes-35fdc1552a42" : "2026-11-11-life-week")
        app.launchArguments = ["-native.weekMonth.previewEnabled", "YES",
                               "-native.life.firstWeekHandled", "YES",
                               "-native.whatsNew.lastSeenRelease", seen] + EditorialArtTestMode.arguments
            + (ritualFixture ? ["-SpreadPauseReviewForAudit"] : [])
            + (captureProbe ? ["-SpreadV2StartCaptureProbe"] : [])
            + (resetFirstWeekGuide ? ["-SpreadResetFirstWeekGuide"] : [])
        app.launchEnvironment = ritualFixture ? [
            "SPREAD_RITUAL_AUDIT_FIXTURE": ritualData(withCapacity: withCapacity, withNotes: v2Audit)
        ] : [:]
        if quickTimeAudit { app.launchEnvironment["SPREAD_V2_CAPTURE_AUDIT"] = UUID().uuidString }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "life-root").firstMatch
            .waitForExistence(timeout: 90), "The opted-in native Life root did not load.")
        if !showWhatsNew {
            let done = app.buttons["whats-new-done"]
            if done.waitForExistence(timeout: 4) { done.tap() }
            waitUntilHittable(app.buttons["life-more"])
        }
    }

    func testV2QuickTimeCaptureAndPause() {
        startLife(ritualFixture: true, v2Audit: true, quickTimeAudit: true)
        app.buttons["life-more"].tap()
        let quickTime = app.buttons["more-quick-time"]
        for _ in 0..<5 where !quickTime.isHittable { app.swipeUp() }
        waitUntilHittable(quickTime)
        quickTime.tap()
        let picker = app.buttons["quick-time-area"]
        waitUntilHittable(picker)
        picker.tap()
        let work = app.buttons["Work"].firstMatch
        if work.exists { work.tap() } else { app.staticTexts["Work"].firstMatch.tap() }
        let log = app.buttons["quick-time-log-15"]
        waitUntilHittable(log)
        capture("audit-v2-quick-time-before-log")
        log.tap()
        let actual = app.descendants(matching: .any).matching(identifier: "quick-time-actual-total").firstMatch
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            actual.exists && actual.value as? String == "15 minutes"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 15), .completed,
                       "The receipt did not update actual time to 15 minutes.")
        capture("audit-v2-quick-time-actual-balance")
        let start = app.buttons["quick-time-start"]
        for _ in 0..<3 where !start.isHittable { app.swipeUp() }
        waitUntilHittable(start)
        start.tap()
        let pause = app.buttons["quick-time-pause"]
        waitUntilHittable(pause)
        pause.tap()
        XCTAssertTrue(app.buttons["quick-time-resume"].waitForExistence(timeout: 10))
        capture("audit-v2-quick-time-paused")
        let discard = app.buttons["quick-time-discard"]
        waitUntilHittable(discard)
        discard.tap()
        waitUntilHittable(app.buttons["quick-time-start"])
    }

    private func waitUntilHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed,
                       "Control did not become tappable: \(element)", file: file, line: line)
    }

    private func navigate(_ page: String) {
        if page == "hours" {
            let toggle = app.buttons["life-budget-toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 20))
            toggle.tap()
            return
        }
        let direct = app.buttons["life-nav-" + page]
        if direct.exists && direct.isHittable { direct.tap(); return }
        let rail = app.buttons["planner-nav-" + page]
        if rail.exists && rail.isHittable { rail.tap(); return }
        XCTFail("No active navigation control for " + page)
    }

    private func capture(_ title: String) {
        capture(title, screenshot: app.screenshot())
    }

    private func capture(_ title: String, screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testV2BaselineLifeNotesAndFocus() {
        startLife(ritualFixture: true, v2Audit: true)
        let work = app.descendants(matching: .any).matching(identifier: "life-card-work").firstMatch
        if !work.waitForExistence(timeout: 25) {
            capture("audit-v2-baseline-startup-delay")
            // A cold simulator sometimes reaches the native shell before the seeded planner loads.
            startLife(ritualFixture: true, v2Audit: true)
        }
        XCTAssertTrue(work.waitForExistence(timeout: 40), "The audit fixture did not reach the native planner.")
        // The center of a collapsed card is covered by the next card. Tap its exposed strip.
        let strip = work.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.07))
        capture("audit-v2-baseline-stack")
        strip.tap()
        let taskList = app.buttons["life-tasks-button"]
        if !taskList.waitForExistence(timeout: 5), work.exists { strip.tap() }
        for _ in 0..<3 where taskList.exists && !taskList.isHittable { app.swipeUp() }
        waitUntilHittable(taskList)
        capture("audit-v2-baseline-life")
        taskList.tap()

        let task = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Share the proposal")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(task.frame))
        // Tap the title in the visible row, between its completion and priority buttons.
        task.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        let noteEditor = app.textViews["life-rich-notes"]
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 10))
        XCTAssertTrue((noteEditor.value as? String)?.contains("Send the draft before the review.") == true)
        capture("audit-v2-baseline-notes")
        let done = app.buttons["task-sheet-done"]
        waitUntilHittable(done)
        done.tap()

        waitUntilHittable(taskList)
        if taskList.value as? String == "Open" { taskList.tap() }
        let focus = app.buttons["life-focus-timer"]
        XCTAssertTrue(focus.waitForExistence(timeout: 10))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(focus.frame))
        focus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["focus-start"].waitForExistence(timeout: 10))
        capture("audit-v2-baseline-focus")
    }

    func testV2SyntheticLiveActivityRoute() {
        startLife(ritualFixture: true, captureProbe: true, v2Audit: true)
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.035))
        island.press(forDuration: 1)
        let action = springboard.buttons["Test action"].firstMatch
        let available = action.waitForExistence(timeout: 8)
        capture(available ? "audit-v2-activity-ready" : "audit-v2-activity-unavailable", screenshot: XCUIScreen.main.screenshot())
        XCTAssertTrue(available, "The simulator did not expose the synthetic Dynamic Island button.")
        action.tap()
        let feedback = springboard.staticTexts.matching(NSPredicate(format: "label IN %@",
            ["Test action recorded", "Test storage unavailable"])).firstMatch
        let responded = feedback.waitForExistence(timeout: 12)
        let savedMarker = responded && feedback.label == "Test action recorded"
        let name = savedMarker ? "audit-v2-activity-recorded" :
            (responded ? "audit-v2-activity-storage-unavailable" : "audit-v2-activity-after-tap")
        capture(name,
                screenshot: XCUIScreen.main.screenshot())
        // Installed route verification checks a truthful response. Shared durability is a separate device gate.
        XCTAssertTrue(responded, "The expanded activity gave no feedback. See the probe logs and screenshot.")
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    func testAuditActiveLifeControls() throws {
        startLife(ritualFixture: true)
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'life-card-'")).firstMatch
        waitUntilHittable(card)
        XCTAssertGreaterThanOrEqual(card.frame.width, 44)
        XCTAssertGreaterThanOrEqual(card.frame.height, 44)
        XCTAssertTrue(card.label.contains("weekly budget"))
        card.tap()

        let tasks = app.buttons["life-tasks-button"]
        waitUntilHittable(tasks)
        XCTAssertGreaterThanOrEqual(tasks.frame.height, 44)
        XCTAssertEqual(card.value as? String, "Focused")
        capture("accessibility-focused-life-card")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])

        navigate("week")
        let month = app.descendants(matching: .any)
            .matching(identifier: "life-week-month-toggle").firstMatch
        waitUntilHittable(month)
        capture("accessibility-week")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
        month.tap()
        capture("accessibility-month")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
    }

    func testAuditWeeklyTimeAndTaskNotebook() throws {
        startLife(ritualFixture: true)
        navigate("hours")
        capture("accessibility-weekly-time")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
        let done = app.buttons["life-budget-done"]
        waitUntilHittable(done)
        done.tap()

        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'life-card-'")).firstMatch
        waitUntilHittable(card)
        card.tap()
        let tasks = app.buttons["life-tasks-button"]
        waitUntilHittable(tasks)
        tasks.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "life-task-notebook")
            .firstMatch.waitForExistence(timeout: 10))
        capture("accessibility-task-notebook")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
    }

    func testAuditMoreAndFocusTimer() throws {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 10))
        capture("accessibility-more")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
        let focus = app.buttons["more-focus-timer"]
        revealFirstWeekControl(focus)
        focus.tap()
        XCTAssertTrue(app.navigationBars["Focus Timer"].waitForExistence(timeout: 10))
        capture("accessibility-focus")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
    }

    func testSheetAppearanceFollowsPreference() throws {
        startLife(ritualFixture: true, v2Audit: true)
        app.buttons["life-more"].tap()
        let more = app.navigationBars["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))

        let system = app.buttons["appearance-system"]
        system.tap()
        let systemScreenshot = app.screenshot()
        let systemIsLight = try sheetCanvasCount(systemScreenshot, light: true) >
            sheetCanvasCount(systemScreenshot, light: false)
        try assertSheetAppearance("more-system", light: systemIsLight)

        for light in [false, true] {
            let mode = light ? "light" : "dark"
            let preference = app.buttons["appearance-" + mode]
            revealFirstWeekControl(preference)
            preference.tap()
            try assertSheetAppearance("more-" + mode, light: light, titleBar: more)
            for (route, title, screenshot) in [
                ("more-quick-time", "Quick Time and imports", "quick-time"),
                ("more-focus-timer", "Focus Timer", "focus"),
                ("spread-reminder-settings", "Daily Reminders", "reminders"),
                ("more-week-ahead", "Week Ahead", "week-ahead"),
                ("more-your-journey", "Your Journey", "journey"),
            ] {
                let entry = app.buttons[route]
                revealFirstWeekControl(entry)
                entry.tap()
                let bar = app.navigationBars[title]
                XCTAssertTrue(bar.waitForExistence(timeout: 10), title)
                try assertSheetAppearance(screenshot + "-" + mode, light: light)
                bar.buttons["Done"].tap()
                waitUntilHittable(app.buttons["close-more"])
            }
            let profiles = app.buttons["manage-profiles"]
            revealFirstWeekControl(profiles)
            profiles.tap()
            let profileBar = app.navigationBars["Profiles"]
            XCTAssertTrue(profileBar.waitForExistence(timeout: 10))
            try assertSheetAppearance("profiles-" + mode, light: light)
            profileBar.buttons["Done"].tap()
            let reopen = app.buttons["life-more"]
            waitUntilHittable(reopen)
            reopen.tap()
            XCTAssertTrue(more.waitForExistence(timeout: 10))
        }

        revealFirstWeekControl(system)
        system.tap()
        try assertSheetAppearance("more-system-restored", light: systemIsLight, titleBar: more)
    }

    private func assertSheetAppearance(_ name: String, light: Bool, titleBar: XCUIElement? = nil) throws {
        let screenshot = app.screenshot()
        capture("audit-sheet-" + name, screenshot: screenshot)
        let expected = try sheetCanvasCount(screenshot, light: light)
        let opposite = try sheetCanvasCount(screenshot, light: !light)
        XCTAssertGreaterThan(expected, 200, "Expected the Life canvas in " + name)
        XCTAssertGreaterThan(expected, opposite, "The wrong appearance is visible in " + name)
        if let titleBar {
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width
            let bar = titleBar.frame
            let title = CGRect(x: (bar.midX - 38) * scale, y: bar.minY * scale,
                               width: 76 * scale, height: bar.height * scale)
            let crop = try XCTUnwrap(image.cropping(to: title.integral))
            let ink = try pixelCount(crop, width: 76, height: 44) { red, green, blue in
                light ? max(red, green, blue) < 75 : min(red, green, blue) > 205
            }
            XCTAssertGreaterThan(ink, 12, "Expected readable title text in " + name)
        }
    }

    private func sheetCanvasCount(_ screenshot: XCUIScreenshot, light: Bool) throws -> Int {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let canvas = light ? (245, 240, 230) : (17, 20, 24)
        return try pixelCount(image, width: 48, height: 96) { red, green, blue in
            abs(red - canvas.0) <= 3 && abs(green - canvas.1) <= 3 && abs(blue - canvas.2) <= 3
        }
    }

    private func pixelCount(_ image: CGImage, width: Int, height: Int, matches: (Int, Int, Int) -> Bool) throws -> Int {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return stride(from: 0, to: width * height * 4, by: 4).reduce(into: 0) { count, i in
            if matches(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])) { count += 1 }
        }
    }

    func testAuditGuideAtLargestText() throws {
        launchEmptyFirstWeek(forceWelcome: true, largestText: true)
        assertFirstWeekPrompt("Let’s plan your week")
        let action = app.buttons["life-first-week-action"]
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        waitUntilHittable(action)
        assertRequiredFirstWeek()
        capture("accessibility-first-week-largest-text")
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
    }

    func testAuditRitualEntryScreens() throws {
        for (route, screenshot) in [("more-week-in-review", "review"),
                                    ("more-week-ahead", "ahead"), ("more-your-journey", "journey")] {
            startLife(ritualFixture: true)
            app.buttons["life-more"].tap()
            let destination = app.buttons[route]
            revealFirstWeekControl(destination)
            destination.tap()
            if route == "more-week-in-review" {
                waitUntilHittable(app.buttons["week-review-continue"])
            } else {
                let title = route == "more-week-ahead" ? "Week Ahead" : "Your Journey"
                XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
            }
            capture("accessibility-ritual-" + screenshot)
            try app.performAccessibilityAudit(for: [.hitRegion, .textClipped])
        }
    }

    func testDailyRitualColdLaunchOpensMorningPlanBeforeReleaseNotes() throws {
        try launchFromDailyRitual("spread.daily.planning")
        XCTAssertTrue(app.navigationBars["Today’s Plan"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Send the recap"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Outline tomorrow"].exists)
        XCTAssertFalse(app.buttons["whats-new-done"].exists)
        capture("audit-daily-ritual-morning")
    }

    func testDailyRitualEveningShowsCompletionAndTomorrowPlan() throws {
        try launchFromDailyRitual("spread.daily.reflection")
        XCTAssertTrue(app.navigationBars["Evening Reflection"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["1 of 1 planned tasks completed"].waitForExistence(timeout: 20))
        let plan = app.buttons["Plan tomorrow"]
        waitUntilHittable(plan)
        XCTAssertTrue(app.staticTexts["1 of 1 calendar events completed"].exists)
        capture("audit-daily-ritual-evening")
        revealFirstWeekControl(app.staticTexts["Unplaced calendar imports this week"])
        XCTAssertTrue(app.staticTexts["Review materials"].exists)
        revealFirstWeekControl(app.staticTexts["Outline tomorrow"])
        waitUntilHittable(plan)
        plan.tap()
        let week = app.descendants(matching: .any).matching(identifier: "life-week-page").firstMatch
        XCTAssertTrue(week.waitForExistence(timeout: 20))
        XCTAssertFalse(app.navigationBars["Evening Reflection"].exists)
        capture("audit-daily-ritual-week-handoff")
    }

    func testDailyReminderSettingsOffersBothTimes() {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        let settings = app.buttons["spread-reminder-settings"]
        revealFirstWeekControl(settings)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Daily Reminders"].waitForExistence(timeout: 10))
        for id in ["daily-reminder-toggle", "daily-reminder-time", "evening-reminder-time"] {
            let control = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 10), "Missing reminder setting: \(id)")
        }
        capture("audit-daily-ritual-settings")
    }

    private func launchFromDailyRitual(_ ritual: String) throws {
        if app.state != .notRunning { app.terminate() }
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        let dates = [Date(), calendar.date(byAdding: .day, value: 1, to: Date())!]
        let includesCalendarImports = ritual == "spread.daily.reflection"
        var weeks: [String: [String: Any]] = [:]
        var firstWeek = ""
        for (index, date) in dates.enumerated() {
            let offset = (calendar.component(.weekday, from: date) + 5) % 7
            let start = calendar.date(byAdding: .day, value: -offset, to: date)!
            let week = formatter.string(from: start)
            if firstWeek.isEmpty { firstWeek = week }
            let id = "slot-\(index)"
            let allocation: [String: Any] = ["id": id, "hatId": "work", "day": formatter.string(from: date),
                                                   "hours": 1, "order": 0]
            let task: [String: Any] = ["id": "task-\(index)", "allocationId": id,
                                             "text": index == 0 ? "Send the recap" : "Outline tomorrow",
                                             "done": index == 0]
            let saved = weeks[week]
            let slots = (saved?["allocations"] as? [[String: Any]] ?? []) + [allocation]
            let boxes = saved?["boxes"] as? [[String: Any]]
            var tasks = (boxes?.first?["tasks"] as? [[String: Any]] ?? []) + [task]
            if includesCalendarImports && index == 0 {
                tasks.append(["id": "calendar-today", "allocationId": id, "text": "Design review", "done": true])
                tasks.append(["id": "calendar-unplaced", "text": "Review materials", "done": false])
            }
            let box: [String: Any] = ["hatId": "work", "hours": 4, "tasks": tasks]
            weeks[week] = ["boxes": [box], "allocations": slots, "life": ["version": 1, "capacityHours": 12]]
        }
        var plan: [String: Any] = ["currentWeek": firstWeek, "weeks": weeks, "hats": [
            ["id": "work", "name": "Work", "defaultHours": 4, "color": "#34C759", "category": "work"]
        ]]
        if includesCalendarImports {
            let generation = UUID().uuidString.lowercased()
            let receipts = ["calendar-today", "calendar-unplaced"].map { effect in
                ["id": UUID().uuidString.lowercased(), "generation": generation,
                 "digest": String(repeating: "a", count: 64), "effectId": effect]
            }
            plan["capture"] = ["version": 1, "generation": generation, "receipts": receipts, "actualTime": []]
        }
        let fixture = try JSONSerialization.data(withJSONObject: plan)
        // An unseen release tests that a cold-start reminder takes precedence over automatic release notes.
        app.launchArguments = ["-native.whatsNew.lastSeenRelease", "unseen-ritual-fixture",
                               "-native.reminder.enabled", "NO"]
        app.launchEnvironment = ["SPREAD_RITUAL_AUDIT_FIXTURE": String(decoding: fixture, as: UTF8.self),
                                 "SPREAD_AUDIT_DAILY_RITUAL": ritual]
        app.launch()
    }

    func testAuditPlannerScreens() {
        startLife()
        let week = app.buttons["life-nav-week"]
        waitUntilHittable(week)
        week.tap()
        let planner = app.buttons["life-plan-ahead-open"]
        waitUntilHittable(planner)
        capture("audit-week")
        planner.tap()
        XCTAssertTrue(app.navigationBars["Planner"].waitForExistence(timeout: 10))
        capture("audit-planner")
    }

    func testAuditWeekReview() {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        let review = app.buttons["more-week-in-review"]
        waitUntilHittable(review)
        capture("audit-more")
        review.tap()

        let playback = app.buttons["week-review-playback"]
        waitUntilHittable(playback)
        if playback.label == "Pause stories" { playback.tap() }
        XCTAssertEqual(playback.label, "Play stories")
        let heading = app.staticTexts["week-review-story-heading"]
        let next = app.buttons["week-review-continue"]
        let scenes = [
            ("A week of your life.", "week-in-review"),
            ("You made room for", "week-review-hours"),
            ("Work", "week-review-work"),
            ("Home", "week-review-home"),
            ("Health", "week-review-health"),
            ("You followed through.", "week-review-tasks"),
            ("You made the most room for Work.", "week-review-highlight")
        ]
        for (index, scene) in scenes.enumerated() {
            if index > 0 {
                waitUntilHittable(next)
                next.tap()
            }
            let expected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@", scene.0), object: heading
            )
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed)
            if index < scenes.count - 1 { XCTAssertEqual(playback.label, "Play stories") }
            capture("audit-" + scene.1)
        }
        let handoff = app.buttons["week-review-plan-next"]
        waitUntilHittable(handoff)
        handoff.tap()
        XCTAssertTrue(app.navigationBars["Week Ahead"].waitForExistence(timeout: 10))
    }

    func testAuditWeekAhead() {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        let ahead = app.buttons["more-week-ahead"]
        waitUntilHittable(ahead)
        ahead.tap()
        XCTAssertTrue(app.navigationBars["Week Ahead"].waitForExistence(timeout: 10))
        let choose = app.buttons["week-ahead-plan-selected"]
        waitUntilHittable(choose)
        capture("audit-week-ahead")
        choose.tap()
        let advance = app.buttons["week-ahead-next"]
        let location = app.staticTexts["week-ahead-question"]
        XCTAssertTrue(location.waitForExistence(timeout: 8))
        waitUntilHittable(advance)
        XCTAssertEqual(advance.label, "Keep 8 hours")
        capture("audit-week-ahead-hours")
        advance.tap()
        let place = app.buttons["week-ahead-place-hour"]
        XCTAssertTrue(place.waitForExistence(timeout: 8))
        XCTAssertEqual(advance.label, "Keep current days")
        capture("audit-week-ahead-days")
        advance.tap()

        let field = app.textFields["week-ahead-task-name"]
        waitUntilHittable(field)
        capture("audit-week-ahead-tasks")
        field.tap()
        field.typeText("Draft the weekly outline\n")
        let added = app.staticTexts["Draft the weekly outline"]
        XCTAssertTrue(added.waitForExistence(timeout: 12))
        waitUntilHittable(advance)
        advance.tap()
        waitUntilHittable(advance)
        XCTAssertEqual(advance.label, "Keep 4 hours")
        capture("audit-week-ahead-next-area")
        let skip = app.buttons["week-ahead-skip-area"]
        waitUntilHittable(skip)
        skip.tap()
        waitUntilHittable(advance)
        XCTAssertEqual(advance.label, "Keep 3 hours")
        capture("audit-week-ahead-after-skip")
        for _ in 0..<3 {
            waitUntilHittable(advance)
            advance.tap()
        }
        let finish = app.buttons["week-ahead-finish"]
        waitUntilHittable(finish)
        XCTAssertEqual(location.label, "You made room for your week.")
        capture("audit-week-ahead-complete")
        finish.tap()
    }

    func testAuditJourney() {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        let journey = app.buttons["more-your-journey"]
        waitUntilHittable(journey)
        journey.tap()
        XCTAssertTrue(app.navigationBars["Your Journey"].waitForExistence(timeout: 10))
        for (id, value) in [("journey-hours", "21"), ("journey-tasks", "6"), ("journey-weeks", "3")] {
            let metric = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(metric.waitForExistence(timeout: 8))
            XCTAssertTrue(metric.label.contains(value), "Unexpected value for \(id): \(metric.label)")
        }
        capture("audit-your-journey")
        let contributions = app.staticTexts["By Life area"]
        for _ in 0..<4 where !contributions.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(contributions.isHittable)
        capture("audit-your-journey-contributions")
        let history = app.staticTexts["Week by week"]
        for _ in 0..<8 where !history.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(history.isHittable)
        capture("audit-your-journey-history")
    }

    func testAuditRitualValidationError() {
        startLife(ritualFixture: true, withCapacity: false)
        app.buttons["life-more"].tap()
        let ahead = app.buttons["more-week-ahead"]
        waitUntilHittable(ahead)
        ahead.tap()
        let choose = app.buttons["week-ahead-plan-selected"]
        waitUntilHittable(choose)
        choose.tap()
        let capacity = app.textFields["week-ahead-capacity"]
        waitUntilHittable(capacity)
        capacity.tap()
        capacity.typeText("999")
        let save = app.buttons["week-ahead-save-capacity"]
        waitUntilHittable(save)
        save.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "week-ahead-error").firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(capacity.value as? String, "999")
        capture("audit-week-ahead-error")
    }

    private func ritualData(withCapacity: Bool, withNotes: Bool = false) -> String {
        let weeks = [
            ("2026-11-02", 4, 1, 1, 0),
            ("2026-11-09", 5, 2, 1, 1),
            ("2026-11-16", 6, 3, 2, 1)
        ]
        let hats: [[String: Any]] = [
            ["id": "work", "name": "Work", "defaultHours": 8, "color": "#34C759", "category": "work"],
            ["id": "home", "name": "Home", "defaultHours": 4, "color": "#FF9500", "category": "home"],
            ["id": "health", "name": "Health", "defaultHours": 3, "color": "#30B0C7", "category": "health"]
        ]
        let saved: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: weeks.map {
            (date, workHours, homeHours, workDone, homeDone) in
            let boxes: [[String: Any]] = [
                ["hatId": "work", "hours": 8, "tasks": (0..<workDone).map { index in
                    var task: [String: Any] = [
                        "id": "work-\(date)-\(index)", "text": ["Share the proposal", "Send the recap"][index], "done": true
                    ]
                    if withNotes && index == 0 {
                        task["content"] = ["blocks": [["id": "v2-audit-note", "type": "notes", "text": "Send the draft before the review."]]]
                    }
                    return task
                }],
                ["hatId": "home", "hours": 4, "tasks": (0..<homeDone).map { _ in
                    ["id": "home-\(date)", "text": "Plan Sunday dinner", "done": true]
                }],
                ["hatId": "health", "hours": 3, "tasks": []]
            ]
            let allocations: [[String: Any]] = [
                ["id": "work-slot-\(date)", "hatId": "work", "day": date, "hours": workHours, "order": 0],
                ["id": "home-slot-\(date)", "hatId": "home", "day": date, "hours": homeHours, "order": 1]
            ]
            let life = withCapacity ? ["version": 1, "capacityHours": 20] : ["version": 1]
            return (date, ["boxes": boxes, "allocations": allocations, "life": life])
        })
        let data: [String: Any] = ["currentWeek": "2026-11-16", "hats": hats, "weeks": saved]
        do {
            let json = try JSONSerialization.data(withJSONObject: data, options: .sortedKeys)
            return String(decoding: json, as: UTF8.self)
        } catch {
            XCTFail("Could not serialize the ritual fixture: \(error)")
            return "{}"
        }
    }

    func testAuditQuickStart() {
        startLife()
        let addLife = app.buttons["life-new-area"]
        let window = app.windows.firstMatch
        // A button behind the floating dock can still report isHittable.
        // Scroll down the middle of Life and clear the dock before tapping.
        let dockTop = window.frame.maxY - 116
        for _ in 0..<4 {
            if addLife.isHittable && addLife.frame.maxY < dockTop { break }
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.77))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.44)))
        }
        XCTAssertTrue(addLife.isHittable && addLife.frame.midY < dockTop, "Add Life is behind the dock")
        capture("audit-add-life-entry")
        addLife.tap()
        XCTAssertTrue(app.navigationBars["Add Life"].waitForExistence(timeout: 10))
        capture("audit-add-life-quick-start")
        for category in ["work", "home", "family", "health", "personal"] {
            let preset = app.buttons["quick-life-" + category]
            waitUntilHittable(preset)
            XCTAssertEqual(preset.label, category.capitalized)
            preset.tap()
            XCTAssertTrue(preset.isSelected)
            XCTAssertFalse(preset.isEnabled)
        }
        capture("audit-add-life-five-drafts")
    }

    func testAuditCardIntention() {
        startLife()
        let card = app.descendants(matching: .any).matching(identifier: "life-card-health").firstMatch
        waitUntilHittable(card)
        XCTAssertFalse(app.buttons["life-card-setup-health"].exists)
        capture("audit-life-card-collapsed")
        card.tap()
        let details = app.buttons["life-details-button"]
        for _ in 0..<4 where !details.isHittable { app.swipeUp() }
        waitUntilHittable(details)
        capture("audit-life-card-focused")
        details.tap()
        let editor = app.navigationBars["Details"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let intention = app.descendants(matching: .any).matching(identifier: "role-intention-field").firstMatch
        waitUntilHittable(intention)
        capture("audit-life-intention-editor")
        intention.tap()
        intention.typeText("Take a walk before the day gets busy.")
        editor.buttons["Save"].tap()
        waitUntilHittable(card)
        XCTAssertTrue(card.label.contains("Take a walk before the day gets busy."))
        XCTAssertFalse(app.buttons["Edit intention"].exists)
        capture("audit-life-card-intention")
    }

    func testWhatsNewAppearsOnUpdateAndCanBeReopenedFromMore() {
        startLife(showWhatsNew: true)
        let done = app.buttons["whats-new-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20),
                      "An unseen update should explain what changed")
        XCTAssertTrue(app.staticTexts["A clearer way to plan your week"].exists)
        capture("whats-new-first-launch")
        done.tap()
        let more = app.buttons["life-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        more.tap()
        let notes = app.buttons["more-whats-new"]
        XCTAssertTrue(notes.waitForExistence(timeout: 10))
        notes.tap()
        XCTAssertTrue(app.staticTexts["A clearer way to plan your week"].waitForExistence(timeout: 10))
        capture("whats-new-from-more")
    }

    func testLifeStorageBudgetSummaryShowsHoursAndOpensAllocator() {
        startLife()
        let toggle = app.buttons["life-budget-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        capture("life-storage-weekly-time-budget")
        toggle.tap()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-budget-editor").firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["life-budget-capacity-value"].exists)
        XCTAssertFalse(app.buttons["life-budget-save-capacity"].exists,
                       "Direct entry actions should stay out of the way until requested")
        app.buttons["life-budget-capacity-value"].tap()
        XCTAssertTrue(app.textFields["life-budget-capacity-input"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["life-budget-save-capacity"].exists)
        app.buttons["life-budget-done"].tap()
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: "life-budget-editor").firstMatch.exists)
    }
    func testLifeWeeklyTimeIsFullWidthWithoutRedundantLifeHeading() {
        startLife()
        let summary = app.descendants(matching: .any)
            .matching(identifier: "life-weekly-time-summary").firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["life-page-title"].exists,
                       "The Life heading must not squeeze the Weekly Time strip")
        let window = app.windows.firstMatch.frame
        let expectedMinWidth = window.width <= 700 ? window.width - 48 : 640
        XCTAssertGreaterThanOrEqual(summary.frame.width, expectedMinWidth)
        XCTAssertLessThanOrEqual(summary.frame.width, window.width)
        capture("life-full-width-weekly-time")
    }
    func testHourAndCalendarValuesShareArrowControl() {
        startLife()
        app.buttons["life-budget-toggle"].tap()
        XCTAssertTrue(app.buttons["life-budget-capacity-value"].waitForExistence(timeout: 10))
        // Both hour controllers reuse the same compact navigation shape.
        let role = app.descendants(matching: .any)
            .matching(identifier: "life-budget-role-controls").firstMatch
        XCTAssertTrue(role.waitForExistence(timeout: 10) || app.staticTexts["Choose a Life area to adjust"].exists)
        let week = app.descendants(matching: .any)
            .matching(identifier: "calendar-week-navigator").firstMatch
        XCTAssertTrue(week.exists)
        capture("life-shared-arrow-controls")
    }

    func testInlineBudgetAndTaskPriorityAreAccessible() {
        startLife()
        let bar = app.descendants(matching: .any)
            .matching(identifier: "life-budget-segments").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["life-budget-toggle"].exists)
        app.buttons["life-budget-toggle"].tap()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-budget-editor").firstMatch.waitForExistence(timeout: 20))
        capture("life-expanded-weekly-hours")
    }
    func testFirstWeekReplayCanBeClosed() {
        startLife(ritualFixture: true)
        app.buttons["life-more"].tap()
        let replay = app.buttons["more-first-week-guide"]
        revealFirstWeekControl(replay)
        replay.tap()
        let close = app.buttons["life-first-week-close"]
        waitUntilHittable(close)
        assertPlannerIsOutsideFirstWeek()
        close.tap()
        waitUntilHittable(app.buttons["life-more"])
    }

    private func assertGuideInstruction(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let instruction = app.staticTexts.matching(identifier: "life-first-week-instruction")
            .matching(NSPredicate(format: "label == %@", message)).firstMatch
        XCTAssertTrue(instruction.waitForExistence(timeout: 12), message, file: file, line: line)
    }

    func testFirstWeekGuideBuildsARealPlan() {
        let seededAreas = ##"{"currentWeek":"2026-11-16","hats":[{"id":"work","name":"Work","color":"#30B0C7","defaultHours":1,"category":"work"}],"weeks":{"2026-11-16":{"boxes":[{"hatId":"work","hours":1,"tasks":[]}],"allocations":[]}}}"##
        launchEmptyFirstWeek(forceWelcome: true, initialPlan: seededAreas)
        assertFirstWeekPrompt("Let’s plan your week")
        assertRequiredFirstWeek()
        capture("audit-first-week-welcome")
        app.buttons["life-first-week-action"].tap()
        assertFirstWeekPrompt("Pick one part of your life")
        let addLifeAction = app.buttons["life-first-week-action"]
        addLifeAction.tap()
        let addLifeSheet = app.navigationBars["Add Life"]
        XCTAssertTrue(addLifeSheet.waitForExistence(timeout: 10))
        assertPlannerIsOutsideFirstWeek()
        assertGuideInstruction("Tap Home to try it, or pick your own.")
        XCTAssertFalse(app.buttons["add-another-spread"].exists)
        let start = addLifeSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.67))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(addLifeSheet.exists, "Dragging down must keep Add Life on screen.")
        assertPlannerIsOutsideFirstWeek()
        capture("audit-first-week-add-life-after-drag")
        app.buttons["add-life-cancel"].tap()
        XCTAssertTrue(addLifeSheet.waitForNonExistence(timeout: 10))
        assertFirstWeekPrompt("Pick one part of your life")
        waitUntilHittable(addLifeAction)
        addLifeAction.tap()
        let home = app.buttons["quick-life-home"]
        waitUntilHittable(home)
        app.buttons["quick-life-family"].tap()
        home.tap()
        XCTAssertEqual(app.textFields.matching(identifier: "role-name-field").count, 1)
        assertGuideInstruction("Tap Save Life areas to continue.")
        let saveLife = app.buttons["save-spreads"]
        revealFirstWeekControl(saveLife)
        capture("audit-first-week-spotlight-save-life")
        saveLife.tap()
        assertFirstWeekPrompt("Choose your weekly hours")
        app.buttons["life-first-week-story-back"].tap()
        assertFirstWeekPrompt("Pick one part of your life")
        app.buttons["life-first-week-story-next"].tap()
        assertFirstWeekPrompt("Choose your weekly hours")

        app.buttons["life-first-week-action"].tap()
        let capacity = app.buttons["life-budget-capacity-value"]
        waitUntilHittable(capacity)
        assertPlannerIsOutsideFirstWeek()
        assertGuideInstruction("Tap the number or Set hours.")
        XCTAssertFalse(app.buttons["life-budget-done"].isEnabled)
        capture("audit-first-week-weekly-hours")
        capacity.tap()
        assertGuideInstruction("Use these hours or type your own. Then tap Set.")
        let hours = app.textFields["life-budget-capacity-input"]
        waitUntilHittable(hours)
        XCTAssertEqual(hours.value as? String, "3")
        app.buttons["life-budget-save-capacity"].tap()
        assertGuideInstruction("Tap Done to continue.")
        tapReadyGuideDone(app.buttons["life-budget-done"])
        assertFirstWeekPrompt("Pick a day")
        let next = app.buttons["life-first-week-action"]
        waitUntilHittable(next)
        next.tap()
        assertGuideInstruction("Tap Plan days on your card.")
        assertPlannerIsOutsideFirstWeek()
        capture("audit-first-week-card-plan-days")
        let planDays = app.buttons["life-place-hours"]
        revealFirstWeekControl(planDays)
        planDays.tap()
        let placeHours = app.navigationBars["Place hours"]
        XCTAssertTrue(placeHours.waitForExistence(timeout: 10))
        assertPlannerIsOutsideFirstWeek()
        assertGuideInstruction("Tap + beside the day you want. Each tap adds 30 minutes.")
        XCTAssertFalse(app.buttons["life-reserve-done"].isEnabled)
        capture("audit-first-week-place-hours")
        let increase = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Increase Home on ")).firstMatch
        waitUntilHittable(increase)
        increase.tap()
        assertGuideInstruction("Tap Done to continue.")
        tapReadyGuideDone(app.buttons["life-reserve-done"])

        assertFirstWeekPrompt("Add one thing to do")
        waitUntilHittable(next)
        next.tap()
        assertGuideInstruction("Tap Tasks on your card.")
        app.buttons["life-tasks-button"].tap()
        assertGuideInstruction("Tap Add a task.")
        let addTask = app.buttons["Add a task"]
        revealFirstWeekControl(addTask)
        addTask.tap()
        assertPlannerIsOutsideFirstWeek()
        assertGuideInstruction("Type one thing to do, like “Water the plant.”")
        capture("audit-first-week-add-task")
        let taskName = app.textFields["life-add-task-name"]
        waitUntilHittable(taskName)
        taskName.tap()
        taskName.typeText("Make dinner")
        assertGuideInstruction("Tap Add task to save it.")
        app.buttons["Add task"].tap()
        assertGuideInstruction("Tap your task to see its details.")
        capture("audit-first-week-card-saved-task")
        let savedTask = app.buttons["first-week-open-saved-task"]
        revealFirstWeekControl(savedTask)
        savedTask.tap()
        assertGuideInstruction("Here are your task details. Tap Done to finish.")
        let taskEditor = app.descendants(matching: .any)["task-editor"].firstMatch
        XCTAssertTrue(taskEditor.waitForExistence(timeout: 10))
        XCTAssertEqual(taskEditor.value as? String, "Make dinner")
        capture("audit-first-week-card-task-details")
        app.buttons["task-sheet-done"].tap()
        assertFirstWeekPrompt("Get a reminder to check in")
        XCTAssertEqual(next.label, "Enable reminders")
        capture("audit-first-week-reminder-offer")
        let later = app.buttons["life-first-week-reminders-skip"]
        waitUntilHittable(later)
        later.tap()
        assertFirstWeekPrompt("Your first plan is ready")
        assertRequiredFirstWeek()
        waitUntilHittable(next)
        next.tap()
        XCTAssertTrue(app.staticTexts["Your week"].waitForExistence(timeout: 15))
        XCTAssertEqual(openDailyReminderToggle().value as? String, "0")
        app.terminate()
        launchEmptyFirstWeek(forceWelcome: false)
        XCTAssertFalse(app.buttons["life-first-week-action"].exists)
    }

    // The hosted first-week lane starts with a fresh simulator and an undetermined iOS permission.
    func testFirstWeekReminderRequestsPermissionAndEnablesDailyRituals() {
        startLife(ritualFixture: true, resetFirstWeekGuide: true)
        app.buttons["life-more"].tap()
        let guide = app.buttons["more-first-week-guide"]
        let visibleArea = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 44)
        for _ in 0..<5 where !guide.exists || !visibleArea.contains(guide.frame) { app.swipeUp() }
        XCTAssertTrue(guide.exists && visibleArea.contains(guide.frame))
        guide.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertFirstWeekPrompt("Get a reminder to check in")

        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
        XCTAssertFalse(allow.exists, "iOS should ask only after the user chooses Enable reminders.")
        let next = app.buttons["life-first-week-action"]
        waitUntilHittable(next)
        next.tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 12), "The iOS notification permission alert did not appear.")
        capture("audit-first-week-notification-permission", screenshot: XCUIScreen.main.screenshot())
        allow.tap()

        assertFirstWeekPrompt("Your first plan is ready")
        waitUntilHittable(next)
        next.tap()
        XCTAssertEqual(openDailyReminderToggle().value as? String, "1")
    }

    private func openDailyReminderToggle() -> XCUIElement {
        let more = app.buttons["life-more"]
        waitUntilHittable(more)
        more.tap()
        let reminders = app.buttons["spread-reminder-settings"]
        revealFirstWeekControl(reminders)
        reminders.tap()
        let toggle = app.switches["daily-reminder-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        return toggle
    }

    func testFirstWeekFailedSaveLeavesDraftAndStepAvailable() {
        let name = "Home"
        launchEmptyFirstWeek(forceWelcome: true, failedSave: name)
        assertFirstWeekPrompt("Let’s plan your week")
        app.buttons["life-first-week-action"].tap()
        assertFirstWeekPrompt("Pick one part of your life")
        app.buttons["life-first-week-action"].tap()
        let preset = app.buttons["quick-life-home"]
        waitUntilHittable(preset)
        preset.tap()
        let field = app.textFields["role-name-field"].firstMatch
        let save = app.buttons["save-spreads"]
        revealFirstWeekControl(save)
        save.tap()
        XCTAssertTrue(app.staticTexts["add-life-error"].waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, name)
        XCTAssertEqual(save.label, "Retry saving")
        save.tap()
        assertFirstWeekPrompt("Choose your weekly hours")
        app.buttons["life-first-week-action"].tap()
        waitUntilHittable(app.buttons["life-budget-done"])
        let matchingAreas = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ","))
        XCTAssertEqual(matchingAreas.count, 1)
        assertPlannerIsOutsideFirstWeek()
    }

    func testFirstWeekResumesAtHoursAfterAnAreaWasSaved() {
        launchEmptyFirstWeek(forceWelcome: true)
        app.buttons["life-first-week-action"].tap()
        assertFirstWeekPrompt("Pick one part of your life")
        app.buttons["life-first-week-action"].tap()
        let home = app.buttons["quick-life-home"]
        waitUntilHittable(home)
        home.tap()
        let save = app.buttons["save-spreads"]
        revealFirstWeekControl(save)
        save.tap()
        assertFirstWeekPrompt("Choose your weekly hours")
        app.terminate()

        // The simulator's isolated WebKit store is seeded with the saved area on relaunch.
        let savedArea = ##"{"currentWeek":"2026-11-16","hats":[{"id":"home","name":"Home","color":"#30B0C7","defaultHours":0,"category":"home"}],"weeks":{"2026-11-16":{"boxes":[{"hatId":"home","hours":0,"tasks":[]}],"allocations":[]}}}"##
        launchEmptyFirstWeek(forceWelcome: false, savedArea: savedArea)
        assertFirstWeekPrompt("Choose your weekly hours")
        assertRequiredFirstWeek()
        capture("first-week-resumed-after-area")
    }

    private func launchEmptyFirstWeek(forceWelcome: Bool, failedSave: String? = nil, savedArea: String? = nil,
                                      initialPlan: String? = nil, largestText: Bool = false) {
        app.launchArguments = ["-SpreadPauseReviewForAudit"]
        if forceWelcome { app.launchArguments += ["-SpreadResetFirstWeekGuide"] }
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if let failedSave { app.launchArguments += ["-SpreadFailSaveMarker", failedSave] }
        app.launchEnvironment = ["SPREAD_FIRST_WEEK_AUDIT": "1", "SPREAD_RITUAL_AUDIT_FIXTURE": savedArea ?? initialPlan ??
            #"{"currentWeek":"2026-11-16","hats":[],"weeks":{"2026-11-16":{"boxes":[],"allocations":[]}}}"#]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "life-root")
            .firstMatch.waitForExistence(timeout: 90), "The native Life planner did not load")
        let notes = app.buttons["whats-new-done"]
        if forceWelcome || savedArea != nil {
            let action = app.buttons["life-first-week-action"]
            XCTAssertTrue(action.waitForExistence(timeout: 30))
            waitUntilHittable(action)
            XCTAssertFalse(notes.exists, "What's New must not cover the first-week guide.")
        } else {
            if notes.waitForExistence(timeout: 6) { notes.tap() }
            waitUntilHittable(app.buttons["life-more"])
        }
    }

    private func assertFirstWeekPrompt(_ text: String) {
        XCTAssertTrue(app.staticTexts.matching(identifier: "life-first-week-title")
            .matching(NSPredicate(format: "label == %@", text)).firstMatch.waitForExistence(timeout: 15),
            "Expected first-week prompt: \(text)")
        assertPlannerIsOutsideFirstWeek()
    }

    private func assertRequiredFirstWeek(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.buttons["Skip"].exists, "First-run onboarding requires completion.", file: file, line: line)
        XCTAssertFalse(app.buttons["life-first-week-close"].exists, "Close is available on replay.", file: file, line: line)
        assertPlannerIsOutsideFirstWeek(file: file, line: line)
    }

    private func tapReadyGuideDone(_ done: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            done.exists && done.isHittable && done.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
        done.tap()
    }

    private func assertPlannerIsOutsideFirstWeek(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.buttons["life-more"].exists, "The planner header must be absent during the guide.", file: file, line: line)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "life-page").firstMatch.exists,
                       "The Life page must be absent during the guide.", file: file, line: line)
    }

    private func revealFirstWeekControl(_ control: XCUIElement) {
        for _ in 0..<5 where !control.isHittable { app.swipeUp() }
        waitUntilHittable(control)
    }

    func testLifeWalletSettlesAcrossRepeatedFocusAndClose() {
        startLife(ritualFixture: true)
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'life-card-'")).firstMatch
        waitUntilHittable(card)
        let area = card.identifier
        let target = app.descendants(matching: .any).matching(identifier: area).firstMatch
        for index in 0..<100 {
            waitUntilHittable(target)
            target.tap()
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Focused'"), object: target)
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed, "Focus cycle \(index + 1)")
            waitUntilHittable(target)
            target.tap()
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Closed'"), object: target)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 4), .completed, "Close cycle \(index + 1)")
        }
        capture("life-wallet-after-100-cycles")
    }

    func testFocusedLifeDetailsAndTasksAreContextual() {
        startLife()
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'life-card-'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["life-edit"].exists)
        XCTAssertFalse(app.buttons["life-details-button"].exists)
        XCTAssertFalse(app.buttons["life-tasks-button"].exists)

        // Long-press does not enter a hidden edit mode.
        let strip = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        strip.press(forDuration: 0.7)
        XCTAssertFalse(app.buttons["life-details-button"].exists)
        strip.tap()

        let details = app.buttons["life-details-button"]
        let tasks = app.buttons["life-tasks-button"]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertTrue(tasks.waitForExistence(timeout: 10))
        let notebook = app.descendants(matching: .any).matching(identifier: "life-task-notebook").firstMatch
        XCTAssertFalse(notebook.exists, "Task notebook starts closed until Tasks is selected")
        tasks.tap()
        XCTAssertTrue(notebook.waitForExistence(timeout: 10))
        XCTAssertEqual(tasks.value as? String, "Open")
        capture("life-focused-tasks-notebook")
        tasks.tap()
        XCTAssertFalse(notebook.exists)

        details.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "life-area-name").firstMatch.exists)
        XCTAssertTrue(app.buttons["life-manage-delete"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(details.waitForExistence(timeout: 10), "Dismissing Details must preserve card focus")
        capture("life-focused-contextual-details")

        // A second card tap returns to the stack, hiding both actions.
        card.tap()
        XCTAssertFalse(details.exists)
        XCTAssertFalse(tasks.exists)
    }

    func testFocusedLifeActionsFollowTheSelectedRole() {
        startLife(ritualFixture: true)
        let actions = app.buttons["life-tasks-button"]
        let planDays = app.buttons["life-place-hours"]

        for role in ["work", "home", "health"] {
            let card = app.descendants(matching: .any).matching(identifier: "life-card-" + role).firstMatch
            waitUntilHittable(card)
            let strip = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
            strip.tap()
            XCTAssertTrue(planDays.waitForExistence(timeout: 10))
            XCTAssertEqual(actions.value as? String, "Closed")
            XCTAssertTrue(card.label.contains(role.capitalized))
            capture("audit-life-palette-" + role)

            strip.tap()
            XCTAssertFalse(planDays.exists)
            XCTAssertFalse(actions.exists)
        }
    }

    func testLifeDeleteThroughDetailsRestoresExactAreaWithUndo() {
        startLife()
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'life-card-'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        let id = String(card.identifier.dropFirst("life-card-".count))
        let exact = app.descendants(matching: .any).matching(identifier: "life-card-" + id).firstMatch

        card.swipeLeft()
        XCTAssertTrue(exact.exists, "Browsing gestures must not delete a Life area")
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'life-reveal-manage-'")).firstMatch.exists)
        if !app.buttons["life-details-button"].exists {
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(app.buttons["life-details-button"].waitForExistence(timeout: 10))
        app.buttons["life-details-button"].tap()
        let delete = app.buttons["life-manage-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        delete.tap()

        let disappeared = NSPredicate(format: "exists == false")
        expectation(for: disappeared, evaluatedWith: exact)
        waitForExpectations(timeout: 12)
        let undo = app.buttons["life-undo"]
        if !undo.isHittable {
            let opener = app.buttons["life-navigation"]
            if opener.exists { opener.tap() }
        }
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "Delete must preserve the planner's Undo path")
        undo.tap()
        XCTAssertTrue(exact.waitForExistence(timeout: 15), "Undo must restore the exact Life area")
        capture("life-deleted-from-details-and-restored")
        let close = app.buttons["life-navigation-close"]
        if close.exists && close.isHittable { close.tap() }

        navigate("week")
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-week-page").firstMatch.waitForExistence(timeout: 10))
    }

    func testLifeWeekToggleAndCalendarNavigatorAreReachable() {
        startLife()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-week-toggle").firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["life-nav-life"].exists)
        XCTAssertTrue(app.buttons["life-nav-week"].exists)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-week-navigator").firstMatch.exists)
        navigate("week")
        XCTAssertTrue(app.buttons["life-plan-ahead-open"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.buttons["life-plan-ahead-open"].label, "Planner")
        app.buttons["life-plan-ahead-open"].tap()
        // Plan Ahead opens to the plans list; one-time moves are one tap away.
        XCTAssertTrue(app.buttons["plan-ahead-move-once"].waitForExistence(timeout: 20))
        capture("life-plan-ahead-plans")
        app.buttons["plan-ahead-move-once"].tap()
        XCTAssertTrue(app.buttons["plan-ahead-preview"].waitForExistence(timeout: 20))
        capture("life-plan-ahead-intentional")
    }
    func testLifeWeekAndMoreReachability() {
        startLife()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-page").firstMatch.waitForExistence(timeout: 30))
        navigate("week")
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "life-week-page").firstMatch.waitForExistence(timeout: 20))
        let inbox = app.buttons["life-to-place-inbox"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 20))
        inbox.tap()
        XCTAssertEqual(inbox.value as? String, "Expanded")
        let morph = app.descendants(matching: .any)
            .matching(identifier: "life-week-month-toggle").firstMatch
        XCTAssertTrue(morph.exists)
        morph.tap()
        capture("life-month")
        app.buttons["life-more"].tap()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "more-overview").firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["more-new-spread"].exists)
        XCTAssertFalse(app.buttons["more-review-tasks"].exists)
        XCTAssertFalse(app.buttons["more-rollover"].exists)
        for (id, title) in [("more-week-in-review", "Week in Review"), ("more-week-ahead", "Week Ahead"),
                            ("more-your-journey", "Your Journey")] {
            let entry = app.buttons[id]
            XCTAssertTrue(entry.isHittable)
            entry.tap()
            if id == "more-week-in-review" {
                let close = app.buttons["week-review-close"]
                XCTAssertTrue(close.waitForExistence(timeout: 5))
                close.tap()
            } else {
                let destination = app.navigationBars[title]
                XCTAssertTrue(destination.waitForExistence(timeout: 5))
                destination.buttons["Done"].tap()
            }
        }
        capture("life-more")
    }
    func testWeekReviewHoldResumesAndHandoffNeedsAnExplicitTap() throws {
        startLife()
        app.buttons["life-more"].tap()
        app.buttons["more-week-in-review"].tap()
        let heading = app.staticTexts["week-review-story-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        let playback = app.buttons["week-review-playback"]
        guard playback.label == "Pause stories" else {
            throw XCTSkip("Run with default Dynamic Type, VoiceOver off and Reduce Motion off for autoplay.")
        }

        XCTAssertEqual(heading.label, "A week of your life.")
        let storyEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        storyEdge.press(forDuration: 6.5)
        XCTAssertEqual(heading.label, "A week of your life.", "Holding past the deadline must pause the story.")
        capture("review-opening")
        expectation(for: NSPredicate(format: "label == %@", "You made room for"), evaluatedWith: heading)
        waitForExpectations(timeout: 8)

        playback.tap()
        let next = app.buttons["week-review-continue"]
        let back = app.buttons["week-review-back"]
        let handoff = app.buttons["week-review-plan-next"]
        next.tap()
        let firstArea = heading.label
        XCTAssertFalse(firstArea.isEmpty)
        capture("review-first-life-area")
        back.tap()
        XCTAssertEqual(heading.label, "You made room for")
        next.tap()
        XCTAssertEqual(heading.label, firstArea)
        let deadline = Date().addingTimeInterval(60)
        while next.exists && Date() < deadline { next.tap() }
        XCTAssertTrue(handoff.exists)
        capture("review-highlight")
        XCTAssertFalse(app.navigationBars["Week Ahead"].exists)
        handoff.tap()
        XCTAssertTrue(app.navigationBars["Week Ahead"].waitForExistence(timeout: 10))
        capture("ahead-week-choice")
    }

    func testWeekAheadKeepsExistingPlanAndPersistsAnExplicitTask() {
        startLife()
        app.buttons["life-more"].tap()
        app.buttons["more-week-ahead"].tap()
        app.buttons["week-ahead-plan-selected"].tap()
        let capacity = app.textFields["week-ahead-capacity"]
        if capacity.exists {
            capacity.tap()
            capacity.typeText("168")
            app.buttons["week-ahead-save-capacity"].tap()
        }

        let next = app.buttons["week-ahead-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        let currentBudget = next.label
        XCTAssertTrue(currentBudget.hasPrefix("Keep "))
        capture("ahead-hours")
        next.tap()
        capture("ahead-days")
        app.buttons["Back"].tap()
        XCTAssertEqual(next.label, currentBudget)
        next.tap()
        next.tap()

        let task = app.textFields["week-ahead-task-name"]
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        capture("ahead-tasks")
        let name = "Ritual QA " + String(UUID().uuidString.prefix(8))
        if !task.isHittable { app.scrollViews.firstMatch.swipeUp() }
        task.tap()
        task.typeText(name + "\n")
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10), "The task should appear after an ACK.")

        startLife()
        app.buttons["life-more"].tap()
        app.buttons["more-week-ahead"].tap()
        app.buttons["week-ahead-plan-selected"].tap()
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        XCTAssertEqual(next.label, currentBudget)
        next.tap()
        next.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10), "The task should survive relaunch.")
        let skip = app.buttons["week-ahead-skip-area"]
        let done = app.buttons["week-ahead-finish"]
        let deadline = Date().addingTimeInterval(60)
        while skip.exists && Date() < deadline { skip.tap() }
        XCTAssertTrue(done.exists)
        capture("ahead-finish")
        done.tap()

        app.buttons["more-your-journey"].tap()
        let savedWeeks = app.descendants(matching: .any).matching(identifier: "journey-weeks").firstMatch
        XCTAssertTrue(savedWeeks.waitForExistence(timeout: 10))
        XCTAssertTrue(savedWeeks.label.contains("Saved weeks"))
        capture("journey-totals")
        let history = app.staticTexts["Week by week"]
        for _ in 0..<25 {
            if history.exists && history.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(history.isHittable)
        capture("journey-history")
    }

    func testCapacityUsesRealStoreAndSurvivesRelaunch() {
        startLife()
        let toggle = app.buttons["life-budget-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        toggle.tap()
        let value = app.buttons["life-budget-capacity-value"]
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        value.tap()
        let field = app.textFields["life-budget-capacity-input"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let existing = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count) + "168")
        app.buttons["life-budget-save-capacity"].tap()
        let number = app.descendants(matching: .any)
            .matching(identifier: "life-budget-segments").firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 20))
        capture("life-capacity")
        app.terminate()
        startLife()
        app.buttons["life-budget-toggle"].tap()
        app.buttons["life-budget-capacity-value"].tap()
        let restored = app.textFields["life-budget-capacity-input"]
        XCTAssertTrue(restored.waitForExistence(timeout: 20))
        XCTAssertTrue(((restored.value as? String) ?? "").contains("168"),
                      "Acknowledged capacity should survive process relaunch")
    }
    func testHoldingWeekArrowMovesFasterThanSingleTap() {
        startLife()
        let current = app.buttons["calendar-period-label"]
        let next = app.buttons["Next week"]
        let previous = app.buttons["Previous week"]
        XCTAssertTrue(current.waitForExistence(timeout: 20))
        XCTAssertTrue(next.exists && previous.exists)
        let before = current.label

        next.tap()
        let singleAdvance = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", before), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [singleAdvance], timeout: 20), .completed)
        let once = current.label

        previous.tap()
        let reset = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", before), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 20), .completed)

        next.press(forDuration: 1.7)
        let multipleAdvances = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@ AND label != %@", before, once),
            object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [multipleAdvances], timeout: 20), .completed,
                       "Held right arrow must advance past one week without a fast swipe")
        capture("life-held-calendar-arrow")
    }

    func testNavigationHasNoMetallicCrownOrRedundantPlus() {
        startLife()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "calendar-week-navigator").firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Add task"].exists)
        XCTAssertFalse(app.buttons["Crown position"].exists)
        capture("life-new-calendar-navigation")
    }
}
