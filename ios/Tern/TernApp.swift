import SwiftUI

@main
struct TernApp: App {
    @State private var accounts = Accounts()

    var body: some Scene {
        WindowGroup {
            OpenAccount(accounts: accounts) { _ in RootView() }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.signedIn {
                MailView(today: AppModel.opensToToday(model.accountId))
                    .overlay(alignment: .bottom) { ToastView() }
                    .task {
                        await model.refreshAll()
                        await debugWorkOffline(model)
                    }
                    .task { await model.followChanges() }
                    .task {
                        // Once the list is up and still, so the first email opens as fast as the next.
                        try? await Task.sleep(for: .seconds(1))
                        if !Task.isCancelled { MailWebPool.warmUp() }
                    }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.reloadIfChanged() } } }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in model.freeMemory() }
                    // Another account starts afresh, on its own first page and with nothing of the last one's open.
                    .id(model.accountId)
            } else {
                SignInView()
            }
        }
        .ternLook()
        .background(Color.paper)
        .animation(Motion.move, value: model.signedIn)
        .task {
            await debugFillAppleCalendar()
            await debugDemoSignIn(accounts)
        }
    }
}

/// The undo bar: a strip along the bottom, under a thick line, for a few seconds.
struct ToastView: View {
    /// Off for a second bar on a sheet, so the phone doesn't buzz twice for one change.
    var feels = true
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // One bar that changes its words when the next change comes, rather than two passing each other.
            if let toast = model.toast {
                ToastBar(toast: toast)
                    .transition(Motion.barTransition(reduced: reduceMotion))
            }
        }
        .sensoryFeedback(trigger: model.toast?.id) { _, _ in
            guard feels else { return nil }
            return model.toast.map { $0.problem ? SensoryFeedback.error : .success }
        }
    }
}

/// Swipe it down to put it away, back the way it came. It follows the finger, gives only a little
/// upwards, and waits for as long as it's touched.
private struct ToastBar: View {
    @Environment(AppModel.self) private var model
    let toast: Toast
    @State private var pull: CGFloat = 0
    /// Ends by itself when the system takes the touch away, which `onEnded` doesn't report.
    @GestureState private var touched = false

    var body: some View {
        VStack(spacing: 0) {
            Rule()
                .overlay(alignment: .bottomLeading) {
                    // What needed you, on its way off the line. It leaves when the time to undo is over.
                    if let held = toast.heldDraft { LeavingMark(seconds: seconds).id(held) }
                }
            HStack(spacing: 16) {
                Text(toast.text)
                    .lineLimit(2)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if toast.canUndo {
                    Button("Undo") {
                        Task { await model.undoToast() }
                    }
                    .buttonStyle(.square())
                }
            }
            .padding(.horizontal, Look.margin)
            .frame(minHeight: 76)
        }
        .background(Color.paper.ignoresSafeArea(edges: .bottom))
        .offset(y: pull)
        .gesture(
            // Global, since the bar itself moves under the finger.
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($touched) { _, touched, _ in touched = true }
                .onChanged { drag in
                    let y = drag.translation.height
                    pull = y > 0 ? y : y * 0.2
                }
                .onEnded { drag in
                    // Far enough, or a quick flick that was heading there.
                    if drag.translation.height > 28 || drag.predictedEndTranslation.height > 80 {
                        withAnimation(Motion.bar) { model.toast = nil }
                    }
                }
        )
        .onChange(of: touched) {
            model.holdingToast = touched
            if !touched, model.toast != nil { withAnimation(Motion.quick) { pull = 0 } }
        }
        .onDisappear { model.holdingToast = false }
        .accessibilityAction(.escape) { withAnimation(Motion.bar) { model.toast = nil } }
    }

    private var seconds: Double { Double(model.undoSend?.seconds ?? 10) }
}

/// The red mark, which runs along the line for as long as you can take a message back.
private struct LeavingMark: View {
    let seconds: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var far = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: Look.line)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .bottomLeading) {
                LineIcon("needs", size: 26)
                    .foregroundStyle(Color.needsYou)
                    .offset(x: far ? width - 44 : 20, y: 5 - Look.line)
                    .animation(.linear(duration: max(seconds - 0.4, 1)), value: far)
            }
            .task(id: width) { if width > 0, !reduceMotion { far = true } }
            .accessibilityHidden(true)
    }
}
