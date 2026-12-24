import SwiftUI

/// Tern for the Mac: the same server and the same rules as the phone. Agents sort and draft;
/// only you send. Three panes, and the keys from the web app.
@main
struct TernMacApp: App {
    @State private var accounts = Accounts()
    @StateObject private var updater = MacUpdater()
    /// Set while Settings is in front, where ⌘F searches it instead.
    @FocusedValue(\.searchSettings) private var searchSettings

    private var model: AppModel { accounts.current }
    private var ui: MacUI { MacUI.of(accounts.openId) }

    var body: some Scene {
        WindowGroup("Tern", id: "main") {
            MacRootView()
                .environment(accounts)
                .environment(model)
                .environment(ui)
                .environmentObject(updater)
                .frame(minWidth: 960, minHeight: 600)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            // View → Show/Hide Sidebar, on ⌘B like Superhuman and most editors.
            CommandGroup(replacing: .sidebar) {
                Button(ui.columns == .all ? "Hide Sidebar" : "Show Sidebar") {
                    ui.toggleSidebar()
                }
                .keyboardShortcut("b")
                Button("Command Palette…") { ui.paletteOpen.toggle() }
                    .keyboardShortcut("k")
                    .disabled(!model.signedIn || ui.writing)
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater, ui: ui)
            }
            CommandGroup(replacing: .appSettings) { SettingsButton() }
            CommandGroup(replacing: .newItem) {
                Button("New Message") { ui.write(model: model) }
                    .keyboardShortcut("n")
                    .disabled(!model.signedIn)
            }
            CommandMenu("Mailbox") {
                Button("Get New Mail") { Task { await model.syncAndReload() } }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!model.signedIn)
                Button(searchSettings == nil ? "Search Mail" : "Search Settings") {
                    if let searchSettings { searchSettings() } else { ui.searchFocus += 1 }
                }
                    .keyboardShortcut("f")
                    .disabled(searchSettings == nil && (!model.signedIn || ui.paletteOpen))
                Divider()
                Button("Review") { ui.choose("review", model: model) }
                    .keyboardShortcut("1")
                Button("Inbox") { ui.choose("inbox", model: model) }
                    .keyboardShortcut("2")
                Button("Starred") { ui.choose("starred", model: model) }
                    .keyboardShortcut("3")
                // With the sidebar hidden, the rest of the mailboxes are here.
                Button("Snoozed") { ui.choose("snoozed", model: model) }
                    .keyboardShortcut("4")
                Button("Sent") { ui.choose("sent", model: model) }
                    .keyboardShortcut("5")
                Button("All Mail") { ui.choose("all", model: model) }
                    .keyboardShortcut("6")
                Button("Calendar") { ui.choose("calendar", model: model) }
                    .keyboardShortcut("7")
                if accounts.several {
                    Divider()
                    ForEach(Array(accounts.all.enumerated()), id: \.element.id) { i, account in
                        Toggle(account.email, isOn: Binding(get: { account.id == accounts.openId }, set: { _ in accounts.open(account.id) }))
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
                    }
                }
            }
        }

        // A window of our own rather than a Settings scene, which can't go without its title bar.
        Window("Settings", id: "settings") {
            MacSettingsView()
                .id(model.accountId)
                .environment(accounts)
                .environment(model)
                .windowMinimizeBehavior(.disabled)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()
    }
}

/// Tern → Settings…
private struct SettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Settings…") { openWindow(id: "settings") }
            .keyboardShortcut(",")
    }
}

struct MacRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(MacUI.self) private var ui
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.signedIn {
                MacMailWindow()
                    .task {
                        await model.refreshAll()
                        if debugStartScreen() == "settings" { openWindow(id: "settings") }
                        debugOpenThread(model, ui)
                        debugSendLater(model, ui)
                        await debugWorkOffline(model)
                    }
                    .task { await model.followChanges() }
                    .task {
                        // Once the list is up, so the first emails open as fast as the next.
                        try? await Task.sleep(for: .seconds(1))
                        if !Task.isCancelled { MailWebPool.warmUp() }
                    }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.reloadIfChanged() } } }
                    // Uncovered, or back from another space, without being clicked.
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
                        if AppModel.inView, scenePhase != .active { Task { await model.reloadIfChanged() } }
                    }
                    .id(model.accountId)
            } else {
                MacSignInView()
            }
        }
        .animation(Motion.move, value: model.signedIn)
        .onChange(of: model.signedIn) { if !model.signedIn { MacUI.forgetAll() } }
        // The sidebar is the window's, not an account's.
        .onChange(of: accounts.openId) { last, now in MacUI.of(now).columns = MacUI.of(last).columns }
        .task {
            await debugFillAppleCalendar()
            await debugDemoSignIn(accounts)
        }
        .task { await macSnapshotIfAsked() }
    }
}

/// The undo bar: a small dark card in the bottom-left corner for a few seconds, with an accent
/// edge, what just happened, Undo (or Z) and a close button. It changes its words when the next
/// change comes, rather than two bars passing each other.
struct MacToast: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 14) {
                Text(toast.text)
                    .font(.callout)
                    .lineLimit(2)
                    .contentTransition(.opacity)
                if toast.canUndo {
                    Button("Undo") {
                        Task { await model.undoToast() }
                    }
                    .buttonStyle(PressStyle())
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .help("Undo (Z)")
                }
                Button {
                    withAnimation(Motion.bar) { model.toast = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            // On the card alone: a shadow around everything is redrawn from the text and buttons too.
            .background(Color(nsColor: .controlBackgroundColor).shadow(.drop(color: .black.opacity(0.25), radius: 10, y: 3)), in: .rect(cornerRadius: 6))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6)
                    .fill(Color.accentColor)
                    .frame(width: 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            .onHover { model.holdingToast = $0 }
            .onDisappear { model.holdingToast = false }
            .padding(20)
            .transition(Motion.barTransition(reduced: reduceMotion))
        }
    }
}
