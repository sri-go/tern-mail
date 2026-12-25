import AppKit
import ApplicationServices
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, name as CFString, &v); return v }
func walk(_ e: AXUIElement, _ deep: Int = 0) {
    let role = get(e, "AXRole") as? String ?? ""
    if role == "AXMenuBar" || deep > 40 { return }
    let t = ["AXTitle", "AXDescription", "AXValue"].compactMap { get(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " / ")
    var p = CGPoint.zero, s = CGSize.zero
    if let v = get(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = get(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    if role == "AXScrollArea" || (!t.isEmpty && p.x < 380) { print("LOOK \(role) \(t.prefix(60)) \(Int(p.x)),\(Int(p.y)) \(Int(s.width))x\(Int(s.height))") }
    for c in get(e, "AXChildren") as? [AXUIElement] ?? [] { walk(c, deep + 1) }
}
walk(app); print("LOOK end")
