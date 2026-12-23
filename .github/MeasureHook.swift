import SwiftUI

@MainActor private func scrollViews(_ v: NSView?) -> [NSScrollView] {
    guard let v else { return [] }
    return (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap { scrollViews($0) }
}

/// Steps through emails while the screen is recorded, and writes down when each step was.
@MainActor func measureSteps(_ model: AppModel, _ ui: MacUI) async {
    guard let to = UserDefaults.standard.string(forKey: "measureTo") else { return }
    let dir = URL(fileURLWithPath: to)
    func mark(_ name: String, _ text: String) { try? text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8) }
    if UserDefaults.standard.bool(forKey: "snapshotDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
    NSApp.activate()
    try? await Task.sleep(for: .seconds(8))
    await model.select(mailbox: "all"); ui.sidebar = "all"
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let screen = window.screen else { return }
    window.setFrame(screen.visibleFrame, display: true)
    try? await Task.sleep(for: .seconds(5))
    let ids = model.threads.filter { $0.id.hasPrefix("big-") }.map(\.id)
    ui.selectedThread = ids[0]
    try? await Task.sleep(for: .seconds(3))
    let pane = scrollViews(window.contentView).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }!
    let f = window.convertToScreen(pane.convert(pane.bounds, to: nil)), s = screen.frame
    mark("ready", "\((f.minX - s.minX) / s.width) \((s.maxY - f.maxY) / s.height) \(f.width / s.width) \(f.height / s.height)")
    while !FileManager.default.fileExists(atPath: dir.appending(path: "go").path) { try? await Task.sleep(for: .milliseconds(50)) }
    var log = ""
    func step(_ phase: String, _ id: String, _ wait: Int) async {
        log += "\(phase) \(Date.now.timeIntervalSince1970) \(id)\n"
        ui.selectedThread = id
        try? await Task.sleep(for: .milliseconds(wait))
    }
    for id in ids[1...15] { await step("new", id, 1500) }
    for id in ids[1...14].reversed() { await step("again", id, 1400) }
    for id in ids[2...11] {
        pane.contentView.scroll(to: NSPoint(x: 0, y: 900)); pane.reflectScrolledClipView(pane.contentView)
        try? await Task.sleep(for: .milliseconds(500))
        await step("scrolled", id, 600)
    }
    for id in ids[12...41] { await step("fast", id, 60) }
    try? await Task.sleep(for: .milliseconds(800))
    log += "end \(Date.now.timeIntervalSince1970) \(pane.contentView.bounds.minY)\n"
    mark("steps", log)
    try? await Task.sleep(for: .seconds(6))
    NSApp.terminate(nil)
}
