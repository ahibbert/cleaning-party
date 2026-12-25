import XCTest

final class TaskGroupUITests: XCTestCase {
    private func show(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }

    func testJoinPartnerTickEndEarlyAndReopenHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-testing-reset", "-ui-testing-group-invite"]
        app.launch()
        let home = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'homeGroup-'")).firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        home.tap()
        let field = app.textFields["groupMemberName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Chris\\n")
        let join = app.buttons["joinGroupParty"]
        show(join, in: app); join.tap()
        let check = app.buttons["completeGroupTask-balcony"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        show(check, in: app); check.tap()
        let end = app.buttons["endGroupParty"]
        show(end, in: app); end.tap()
        app.buttons["End party"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Party history"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Tasks"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Tasks"].tap()
        app.buttons["openTaskGroups"].tap()
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'groupHistory-'")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        show(history, in: app); history.tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Done by Chris'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["endGroupParty"].exists)
        XCTAssertFalse(app.buttons["Back to the party"].exists)
    }

    func testCreateGroupStartCompleteAndArchiveParty() {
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
        app.buttons["newTaskGroup"].tap()
        let groupName = app.textFields["groupName"]
        XCTAssertTrue(groupName.waitForExistence(timeout: 5))
        groupName.tap(); groupName.typeText("UI group\n")
        let floorTask = app.buttons["groupTask-floor-trash"]
        XCTAssertTrue(floorTask.waitForExistence(timeout: 5))
        for _ in 0..<8 where !floorTask.isHittable { app.swipeUp() }
        XCTAssertTrue(floorTask.isHittable); floorTask.tap()
        app.buttons["saveGroup"].tap()

        let start = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "startGroup-")).matching(NSPredicate(format: "label CONTAINS %@", "UI group")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        for _ in 0..<5 where !start.isHittable { app.swipeUp() }
        XCTAssertTrue(start.isHittable); start.tap()
        let complete = app.buttons["completeGroupTask-floor-trash"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        for _ in 0..<5 where !complete.isHittable { app.swipeUp() }
        XCTAssertTrue(complete.isHittable); complete.tap()
        let celebration = app.buttons["Back to the party"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 5)); celebration.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Done by Aydin")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["closeGroupParty"].waitForExistence(timeout: 5)); app.buttons["closeGroupParty"].tap()
        XCTAssertTrue(app.staticTexts["RECENT HISTORY"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI group"].exists)
    }
}
