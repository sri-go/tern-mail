import XCTest

final class Tap: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "dev.tern.mail.ios")

    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/taps/\(name).png"))
    }
    func check(_ ok: Bool, _ what: String) { print("TAP CHECK \(ok ? "ok" : "FAILED") \(what)"); XCTAssert(ok, what) }
    var composing: Bool { app.buttons["Send"].firstMatch.exists }
    var inThread: Bool { app.buttons["Snooze"].firstMatch.exists }

    /// A finger from one place to another, in points, and a picture while it's still down.
    func drag(_ x: CGFloat, _ y: CGFloat, by dx: CGFloat, _ dy: CGFloat = 0, speed: CGFloat = 400, hold: TimeInterval = 0.3, held: String? = nil) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        if let held { DispatchQueue.global().asyncAfter(deadline: .now() + 3) { self.snap(held) } }
        origin.withOffset(CGVector(dx: x, dy: y))
            .press(forDuration: 0.03, thenDragTo: origin.withOffset(CGVector(dx: x + dx, dy: y + dy)), withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: held == nil ? hold : 6)
        sleep(2)
    }
    func fields() -> String {
        let all = app.textFields.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "")" } + app.textViews.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "")" }
            + app.staticTexts.allElementsBoundByIndex.map(\.label) + app.buttons.allElementsBoundByIndex.map(\.label)
        return all.joined(separator: " | ")
    }
    func shut(_ what: String) {
        guard composing else { return }
        app.buttons["Close"].firstMatch.tap(); sleep(2)
        check(!composing, "closed \(what)")
    }
    func open(_ subject: String) {
        let row = app.staticTexts[subject].firstMatch
        check(row.waitForExistence(timeout: 60), "\(subject) in the list")
        row.tap(); sleep(4)
        check(inThread, "\(subject) open")
    }
    func middle(_ text: String) -> CGPoint {
        let it = app.staticTexts[text].firstMatch
        return it.waitForExistence(timeout: 10) ? CGPoint(x: it.frame.midX, y: it.frame.midY) : .zero
    }

    func testSwipes() {
        continueAfterFailure = true
        app.activate()
        open("Re: Q1 roadmap draft"); snap("01-thread")
        let leo = middle("leo@northpeak.example"), ana = middle("ana@northpeak.example")
        print("TAP leo \(leo) ana \(ana) width \(app.frame.width)")

        drag(120, leo.y, by: 40); check(!composing && inThread, "a short pull does nothing")
        drag(120, leo.y, by: 140, held: "02-held-reply"); snap("03-reply")
        check(composing, "right on Leo's email replies"); var now = fields(); print("TAP reply: \(now)")
        check(now.contains("Leo Martin") && now.contains("Re: Q1 roadmap draft"), "to Leo, not Ana"); shut("reply")
        drag(300, ana.y, by: -140, held: "04-held-forward"); sleep(1); snap("05-forward")
        check(composing, "left on Ana's email forwards"); now = fields(); print("TAP forward: \(now)")
        check(now.contains("Fwd: ") , "it's a forward"); shut("forward")
        // Out past the mark and back again: on its way there, it changes its mind.
        drag(120, leo.y, by: 60, speed: 100); check(!composing, "a slow pull short of the mark does nothing")
        drag(120, leo.y, by: 60, speed: 1500, hold: 0); print("TAP a short flick opens: \(composing)"); shut("flick")

        let before = middle("leo@northpeak.example").y
        drag(200, 600, by: 10, -250); let after = middle("leo@northpeak.example").y
        check(!composing && after < before - 20 || after == 0, "scrolls from an email: \(before) to \(after)"); snap("06-scrolled")
        drag(200, 400, by: 10, 250)
        drag(1, 500, by: 300, speed: 800); snap("07-edge"); check(!inThread && !composing, "the left edge goes back")
        if inThread { app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(2) }

        // The sale email is HTML, so a finger there is on the web view.
        let promo = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'winter sale' OR label CONTAINS[c] '30%'")).firstMatch
        print("TAP promo \(promo.waitForExistence(timeout: 10)) \(promo.exists ? promo.label : "")")
        if !promo.exists { drag(200, 600, by: 0, -300) }
        app.launchArguments = ["-serverURL", "http://localhost:8787", "-demoSignIn", "YES", "-startTab", "pictures"]
        app.launch(); sleep(20); snap("08-html")
        check(inThread, "the sale email is open")
        let page = app.webViews.firstMatch; print("TAP web \(page.exists ? "\(page.frame)" : "none")")
        let y = page.exists ? min(page.frame.midY, 520) : 450
        drag(120, y, by: 140, held: "09-held-html"); snap("10-html-reply"); check(composing, "right on HTML replies"); shut("html reply")
        drag(300, y, by: -140, held: "11-held-html-left"); sleep(2); check(composing, "left on HTML forwards"); snap("12-html-forward"); shut("html forward")
        let top = page.frame.minY
        drag(200, y, by: 0, -200); print("TAP html scrolled from \(top) to \(page.frame.minY)")
        drag(200, y, by: 0, 300)
        // Not on an email: iOS's own way back, from anywhere.
        drag(150, 180, by: 220, speed: 800); snap("13-title"); print("TAP back from the title: \(!inThread)")
    }
}
