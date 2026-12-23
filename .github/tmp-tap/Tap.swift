import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    var bar: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Section'")).firstMatch }
    func snap(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png")) }
    func state(_ what: String) {
        let lists = app.collectionViews
        let cells = lists.firstMatch.cells
        print("TAP \(what): title=\(app.navigationBars.firstMatch.identifier) section=\(bar.exists ? "\(bar.value ?? "?")" : "no bar") nav=\(app.navigationBars.firstMatch.frame) lists=\(lists.count) \(lists.firstMatch.exists ? "\(lists.firstMatch.frame)" : "-") cells=\(cells.count) first=\(cells.firstMatch.exists ? "\(cells.firstMatch.frame) \(cells.firstMatch.staticTexts.firstMatch.label)" : "-")")
        snap(what)
    }
    /// Asks the shell for a picture while the finger is still down.
    func during(_ name: String) { FileManager.default.createFile(atPath: "/tmp/req/\(name)", contents: nil) }
    func at(_ x: CGFloat, _ y: CGFloat = 0.8) -> XCUICoordinate { bar.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    func slide(_ a: CGFloat, _ b: CGFloat, hold: TimeInterval, speed: CGFloat = 200) {
        at(a).press(forDuration: 0.02, thenDragTo: at(b), withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: hold)
    }
    func finger(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, hold: TimeInterval = 0.3) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x1, dy: y1)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x2, dy: y2)), withVelocity: 500, thenHoldForDuration: hold)
    }
    func slideUp() { at(0.5, 0.5).press(forDuration: 0.02, thenDragTo: at(0.5, -4), withVelocity: 600, thenHoldForDuration: 0.1) }
    func title() -> String { app.navigationBars.firstMatch.identifier }

    func testBar() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 90))
        sleep(3); state("t01-start"); print("TAP bar \(bar.frame)")
        at(0.5).tap(); sleep(1); snap("u02-tapped-dots"); sleep(4)
        during("u03-low-slide"); bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.25)).press(forDuration: 0.02, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 1.25)), withVelocity: 200, thenHoldForDuration: 4); sleep(3); state("u04-after-low-slide"); XCTAssertNotEqual(title(), "Inbox")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.3)).tap(); sleep(1); snap("u05-low-tap"); at(0.08, 0.5).tap(); sleep(3); state("u06-inbox"); XCTAssertEqual(title(), "Inbox")
        slideUp(); sleep(1); state("u07-swiped-up")
        app.collectionViews.firstMatch.cells.element(boundBy: 3).tap(); sleep(3); state("u08-email")
    }
}
