import Combine
import Sparkle
import SwiftUI

/// Keeps Tern for Mac up to date with Sparkle. Each merge to main publishes a signed release on
/// GitHub (see scripts/release-mac.sh); Tern checks hourly and downloads it in the background.
/// Once it's ready, the window offers Relaunch to update. Quitting Tern installs it too.
@MainActor
final class MacUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController!
    @Published private(set) var canCheck = false
    /// Installs the downloaded update and reopens Tern. Nil until an update is ready.
    @Published private(set) var relaunch: (() -> Void)?

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: !Self.takingScreenshot, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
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

    func checkForUpdates() { controller.updater.checkForUpdates() }

    // Returning true keeps the update waiting for our button. Sparkle pauses its checks until
    // then, and still installs the update if Tern quits first.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        relaunch = immediateInstallHandler
        return true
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
            .buttonStyle(.plain)
            .disabled(ui.hasUnsentText)
            .help(ui.relaunchHelp)
            .padding(10)
        }
    }
}
