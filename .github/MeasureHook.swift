import SwiftUI

@MainActor private func mark(_ name: String, _ text: String = "") {
    let dir = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "measureTo") ?? "/tmp")
    try? text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
}

@MainActor func measureSteps(_ model: AppModel, _ ui: MacUI) async {
    guard UserDefaults.standard.string(forKey: "measureTo") != nil, UserDefaults.standard.bool(forKey: "measureSteps") else { return }
    try? await Task.sleep(for: .seconds(14))
    // Other emails than those that were just open, from all mail.
    await model.select(mailbox: "all")
    ui.sidebar = "all"
    try? await Task.sleep(for: .seconds(2))
    let ids = model.threads.filter { $0.id.hasPrefix("big-") }.map(\.id)
    var painted = 0
    let watch = NotificationCenter.default.addObserver(forName: .init("measurePainted"), object: nil, queue: .main) { _ in MainActor.assumeIsolated { painted += 1 } }
    defer { NotificationCenter.default.removeObserver(watch) }
    func open(_ list: [String]) async -> [Double] {
        var times: [Double] = []
        for id in list {
            let was = painted, start = ContinuousClock.now
            ui.selectedThread = id
            while painted == was, ContinuousClock.now - start < .seconds(3) { try? await Task.sleep(for: .milliseconds(2)) }
            let took = ContinuousClock.now - start
            times.append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000)
            try? await Task.sleep(for: .milliseconds(250))
        }
        return times
    }
    func line(_ t: [Double]) -> String { let s = t.sorted(); return "median \(Int(s[s.count / 2])) ms, p90 \(Int(s[s.count * 9 / 10])) ms, max \(Int(s.last ?? 0)) ms, n \(s.count)" }
    mark("ready")
    try? await Task.sleep(for: .seconds(2))
    let first = await open(Array(ids[2..<62]))
    mark("shown", "\(ui.selectedThread ?? "") ")
    try? await Task.sleep(for: .seconds(2))
    let again = await open(Array(ids[2..<62].reversed()))
    mark("opened", "first \(line(first)); again \(line(again))")
}

@MainActor func measureState(_ model: AppModel) async {
    NSApp.activate()
    Task {
        // A file called quit ends the app the way a person would, which a signal doesn't.
        let dir = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "measureTo") ?? "/tmp")
        while !FileManager.default.fileExists(atPath: dir.appending(path: "quit").path) { try? await Task.sleep(for: .milliseconds(500)) }
        NSApp.terminate(nil)
    }
    for i in 0..<6 {
        mark("state\(i)", "signedIn \(model.signedIn) token \(UserDefaults.standard.string(forKey: "debugToken")?.count ?? -1) threads \(model.threads.count) offline \(Connection.shared.offline) windows \(NSApp.windows.filter(\.isVisible).count) problem \(model.loadProblem ?? "")")
        try? await Task.sleep(for: .seconds(1.5))
    }
}
