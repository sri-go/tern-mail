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
        .animation(Motion.move, value: model.signedIn)
        .task { await debugDemoSignIn(model) }
        .task { await macSnapshotIfAsked() }
        .task {
            try? await Task.sleep(for: .seconds(5))
            var out = ""
            func log(_ s: String) { out += "CHECK \(s) n=\(model.threads.count) first=\(model.threads.prefix(3).map(\.id)) sel=\(ui.selectedThread ?? "-") toast=\(model.toast?.text ?? "-") star=\(model.threads.first?.starred ?? false)\n"; try? out.write(toFile: "/tmp/tern-check.txt", atomically: true, encoding: .utf8) }
            log("start")
            let three = Array(model.threads.prefix(3))
            ui.act({ _ in .archive }, on: three, model: model); log("archive3 same frame")
            await model.undoToast(); log("undo while pending")
            try? await Task.sleep(for: .seconds(3)); log("undo settled")
            ui.act(.archive, on: model.threads[0], model: model); log("archive1")
            try? await Task.sleep(for: .milliseconds(700)); let t = Task { await model.undoToast() }
            try? await Task.sleep(for: .milliseconds(100)); log("undo confirmed, before server"); await t.value
            ui.act(.star, on: model.threads[0], model: model); log("star, will be refused")
            try? await Task.sleep(for: .seconds(1)); log("after refusal")
            ui.choose("starred", model: model); log("choose starred, uncached loading=\(model.loading)")
            try? await Task.sleep(for: .seconds(1)); log("starred loaded loading=\(model.loading)")
            ui.choose("inbox", model: model); log("back to inbox, cached loading=\(model.loading)")
            try? out.write(toFile: "/tmp/tern-check.txt", atomically: true, encoding: .utf8)
        }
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
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .help("Undo (Z)")
                }
                Button {
                    withAnimation(Motion.move) { model.toast = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            // On the card alone: a shadow around everything is redrawn from the text and buttons too.
            .background(Color(nsColor: .controlBackgroundColor).shadow(.drop(color: .black.opacity(0.25), radius: 10, y: 3)), in: .rect(cornerRadius: 6))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6)
                    .fill(Color.accentColor)
                    .frame(width: 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            .padding(20)
            .transition(Motion.bar(reduced: reduceMotion))
        }
    }
}
