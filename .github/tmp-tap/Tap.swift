import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")

    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func say(_ s: String) { print("TAP \(s)") }
    func title() -> String { app.navigationBars.firstMatch.identifier }
    func rows() -> [String] {
        app.collectionViews.firstMatch.cells.allElementsBoundByIndex.prefix(8).map { c in
            (c.isSelected ? "[x] " : "[ ] ") + (c.staticTexts.allElementsBoundByIndex.first?.label ?? c.label)
        }
    }
    func state(_ what: String) { say("\(what): title=\(title()) rows=\(rows())"); snap(what) }

    func testAll() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 60))
        let cells = app.collectionViews.firstMatch.cells
        state("1-start")

        // An ordinary tap still opens the email, and leaves nothing selected.
        cells.element(boundBy: 1).tap()
        XCTAssert(app.buttons["Reply all"].waitForExistence(timeout: 10)); state("2-opened")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 10)); state("3-back")

        app.buttons["Select"].tap(); sleep(1)
        state("4-selecting-none")
        XCTAssertFalse(app.buttons["Done"].isEnabled)
        cells.element(boundBy: 0).tap(); cells.element(boundBy: 2).tap(); sleep(1)
        state("5-two")
        XCTAssertEqual(title(), "2 Selected")
        app.buttons["Done"].tap(); usleep(700_000)
        state("6-done")
        XCTAssert(app.buttons["Undo"].exists)
        app.buttons["Undo"].tap(); sleep(2)
        state("7-undone")

        // Holding a row.
        cells.element(boundBy: 1).press(forDuration: 1.0); sleep(1)
        snap("8-menu"); say("menu: \(app.buttons.allElementsBoundByIndex.map(\.label))")
        app.collectionViews.buttons["Select"].firstMatch.tap(); sleep(1)
        state("9-from-menu")
        XCTAssertEqual(title(), "1 Selected")
        app.buttons["Select All"].tap(); sleep(1)
        state("10-all")
        XCTAssert(app.buttons["Deselect All"].exists)
        app.buttons["Snooze"].tap(); sleep(1); snap("11-snooze")
        app.buttons["Tomorrow morning"].tap(); sleep(2)
        state("12-snoozed")
        if app.buttons["Undo"].exists { app.buttons["Undo"].tap() }
        sleep(4); state("13-unsnoozed")

        app.buttons["Select"].tap(); sleep(1)
        cells.element(boundBy: 0).tap(); cells.element(boundBy: 1).tap()
        app.buttons["Star"].firstMatch.tap(); sleep(2); state("14-starred")
        app.buttons["Select"].tap(); sleep(1)
        cells.element(boundBy: 0).tap()
        app.buttons["Cancel"].tap(); sleep(1); state("15-cancelled")

        // Swipes still work.
        cells.element(boundBy: 0).swipeRight(); sleep(1); state("16-swiped")
    }
}
