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
