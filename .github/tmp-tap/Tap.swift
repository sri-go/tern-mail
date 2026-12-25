import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    func snap(_ name: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png")) }
    func row(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }
    func state(_ what: String) {
        sleep(3)
        let order = ["Inbox", "Important", "Starred", "Promos", "Settings"].map { ($0, row($0)) }.filter { $0.1.exists }.map { "\($0.0)@\(Int($0.1.frame.minX)),\(Int($0.1.frame.minY))" }
        print("TAP \(what): title=\(app.navigationBars.firstMatch.identifier) \(order)"); snap(what)
    }
    func ask(_ name: String) { FileManager.default.createFile(atPath: "/tmp/req/\(name)", contents: nil) }

    func testMenu() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["Menu"].waitForExistence(timeout: 90))
        sleep(3); app.buttons["Menu"].tap(); state("t01-menu")
        ask("order-0"); sleep(2)
        ask("shot-t02-lifted")
        row("Promos").press(forDuration: 0.7, thenDragTo: row("Important"), withVelocity: 120, thenHoldForDuration: 4); state("t03-promos-first")
        ask("order-1")
        row("Promos").press(forDuration: 0.7, thenDragTo: row("Settings"), withVelocity: 300, thenHoldForDuration: 0.5); state("t04-promos-past-the-end")
        ask("order-2")
        // Without holding it's only a scroll, and a hold without a move changes nothing and opens nothing.
        row("Important").press(forDuration: 0.01, thenDragTo: row("Promos"), withVelocity: 600, thenHoldForDuration: 0.02); state("t05-quick-drag")
        row("Important").press(forDuration: 1); state("t06-only-held")
        ask("order-3")
        row("Promos").tap(); state("t07-tap-opens")
        app.buttons["Menu"].tap(); sleep(1); app.buttons["Settings"].tap(); sleep(2)
        let splits = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Inbox splits'")).firstMatch
        for _ in 0..<4 where !splits.isHittable { app.swipeUp() }
        splits.tap(); state("t08-editor")
        let a = app.staticTexts["Promos"].firstMatch, b = app.staticTexts["Important"].firstMatch
        a.press(forDuration: 1, thenDragTo: b, withVelocity: 150, thenHoldForDuration: 0.5); state("t09-editor-moved")
        app.buttons["Save"].tap(); sleep(3)
        ask("order-4"); sleep(3)
    }
}
