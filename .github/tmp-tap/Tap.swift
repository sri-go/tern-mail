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
        if sheet { button("Cancel").tap(); sleep(2) }
        check(ana.isHittable, "back in the list")
        drag(60, ana.frame.midY, by: 200, held: "t07-held-done"); sleep(1); snap("t08-done")
        check(!row("Q1 roadmap").exists, "far to the right is Done")

        // Scrolling, and scrolling that starts on a row.
        drag(200, 600, by: 4, -300); snap("t09-scrolled"); check(!inThread, "scrolling opens nothing")
        drag(200, 300, by: 4, 330, speed: 1200); sleep(1)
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

    func testCleanup() {
        continueAfterFailure = true
        start(["-startPlace", "inbox"])
        button("Clean Up").tap(); sleep(3); snap("c01-list")
        check(says("hello@gildedspoon.example"), "the list shows whole addresses")
        row("Dune & Harbor").tap(); sleep(2); snap("c02-sender"); check(says("Their emails"), "a tap opens the sender")
        button("Back").tap(); sleep(2); check(says("You never open"), "Back goes to the list")
        let archive = button("Auto-archive mail from Dune & Harbor"); check(archive.isHittable, "Auto-archive is in the row")
        archive.tap(); sleep(3); snap("c03-archived"); check(says("Handled"), "Auto-archive handles it")
        row("Handled").tap(); sleep(1); snap("c04-handled"); let undo = button("Undo for Dune & Harbor"); check(undo.exists, "Handled unfolds")
        if undo.exists { undo.tap(); sleep(3); snap("c05-undone"); check(button("Auto-archive mail from Dune & Harbor").exists, "Undo brings it back") }
        button("Close").tap(); sleep(2); check(button("Menu").isHittable, "Close goes back to the inbox")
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
        sleep(15); snap("d01-today"); check(says("Standup") || says("for the rest of the day"), "Today shows the day")
        button("Calendar").tap(); sleep(3); snap("d04-calendar"); check(button("New event").exists, "the calendar opens")
        button("Close").tap(); sleep(2)
        button("New message").tap(); sleep(3); snap("d05-new"); check(composing, "a new message opens")
        app.typeText("ana"); sleep(2); snap("d06-suggest"); check(says("Ana Ruiz"), "it finishes the address")
        button("Close").tap(); sleep(2); snap("d07-closed")
        if !button("Menu").isHittable, button("Discard").exists { button("Discard").tap(); sleep(2) }
        check(button("Menu").isHittable, "and closes")
    }

    func testDone() {
        continueAfterFailure = true
        start(["-startPlace", "inbox"])
        let y = row("Q1 roadmap").frame.midY
        drag(60, y, by: 200)
        button("Undo").tap(); print("TAP undo tapped"); sleep(4); snap("u1-undone"); check(row("Q1 roadmap").exists, "Undo brings it back")

        drag(330, row("Lumen Studio").frame.midY, by: -180); sleep(1)
        row("Tomorrow morning").tap(); usleep(600_000); snap("u2-snoozed"); check(button("Undo").exists, "snoozing offers Undo"); sleep(2)
        check(!row("Lumen Studio").exists, "a swipe left and a time snoozes it")

        row("CI Bot").press(forDuration: 1.2); sleep(1); button("Snooze").tap(); sleep(2)
        row("Tomorrow morning").tap(); sleep(3); check(!row("CI Bot").exists, "Snooze in the menu snoozes it")

        row("Dinner Thursday").tap(); sleep(3); button("Snooze").tap(); sleep(2)
        row("Tomorrow morning").tap(); sleep(3); snap("u3-from-email")
        check(!inThread && !row("Dinner Thursday").exists, "Snooze in an email snoozes it and goes back")

        row("Priya Shah").press(forDuration: 1.2); sleep(1); button("Select").tap(); sleep(1)
        row("Fast Web Weekly").tap(); sleep(1); button("Snooze").tap(); sleep(2)
        row("Tomorrow morning").tap(); sleep(3); snap("u4-selected")
        check(!row("Priya Shah").exists && !row("Fast Web Weekly").exists, "Snooze on two selected emails")
        row("Skyway Air").tap(); sleep(3); button("Done").tap(); sleep(3); snap("u5-done-in-email")
        check(!inThread && !row("Skyway Air").exists, "Done in an email")
    }
}
