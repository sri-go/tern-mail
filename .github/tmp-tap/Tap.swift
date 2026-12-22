import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    var bar: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Section'")).firstMatch }
    func snap(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png")) }
    func state(_ what: String) {
        let lists = app.collectionViews
        let cells = lists.firstMatch.cells
        print("TAP \(what): title=\(app.navigationBars.firstMatch.identifier) section=\(bar.value ?? "?") nav=\(app.navigationBars.firstMatch.frame) lists=\(lists.count) \(lists.firstMatch.exists ? "\(lists.firstMatch.frame)" : "-") cells=\(cells.count) first=\(cells.firstMatch.exists ? "\(cells.firstMatch.frame) \(cells.firstMatch.staticTexts.firstMatch.label)" : "-")")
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
    func title() -> String { app.navigationBars.firstMatch.identifier }

    func testBar() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Select"].waitForExistence(timeout: 90))
        sleep(3); state("t01-start"); print("TAP bar \(bar.frame)")
        during("t02-resting"); at(0.5).press(forDuration: 4); sleep(4); state("t03-closed")
        during("t04-sliding"); slide(0.5, 0.68, hold: 4); sleep(3); state("t05-slid"); XCTAssertNotEqual(title(), "Inbox")
        during("t06-far-right"); slide(0.5, 0.97, hold: 4); sleep(3); state("t07-review"); XCTAssertEqual(title(), "Review")
        at(0.5).tap(); sleep(1); at(0.08, 0.5).tap(); sleep(3); state("t08-tapped-inbox"); XCTAssertEqual(title(), "Inbox")
        finger(0.5, 0.7, 0.5, 0.25); sleep(1); state("t09-scrolled")
        slide(0.5, 0.36, hold: 0.5); sleep(3); state("t10-other-after-scroll")
        slide(0.5, 0.06, hold: 0.5); sleep(3); state("t11-inbox-again"); XCTAssertEqual(title(), "Inbox")
        let cell = app.collectionViews.firstMatch.cells.element(boundBy: 1)
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).press(forDuration: 0.02, thenDragTo: cell.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)), withVelocity: 300, thenHoldForDuration: 0.3)
        sleep(1); state("t12-row-swiped"); XCTAssert(app.buttons["Snooze"].exists)
        finger(0.5, 0.35, 0.5, 0.65, hold: 1); sleep(2); state("t13-pulled"); XCTAssert(app.keyboards.firstMatch.exists, "pull opens search")
        for name in ["Cancel", "close", "Close"] where app.keyboards.firstMatch.exists && app.buttons[name].exists { app.buttons[name].firstMatch.tap(); sleep(1) }
        app.collectionViews.firstMatch.cells.element(boundBy: 1).tap(); sleep(3); state("t14-email")
        app.navigationBars.buttons.firstMatch.tap(); sleep(2); state("t15-back")
        app.buttons["Select"].firstMatch.tap(); sleep(1); state("t16-select"); app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        // For the film: two taps, then a fast slide across everything.
        FileManager.default.createFile(atPath: "/tmp/req/film", contents: nil); sleep(3)
        at(0.5).tap(); sleep(1); at(0.5, 0.5).tap(); sleep(3)
        slide(0.5, 0.9, hold: 0.2, speed: 600); sleep(3); state("t17-end")
        FileManager.default.createFile(atPath: "/tmp/req/film-end", contents: nil); sleep(4)
    }
}
