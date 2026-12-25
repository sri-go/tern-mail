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

    func launch(_ more: [String]) {
        app.launchArguments = ["-serverURL", "http://localhost:8787", "-demoSignIn", "YES"] + more
        app.launch(); sleep(15)
    }

    func testSwipes() {
        continueAfterFailure = true
        app.activate()
        open("Re: Q1 roadmap draft")
        var leo = middle("leo@northpeak.example")
        drag(120, leo.y, by: 140); sleep(6); snap("01-reply")
        check(composing, "right on Leo's email replies")
        let to = app.textFields.allElementsBoundByIndex.map { "\($0.label)=\($0.value ?? "")" }.joined(separator: " | "); print("TAP to: \(to)")
        check(to.contains("Leo Martin") && !to.contains("Ana"), "to Leo, not Ana"); shut("reply")
        drag(120, leo.y, by: 65, speed: 2500, hold: 0); print("TAP a short flick opens: \(composing)"); shut("flick")
        // iOS's own way back from anywhere, on what isn't an email.
        drag(120, 135, by: 260, speed: 900); snap("02-back"); print("TAP back from the title: \(!inThread)")

        // Letters so large that the thread is several screens long.
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let row = app.staticTexts["Re: Q1 roadmap draft"].firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { drag(200, 600, by: 0, -250) }
        row.tap(); sleep(4); snap("03-large"); check(inThread, "open")
        let title = middle("Re: Q1 roadmap draft")
        drag(150, 550, by: 15, -300); snap("04-scrolled")
        let now = app.staticTexts["Re: Q1 roadmap draft"].firstMatch
        check(!composing && (!now.exists || now.frame.midY < title.y - 150), "scrolls from an email: \(title.y) to \(now.exists ? now.frame.midY : -1)")
        // Leaning, but more down than across.
        drag(100, 600, by: 90, -200); check(!composing, "a leaning scroll isn't a swipe"); snap("05-leaning")
        for _ in 0..<4 where !app.staticTexts["leo@northpeak.example"].firstMatch.exists { drag(200, 500, by: 0, -150) }
        leo = CGPoint(x: 0, y: min(max(app.staticTexts["leo@northpeak.example"].firstMatch.frame.midY, 200), 650))
        drag(120, leo.y, by: 140, held: "06-held-large"); sleep(2); check(composing, "right on a long email replies"); snap("07-large-reply")
    }
}
