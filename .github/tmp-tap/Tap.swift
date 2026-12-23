import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")
    func snap(_ name: String) { sleep(1); try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png")) }
    func values(_ what: String) {
        let f = app.textFields.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "") \($0.frame)" }
        let m = app.textViews.firstMatch
        print("TAP \(what): \(f) body=\(m.exists ? "\(m.value ?? "") \(m.frame)" : "-") keyboard=\(app.keyboards.firstMatch.exists ? "\(app.keyboards.firstMatch.frame)" : "none")")
        snap(what)
    }
    func tap(_ label: String) {
        let b = app.buttons[label].firstMatch
        if b.waitForExistence(timeout: 8) { print("TAP button \(label) \(b.frame) enabled=\(b.isEnabled)"); b.tap() } else { print("TAP missing \(label): \(app.buttons.allElementsBoundByIndex.map(\.label))") }
    }
    func away() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap(); sleep(1) }

    func testCompose() {
        continueAfterFailure = true
        app.activate()
        XCTAssert(app.buttons["New message"].waitForExistence(timeout: 90))
        print("TAP t01"); sleep(3)
        tap("New message"); sleep(3); values("c01-new")
        app.typeText("ana\n"); sleep(1); app.typeText("\nFriday plan\nHi there"); sleep(1)
        let send = app.buttons["Send"].firstMatch
        send.press(forDuration: 1.5); sleep(1); values("c02-hold-send")
        tap("Pick a time…"); sleep(3); snap("c03-time"); tap("Cancel"); sleep(2); values("c04-after-time")
        tap("Format"); sleep(1); values("c05-format"); tap("Link"); sleep(2); snap("c06-link"); tap("Cancel"); sleep(2)
        tap("Hide format controls"); sleep(1)
        tap("Attach and more"); sleep(1); app.buttons.matching(NSPredicate(format: "label == 'Send later'")).firstMatch.tap(); sleep(2); snap("c07-later-menu")
        let hour = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'In 1 hour'")).firstMatch
        print("TAP hour \(hour.exists)"); if hour.exists { hour.tap() }; sleep(3); snap("c08-scheduled")
        if app.buttons["Close"].firstMatch.exists { tap("Close"); sleep(2) }
        app.collectionViews.firstMatch.cells.element(boundBy: 1).tap(); sleep(4)
        tap("Reply all"); sleep(4); values("c09-reply")
        app.typeText("yes, paying it friday"); tap("Write it for me"); snap("c10-writing"); sleep(5); values("c11-written")
        tap("Put back"); sleep(2); values("c12-put-back")
        XCUIDevice.shared.appearance = .dark; sleep(1); tap("Write it for me"); sleep(5); values("c13-dark")
        tap("Attach and more"); tap("Photos"); sleep(5); snap("c14-photos")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap(); sleep(3); snap("c15-picked")
        for name in ["Add", "Done"] where app.buttons[name].firstMatch.exists { tap(name); break }
        sleep(8); values("c16-attached")
        app.swipeDown(velocity: .fast); sleep(3); snap("c17-swiped-away")
    }
}
