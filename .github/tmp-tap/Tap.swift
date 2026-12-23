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
        app.typeText("a"); sleep(1); values("c02-suggest")
        app.typeText("\n"); sleep(1); values("c03-picked")
        app.typeText("\n"); app.typeText("Friday plan"); app.typeText("\n"); sleep(1)
        app.typeText("Hi there, see you "); values("c04-typed")
        tap("Format"); sleep(1); values("c05-format")
        tap("Bold"); app.typeText("on Friday"); tap("Bold"); app.typeText(" at noon."); values("c06-bold")
        tap("Hide format controls"); sleep(1)
        tap("Add Cc and Bcc"); sleep(1); values("c07-cc")
        tap("Hide Cc and Bcc"); sleep(1); values("c08-cc-hidden")
        tap("Attach and more"); sleep(1); values("c09-plus"); away()
        let send = app.buttons["Send"].firstMatch
        print("TAP send \(send.exists) \(send.exists ? "\(send.frame) \(send.isEnabled)" : "")")
        if send.exists { send.press(forDuration: 1.2); sleep(1); values("c10-hold-send") }
        tap("Pick a time…"); sleep(2); snap("c11-time"); tap("Cancel"); sleep(2)
        app.textViews.firstMatch.tap(); for i in 1...14 { app.typeText("\nLine \(i)") }
        values("c12-long")
        XCUIDevice.shared.appearance = .dark; sleep(2); values("c13-dark")
        app.swipeDown(velocity: .slow); sleep(1); values("c14-scrolled")
        XCUIDevice.shared.appearance = .light; sleep(1)
        tap("Attach and more"); tap("Discard draft"); sleep(1); values("c15-discard"); tap("Discard"); sleep(3); snap("c16-discarded")
        tap("New message"); sleep(2); app.typeText("leo\n"); sleep(1); app.typeText("\nLunch\nPizza?"); values("c17-again")
        tap("Send"); sleep(2); snap("c18-sent"); tap("Undo"); sleep(4); values("c19-undone")
        tap("Close"); sleep(2); snap("c20-closed")
        app.collectionViews.firstMatch.cells.element(boundBy: 1).tap(); sleep(4)
        tap("Reply all"); sleep(4); values("c21-reply"); tap("Close"); sleep(2)
        tap("Forward"); sleep(4); values("c22-forward"); tap("Close"); sleep(1)
    }
}
