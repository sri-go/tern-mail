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

    func testGrow() {
        start(["-startPlace", "inbox", "-slowGrow", "YES"])
        let ana = row("Q1 roadmap"); _ = ana.waitForExistence(timeout: 30)
        ana.tap(); for i in 1...6 { snap("g-open\(i)"); usleep(700_000) }
        sleep(8); app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 34, dy: 88)).tap()
        for i in 1...7 { snap("g-close\(i)"); usleep(700_000) }
        sleep(4); snap("g-after")
    }

    func testEdge() {
        continueAfterFailure = true
        for variant in 0...3 {
            start(["-startPlace", "inbox", "-edgeVariant", "\(variant)"])
            for n in 1...4 {
                row(n % 2 == 0 ? "Dinner Thursday" : "Q1 roadmap").tap(); sleep(2)
                if n == 3 { button("Back").tap(); sleep(2); row("Q1 roadmap").tap(); sleep(2) }
                drag(1, [420, 500, 420, 600][n - 1], by: 260, speed: [700, 500, 700, 1400][n - 1])
                print("TAP edge variant \(variant) swipe \(n) \(inThread ? "STAYED" : "went back")")
                if inThread { snap("e\(variant)-\(n)"); button("Back").tap(); sleep(2) }
            }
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
        drag(1, 420, by: 260, speed: 700); snap("t04-edge")
        check(!inThread && ana.isHittable, "a swipe from the left edge goes back")

        if inThread { button("Back").tap(); sleep(2) }
        // Pulling a row.
        let y = ana.frame.midY
        drag(140, y, by: 50); check(ana.exists && !says("Snooze until"), "a short pull does nothing")
        drag(330, y, by: -180, held: "t05-held-snooze"); sleep(1); snap("t06-snooze")
        let sheet = says("Tomorrow"); check(sheet, "far to the left asks until when")
        if sheet { if let close = app.buttons.matching(identifier: "Close").allElementsBoundByIndex.last(where: \.isHittable) { close.tap() }; sleep(1) }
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

    func testPlaces() {
        continueAfterFailure = true
        start(["-startPlace", "inbox"])
        let h = app.frame.height, w = app.frame.width
        drag(w / 2, h - 42, by: 60, speed: 120, press: 0.2, held: "p01-held-bar"); snap("p02-bar")
        button("Menu").tap(); sleep(1); snap("p03-menu")
        row("Sent").tap(); sleep(2); check(says("Dinner on Saturday?"), "the menu opens Sent")
        drag(1, 420, by: 240); snap("p04-edge-menu"); check(row("Settings").isHittable, "the left edge opens the menu")
        if !row("Inbox").exists { button("Menu").tap(); sleep(1) }
        row("Inbox").tap(); sleep(2); check(row("Lumen Studio").isHittable, "and goes to the inbox")

        // Pull down to search, type, open what's found and come back.
        drag(200, 320, by: 0, 260, speed: 500, held: "p05-held-pull"); sleep(1); snap("p06-search")
        let pulled = says("Search your mail")
        check(pulled, "pulling down opens search")
        if !pulled { button("Search").tap(); sleep(1) }
        app.typeText("noodle"); sleep(3); snap("p07-found")
        check(says("noodle"), "it finds the noodle place")
        let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS 'noodle place on'")).firstMatch; if hit.exists { hit.tap(); sleep(3); snap("p08-from-search"); check(inThread, "a result opens") }
        if inThread { button("Back").tap(); sleep(2); snap("p09-back-in-search"); check(!inThread, "back to the results") }
        if let close = app.buttons.matching(identifier: "Close").allElementsBoundByIndex.last(where: \.isHittable) { close.tap(); sleep(1) }
        check(button("Menu").isHittable, "search closes")

        // In an email: right replies, left forwards.
        row("Dinner Thursday").tap(); sleep(3)
        drag(120, 290, by: 160, held: "p10-held-reply"); sleep(1); snap("p11-reply"); check(composing && says("Maya"), "a pull to the right replies")
        if composing { app.textViews.firstMatch.tap(); sleep(1); app.typeText("Yes"); sleep(1); snap("p12-typed") }
        let to = app.textFields["To"].firstMatch
        if to.exists { to.tap(); sleep(1); app.typeText("leo"); sleep(1); snap("p12b-to"); print("TAP to field: \(to.value ?? "none")"); check("\(to.value ?? "")".contains(">, leo"), "a tap on To lets you add someone") }
        if button("Close").exists { button("Close").tap() }; sleep(2); snap("p13-after-close")
        drag(300, 290, by: -160); sleep(2); snap("p14-forward"); check(composing, "a pull to the left forwards")
        if button("Close").exists { button("Close").tap(); sleep(2) }
        if inThread { button("Back").tap(); sleep(2) }
        check(button("Menu").isHittable, "back to the inbox")
    }

    func testToday() {
        continueAfterFailure = true
        start(["-startTab", "today", "-clock", "9:05"])
        snap("d01-today"); check(says("Standup"), "Today shows the day")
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
