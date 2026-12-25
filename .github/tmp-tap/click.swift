import AppKit
import ApplicationServices

// Clicks and types in the Mac app like a person would. swiftc click.swift -o click && ./click <pid>
let pid = pid_t(CommandLine.arguments[1])!
let app = AXUIElementCreateApplication(pid)
let source = CGEventSource(stateID: .hidSystemState)

func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, name as CFString, &v); return v }
func text(_ e: AXUIElement) -> String { ["AXTitle", "AXDescription", "AXValue", "AXHelp", "AXLabel"].compactMap { get(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " / ") }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = get(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = get(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
struct Item { let role, text: String; let frame: CGRect }
func walk(_ e: AXUIElement, _ deep: Int = 0, _ out: inout [Item]) {
    guard deep < 40 else { return }
    let role = get(e, "AXRole") as? String ?? ""
    if role == "AXMenuBar" { return }
    let t = text(e); if !t.isEmpty { out.append(Item(role: role, text: t, frame: frame(e))) }
    for c in get(e, "AXChildren") as? [AXUIElement] ?? [] { walk(c, deep + 1, &out) }
}
func all() -> [Item] { var out: [Item] = []; walk(app, 0, &out); return out }
func find(_ words: String, _ role: String? = nil) -> Item? { all().first { $0.text.contains(words) && (role == nil || $0.role == role) && $0.frame.width > 0 } }
func has(_ words: String) -> Bool { find(words) != nil }
func wait(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
var failed = 0
func check(_ ok: Bool, _ what: String) { print("TAP CHECK \(ok ? "ok" : "FAILED") \(what)"); if !ok { failed += 1; snap("failed-\(failed)") } }
func snap(_ name: String) { let p = Process(); p.launchPath = "/usr/sbin/screencapture"; p.arguments = ["-x", "shots/click-\(name).png"]; p.launch(); p.waitUntilExit() }
func mouse(_ type: CGEventType, _ at: CGPoint, _ flags: CGEventFlags = [], _ button: CGMouseButton = .left, count: Int64 = 1) {
    let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button)!
    e.flags = flags; e.setIntegerValueField(.mouseEventClickState, value: count); e.post(tap: .cghidEventTap)
}
func click(_ at: CGPoint, _ flags: CGEventFlags = []) {
    mouse(.mouseMoved, at); wait(0.15); mouse(.leftMouseDown, at, flags); wait(0.06); mouse(.leftMouseUp, at, flags); wait(1.0)
}
func click(_ words: String, _ flags: CGEventFlags = [], role: String? = nil, dx: CGFloat? = nil) {
    guard let it = find(words, role) else { return check(false, "\(words) is there to click") }
    click(CGPoint(x: dx.map { it.frame.minX + $0 } ?? it.frame.midX, y: it.frame.midY), flags)
}
func drag(_ a: CGPoint, _ b: CGPoint) {
    mouse(.mouseMoved, a); wait(0.3); mouse(.leftMouseDown, a); wait(0.1)
    for i in 1...20 { let t = CGFloat(i) / 20; mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)); wait(0.02) }
    mouse(.leftMouseUp, b); wait(0.8)
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!; e.flags = flags; e.post(tap: .cghidEventTap); wait(0.04) }
    wait(0.6)
}
func type(_ s: String) {
    for c in s { for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)!; e.flags = []; e.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array(String(c).utf16)); e.post(tap: .cghidEventTap) }; wait(0.05) }
    wait(0.8)
}
let esc: CGKeyCode = 53, ret: CGKeyCode = 36, e: CGKeyCode = 14, j: CGKeyCode = 38, r: CGKeyCode = 15, k: CGKeyCode = 40, z: CGKeyCode = 6, a: CGKeyCode = 0, x: CGKeyCode = 7, f: CGKeyCode = 3
func window() -> CGRect { (get(app, "AXWindows") as? [AXUIElement])?.first.map(frame) ?? .zero }
/// How many things say it: a row, and the title of the open email.
func times(_ words: String) -> Int { all().filter { $0.text.contains(words) }.count }

for _ in 0..<30 { if has("Lumen Studio") { break }; wait(1) }
print("TAP trusted \(AXIsProcessTrusted()) window \(window())")
for i in all().prefix(90) { print("TAP item \(i.role) \(i.text.prefix(70)) \(i.frame.integral)") }
snap("01-start")

