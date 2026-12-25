import XCTest

/// Muse verification test (22 Dec 2026): start a shared session (party)
/// from the SEEDED "Weekly Refresh" group, tick a seeded task, end early.
final class SeededWeeklyRefreshUITests: XCTestCase {
    private func shot(_ name: String, in app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testStartPartyFromSeededWeeklyRefreshGroup() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-testing-reset"]
        app.launch()

        let tasksTab = app.tabBars.buttons["Tasks"]
        XCTAssertTrue(tasksTab.waitForExistence(timeout: 10))
        tasksTab.tap()
        let openGroups = app.buttons["openTaskGroups"]
        XCTAssertTrue(openGroups.waitForExistence(timeout: 5))
        openGroups.tap()

        let name = app.textFields["groupMemberName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Aydin\n")

        // The seeded Weekly Refresh group must be listed with a start button.
        let start = app.buttons["startGroup-A1759284-E23D-452D-AB4F-738A735FF215"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        for _ in 0..<8 where !start.isHittable { app.swipeUp() }
        XCTAssertTrue(start.isHittable)
        shot("groups-list-with-seeded-weekly-refresh", in: app)
        start.tap()

        // Party screen must snapshot the seeded tasks.
        let balcony = app.buttons["completeGroupTask-balcony"]
        XCTAssertTrue(balcony.waitForExistence(timeout: 5))
        let nappy = app.buttons["completeGroupTask-sadie-nappy-bag"]
        for _ in 0..<8 where !nappy.exists { app.swipeUp() }
        XCTAssertTrue(nappy.exists)
        let daycare = app.buttons["completeGroupTask-sadie-daycare-bag"]
        for _ in 0..<8 where !daycare.exists { app.swipeUp() }
        XCTAssertTrue(daycare.exists)
        shot("weekly-refresh-party-started", in: app)

        // Tick the nappy-bag task; attribution must show.
        for _ in 0..<8 where !nappy.isHittable { app.swipeUp() }
        nappy.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Done by Aydin")).firstMatch.waitForExistence(timeout: 5))

        // End the party early; it must land in history.
        let end = app.buttons["endGroupParty"]
        for _ in 0..<8 where !end.isHittable { app.swipeDown() }
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        end.tap()
        app.buttons["End party"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Party history"].waitForExistence(timeout: 5))
        shot("weekly-refresh-party-in-history", in: app)
    }
}
