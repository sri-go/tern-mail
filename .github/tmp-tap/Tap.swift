import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")

    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    var field: XCUIElement { app.textFields["Search mail"].firstMatch }
    var open: Bool { app.buttons["Close"].firstMatch.exists }
    func state(_ what: String) {
        print("TAP \(what): open=\(open) keyboard=\(app.keyboards.firstMatch.exists) fields=\(app.searchFields.count)+\(app.textFields.count) title=\(app.navigationBars.firstMatch.identifier) bar=\(app.navigationBars.firstMatch.frame) first=\(app.collectionViews.firstMatch.cells.firstMatch.exists ? "\(app.collectionViews.firstMatch.cells.firstMatch.frame)" : "none")")
        snap(what)
    }
    func pull(_ from: CGFloat, _ to: CGFloat, speed: CGFloat = 500, hold: TimeInterval = 0.5) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
        for n in 0..<4 {
            a.press(forDuration: 0.02, thenDragTo: b, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: hold)
            // The machine stalled before the finger moved, so iOS took it for a hold.
            guard app.buttons["Mark Read"].exists || app.buttons["Mark Unread"].exists else { return }
            print("TAP stalled into a menu, try \(n)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap(); sleep(3)
        }
    }
    /// A screenshot while the finger is still down.
    func heldPull(_ from: CGFloat, _ to: CGFloat, _ name: String, after: Double = 2.5) {
        DispatchQueue.global().asyncAfter(deadline: .now() + after) { self.snap(name) }
        pull(from, to, hold: 5)
    }
    func close() { if open { app.buttons["Close"].firstMatch.tap(); sleep(1) } }
    func check(_ ok: Bool, _ what: String) { print("TAP CHECK \(ok ? "ok" : "FAILED") \(what)"); XCTAssert(ok, what) }

    func testPull() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 90)); sleep(3)
        state("01-start"); check(!open && app.searchFields.count + app.textFields.count == 0, "no bar at rest")
        heldPull(0.35, 0.65, "02-held"); let up = app.keyboards.firstMatch.waitForExistence(timeout: 8); state("03-opened"); check(open && up, "pull opens search, keyboard up")
        if !up { app.searchFields.firstMatch.tap(); sleep(2) }
        app.typeText("invoice"); sleep(3); state("04-found")
        let hit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Invoice #1042'")).allElementsBoundByIndex.last { $0.isHittable }
        hit?.tap(); sleep(3); state("05-email"); check(app.buttons["Snooze"].exists, "email opens from the results")
        app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(2); state("06-back"); check(open && !app.keyboards.firstMatch.exists, "back to the results, keyboard down")
        close(); state("07-closed"); check(!open, "closed")
        pull(0.35, 0.40); sleep(1); check(!open, "small pull does nothing")
        // From further down.
        pull(0.70, 0.35); sleep(1); state("08-scrolled")
        for n in 0..<3 where !open {
            if n > 0 { pull(0.70, 0.35); sleep(1); state("08-scrolled-\(n)") }
            heldPull(0.30, 0.85, "09-held-from-below-\(n)"); sleep(1); state("10-from-below-\(n)")
        }
        check(open, "pull from below opens"); close(); state("11-closed")
        // A flick to the top.
        pull(0.75, 0.25); sleep(1); app.collectionViews.firstMatch.swipeDown(velocity: .fast); sleep(1); state("12-flicked"); check(!open, "flick doesn't open")
        app.buttons["Select"].tap(); sleep(1); heldPull(0.35, 0.65, "13-held-selecting"); sleep(1); check(!open, "nothing while selecting")
        app.buttons["Cancel"].tap(); sleep(1)
        app.buttons["Starred"].firstMatch.tap(); sleep(2); state("14-starred"); pull(0.35, 0.65); sleep(1); check(open, "Starred"); close()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review'")).firstMatch.tap(); sleep(2); state("15-review"); check(app.searchFields.count + app.textFields.count == 0, "no bar in Review")
        heldPull(0.58, 0.88, "16-held-review"); sleep(1); state("17-review-opened"); check(open, "Review, empty, on its words"); close(); state("18-end")
    }
    func testDark() {
        app.activate(); sleep(3); if open { close() }
        app.buttons["Inbox"].firstMatch.tap(); sleep(2); state("20-dark")
        heldPull(0.35, 0.65, "21-dark-held"); sleep(1); app.typeText("invoice"); sleep(3); state("22-dark-found"); close()
    }
}
