import AppKit
// type:text  key:code  cmd:code  click:x,y  wait:seconds  shot:name
func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap); usleep(40_000) }
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down); e?.flags = flags; post(e) }
}
for arg in CommandLine.arguments.dropFirst() {
    let parts = arg.split(separator: ":", maxSplits: 1).map(String.init)
    switch parts[0] {
    case "type":
        for c in parts[1] {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                var u = Array(String(c).utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u); e?.flags = []; post(e)
            }
            usleep(60_000)
        }
    case "key": key(CGKeyCode(Int(parts[1])!))
    case "cmd": key(CGKeyCode(Int(parts[1])!), .maskCommand)
    case "click":
        let n = parts[1].split(separator: ",").map { Double($0)! }, p = CGPoint(x: n[0], y: n[1])
        post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)); usleep(300_000)
        post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left))
        post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left))
    case "wait": usleep(UInt32(Double(parts[1])! * 1_000_000))
    case "shot":
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "shots/\(parts[1]).png"]; try? p.run(); p.waitUntilExit()
    default: print("?", arg)
    }
}
