import AppKit
import ApplicationServices
// usage: tmp-click <pid> dump | click <role-substring> <name> [xfraction] | title
let pid = pid_t(CommandLine.arguments[1])!
let app = AXUIElementCreateApplication(pid)
func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v }
func text(_ e: AXUIElement) -> String { ["AXTitle", "AXDescription", "AXValue"].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: "|") }
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
var found: [(AXUIElement, [AXUIElement])] = []
func walk(_ e: AXUIElement, _ path: [AXUIElement], _ visit: (AXUIElement, [AXUIElement]) -> Void) {
    visit(e, path)
    guard path.count < 30, role(e) != "AXMenuBar", role(e) != "AXWebArea" else { return }
    for c in attr(e, "AXChildren") as? [AXUIElement] ?? [] { walk(c, path + [e], visit) }
}
switch CommandLine.arguments[2] {
case "title":
    for w in attr(app, "AXWindows") as? [AXUIElement] ?? [] { print("WINDOW", text(w), frame(w)) }
case "dump":
    walk(app, []) { e, p in let t = text(e); if !t.isEmpty { print(String(repeating: " ", count: p.count), role(e), t.prefix(80), frame(e), (attr(e, "AXSelected") as? Bool) == true ? "SELECTED" : "") } }
default:
    // The sidebar row or tab that holds this text.
    let want = CommandLine.arguments[4], kind = CommandLine.arguments[3], x = CommandLine.arguments.count > 5 ? Double(CommandLine.arguments[5])! : 0.5
    var hit: CGRect?
    walk(app, []) { e, p in
        guard hit == nil, text(e).split(separator: "|").contains(where: { $0 == want || $0.hasPrefix(want + ",") }) else { return }
        if kind == "row", let row = p.last(where: { role($0) == "AXRow" }), frame(row).minX < 300, frame(row).width < 300 { hit = frame(row) }
        if kind == "tab" || kind == "right", role(e) == "AXButton" { hit = frame(e) }
    }
    if kind == "drag" { walk(app, []) { e, p in
        guard hit == nil, text(e).split(separator: "|").contains(where: { $0 == want || $0.hasPrefix(want + ",") }), role(e) == "AXButton" else { return }
        hit = frame(e) } }
    guard let hit else { print("NOT FOUND", want); exit(1) }
    let at = CGPoint(x: hit.minX + hit.width * x, y: hit.midY)
    print(kind, want, hit, at)
    if kind == "drag" {
        // drag <name> <xfraction> <dx> <hold ms> <rest ms> [dy]
        let a = CommandLine.arguments, dx = Double(a[6])!, hold = UInt32(a[7])!, rest = UInt32(a[8])!, dy = a.count > 9 ? Double(a[9])! : 0
        func post(_ t: CGEventType, _ x: Double, _ y: Double) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap) }
        post(.mouseMoved, at.x, at.y); usleep(80_000)
        post(.leftMouseDown, at.x, at.y); usleep(hold * 1000)
        for i in 1...30 { post(.leftMouseDragged, at.x + dx * Double(i) / 30, at.y + dy * Double(i) / 30); usleep(12_000) }
        usleep(rest * 1000)
        post(.leftMouseUp, at.x + dx, at.y + dy); usleep(80_000)
        exit(0)
    }
    if kind == "right" {
        for type in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .right)?.post(tap: .cghidEventTap); usleep(80_000) }
        exit(0)
    }
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}
