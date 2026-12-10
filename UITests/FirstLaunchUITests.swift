import XCTest

/// First launch of the Mac app on clean storage (Todo-first desktop spec T02, INST-03; restart part of T12). Each test
/// starts its own HEYGENDA_PROFILE: empty data and preferences under a new name, the real first-run decision, nothing of
/// the user's. The app has no installer, so the first-run welcome asks "Choose your features".
final class FirstLaunchUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func launch(_ profile: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HEYGENDA_PROFILE"] = profile
        app.launch()
        return app
    }

    func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    func isOn(_ element: XCUIElement) -> Bool {
        if let number = element.value as? NSNumber { return number.boolValue }
        return (element.value as? String) == "1"
    }

    func testAFirstLaunchIsTodoOnlyAndAsksWhichFeaturesToAdd() {
        let profile = "first-\(UUID().uuidString)"
        let app = launch(profile)
        XCTAssertTrue(app.staticTexts["Welcome to Hey Genda"].waitForExistence(timeout: 30), "the first-run welcome")
        XCTAssertTrue(app.staticTexts["Choose your features"].exists)
        let mail = app.checkBoxes["SetupMail"], notes = app.checkBoxes["SetupNotes"]
        XCTAssertTrue(mail.exists, "Mail option")
        XCTAssertTrue(notes.exists, "Notes option")
        XCTAssertFalse(isOn(mail), "Mail is not preselected")
        XCTAssertFalse(isOn(notes), "Notes is not preselected")

        app.buttons["Start empty"].click()

        XCTAssertTrue(waitGone(app.staticTexts["Welcome to Hey Genda"]), "the welcome closes")
        XCTAssertTrue(app.buttons["To-do"].waitForExistence(timeout: 10), "the To-do tab")
        // Compact chrome shows the two-tone text wordmark (D-029, AL1-SPEC-0026 BRAND-06).
        XCTAssertTrue(app.descendants(matching: .any)["wordmark"].firstMatch.exists, "the wordmark in the header")
        XCTAssertFalse(app.buttons["Mail"].exists, "no Mail tab")
        XCTAssertFalse(app.buttons["Notes"].exists, "no Notes tab")

        // A restart keeps To-do only and does not ask again.
        app.terminate()
        let again = launch(profile)
        XCTAssertTrue(again.buttons["To-do"].waitForExistence(timeout: 30))
        XCTAssertFalse(again.staticTexts["Welcome to Hey Genda"].exists, "asked only once")
        XCTAssertFalse(again.buttons["Mail"].exists)
        XCTAssertFalse(again.buttons["Notes"].exists)
        again.terminate()
    }

    func testChoosingNotesOnTheFirstLaunchAddsNotesOnly() {
        let profile = "notes-\(UUID().uuidString)"
        let app = launch(profile)
        XCTAssertTrue(app.checkBoxes["SetupNotes"].waitForExistence(timeout: 30))
        app.checkBoxes["SetupNotes"].click()
        XCTAssertTrue(isOn(app.checkBoxes["SetupNotes"]))
        XCTAssertFalse(isOn(app.checkBoxes["SetupMail"]), "choosing Notes does not choose Mail")

        app.buttons["Start empty"].click()

        XCTAssertTrue(waitGone(app.staticTexts["Welcome to Hey Genda"]), "the welcome closes")
        XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 10), "the Notes tab")
        XCTAssertTrue(app.buttons["To-do"].exists)
        XCTAssertFalse(app.buttons["Mail"].exists)

        app.terminate()
        let again = launch(profile)
        XCTAssertTrue(again.buttons["Notes"].waitForExistence(timeout: 30), "the choice survives a restart")
        XCTAssertFalse(again.buttons["Mail"].exists)
        again.terminate()
    }

    // AL1-SPEC-0024 §4: My Day, Important and Planned first, the other views under More views (collapsed); hiding a
    // view from its context menu lasts across a restart, and Settings → Navigation brings it back.
    func testNavigationShowsThreeViewsFirstAndRemembersAHiddenView() {
        let profile = "nav-\(UUID().uuidString)"
        let app = launch(profile)
        XCTAssertTrue(app.buttons["Start empty"].waitForExistence(timeout: 30))
        app.buttons["Start empty"].click()
        XCTAssertTrue(waitGone(app.staticTexts["Welcome to Hey Genda"]), "the welcome closes")
        let row = { (key: String) in app.descendants(matching: .any).matching(identifier: "nav-view-\(key)").firstMatch }
        for key in ["myday", "important", "planned"] { XCTAssertTrue(row(key).waitForExistence(timeout: 10), key) }
        XCTAssertFalse(row("upcoming").exists, "Upcoming waits under More views")
        XCTAssertTrue(app.staticTexts["My lists"].exists, "My lists heading")
        XCTAssertTrue(app.staticTexts["More views"].exists, "More views")

        row("important").rightClick()
        XCTAssertTrue(app.menuItems["Hide"].waitForExistence(timeout: 5))
        app.menuItems["Hide"].click()
        XCTAssertTrue(waitGone(row("important")), "Important is hidden")

        app.terminate()
        let again = launch(profile)
        XCTAssertTrue(again.descendants(matching: .any).matching(identifier: "nav-view-myday").firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(again.descendants(matching: .any).matching(identifier: "nav-view-important").firstMatch.exists, "still hidden after a restart")
        again.terminate()
    }

    // AL1-SPEC-0023 §5: Planned has Month and List; the mode chosen is remembered after a restart.
    func testPlannedSwitchesBetweenMonthAndListAndRemembersIt() {
        let profile = "planned-\(UUID().uuidString)"
        let app = launch(profile)
        XCTAssertTrue(app.buttons["Start empty"].waitForExistence(timeout: 30))
        app.buttons["Start empty"].click()
        XCTAssertTrue(waitGone(app.staticTexts["Welcome to Hey Genda"]), "the welcome closes")
        let planned = app.descendants(matching: .any).matching(identifier: "nav-view-planned").firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 10))
        planned.click()
        XCTAssertTrue(app.buttons["Previous month"].waitForExistence(timeout: 5), "Month is the Mac's first mode")
        app.radioButtons["List"].click()
        XCTAssertTrue(app.buttons["Previous day"].waitForExistence(timeout: 5), "List moves by day")
        app.terminate()
        let again = launch(profile)
        let planned2 = again.descendants(matching: .any).matching(identifier: "nav-view-planned").firstMatch
        XCTAssertTrue(planned2.waitForExistence(timeout: 30))
        planned2.click()
        XCTAssertTrue(again.buttons["Previous day"].waitForExistence(timeout: 5), "List is remembered")
        again.terminate()
    }

    // Todo-first desktop spec T18: with Notes off, a note link opens nothing and turns nothing on; the app says how to
    // turn Notes on and stays in To-do.
    func testANoteLinkWithNotesOffOpensNothingAndSaysHowToTurnNotesOn() {
        let profile = "links-\(UUID().uuidString)"
        let app = launch(profile)
        XCTAssertTrue(app.buttons["Start empty"].waitForExistence(timeout: 30))
        app.buttons["Start empty"].click()
        XCTAssertTrue(waitGone(app.staticTexts["Welcome to Hey Genda"]), "the welcome closes")
        XCTAssertTrue(app.buttons["To-do"].waitForExistence(timeout: 10))

        app.open(URL(string: "heygenda://note/0123456789abcdef0123456789abcdef")!)
        XCTAssertTrue(app.staticTexts["Turn on Notes in Settings → Features to open notes."].waitForExistence(timeout: 10),
                      "the app says how to turn Notes on")
        XCTAssertFalse(app.buttons["Notes"].exists, "Notes stays off")
        XCTAssertFalse(app.buttons["Mail"].exists, "Mail stays off")
        XCTAssertTrue(app.buttons["To-do"].exists, "To-do stays open")
        app.terminate()
    }
}
