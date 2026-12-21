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
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.signedIn {
                MailView()
                    .overlay(alignment: .bottom) { ToastView() }
                    .task { await model.refreshAll() }
                    .task { await model.followChanges() }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.reloadIfChanged() } } }
            } else {
                SignInView()
            }
        }
        .animation(.snappy, value: model.signedIn)
        .task { await debugDemoSignIn(model) }
    }
}

/// The undo bar: a glass capsule that floats above the bottom bar for a few seconds.
struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 16) {
                Text(toast.text)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if !toast.actionIds.isEmpty {
                    Button("Undo") {
                        Task { await model.undo(toast.actionIds) }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.bottom, 84)
            .padding(.horizontal, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
            .sensoryFeedback(.success, trigger: toast.id)
        }
    }
}
