import AppKit

/// For screenshots on the build machine; does nothing in Release builds. Launch with
/// `-snapshotTo /path/shot.png` and the app draws its window into that file, then quits.
/// It draws the window itself, so it needs no screen-recording permission.
func macSnapshotIfAsked() async {
    #if DEBUG
    guard let path = UserDefaults.standard.string(forKey: "snapshotTo") else { return }
    if UserDefaults.standard.bool(forKey: "snapshotDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
    NSApp.activate()
    try? await Task.sleep(for: .seconds(15))
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
          let view = window.contentView?.superview ?? window.contentView,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else {
        NSApp.terminate(nil)
        return
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: path))
    }
    NSApp.terminate(nil)
    #endif
}
