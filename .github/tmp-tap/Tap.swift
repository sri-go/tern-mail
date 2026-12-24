import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    func snap(_ name: String) {
        sleep(1)
        let f = app.textFields.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "")" }
        print("TAP \(name): \(f) buttons=\(app.buttons.allElementsBoundByIndex.prefix(40).map(\.label)) cells=\(app.cells.count) keyboard=\(app.keyboards.firstMatch.exists)")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func tap(_ label: String) {
        let b = app.buttons[label].firstMatch
        if b.waitForExistence(timeout: 8) { print("TAP button \(label) \(b.frame) hittable=\(b.isHittable)"); b.tap() } else { print("TAP missing \(label)") }
    }

    /// The one you can see, not the list behind the search.
    func hit(_ text: String) {
        let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).allElementsBoundByIndex.last { $0.isHittable }
        print("TAP hit \(text) \(found?.label ?? "none")"); found?.tap()
    }

    func testSearch() {
        continueAfterFailure = true
        app.activate()
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 90))
        print("TAP t01"); sleep(4)
        snap("s01-empty")
        if app.buttons["Continue"].firstMatch.exists { tap("Continue") }
        app.typeText("dinner"); sleep(3); app.typeText("\n"); sleep(1); snap("r01-dinner")
        hit("Dinner Thursday"); sleep(3); snap("r02-opened")
        hit("Back"); sleep(2); snap("r03-back")
        tap("Clear"); sleep(1); snap("r04-recent")
        tap("Has attachment"); sleep(2); app.typeText("\n"); sleep(1); snap("r05-attachment")
        tap("Clear"); sleep(1); snap("r06-two-recent")
        app.typeText("di"); sleep(1); snap("r07-typing-recent")
        tap("Clear"); hit("dinner"); sleep(3); snap("r08-again")
        tap("Clear"); sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label == 'dinner'")).allElementsBoundByIndex.first { $0.isHittable }
        row?.swipeLeft(); sleep(1); snap("r09-swiped")
        if app.buttons["Remove"].firstMatch.exists { tap("Remove") }; sleep(1); snap("r10-removed")
        tap("Clear recent searches"); sleep(1); snap("r11-cleared")
        XCUIDevice.shared.appearance = .dark; app.typeText("before:"); sleep(1); snap("r12-before-dark")
    }
}
