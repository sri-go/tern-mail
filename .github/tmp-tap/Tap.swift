import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    func snap(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png")) }
    func finger(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, speed: CGFloat = 700, hold: TimeInterval = 0.02) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x1, dy: y1)).press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x2, dy: y2)), withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: hold)
    }
    var title: String { app.navigationBars.firstMatch.identifier }
    var menuOut: Bool { app.buttons["Settings"].exists && app.buttons["Settings"].isHittable }
    func state(_ what: String) { sleep(1); print("TAP \(what): title=\(title) menu=\(menuOut) emailOpen=\(app.navigationBars.buttons["Back"].exists)"); snap(what) }
    func film(_ on: Bool, _ name: String) { FileManager.default.createFile(atPath: on ? "/tmp/req/film" : "/tmp/req/film-end", contents: Data(name.utf8)); sleep(3) }

    func testMenu() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Menu"].waitForExistence(timeout: 90))
        sleep(3); state("t01-start")
        film(true, "menu")
        app.buttons["Menu"].tap(); state("t02-menu-tapped")
        app.buttons["Sent"].firstMatch.tap(); state("t03-sent")
        finger(0.0, 0.5, 0.7, 0.5); state("t04-edge")
        finger(0.6, 0.5, 0.05, 0.5); state("t05-dragged-shut")
        finger(0.0, 0.5, 0.25, 0.5, speed: 150, hold: 0.4); state("t06-let-go-early")
        app.buttons["Menu"].tap(); sleep(1)
        // Off a row, so letting go on it mustn't choose it.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Starred'")).firstMatch
        row.press(forDuration: 0.01, thenDragTo: app.buttons["Settings"], withVelocity: 600, thenHoldForDuration: 0.02); state("t07-up-and-down")
        if !menuOut { app.buttons["Menu"].tap(); sleep(1) }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap(); state("t08-tapped-beside")
        app.buttons["Menu"].tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Packages'")).firstMatch.tap(); state("t09-packages")
        film(false, "menu")
        film(true, "boxes")
        finger(0.7, 0.33, 0.2, 0.33); state("t10-next-box")
        finger(0.7, 0.33, 0.2, 0.33); state("t11-third-box")
        finger(0.3, 0.33, 0.8, 0.33); state("t12-back-a-box")
        film(false, "boxes")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shipped'")).firstMatch.tap(); state("t13-email")
        finger(0.0, 0.5, 0.8, 0.5); state("t14-edge-goes-back")
        app.buttons["Menu"].tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Inbox'")).firstMatch.tap(); state("t15-inbox")
        // On a row, away from the edge: its own swipe.
        finger(0.2, 0.4, 0.5, 0.4, speed: 300, hold: 0.3); state("t16-row-swipe")
        finger(0.6, 0.4, 0.3, 0.4); sleep(1)
        app.buttons["Menu"].tap(); sleep(1); app.buttons["Settings"].tap(); sleep(1); state("t17-settings")
    }
}
