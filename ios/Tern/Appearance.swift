import SwiftUI

/// Whether Tern is light, dark, or the same as the device. It's kept on this device, for every account.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

/// The Appearance choice in Settings.
struct AppearancePicker: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(Appearance.allCases) { Text($0.title).tag($0) }
        }
    }
}

extension View {
    /// Keeps the app in the appearance picked in Settings. It's set on the app or its window rather than
    /// with `preferredColorScheme`, which leaves an open sheet as it was when you go back to System.
    func followsAppearance() -> some View {
        modifier(AppearanceFollower()).task {
            #if DEBUG
            guard let path = UserDefaults.standard.string(forKey: "appearanceFile") else { return }
            while !Task.isCancelled {
                if let wanted = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   wanted != UserDefaults.standard.string(forKey: Appearance.key) { UserDefaults.standard.set(wanted, forKey: Appearance.key) }
                try? await Task.sleep(for: .milliseconds(500))
            }
            #endif
        }
    }
}

private struct AppearanceFollower: ViewModifier {
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    #if os(macOS)
    func body(content: Content) -> some View {
        content.onChange(of: appearance, initial: true) {
            NSApplication.shared.appearance = switch appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }
    #else
    func body(content: Content) -> some View {
        content.background { WindowStyle(style: style).allowsHitTesting(false).accessibilityHidden(true) }
    }

    private var style: UIUserInterfaceStyle {
        switch appearance {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
    #endif
}

#if !os(macOS)
/// Styles the window it's in, before the window first draws, so a dark Tern doesn't open with a light flash.
private struct WindowStyle: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StylingView { StylingView() }
    func updateUIView(_ view: StylingView, context: Context) { view.style = style }

    final class StylingView: UIView {
        var style = UIUserInterfaceStyle.unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}
#endif
