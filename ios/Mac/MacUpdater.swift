import Combine
import Sparkle
import SwiftUI

/// Keeps Tern for Mac up to date with Sparkle. Each merge to main publishes a signed release on
/// GitHub (see scripts/release-mac.sh); Tern checks hourly and installs it in the background.
@MainActor
final class MacUpdater: ObservableObject {
    private let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    @Published private(set) var canCheck = false

    init() {
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    func checkForUpdates() { controller.updater.checkForUpdates() }
}

/// Tern → Check for Updates…
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: MacUpdater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
