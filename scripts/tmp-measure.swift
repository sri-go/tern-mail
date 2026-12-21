import AppKit
import WebKit
let src = try! String(contentsOfFile: "ios/Tern/MailHTMLView.swift", encoding: .utf8)
let new = src.components(separatedBy: "static let measureScript = \"\"\"\n")[1].components(separatedBy: "\"\"\"")[0]
let old = "(() => { const b = document.body; if (!b) return 0; const s = getComputedStyle(b); return Math.ceil(b.scrollHeight + parseFloat(s.marginTop) + parseFloat(s.marginBottom)); })()"
final class Nav: NSObject, WKNavigationDelegate {
    var done: (() -> Void)?
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { done?() }
}
@MainActor func run() async {
    let lines = String(repeating: "x<br>", count: 30)
    let bodies = ["text": String(repeating: "<p>hello</p>", count: 20), "fixed": "<div style='height:50px'>\(lines)</div>", "float": "<div style='float:left'>\(lines)</div>", "table": "<body style='margin:0'><table height='100%' width='100%'><tr><td>\(lines)</td></tr></table></body>"]
    for (name, body) in bodies {
        for (kind, script) in [("old", old), ("new", new)] {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 80), configuration: config)
            let window = NSWindow(contentRect: w.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView?.addSubview(w); window.orderFront(nil)
            let nav = Nav(); w.navigationDelegate = nav
            await withCheckedContinuation { c in nav.done = { c.resume() }; w.loadHTMLString("<meta name=x><style>body { margin: 16px; font: 15px/1.45 -apple-system }</style>" + body, baseURL: nil) }
            var out: [Double] = []
            for i in 1...5 {
                let v: Any? = await withCheckedContinuation { c in w.evaluateJavaScript(script, in: nil, in: .defaultClient) { r in c.resume(returning: try? r.get()) } }
                let h = v as? Double ?? -1
                out.append(h)
                w.frame = CGRect(x: 0, y: 0, width: 600 + Double(i), height: max(h, 80))
                try? await Task.sleep(for: .milliseconds(150))
            }
            print("MEASURE", name, kind, out)
        }
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in await run() }
app.run()
