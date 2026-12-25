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

    func testDone() {
        continueAfterFailure = true
        start(["-startPlace", "inbox"])
        let ana = row("Q1 roadmap")
        drag(60, ana.frame.midY, by: 60); check(ana.exists && !inThread, "a short pull to the right does nothing")
        drag(60, ana.frame.midY, by: 200, held: "t07-held-done"); sleep(1); snap("t08-done")
        check(!row("Q1 roadmap").exists, "far to the right is Done")
        if button("Undo").exists { button("Undo").tap(); sleep(3); snap("t08b-undone"); check(row("Q1 roadmap").exists, "Undo brings it back") } else { print("TAP no Undo button") }
        drag(330, row("Lumen Studio").frame.midY, by: -180); sleep(1)
        check(says("Tomorrow"), "far to the left asks until when")
        print("TAP buttons \(app.buttons.allElementsBoundByIndex.map { "\($0.label) \(Int($0.frame.minY))" }.suffix(6))")
        row("Tomorrow morning").tap(); sleep(3); snap("t08c-snoozed")
        check(!row("Lumen Studio").exists, "picking a time snoozes it")
    }
}
