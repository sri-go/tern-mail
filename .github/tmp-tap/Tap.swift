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

    func testSearch() {
        continueAfterFailure = true
        app.activate()
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 90))
        print("TAP t01"); sleep(4)
        snap("s01-empty")
        tap("From"); snap("s02-from")
        app.typeText("an"); snap("s03-typing-name")
        tap("Ana Ruiz"); sleep(2); snap("s04-person")
        tap("Clear"); app.typeText("may"); sleep(2); snap("s05-word")
        tap("From Maya Brooks"); sleep(2); snap("s06-from-maya")
        app.typeText("dinner"); sleep(2); snap("s07-more-words")
        app.typeText("\n"); sleep(1)
        app.cells.firstMatch.tap(); sleep(3); snap("s08-opened")
        app.navigationBars.buttons.firstMatch.tap(); sleep(2); snap("s09-back")
        tap("Clear"); sleep(1); snap("s10-recent")
        tap("Has attachment"); sleep(2); app.typeText("\n"); sleep(1); snap("s11-attachment")
        tap("Clear"); sleep(1); snap("s12-two-recent")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'dinner'")).firstMatch.tap(); sleep(3); snap("s13-again")
        tap("Clear"); sleep(1)
        app.cells.firstMatch.swipeLeft(); sleep(1); snap("s14-swiped")
        if app.buttons["Remove"].firstMatch.exists { tap("Remove") }; sleep(1); snap("s15-removed")
        tap("Clear recent searches"); sleep(1); snap("s16-cleared")
        app.typeText("before:"); snap("s17-before")
        XCUIDevice.shared.appearance = .dark; tap("Clear"); app.typeText("is:un"); sleep(2); snap("s18-dark")
    }
}
