import XCTest

final class PartySmokeTests: XCTestCase {
    private func selectTab(_ label: String, in app: XCUIApplication) {
        if app.tabBars.firstMatch.exists {
            let tab = app.tabBars.buttons[label]
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing \(label) tab")
            for _ in 0..<3 {
                if tab.isSelected { break }
                tab.tap()
                let deadline = Date().addingTimeInterval(2)
                while Date() < deadline && !tab.isSelected {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
            }
            XCTAssertTrue(tab.isSelected, "\(label) tab did not become selected")
            return
        }
        // iPad floating tabs expose nested same-label buttons without a TabBar ancestor.
        let exactLabel = NSPredicate(format: "label == %@", label)
        let tab = app.buttons.matching(exactLabel).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing \(label) tab")
        for _ in 0..<3 {
            if tab.isSelected { break }
            tab.tap()
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline && !tab.isSelected {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
        }
        XCTAssertTrue(tab.isSelected, "\(label) tab did not become selected")
    }
    private func closePartyReveal(_ app: XCUIApplication) {
        if app.buttons["closeStickerReveal"].waitForExistence(timeout: 5) { app.buttons["closeStickerReveal"].tap() }
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<18 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable)
    }
    private func openAlbum(_ album: XCUIElement, in app: XCUIApplication) {
        let viewport = app.frame
        // Leave room for native navigation, including iPad's top floating tabs.
        var top = viewport.minY + viewport.height * 0.18
        var bottom = viewport.maxY - viewport.height * 0.12
        if app.navigationBars.firstMatch.exists { top = max(top, app.navigationBars.firstMatch.frame.maxY) }
        if app.tabBars.firstMatch.exists { bottom = min(bottom, app.tabBars.firstMatch.frame.minY) }
        let inset: CGFloat = 12
        var ready = false
        for _ in 0..<18 {
            if album.exists {
                let center = album.frame.midY
                if album.isHittable && center >= top + inset && center <= bottom - inset {
                    ready = true
                    break
                }
                if center < top + inset { app.swipeDown() } else { app.swipeUp() }
            } else { app.swipeUp() }
        }
        XCTAssertTrue(ready, "Album centre must be clear of native navigation before tapping")
        guard ready else { return }
        album.tap()
        XCTAssertTrue(app.buttons["chooseAlbumSet"].waitForExistence(timeout: 5))
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIApplication().screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func positionNewControl(_ element: XCUIElement, in app: XCUIApplication) {
        // New Form journeys may return to a control above the current scroll position.
        for _ in 0..<18 {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.midY < app.frame.minY + app.frame.height * 0.18 { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.exists && element.isHittable)
    }
    // -ui-testing-reset must clear app-owned preference keys as well as the isolated
    // household file. Relaunches without reset intentionally verify persistence.
    private func launchFresh(_ extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-testing-reset"] + extraArguments
        app.launch()
        return app
    }
    private func finishAndReturnHome(_ app: XCUIApplication) {
        let finish = app.buttons["wrapParty"]
        positionNewControl(finish, in: app); finish.tap()
        closePartyReveal(app)
        let home = app.buttons["Back to home →"]
        XCTAssertTrue(home.waitForExistence(timeout: 5)); home.tap()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 5))
    }
    private func startWholeFloorTrash(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 10))
        app.buttons["size-small"].tap()
        positionNewControl(app.buttons["browseTasks"], in: app); app.buttons["browseTasks"].tap()
        let choice = app.buttons["browse-item-floor-trash"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.tap()
        app.buttons["startParty"].tap()
        XCTAssertTrue(app.buttons["completeJob"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["completeJob"].label.contains("whole job"))
    }
    private func completeAndReturnHome(_ app: XCUIApplication) {
        app.buttons["completeJob"].tap(); closePartyReveal(app)
        let home = app.buttons["Back to home →"]
        XCTAssertTrue(home.waitForExistence(timeout: 5)); home.tap()
    }
    private func openHistory(_ app: XCUIApplication) {
        selectTab("Collection", in: app)
        let history = app.buttons["Your party history →"]
        positionNewControl(history, in: app); history.tap()
        XCTAssertTrue(app.navigationBars["Party history"].waitForExistence(timeout: 5))
    }
    private func replaceText(_ field: XCUIElement, with value: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap()
        let previous = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        field.typeText(value)
    }
    private func chooseClock(_ value: String, in app: XCUIApplication) {
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Timer display")).firstMatch
        positionNewControl(picker, in: app); picker.tap()
        let option = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", value)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5)); option.tap()
    }
    func testLaunchStartPauseRelaunchAndEditTask() {
        let app = XCUIApplication(); app.launchArguments = ["-ui-testing", "-ui-testing-reset"]; app.launch()
        selectTab("Home", in: app)
        if app.buttons["wrapParty"].exists { app.buttons["wrapParty"].tap(); app.buttons["Back to home →"].tap() }
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 10))
        capture("Home")
        app.buttons["size-small"].tap(); app.buttons["startParty"].tap()
        XCTAssertTrue(app.buttons["pauseParty"].waitForExistence(timeout: 5)); app.buttons["pauseParty"].tap()
        XCTAssertEqual(app.buttons["pauseParty"].label, "Resume")
        capture("Paused party")
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        XCTAssertTrue(app.buttons["pauseParty"].waitForExistence(timeout: 10)); XCTAssertEqual(app.buttons["pauseParty"].label, "Resume")
        app.buttons["wrapParty"].tap(); closePartyReveal(app); app.buttons["Back to home →"].tap()
        selectTab("Tasks", in: app); app.buttons["addTask"].tap()
        let field = app.textFields["taskName"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("Smoke test tidy")
        app.buttons["saveTask"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Smoke test tidy")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let editing = app.textFields["taskName"]; XCTAssertTrue(editing.waitForExistence(timeout: 5)); editing.tap(); editing.typeText(" updated")
        app.buttons["saveTask"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "updated")).firstMatch.waitForExistence(timeout: 5))
        capture("Task list")
    }
    func testCompletionShowsActualHouseholdAverageOnTaskList() {
        let app = XCUIApplication(); app.launchArguments = ["-ui-testing", "-ui-testing-reset"]; app.launch()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 10))
        app.buttons["size-small"].tap()
        positionNewControl(app.buttons["browseTasks"], in: app); app.buttons["browseTasks"].tap()
        let wholeJob = app.buttons["browse-item-floor-trash"]
        XCTAssertTrue(wholeJob.waitForExistence(timeout: 5)); wholeJob.tap()
        app.buttons["startParty"].tap()
        XCTAssertTrue(app.buttons["completeJob"].waitForExistence(timeout: 5))
        app.buttons["completeJob"].tap()
        closePartyReveal(app)
        XCTAssertTrue(app.buttons["Back to home →"].waitForExistence(timeout: 5)); app.buttons["Back to home →"].tap()
        selectTab("Tasks", in: app)
        let measured = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Household average:")).firstMatch
        XCTAssertTrue(measured.waitForExistence(timeout: 5))
        XCTAssertTrue(measured.label.contains("1 completed"))
        capture("First measured household average")
        selectTab("Collection", in: app)
        reveal(app.buttons["Your party history →"], in: app)
        app.buttons["Your party history →"].tap()
        let undo = app.buttons["undoCompletion"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5)); undo.tap()
        let confirmation = app.buttons["Undo completion"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5)); confirmation.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unfinished contribution")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["undoCompletion"].exists)
        capture("Undone completion keeps time")
    }

    func testQuietTickUndoEnvelopeRevealFavouriteAndRelaunch() {
        let app = XCUIApplication(); app.launchArguments = ["-ui-testing", "-ui-testing-reset"]; app.launch()
        selectTab("Collection", in: app)
        let garden = app.buttons["album-garden-party"]
        openAlbum(garden, in: app)
        app.buttons["chooseAlbumSet"].tap()
        capture("Eight fixed album positions")
        app.buttons["Close"].tap()
        selectTab("Tasks", in: app)
        let tick = app.buttons["quickComplete-floor-trash"]
        reveal(tick, in: app); tick.tap()
        XCTAssertTrue(app.buttons["undoQuickToast"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["revealedStickerTitle"].exists)
        capture("Quiet task completion and Undo")
        app.buttons["undoQuickToast"].tap()
        XCTAssertFalse(app.buttons["undoQuickToast"].exists)
        selectTab("Collection", in: app)
        XCTAssertTrue(app.staticTexts["5 PARTY POINTS"].waitForExistence(timeout: 5))
        for _ in 0..<8 { if app.buttons["openEnvelope"].isHittable { break }; app.swipeDown() }
        app.buttons["openEnvelope"].tap()
        let title = app.staticTexts["revealedStickerTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5)); let earnedTitle = title.label
        capture("Sticker reveal")
        app.buttons["closeStickerReveal"].tap()
        openAlbum(garden, in: app)
        let favourite = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "favourite-garden-party-")).firstMatch
        reveal(favourite, in: app); favourite.tap()
        app.buttons["Close"].tap()
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        selectTab("Collection", in: app)
        XCTAssertTrue(app.staticTexts[earnedTitle].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["openEnvelope"].exists)
        capture("Favourite retained after relaunch")
        reveal(app.buttons["Your party history →"], in: app); app.buttons["Your party history →"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Completion undone · not timed")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "0:00")).firstMatch.exists)
        capture("Untimed history stays untimed after Undo")
    }

    func testReturnedOfflineSupplyKeepsEnvelopeWithoutReveal() {
        let app = XCUIApplication(); app.launchArguments = ["-ui-testing", "-ui-testing-reset"]; app.launch()
        selectTab("Settings", in: app)
        let returning = app.buttons["returnUnusedStickers"]
        reveal(returning, in: app); returning.tap()
        selectTab("Tasks", in: app)
        let tick = app.buttons["quickComplete-floor-trash"]
        reveal(tick, in: app); tick.tap()
        XCTAssertTrue(app.buttons["undoQuickToast"].waitForExistence(timeout: 5))
        selectTab("Collection", in: app)
        let envelope = app.buttons["openEnvelope"]
        XCTAssertTrue(envelope.waitForExistence(timeout: 5)); envelope.tap()
        XCTAssertFalse(app.staticTexts["revealedStickerTitle"].exists)
        XCTAssertTrue(app.staticTexts["Your envelope is saved. Sync your household to download more surprises."].exists)
        capture("Empty downloaded supply preserves envelope")
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        selectTab("Collection", in: app)
        XCTAssertTrue(app.buttons["openEnvelope"].waitForExistence(timeout: 5))
    }

    func testLargeTextAndReducedMotionCollectionJourney() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-testing-reset", "-ui-testing-reduce-motion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch(); selectTab("Tasks", in: app)
        let tick = app.buttons["quickComplete-floor-trash"]
        reveal(tick, in: app); tick.tap()
        XCTAssertTrue(app.buttons["undoQuickToast"].waitForExistence(timeout: 5))
        capture("Large text task tick and confirmation")
        selectTab("Collection", in: app)
        let envelope = app.buttons["openEnvelope"]
        reveal(envelope, in: app); envelope.tap()
        XCTAssertTrue(app.staticTexts["revealedStickerTitle"].waitForExistence(timeout: 5))
        reveal(app.buttons["closeStickerReveal"], in: app)
        capture("Large text reveal with reduced motion")
        app.buttons["closeStickerReveal"].tap()
        let album = app.buttons["album-kitchen-disco"]
        openAlbum(album, in: app)
        let favourite = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "favourite-kitchen-disco-")).firstMatch
        reveal(favourite, in: app)
        capture("Large text fixed album slots")
    }
    func testChooseNextAndBrowseKeepPartyOnHome() {
        let app = XCUIApplication(); app.launchArguments = ["-ui-testing", "-ui-testing-reset"]; app.launch()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 10))
        capture("Home suggestion")
        app.buttons["size-small"].tap()
        let title = app.staticTexts["suggestionTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let first = title.label
        let next = app.buttons["chooseNext"]
        positionNewControl(next, in: app)
        XCTAssertEqual(next.label, "Choose another task")
        XCTAssertGreaterThanOrEqual(next.frame.width, 44)
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)
        next.tap()
        XCTAssertNotEqual(title.label, first)
        XCTAssertTrue(app.buttons["size-small"].isSelected)
        XCTAssertFalse(app.buttons["pauseParty"].exists)
        let previous = title.label
        let browse = app.buttons["browseTasks"]
        positionNewControl(browse, in: app)
        XCTAssertEqual(browse.label, "Choose your own task")
        browse.tap()
        XCTAssertTrue(app.staticTexts["browse-group-high"].waitForExistence(timeout: 5))
        capture("Browse tasks")
        let selectingTrash = previous != "Clear random trash from the floor"
        let choice = app.buttons[selectingTrash ? "browse-item-floor-trash" : "browse-item-kitchen"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.tap()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, selectingTrash ? "Clear random trash from the floor" : "Bring in three dishes.")
        XCTAssertNotEqual(title.label, previous)
        XCTAssertTrue(app.buttons["size-small"].isSelected)
        XCTAssertFalse(app.buttons["pauseParty"].exists)
    }

    func testCollectionSelectorPersistsForNextParty() {
        let app = launchFresh()
        XCTAssertFalse(app.buttons["partyCollectionSet"].exists)
        selectTab("Collection", in: app)
        let selector = app.buttons["partyCollectionSet"]
        positionNewControl(selector, in: app); selector.tap()
        let garden = app.buttons["Garden Party"].firstMatch
        XCTAssertTrue(garden.waitForExistence(timeout: 5)); garden.tap()
        let album = app.buttons["album-garden-party"]
        positionNewControl(album, in: app)
        XCTAssertTrue(album.label.contains("Collecting with your next party"))
        selectTab("Home", in: app)
        XCTAssertFalse(app.buttons["partyCollectionSet"].exists)
        XCTAssertFalse(app.buttons["pauseParty"].exists)
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        selectTab("Collection", in: app)
        positionNewControl(album, in: app)
        XCTAssertTrue(album.label.contains("Collecting with your next party"))
    }

    func testLargeTextSuggestionControlRemainsUsable() {
        let app = launchFresh(["-ui-testing-reduce-motion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let next = app.buttons["chooseNext"]
        positionNewControl(next, in: app)
        let title = app.staticTexts["suggestionTitle"]
        let first = title.label
        XCTAssertGreaterThanOrEqual(next.frame.width, 44)
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)
        next.tap()
        XCTAssertNotEqual(title.label, first)
        XCTAssertFalse(app.buttons["pauseParty"].exists)
        positionNewControl(app.buttons["browseTasks"], in: app)
        XCTAssertEqual(app.buttons["browseTasks"].label, "Choose your own task")
        capture("Large text Home suggestion controls")
    }

    func testSelectedHomeSuggestionRefreshesAfterTaskEdit() {
        let app = launchFresh()
        app.buttons["size-small"].tap()
        positionNewControl(app.buttons["browseTasks"], in: app)
        app.buttons["browseTasks"].tap()
        let floorTrash = app.buttons["browse-item-floor-trash"]
        XCTAssertTrue(floorTrash.waitForExistence(timeout: 5)); floorTrash.tap()
        app.buttons["Close"].tap()
        let suggestion = app.staticTexts["suggestionTitle"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestion.label, "Clear random trash from the floor")

        selectTab("Tasks", in: app)
        let task = app.buttons["task-floor-trash"]
        positionNewControl(task, in: app); task.tap()
        replaceText(app.textFields["taskName"], with: "Refreshable floor tidy")
        let wholeJobEstimate = app.steppers.matching(NSPredicate(format: "label CONTAINS %@", "Whole job")).firstMatch
        XCTAssertTrue(wholeJobEstimate.waitForExistence(timeout: 5))
        let increment = wholeJobEstimate.buttons["Increment"]
        positionNewControl(increment, in: app)
        increment.tap(); increment.tap(); increment.tap()
        app.buttons["saveTask"].tap()
        selectTab("Home", in: app)
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestion.label, "Collect five pieces of rubbish.")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Small piece")).firstMatch.exists)
        XCTAssertTrue(app.buttons["startParty"].isEnabled)
    }

    func testFirstUseLocalStartDefaultsToFiveAndStartsTinyPiece() {
        let app = launchFresh(["-ui-testing-onboarding"])
        let local = app.buttons["start-local"]
        XCTAssertTrue(local.waitForExistence(timeout: 10)); positionNewControl(local, in: app); local.tap()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["size-small"].isSelected)
        XCTAssertTrue(app.segmentedControls.buttons["5 min"].isSelected)
        XCTAssertFalse(app.buttons["pauseParty"].exists)
        positionNewControl(app.buttons["browseTasks"], in: app); app.buttons["browseTasks"].tap()
        let trash = app.buttons["browse-item-floor-trash"]
        XCTAssertTrue(trash.waitForExistence(timeout: 5)); trash.tap()
        let smaller = app.buttons["makeSmaller"]
        positionNewControl(smaller, in: app); smaller.tap()
        XCTAssertTrue(app.buttons["completeJob"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["completeJob"].label.contains("small piece"))
        XCTAssertTrue(app.staticTexts["YOUR CURRENT JOB · SMALL PIECE"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "First:")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Finish line:")).firstMatch.exists)
        capture("Tiny start shows a real first action and finish line")
        finishAndReturnHome(app)
        XCTAssertTrue(app.buttons["size-small"].isSelected)
        XCTAssertTrue(app.segmentedControls.buttons["2 min"].isSelected)
        openHistory(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Small piece")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unfinished contribution")).firstMatch.exists)
        XCTAssertFalse(app.buttons["undoCompletion"].exists)
    }

    func testGuidedSetupPersistsTaskChoiceAndPartyLengthAcrossRelaunch() {
        let app = launchFresh(["-ui-testing-onboarding"])
        let setup = app.buttons["welcome-setup"]
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
        positionNewControl(setup, in: app)
        capture("Illustrated Cleaning Party welcome")
        setup.tap()
        app.buttons["Choose chores and timing"].tap()
        let dining = app.switches["welcome-task-dining-table"]
        positionNewControl(dining, in: app)
        dining.tap()
        XCTAssertEqual(dining.value as? String, "0")
        let next = app.buttons["welcome-task-continue"]
        XCTAssertTrue(next.isHittable)
        next.tap()
        XCTAssertTrue(app.staticTexts["Set your own pace."].waitForExistence(timeout: 5))
        let duration = app.buttons["welcome-duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 5))
        positionNewControl(duration, in: app)
        duration.tap()
        app.buttons["10 min"].tap()
        let quiet = app.switches["welcome-quiet"]
        positionNewControl(quiet, in: app)
        quiet.tap()
        let save = app.buttons["welcome-save"]
        positionNewControl(save, in: app)
        save.tap()
        let finish = app.buttons["welcome-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        capture("Setup complete with a suggested first task")
        positionNewControl(finish, in: app)
        finish.tap()

        app.terminate()
        app.launchArguments = ["-ui-testing", "-ui-testing-onboarding"]
        app.launch()
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 10))
        XCTAssertFalse(setup.exists)
        XCTAssertTrue(app.buttons["size-medium"].isSelected)
        XCTAssertTrue(app.segmentedControls.buttons["10 min"].isSelected)
        selectTab("Tasks", in: app)
        XCTAssertFalse(app.buttons["task-dining-table"].exists)
    }

    func testGuestResetEditStartSkipAndFinishDoesNotCompleteWork() {
        let app = launchFresh()
        let reset = app.buttons["Guests in ten minutes →"]
        positionNewControl(reset, in: app); reset.tap()
        replaceText(app.textFields["Reset name"], with: "A comfortable welcome")
        let save = app.buttons["saveGuestReset"]
        let start = app.buttons["startGuestReset"]
        XCTAssertTrue(app.descendants(matching: .any)["guestResetUnsaved"].waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled)
        XCTAssertFalse(app.buttons["tinyGuestReset"].isEnabled)
        positionNewControl(save, in: app); save.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5)); XCTAssertTrue(start.isEnabled)
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        positionNewControl(app.buttons["Guests in ten minutes →"], in: app); app.buttons["Guests in ten minutes →"].tap()
        let name = app.textFields["Reset name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); XCTAssertEqual(name.value as? String, "A comfortable welcome")
        let startAfterRelaunch = app.buttons["startGuestReset"]
        positionNewControl(startAfterRelaunch, in: app); XCTAssertTrue(startAfterRelaunch.isEnabled); startAfterRelaunch.tap()
        let complete = app.buttons["completeJob"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5)); let first = complete.label
        let skip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Skip ")).firstMatch
        positionNewControl(skip, in: app); skip.tap()
        XCTAssertTrue(complete.waitForExistence(timeout: 5)); XCTAssertNotEqual(complete.label, first)
        capture("Guest reset moves on without completing skipped work")
        finishAndReturnHome(app)
        openHistory(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unfinished contribution")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["undoCompletion"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Completed · not timed")).firstMatch.exists)
    }

    func testActivePartyActionsStayVisibleAndPartyRewardUsesOneScreen() {
        let app = launchFresh()
        app.buttons["startParty"].tap()
        let complete = app.buttons["completeJob"]
        let pause = app.buttons["pauseParty"]
        let finish = app.buttons["wrapParty"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5)); XCTAssertTrue(complete.isHittable)
        XCTAssertTrue(pause.isHittable); XCTAssertTrue(finish.isHittable)
        complete.tap()
        XCTAssertTrue(app.buttons["Back to home →"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["partyStickerReward"].exists || app.staticTexts["A sticker envelope is saved in Collections."].exists)
        XCTAssertFalse(app.buttons["closeStickerReveal"].exists)
    }

    func testEffortFilterEmptyResultHasAnEasyExit() {
        let app = launchFresh(); selectTab("Tasks", in: app)
        app.swipeDown()
        let search = app.searchFields["Find a task"]
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("Order groceries")
        let task = app.buttons["task-groceries"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        let filter = app.switches["taskEffortFilter"]
        positionNewControl(filter, in: app); filter.tap()
        let exit = app.buttons["Show all effort levels"]
        XCTAssertTrue(exit.waitForExistence(timeout: 5)); XCTAssertFalse(task.exists)
        capture("Effort filter offers an easy empty-state exit")
        exit.tap()
        XCTAssertTrue(task.waitForExistence(timeout: 5)); XCTAssertEqual(filter.value as? String, "0")
        XCTAssertFalse(app.buttons["pauseParty"].exists)
    }

    func testQuietClockAndRewardsPersistWithoutLosingAward() {
        let app = launchFresh(); selectTab("Settings", in: app)
        let quiet = app.switches["Quiet reward acknowledgement"]
        positionNewControl(quiet, in: app); XCTAssertEqual(quiet.value as? String, "0")
        XCTAssertEqual(quiet.label, "Quiet reward acknowledgement", "The native switch query must identify the intended setting")
        XCTAssertTrue(quiet.isHittable, "Quiet acknowledgement switch must be hittable before changing it")
        quiet.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let switchDeadline = Date().addingTimeInterval(3)
        while Date() < switchDeadline && (quiet.value as? String) != "1" {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(quiet.value as? String, "1", "Quiet acknowledgement must turn on immediately")
        chooseClock("Quiet clock", in: app)
        selectTab("Home", in: app)
        XCTAssertTrue(app.buttons["startParty"].waitForExistence(timeout: 5)); app.buttons["startParty"].tap()
        let show = app.buttons["Show time"]
        XCTAssertTrue(show.waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["partyTimer"].exists)
        show.tap(); XCTAssertTrue(app.staticTexts["partyTimer"].waitForExistence(timeout: 5))
        app.buttons["Hide time"].tap(); XCTAssertFalse(app.staticTexts["partyTimer"].exists)
        positionNewControl(app.buttons["wrapParty"], in: app); app.buttons["wrapParty"].tap()
        XCTAssertFalse(app.staticTexts["revealedStickerTitle"].exists)
        let home = app.buttons["Back to home →"]
        XCTAssertTrue(home.waitForExistence(timeout: 5)); home.tap()
        selectTab("Collection", in: app)
        XCTAssertTrue(app.staticTexts["1 of 8 collected"].firstMatch.waitForExistence(timeout: 5))
        capture("Quiet contribution retains its sticker")
        app.terminate(); app.launchArguments = ["-ui-testing"]; app.launch()
        selectTab("Settings", in: app); positionNewControl(app.switches["Quiet reward acknowledgement"], in: app)
        XCTAssertEqual(app.switches["Quiet reward acknowledgement"].value as? String, "1")
        selectTab("Home", in: app); app.buttons["startParty"].tap()
        XCTAssertTrue(app.buttons["Show time"].waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["partyTimer"].exists)
        positionNewControl(app.buttons["wrapParty"], in: app); app.buttons["wrapParty"].tap()
        XCTAssertFalse(app.staticTexts["revealedStickerTitle"].exists)
        XCTAssertTrue(home.waitForExistence(timeout: 5)); home.tap()
    }

    func testEstimateExclusionAndUndoKeepCompletionAndRewards() {
        let app = launchFresh(); startWholeFloorTrash(app); completeAndReturnHome(app)
        selectTab("Collection", in: app)
        let points = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " PARTY POINTS")).firstMatch
        XCTAssertTrue(points.waitForExistence(timeout: 5)); let earnedPoints = points.label
        openHistory(app)
        XCTAssertTrue(app.buttons["undoCompletion"].waitForExistence(timeout: 5))
        let exclude = app.buttons["excludeTiming"]
        positionNewControl(exclude, in: app); exclude.tap()
        XCTAssertTrue(app.staticTexts["Excluded from planning averages · completion and time kept"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["undoCompletion"].exists)
        selectTab("Tasks", in: app)
        let row = app.buttons["task-floor-trash"]
        positionNewControl(row, in: app)
        XCTAssertTrue(row.label.contains("Clear random trash from the floor"))
        let tick = app.buttons["quickComplete-floor-trash"]
        XCTAssertTrue(tick.waitForExistence(timeout: 5)); XCTAssertFalse(tick.isEnabled)
        XCTAssertFalse(row.label.contains("Household average:"))
        selectTab("Collection", in: app)
        // This tab retains its history navigation stack.
        let include = app.buttons["undoTimingExclusion"]
        XCTAssertTrue(include.waitForExistence(timeout: 5)); include.tap()
        XCTAssertFalse(app.staticTexts["Excluded from planning averages · completion and time kept"].exists)
        XCTAssertTrue(app.buttons["undoCompletion"].exists)
        selectTab("Tasks", in: app)
        positionNewControl(row, in: app)
        XCTAssertTrue(row.label.contains("Household average:"))
        XCTAssertTrue(row.label.contains("1 completed"))
        selectTab("Collection", in: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(points.waitForExistence(timeout: 5)); XCTAssertEqual(points.label, earnedPoints)
        capture("Estimate policy Undo keeps earned rewards")
    }

    func testExportHelpAndDestructiveCancelStaySafe() {
        let app = launchFresh(); selectTab("Tasks", in: app)
        let tick = app.buttons["quickComplete-floor-trash"]
        positionNewControl(tick, in: app); tick.tap()
        XCTAssertTrue(app.buttons["undoQuickToast"].waitForExistence(timeout: 5))
        selectTab("Settings", in: app)
        let export = app.buttons["export-household"]
        positionNewControl(export, in: app); export.tap()
        let sharing = app.buttons["Save or share household copy"]
        XCTAssertTrue(sharing.waitForExistence(timeout: 5))
        let clearing = app.buttons["Clear this local list and start fresh"]
        positionNewControl(clearing, in: app); clearing.tap()
        let confirmation = app.alerts["Change this household?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        let cancel = confirmation.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        XCTAssertTrue(sharing.exists)
        capture("Export prepared and destructive action cancelled")
        let help = app.buttons["Getting comfortable with Cleaning Party"]
        positionNewControl(help, in: app); help.tap()
        XCTAssertTrue(app.navigationBars["A little help"].waitForExistence(timeout: 5))
        let pauseHelp = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Pause when you take a break.")).firstMatch
        XCTAssertTrue(pauseHelp.waitForExistence(timeout: 5))
        let sharingHelp = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Local use needs no sign-in.")).firstMatch
        positionNewControl(sharingHelp, in: app); XCTAssertTrue(sharingHelp.exists)
        capture("Help explains local use and shared data")
        selectTab("Tasks", in: app)
        let row = app.buttons["task-floor-trash"]
        positionNewControl(row, in: app)
        XCTAssertTrue(row.label.contains("Clear random trash from the floor"))
        XCTAssertTrue(tick.waitForExistence(timeout: 5)); XCTAssertFalse(tick.isEnabled)
        openHistory(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Completed · not timed")).firstMatch.waitForExistence(timeout: 5))
    }

    func testStoreScreenshotJourneyUsesGenericNativeContent() {
        let app = launchFresh()
        let start = app.buttons["startParty"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(start.isHittable)
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists, tabBar.frame.midY > app.frame.midY {
            XCTAssertLessThanOrEqual(start.frame.maxY, tabBar.frame.minY, "The tab bar must leave the main Start button visible on Home")
        }
        XCTAssertTrue(app.buttons["size-small"].isSelected)
        capture("Store-Home")
        startWholeFloorTrash(app)
        capture("Store-ActiveParty")
        completeAndReturnHome(app)
        selectTab("Tasks", in: app)
        capture("Store-Tasks")
        let measured = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Household average:")).firstMatch
        positionNewControl(measured, in: app); XCTAssertTrue(measured.label.contains("1 completed"))
        capture("Store-Tasks-Timing")
        selectTab("Collection", in: app)
        openAlbum(app.buttons["album-kitchen-disco"], in: app)
        let earnedSticker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "favourite-")).firstMatch
        positionNewControl(earnedSticker, in: app)
        XCTAssertTrue(earnedSticker.isHittable, "Show the earned sticker in the album capture")
        capture("Store-CollectionAlbum")
        app.buttons["Close"].tap()
        selectTab("Home", in: app)
        let reset = app.buttons["Guests in ten minutes →"]
        positionNewControl(reset, in: app); reset.tap()
        XCTAssertTrue(app.textFields["Reset name"].waitForExistence(timeout: 5))
        capture("Store-GuestReset")
        selectTab("Settings", in: app)
        let quiet = app.switches["Quiet reward acknowledgement"]
        positionNewControl(quiet, in: app); XCTAssertTrue(quiet.isHittable)
        capture("Store-Preferences")
    }

}