click("Lumen Studio"); snap("02-lumen"); check(has("Invoice 1042.pdf"), "a click opens the email")
click("CI Bot", .maskCommand); snap("03-two"); check(has("2 selected"), "command-click selects two")
click("Skyway Air", .maskShift); snap("04-range"); print("TAP range: \(all().first { $0.text.contains("selected") }?.text ?? "none")")
key(esc); check(!has(" selected"), "Esc lets go of them")
click("Ana Ruiz"); check(has("Estimates look about right"), "a click opens Ana")
key(j); snap("05-down"); check(has("trip to Lisbon") || has("Skyway"), "J goes down")
key(126); check(has("Estimates look about right"), "the up arrow goes back")
key(e); wait(1); snap("06-done"); check(!has("Ana Ruiz, ") && times("Q1 roadmap draft") == 0, "E is Done")
key(z); wait(1.5); snap("07-undone"); check(times("Q1 roadmap draft") > 0, "Z brings it back")
click("Ana Ruiz")
key(r); wait(1.5); snap("08-reply"); check(has("Send later"), "R opens a reply")
type("Sounds good."); snap("09-typed"); check(has("Sounds good."), "typing goes into it")
key(esc); wait(1); snap("10-closed")
click("Search", role: "AXButton"); type("noodle"); snap("11-search")
key(ret); wait(1); snap("12-search-list"); check(has("Dinner on Saturday"), "search finds the noodle place"); key(125); snap("13-search-down")
key(esc); wait(1); snap("14-search-closed"); check(has("CI Bot"), "Esc brings the inbox back")
key(k, .maskCommand); type("sent"); snap("15-palette"); check(has("Maya Brooks") && !has("Marked as done"), "what you type for the palette stays out of the mail"); key(ret); wait(1.5); snap("16-sent"); check(has("Dinner on Saturday"), "the palette goes to Sent"); key(125); wait(1); check(has("Lunch last week"), "and the arrows work after it")
// The sidebar, the column's edge and the window itself.
click("Show sidebar", role: "AXButton")
wait(0.5); snap("19-sidebar"); check(has("All mail"), "the sidebar opens")
click("Starred", role: "AXButton"); snap("20-starred"); for i in all() where i.frame.minX < 190 { print("TAP side \(i.role) \(i.text.prefix(50)) \(i.frame.integral)") }; click("Inbox", role: "AXButton"); wait(1); check(has("CI Bot"), "the sidebar goes to the inbox")
if let row = find("CI Bot", "AXButton") ?? find("CI Bot") {
    let edge = row.frame.maxX; let y = window().midY + 60
    for d in [0, 1, 2, -1] as [CGFloat] {
        drag(CGPoint(x: edge + d, y: y), CGPoint(x: edge + 70, y: y))
        if let now = find("CI Bot", "AXButton") ?? find("CI Bot"), now.frame.maxX > edge + 20 { print("TAP CHECK ok the column's edge drags: \(edge) to \(now.frame.maxX)"); break }
        if d == -1 { check(false, "the column's edge drags") }
    }
    snap("21-wider")
    mouse(.mouseMoved, CGPoint(x: row.frame.midX, y: row.frame.midY)); wait(0.2)
    mouse(.rightMouseDown, CGPoint(x: row.frame.midX, y: row.frame.midY), [], .right); mouse(.rightMouseUp, CGPoint(x: row.frame.midX, y: row.frame.midY), [], .right); wait(1)
    snap("22-menu"); check(has("Snooze"), "the right button opens the menu"); key(esc)
}
// Clean Up, a page of the window.
click("Clean Up", role: "AXButton"); wait(2); snap("30-cleanup"); check(has("hello@gildedspoon.example"), "Clean Up opens on the first sender")
click("Dune & Harbor", role: "AXButton"); snap("31-second"); check(times("Dune & Harbor") > 1 && !has("hello@gildedspoon.example"), "a click opens another sender")
key(125); check(times("Northwind Rewards") > 1, "the down arrow goes to the next"); key(k); check(times("Dune & Harbor") > 1, "K goes back up")
key(e); wait(1); check(!has("Marked as done") && !has("Handled"), "E does nothing to a sender")
click("Auto-archive", role: "AXButton"); wait(1.5); snap("32-archived"); check(has("Auto-archived") && has("Handled"), "Auto-archive moves it to Handled")
click("Undo", role: "AXButton"); wait(1.5); snap("33-undone"); check(has("None of 4 opened"), "Undo brings it back")
if let mail = all().last(where: { $0.role == "AXButton" && $0.frame.minX > (find("Auto-archive", "AXButton")?.frame.minX ?? 0) - 120 && $0.frame.height > 30 && $0.frame.width > 250 }) { click(CGPoint(x: mail.frame.midX, y: mail.frame.midY)); wait(1); snap("34-email"); check(!has("Their emails"), "a click opens one of their emails"); key(esc); check(has("Their emails"), "Esc goes back to the sender") } else { check(false, "their emails are there to click") }
click("Inbox", role: "AXButton"); wait(1); check(has("CI Bot"), "and back to the inbox")
let was = window(); drag(CGPoint(x: was.minX + 260, y: was.minY + 12), CGPoint(x: was.minX + 320, y: was.minY + 42)); print("TAP window from \(was.origin) to \(window().origin)"); snap("23-moved")
check(window().origin != was.origin, "the top of the window drags it")
key(8); wait(1); snap("24-compose"); check(has("New message"), "C opens a new message")
print("TAP done, \(failed) failed")
