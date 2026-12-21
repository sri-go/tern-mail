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
        .animation(Motion.move, value: model.signedIn)
        .task { await debugDemoSignIn(model) }
    }
}

/// The undo bar: a glass capsule that floats above the bottom bar for a few seconds.
struct ToastView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            bar
        }
        .sensoryFeedback(trigger: model.toast?.id) { _, new in new == nil ? nil : .success }
    }

    // One bar that changes its words when the next change comes, rather than two passing each other.
    @ViewBuilder private var bar: some View {
        if let toast = model.toast {
            HStack(spacing: 16) {
                Text(toast.text)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .contentTransition(.opacity)
                if toast.canUndo {
                    Button("Undo") {
                        Task { await model.undoToast() }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.bottom, 84)
            .padding(.horizontal, 24)
            .transition(Motion.barTransition(reduced: reduceMotion))
        }
    }
}
