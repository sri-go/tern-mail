import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    func snap(_ name: String) {
        sleep(1)
        let f = app.textFields.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "")" }
        print("TAP \(name): \(f) keyboard=\(app.keyboards.firstMatch.exists)")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func tap(_ label: String) {
        let b = app.buttons[label].firstMatch
        if b.waitForExistence(timeout: 8) { print("TAP button \(label) \(b.frame) hittable=\(b.isHittable)"); b.tap() } else { print("TAP missing \(label)") }
    }

    /// The one you can see, not the list behind the search.
    func hit(_ text: String) {
        let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).allElementsBoundByIndex.last { $0.isHittable }
        print("TAP hit \(text) \(found?.label ?? "none") \(found?.frame ?? .zero)"); found?.tap()
    }

    func testSearch() {
        continueAfterFailure = true
        app.activate()
        let field = app.searchFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 90))
        print("TAP t01"); sleep(4)
        snap("s01-empty")
        if app.buttons["Continue"].firstMatch.exists { tap("Continue") }
        app.typeText("dinner"); sleep(3); app.typeText("\n"); sleep(1); snap("r01-dinner")
        tap("Clear"); sleep(1); snap("q01-recent")
        hit("dinner"); sleep(3); snap("q02-row-picked")
        tap("Clear"); sleep(1); app.typeText("di"); sleep(2); snap("q03-typed")
        hit("dinner"); sleep(3); snap("q04-chip-picked")
        app.searchFields.firstMatch.tap(); sleep(1); app.typeText(" is:unread"); sleep(3); snap("q05-more-typed")
    }
}
