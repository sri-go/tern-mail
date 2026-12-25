import AppKit
import Combine
import Sparkle
import SwiftUI

/// Keeps Tern for Mac up to date with Sparkle. Each merge to main publishes a signed release on
/// GitHub (see scripts/release-mac.sh); Tern checks when it opens, when you come back to it and
/// every 15 minutes, and downloads it in the background.
/// Once it's ready, the window offers Relaunch to update. Quitting Tern installs it too.
///
/// Sparkle stops looking once an update is ready, so Tern goes on looking itself. When a newer one is
/// out it drops the one that's ready and gets the newer one, and it looks once more when you relaunch,
/// so one relaunch lands on the newest. `.github/check-updates.sh` tests all of it with real updates.
@MainActor
final class MacUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var updater: SPUUpdater!
    private let windows = MacUpdateWindows(hostBundle: .main, delegate: nil)
    @Published private(set) var canCheck = false
    /// The build that's downloaded and ready. It stays while a newer one takes its place, so the button does too.
    @Published private(set) var ready: String?
    /// You clicked Relaunch to update, and Tern is making sure it's the newest.
    @Published private(set) var relaunching = false

    /// What to do with the ready update the next time Sparkle asks.
    private enum Step { case install, replace }
    private var step: Step?
    /// The check that's running has an update ready, so its end doesn't mean there's none.
    private var foundOne = false
    /// Set from looking for a newer update until that's settled, which takes several of Sparkle's checks.
    private var busy = false
    private var lookedForNewer = Date.distantPast
    private var extraChecks: AnyCancellable?
    /// You closed Sparkle's own update window, so leave the next offer to its slower schedule.
    private var putOff = false

    override init() {
        super.init()
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: windows, delegate: self)
        windows.answer = { [weak self] item in self?.answer(for: item) ?? .dismiss }
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        if !Self.takingScreenshot {
            do {
                try updater.start()
                checkOften()
            } catch {
                NSLog("Tern can't check for updates: %@", error.localizedDescription)
            }
        }
        #if DEBUG
        // For screenshots: `-demoUpdateReady YES` shows the button without an update.
        if UserDefaults.standard.bool(forKey: "demoUpdateReady") { ready = "demo" }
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

    private static var checkEvery: TimeInterval {
        #if DEBUG
        // For check-updates.sh, which can't wait 15 minutes.
        let seconds = UserDefaults.standard.double(forKey: "checkForUpdatesEvery")
        if seconds > 0 { return seconds }
        #endif
        return 15 * 60
    }

    /// Sparkle's own schedule can't be shorter than an hour, so Tern asks for these checks itself.
    private func checkOften() {
        checkQuietly()
        let timer = Timer.publish(every: Self.checkEvery, tolerance: Self.checkEvery / 15, on: .main, in: .common).autoconnect().map { _ in TimeInterval(0) }
        let cameBack = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in TimeInterval(5 * 60) }
        extraChecks = timer.merge(with: cameBack).sink { [weak self] age in self?.checkQuietly(ifOlderThan: age) }
    }

    /// Does nothing while a check is running.
    private func checkQuietly(ifOlderThan age: TimeInterval = 0) {
        guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress, !busy, !putOff else { return }
        if let last = ready == nil ? updater.lastUpdateCheckDate : lookedForNewer, abs(last.timeIntervalSinceNow) < age { return }
        if ready == nil { updater.checkForUpdatesInBackground() } else { lookForNewer() }
    }

    func checkForUpdates() { updater.checkForUpdates() }

    /// Installs the newest update and reopens Tern.
    func relaunch() {
        if let quitAgain = windows.quitAgain { return quitAgain() }
        guard ready != nil, !relaunching else { return }
        relaunching = true
        // If a newer one is already on its way, `settle` relaunches once it's here.
        if !busy { lookForNewer() }
    }

    /// Replaces the ready update if there's a newer one. If that can't be found out, it keeps what it has.
    private func lookForNewer() {
        busy = true
        Task {
            let newest = await newestBuild()
            lookedForNewer = .now
            if let newest, let ready, Self.isOlder(ready, than: newest) {
                await check(.replace)
            } else {
                await settle()
            }
        }
    }

    /// Sparkle can't read the feed while an update is ready. This only decides whether to replace that
    /// one: Sparkle then reads the feed itself, and checks the signature of what it downloads.
    private func newestBuild() async -> String? {
        guard let url = updater.feedURL else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let feed = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever),
              let builds = try? feed.nodes(forXPath: "//*[local-name()='version']").compactMap(\.stringValue) else { return nil }
        return builds.max(by: Self.isOlder)
    }

    private static func isOlder(_ build: String, than other: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(build, toVersion: other) == .orderedAscending
    }

    /// Starts one of Sparkle's checks. With an update ready, that asks `answer(for:)` what to do with it.
    private func check(_ next: Step?) async {
        while updater.sessionInProgress { try? await Task.sleep(for: .milliseconds(100)) }
        step = next
        updater.checkForUpdatesInBackground()
    }

    private func answer(for item: SUAppcastItem) -> SPUUserUpdateChoice {
        switch step {
        case .install: return .install
        case .replace: return .skip // Sparkle's word for dropping it. It skips only this build and older ones.
        case nil:
            (ready, foundOne) = (item.versionString, true)
            return .dismiss
        }
    }

    /// Nothing is left to look for or download, so relaunch if you asked to.
    private func settle() async {
        busy = false
        guard relaunching else { return }
        if ready == nil {
            // The newer one didn't arrive. Sparkle's own window tries again and says what's wrong.
            relaunching = false
            updater.checkForUpdates()
        } else if MacUI.anyUnsentText {
            relaunching = false // You started writing while it downloaded.
        } else {
            busy = true
            await check(.install)
        }
    }

    // Returning false ends Sparkle's check, so the next can start. The update stays ready, and is
    // still installed if Tern quits first.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        (ready, foundOne, step) = (item.versionString, true, nil)
        return false
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        // `answer(for:)` made the choice for an update that's ready, not you.
        if state.stage != .installing { putOff = choice == .dismiss }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let last = step
        step = nil
        switch last {
        case .replace:
            Task {
                // Sparkle's installer needs a moment to quit before it can take the newer one.
                try? await Task.sleep(for: .seconds(1))
                await check(nil)
            }
        case .install:
            // Tern is still open, so the update failed and is gone. The next check gets it again.
            windows.quitAgain = nil
            (ready, relaunching, busy) = (nil, false, false)
        case nil:
            if !foundOne { ready = nil }
            foundOne = false
            Task { await settle() }
        }
    }
}

/// Sparkle's own windows, except that it doesn't ask about an update that's ready: Relaunch to update does.
private final class MacUpdateWindows: SPUStandardUserDriver {
    var answer: ((SUAppcastItem) -> SPUUserUpdateChoice)?
    /// Asks Tern to quit once more, if something kept it open when the update was about to be installed.
    var quitAgain: (() -> Void)?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if state.stage == .installing, let answer {
            reply(answer(appcastItem))
        } else {
            super.showUpdateFound(with: appcastItem, state: state, reply: reply)
        }
    }

    override func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        quitAgain = applicationTerminated ? nil : retryTerminatingApplication
        super.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }
}

/// Tern → Check for Updates…, or Relaunch to Update once one has downloaded.
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: MacUpdater
    let ui: MacUI

    var body: some View {
        if updater.ready != nil {
            Button(updater.relaunching ? "Updating…" : "Relaunch to Update", action: updater.relaunch)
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
        if updater.ready != nil {
            Button(action: updater.relaunch) {
                HStack {
                    Text(updater.relaunching ? "Updating…" : "Relaunch to update")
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
