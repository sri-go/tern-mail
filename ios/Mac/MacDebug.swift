import AppKit

/// For screenshots on the build machine; does nothing in Release builds. Launch with
/// `-snapshotTo /path/shot.png` and the app draws its window into that file, then quits.
/// It draws the window itself, so it needs no screen-recording permission. `-snapshotWidth 1512`
/// first makes the window that wide, even past the edge of the build machine's small screen, with
/// the middle column at its narrowest.
func macSnapshotIfAsked() async {
    #if DEBUG
    guard let path = UserDefaults.standard.string(forKey: "snapshotTo") else { return }
    if UserDefaults.standard.bool(forKey: "snapshotDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
    NSApp.activate()
    let width = UserDefaults.standard.double(forKey: "snapshotWidth")
    if width > 0 {
        try? await Task.sleep(for: .seconds(6))
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: width, height: window.frame.height)), display: true)
            try? await Task.sleep(for: .seconds(1))
            if let split = splitView(in: window.contentView), split.arrangedSubviews.count > 2 { split.setPosition(320, ofDividerAt: 1) }
        }
    }
    try? await Task.sleep(for: .seconds(width > 0 ? 8 : 15))
    let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
    // With `-startTab settings`, that window rather than the mail behind it.
    let settings = debugStartScreen() == "settings" ? windows.first { $0.identifier?.rawValue.contains("settings") == true } : nil
    guard let window = settings ?? windows.first,
          let view = window.contentView?.superview ?? window.contentView,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else {
        NSApp.terminate(nil)
        return
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: path))
    }
    NSApp.terminate(nil)
    #endif
}

#if DEBUG
private func splitView(in view: NSView?) -> NSSplitView? {
    guard let view else { return nil }
    if let split = view as? NSSplitView { return split }
    return view.subviews.lazy.compactMap { splitView(in: $0) }.first
}
#endif

/// For the same screenshots: `-startTab invoice` opens the demo email that has a file, and
/// `-startTab forward` also starts forwarding it, which copies the file and saves a draft.
/// `-startTab pictures` opens the designed one with pictures inside it,
/// `-startTab conversation` the one with several emails, `-startTab write` has a reply written,
/// `-startTab draft` opens the email that Tern drafts a reply to ahead of time, `-startTab compose` a new message
/// with some of everything in it, `-startTab popout` the same popped out into the corner,
/// `-startTab settings -settingsPage writing` a page of Settings (`-settingsSearch undo` finds one there), `-startTab calendar` the calendar, and `-startTab event` the calendar with an event picked. `-startTab calendars` also opens the choice of calendars.
/// `-startTab newevent` starts a new event in it, and `-startTab addedevent` adds one.
func debugOpenThread(_ model: AppModel, _ ui: MacUI) {
    #if DEBUG
    guard let screen = debugStartScreen() else { return }
    if screen == "conversation" || screen == "offline" { ui.selectedThread = "demo-project" }
    if screen == "pictures" { ui.selectedThread = "demo-promo" }
    if screen == "invite" { ui.selectedThread = "demo-recruiter" }
    if screen == "draft" { ui.selectedThread = "demo-dinner" }
    if screen == "write" { ui.writeReply("demo-project", model: model) }
    if screen == "compose" { debugCompose(model) { ui.compose = $0 } }
    if screen == "popout" {
        debugCompose(model) {
            ui.compose = $0
            ui.dock()
        }
    }
    if ["cleanup", "cleaned", "sender-mail", "sender-email"].contains(screen) { ui.cleaning = true }
    if screen == "calendars" { ui.sidebar = "calendar" }
    if screen == "newevent" || screen == "addedevent" {
        ui.sidebar = "calendar"
        Task { await debugNewEvent(model) }
    }
    if screen == "event" {
        ui.sidebar = "calendar"
        Task {
            while !model.calendar.ready { try? await Task.sleep(for: .milliseconds(200)) }
            model.calendar.selected = model.calendar.days.flatMap { model.calendar.events(on: $0) }.first { $0.title.contains("roadmap") }?.id
        }
    }
    guard screen == "invoice" || screen == "forward" else { return }
    ui.selectedThread = "demo-invoice"
    guard screen == "forward" else { return }
    ui.forward("demo-invoice", model: model)
    Task {
        try? await Task.sleep(for: .seconds(2))
        ui.compose?.fields.to = "Ana Ruiz <ana@northpeak.example>"
        ui.compose?.fields.body = "Can you pay this one?"
    }
    #endif
}

/// Also for the screenshots: `-startTab scheduled` schedules a message, sends another and shows
/// Review while the second is held; `-startTab undo` sends one and takes it back with Undo.
func debugSendLater(_ model: AppModel, _ ui: MacUI) {
    #if DEBUG
    guard let screen = debugStartScreen(), screen == "scheduled" || screen == "undo" else { return }
    Task {
        func draft(_ body: String) async throws -> Int {
            try await model.api.createDraft(threadId: "demo-landlord", .init(to: "Dan Okafor <dan@harborproperty.example>", subject: "Re: Radiator repair visit", body: body)).id
        }
        do {
            await model.setUndoSend(20)
            if screen == "scheduled" {
                ui.choose("review", model: model)
                try await model.sendDraft(try await draft("Monday works."), at: SendLater.options().last?.date)
            }
            try await model.sendDraft(try await draft("Wednesday afternoon is better."))
            if screen == "undo" {
                try await Task.sleep(for: .seconds(2))
                await model.undoToast()
            }
        } catch {
            model.showProblem(error.localizedDescription)
        }
    }
    #endif
}
