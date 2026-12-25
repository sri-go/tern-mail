import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")

    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func check(_ ok: Bool, _ what: String) {
        print("TAP CHECK \(ok ? "ok" : "FAILED") \(what)")
        if !ok { snap("failed-\(what.prefix(24).replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "'", with: ""))") }
        XCTAssert(ok, what)
    }
    func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
    var inThread: Bool { button("Back").exists && button("Snooze").exists }
    var composing: Bool { button("Send").exists }

    func drag(_ x: CGFloat, _ y: CGFloat, by dx: CGFloat, _ dy: CGFloat = 0, speed: CGFloat = 500, press: TimeInterval = 0.03, held: String? = nil) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        if let held { DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) { self.snap(held) } }
        origin.withOffset(CGVector(dx: x, dy: y))
            .press(forDuration: press, thenDragTo: origin.withOffset(CGVector(dx: x + dx, dy: y + dy)), withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: held == nil ? 0.2 : 4)
        usleep(1_500_000)
    }
    func start(_ more: [String] = []) {
        app.terminate()
        app.launchArguments = ["-serverURL", "http://localhost:8787", "-demoSignIn", "YES"] + more
        app.launch()
        _ = button("Menu").waitForExistence(timeout: 60)
        sleep(4)
    }
    /// The row with these words in it.
    func row(_ words: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }
    func says(_ words: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists
    }

    /// The same swipes on an email and on a page of Settings, which has iOS's own bar.
    func testEdge() {
        continueAfterFailure = true
        let swipes: [(String, CGFloat, CGFloat, TimeInterval)] = [("65% and stop", 260, 700, 0.2), ("85% and stop", 340, 700, 0.2), ("65% and let go", 260, 700, 0), ("a flick", 130, 1500, 0), ("a slow flick", 200, 500, 0)]
        func swipe(_ s: (String, CGFloat, CGFloat, TimeInterval)) {
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: 1, dy: 420)).press(forDuration: 0.03, thenDragTo: origin.withOffset(CGVector(dx: 1 + s.1, dy: 420)), withVelocity: XCUIGestureVelocity(s.2), thenHoldForDuration: s.3)
            sleep(2)
        }
        start(["-startPlace", "inbox"])
        for s in swipes {
            row("Q1 roadmap").tap(); sleep(2); swipe(s)
            print("TAP edge email, \(s.0): \(inThread ? "STAYED" : "went back")")
            if inThread { button("Back").tap(); sleep(2) }
        }
        button("Menu").tap(); sleep(1); row("Settings").tap(); sleep(3); snap("s1-settings")
        for s in swipes {
            row("Inbox splits").tap(); sleep(2); snap("s2-page")
            let there = button("Back").exists
            swipe(s)
            print("TAP edge settings (opened \(there)), \(s.0): \(button("Back").exists ? "STAYED" : "went back")")
            if button("Back").exists { button("Back").tap(); sleep(2) }
        }
        // iOS's own, with nothing of Tern's.
        let plain = XCUIApplication(); plain.launch(); sleep(3)
        for s in swipes {
            plain.buttons["Open"].firstMatch.tap(); sleep(2)
            let origin = plain.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: 1, dy: 420)).press(forDuration: 0.03, thenDragTo: origin.withOffset(CGVector(dx: 1 + s.1, dy: 420)), withVelocity: XCUIGestureVelocity(s.2), thenHoldForDuration: s.3)
            sleep(2)
            let still = plain.staticTexts["Second page"].exists
            print("TAP edge plain iOS, \(s.0): \(still ? "STAYED" : "went back")")
            if still { plain.navigationBars.buttons.firstMatch.tap(); sleep(2) }
        }
    }

    func testList() {
        continueAfterFailure = true
        start(["-startPlace", "inbox"])
        let ana = row("Q1 roadmap")
        check(ana.waitForExistence(timeout: 30), "the inbox shows Ana")
        print("TAP ana \(ana.frame) width \(app.frame)")

        ana.tap(); usleep(150_000); snap("t01-opening"); sleep(2); snap("t02-open")
        check(inThread, "a tap opens the email")
        button("Back").tap(); usleep(150_000); snap("t03-closing"); sleep(2)
        check(!inThread && ana.exists, "Back closes it")
        ana.tap(); sleep(2)
        drag(1, 420, by: 340, speed: 1400); snap("t04-edge")
        check(!inThread && ana.isHittable, "a swipe from the left edge goes back")

        if inThread { button("Back").tap(); sleep(2) }
        // Pulling a row.
        let y = ana.frame.midY
        drag(140, y, by: 50); check(ana.exists && !says("Snooze until"), "a short pull does nothing")
        drag(330, y, by: -180, held: "t05-held-snooze"); sleep(1); snap("t06-snooze")
        let sheet = says("Tomorrow"); check(sheet, "far to the left asks until when")
        if sheet { if let close = app.buttons.matching(identifier: "Close").allElementsBoundByIndex.max(by: { $0.frame.minY < $1.frame.minY }) { close.tap() }; sleep(2) }
        check(ana.isHittable, "back in the list")
        drag(60, ana.frame.midY, by: 200, held: "t07-held-done"); sleep(1); snap("t08-done")
        check(!row("Q1 roadmap").exists, "far to the right is Done")

        // Scrolling, and scrolling that starts on a row.
        drag(200, 600, by: 4, -300); snap("t09-scrolled"); check(!inThread, "scrolling opens nothing")
        drag(200, 300, by: 4, 420, speed: 1200); sleep(1)
        // Holding.
        let first = row("Lumen Studio")
        first.press(forDuration: 1.2); sleep(1); snap("t10-hold")
        check(button("Star").exists && button("Select").exists, "holding a row opens its menu")
        button("Star").tap(); sleep(2); check(says("Starred"), "Star in the menu stars it")
        // Selecting.
        button("Select").tap(); sleep(1)
        row("Lumen Studio").tap(); row("CI Bot").tap(); sleep(1); snap("t11-selected")
        check(!inThread && says("2 selected"), "taps select two")
        button("Cancel").tap(); sleep(1); check(button("Menu").exists, "Cancel ends it")
    }

    func testToday() {
        continueAfterFailure = true
        start(["-startTab", "today", "-clock", "9:05"])
        sleep(15); snap("d01-today"); check(says("Standup"), "Today shows the day")
        // The bird, picked up and carried along the line.
        drag(56, 232, by: 200, speed: 300, held: "d02-held-bird"); sleep(1); snap("d03-let-go")
        button("Calendar").tap(); sleep(3); snap("d04-calendar"); check(button("New event").exists, "the calendar opens")
        button("Close").tap(); sleep(2)
        button("New message").tap(); sleep(3); snap("d05-new"); check(composing, "a new message opens")
        app.typeText("ana"); sleep(2); snap("d06-suggest"); check(says("Ana Ruiz"), "it finishes the address")
        button("Close").tap(); sleep(2); snap("d07-closed")
        if !button("Menu").isHittable, button("Discard").exists { button("Discard").tap(); sleep(2) }
        check(button("Menu").isHittable, "and closes")
    }
}
