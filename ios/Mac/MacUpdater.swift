import AppKit
import Combine
import Sparkle
import SwiftUI

/// Keeps Tern for Mac up to date with Sparkle. Each merge to main publishes a signed release on
/// GitHub (see scripts/release-mac.sh); Tern checks when it opens, when you come back to it and
/// every 15 minutes, and downloads it in the background.
/// Once it's ready, the window offers Relaunch to update. Quitting Tern installs it too.
@MainActor
final class MacUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController!
    @Published private(set) var canCheck = false
    /// Installs the downloaded update and reopens Tern. Nil until an update is ready.
    @Published private(set) var relaunch: (() -> Void)?

    private var extraChecks: AnyCancellable?
    /// You closed Sparkle's own update window, so leave the next offer to its slower schedule.
    private var putOff = false

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: !Self.takingScreenshot, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        if !Self.takingScreenshot { checkOften() }
        #if DEBUG
        // For screenshots: `-demoUpdateReady YES` shows the button without an update.
        if UserDefaults.standard.bool(forKey: "demoUpdateReady") { relaunch = {} }
        #endif
    }

    /// The build machine's copy would otherwise replace itself with the latest release between shots.
    private static var takingScreenshot: Bool {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "snapshotTo") != nil
        #else
        return false
        #endif
    }

    /// Sparkle's own schedule can't be shorter than an hour, so Tern asks for these checks itself.
    private func checkOften() {
        checkQuietly()
        let timer = Timer.publish(every: 15 * 60, tolerance: 60, on: .main, in: .common).autoconnect().map { _ in TimeInterval(0) }
        let cameBack = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in TimeInterval(5 * 60) }
        extraChecks = timer.merge(with: cameBack).sink { [weak self] age in self?.checkQuietly(ifOlderThan: age) }
    }

    /// Does nothing while a check is running or an update waits for its relaunch.
    private func checkQuietly(ifOlderThan age: TimeInterval = 0) {
        let updater = controller.updater
        guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress, !putOff else { return }
        if let last = updater.lastUpdateCheckDate, abs(last.timeIntervalSinceNow) < age { return }
        updater.checkForUpdatesInBackground()
    }

    func checkForUpdates() { controller.updater.checkForUpdates() }

    // Returning true keeps the update waiting for our button. Sparkle pauses its checks until
    // then, and still installs the update if Tern quits first.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        relaunch = immediateInstallHandler
        return true
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        putOff = choice == .dismiss
    }

    // The waiting update failed or was dropped, so its handler no longer does anything.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        relaunch = nil
    }
}

/// Tern → Check for Updates…, or Relaunch to Update once one has downloaded.
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: MacUpdater
    let ui: MacUI

    var body: some View {
        if let relaunch = updater.relaunch {
            Button("Relaunch to Update", action: relaunch)
                .disabled(ui.hasUnsentText)
        } else {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
        }
    }
}

/// The row at the foot of the sidebar when an update has downloaded.
struct MacRelaunchRow: View {
    @EnvironmentObject private var updater: MacUpdater
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let relaunch = updater.relaunch {
            Button(action: relaunch) {
                HStack {
                    Text("Relaunch to update")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(.quaternary, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(shrinks: false))
            .disabled(ui.hasUnsentText)
            .help(ui.relaunchHelp)
            .padding(10)
        }
    }
}
