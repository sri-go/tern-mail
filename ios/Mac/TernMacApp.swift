import SwiftUI

/// Tern for the Mac: the same server and the same rules as the phone. Agents sort and draft;
/// only you send. Three panes, and the keys from the web app.
@main
struct TernMacApp: App {
    @State private var model = AppModel()
    @State private var ui = MacUI()
    @StateObject private var updater = MacUpdater()

    var body: some Scene {
        WindowGroup("Tern", id: "main") {
            MacRootView()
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
                    withAnimation { ui.columns = ui.columns == .all ? .doubleColumn : .all }
                }
                .keyboardShortcut("b")
                Button("Command Palette…") { ui.paletteOpen.toggle() }
                    .keyboardShortcut("k")
                    .disabled(!model.signedIn || ui.compose != nil)
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Message") { ui.compose = ComposeContext() }
                    .keyboardShortcut("n")
                    .disabled(!model.signedIn)
            }
            CommandMenu("Mailbox") {
                Button("Get New Mail") { Task { await model.syncAndReload() } }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!model.signedIn)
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
            }
        }

        Settings {
            MacSettingsView()
                .environment(model)
        }
    }
}

struct MacRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.signedIn {
                MacMailWindow()
                    .task {
                        await model.refreshAll()
                        await model.loadReview()
                    }
                    .task { await model.followChanges() }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.reloadIfChanged() } } }
            } else {
                MacSignInView()
            }
        }
        .animation(.snappy, value: model.signedIn)
        .task { await debugDemoSignIn(model) }
        .task { await macSnapshotIfAsked() }
    }
}

/// The undo bar, floating at the bottom of the window for a few seconds.
struct MacToast: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 16) {
                Text(toast.text)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                if !toast.actionIds.isEmpty {
                    Button("Undo") {
                        Task { await model.undo(toast.actionIds) }
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
        }
    }
}
