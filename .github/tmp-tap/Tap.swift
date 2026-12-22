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
        pull(0.35, 0.60, hold: 3); usleep(300_000); state("02-pulled-at-top"); sleep(3); state("03-later")
        back()
        pull(0.70, 0.35); sleep(1); state("04-scrolled")
        pull(0.40, 0.50); sleep(1); state("05-small-pull")
        back()
        pull(0.35, 0.65); sleep(1); state("06-pull-again")
        back()
        pull(0.35, 0.65); sleep(1); state("07-and-again")
        back()
    }
    func back() {
        for name in ["Cancel", "close", "Close"] where app.keyboards.firstMatch.exists && app.buttons[name].exists {
            app.buttons[name].firstMatch.tap(); sleep(1); state("back-\(name)"); return
        }
    }
}
