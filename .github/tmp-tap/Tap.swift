import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")

    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func state(_ what: String) {
        let field = app.searchFields.firstMatch
        let list = app.collectionViews.firstMatch
        let first = list.cells.firstMatch
        print("TAP \(what): field=\(field.exists ? "\(field.frame) hittable=\(field.isHittable)" : "none") keyboard=\(app.keyboards.firstMatch.exists) title=\(app.navigationBars.firstMatch.identifier) bar=\(app.navigationBars.firstMatch.frame) first=\(first.exists ? "\(first.frame)" : "none") spinners=\(app.activityIndicators.count)")
        snap(what)
    }
    /// A finger from `from` to `to` (parts of the screen's height), held at the end before it lifts.
    func pull(_ from: CGFloat, _ to: CGFloat, speed: CGFloat = 500, hold: TimeInterval = 0.3) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
        a.press(forDuration: 0.02, thenDragTo: b, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: hold)
    }

    func testPull() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 90))
        sleep(3)
        state("01-start")
        pull(0.35, 0.65, hold: 3); sleep(1); state("02-pull-at-top")
        XCTAssert(app.keyboards.firstMatch.exists, "a pull at the top opens search")
        app.typeText("invoice"); sleep(3); state("03-found")
        back(); XCTAssertFalse(app.keyboards.firstMatch.exists)
        pull(0.35, 0.40); sleep(1); state("04-small-pull"); XCTAssertFalse(app.keyboards.firstMatch.exists)
        for speed in [500, 1000, 1800, 1800, 2500, 2500, 4000, 4000] as [CGFloat] {
            NSLog("PULLLOG test speed \(speed)")
            pull(0.35, 0.65, speed: speed, hold: 0); sleep(1)
            print("TAP quick \(speed): \(app.keyboards.firstMatch.exists)")
            XCTAssert(app.keyboards.firstMatch.exists, "a quick pull opens search at \(speed)"); back()
        }
        for n in 0..<4 {
            pull(0.70, 0.35); sleep(1); state("06-scrolled-\(n)")
            pull(0.40, 0.52); sleep(1); state("07-a-bit-back-\(n)"); XCTAssertFalse(app.keyboards.firstMatch.exists)
            NSLog("PULLLOG test past top")
            pull(0.30, 0.75); sleep(1); state("08-pull-past-top-\(n)"); XCTAssert(app.keyboards.firstMatch.exists, "past the top"); back()
        }
        // A flick that throws the list to its top only shows the field.
        pull(0.75, 0.25); pull(0.75, 0.25); sleep(1); state("09-far-down")
        app.collectionViews.firstMatch.swipeDown(velocity: .fast); app.collectionViews.firstMatch.swipeDown(velocity: .slow); sleep(1); state("10-flicked"); back()
        // Selecting: a pull does nothing.
        app.buttons["Select"].tap(); sleep(1); pull(0.35, 0.65); sleep(1); state("11-selecting"); XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["Cancel"].tap(); sleep(1)
        // Review, and a list with nothing in it.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review'")).firstMatch.tap(); sleep(2); state("12-review")
        pull(0.35, 0.65); sleep(1); state("13-review-pulled"); XCTAssert(app.keyboards.firstMatch.exists, "Review"); back()
        let snoozed = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Snoozed'")).firstMatch
        for _ in 0..<4 where !(snoozed.exists && snoozed.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.925)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.925)))
            sleep(1)
        }
        print("TAP buttons \(app.buttons.allElementsBoundByIndex.map(\.label))"); snap("14-bar")
        snoozed.tap(); sleep(2); state("15-empty")
        pull(0.35, 0.65); sleep(1); state("16-empty-pulled"); XCTAssert(app.keyboards.firstMatch.exists, "empty list"); back()
        pull(0.50, 0.80); sleep(1); state("17-empty-pulled-on-words"); XCTAssert(app.keyboards.firstMatch.exists, "empty list, on its words"); back()
    }
    func back() {
        for name in ["Cancel", "close", "Close"] where app.keyboards.firstMatch.exists && app.buttons[name].exists {
            app.buttons[name].firstMatch.tap(); sleep(1); state("back-\(name)"); return
        }
    }
}
