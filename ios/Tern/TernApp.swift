import SwiftUI

@main
struct TernApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.signedIn {
                MainTabs()
            } else {
                SignInView()
            }
        }
        .animation(.snappy, value: model.signedIn)
        #if DEBUG
        .task {
            if !model.signedIn && DebugHooks.wantsDemoSignIn { await DebugHooks.demoSignIn(model) }
        }
        #endif
    }
}

enum AppTab: Hashable {
    case mail, review, settings, search
}

/// Apple's own floating glass tab bar. It shrinks while you scroll down and comes back when you scroll up.
struct MainTabs: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AppTab = .mail

    var body: some View {
        TabView(selection: $tab) {
            Tab("Mail", systemImage: "tray", value: AppTab.mail) {
                MailView()
            }
            Tab("Review", systemImage: "text.bubble", value: AppTab.review) {
                ReviewView()
            }
            .badge(model.pendingCount)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
            Tab(value: AppTab.search, role: .search) {
                SearchView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .bottom) {
            ToastView()
        }
        .task {
            #if DEBUG
            if let start = DebugHooks.startTab { tab = start }
            #endif
            await model.refreshAll()
        }
    }
}

/// The undo bar: a glass capsule that floats above the tab bar for a few seconds.
struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 16) {
                Text(toast.text)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if let actionId = toast.actionId {
                    Button("Undo") {
                        Task { await model.undo(actionId) }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.bottom, 100)
            .padding(.horizontal, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .sensoryFeedback(.success, trigger: toast.id)
        }
    }
}
