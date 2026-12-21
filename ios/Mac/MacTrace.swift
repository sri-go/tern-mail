import SwiftUI

struct SplitTrace: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        var watch: NSKeyValueObservation?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                self.look()
            }
        }
        func splits(_ v: NSView) -> [NSSplitView] { ((v as? NSSplitView).map { [$0] } ?? []) + v.subviews.flatMap(splits) }
        func look() {
            guard let root = window?.contentView?.superview else { return }
            let variant = UserDefaults.standard.string(forKey: "variant") ?? "none"
            NSLog("DBG variant \(variant) window \(window!.frame) screen \(String(describing: window!.screen?.frame))")
            for split in splits(root) {
                NSLog("DBG split \(type(of: split)) delegate \(String(describing: split.delegate.map { type(of: $0) }))")
                var v: NSView? = split
                while let x = v {
                    for t in x.trackingAreas { NSLog("DBG  track on \(type(of: x)) rect \(t.rect) opts \(t.options.rawValue) owner \(String(describing: t.owner.map { type(of: $0) })) info \(String(describing: t.userInfo))") }
                    v = x.superview
                }
                guard let c = split.delegate as? NSSplitViewController else { continue }
                NSLog("DBG inline \(c.minimumThicknessForInlineSidebars)")
                for i in c.splitViewItems { NSLog("DBG  item b=\(i.behavior.rawValue) collapsed=\(i.isCollapsed) can=\(i.canCollapse) resize=\(i.canCollapseFromWindowResize) spring=\(i.isSpringLoaded) cb=\(i.collapseBehavior.rawValue) min=\(i.minimumThickness) max=\(i.maximumThickness)") }
                guard let side = c.splitViewItems.first, side.behavior == .sidebar else { continue }
                watch = side.observe(\.isCollapsed) { _, _ in
                    NSLog("DBG isCollapsed changed")
                    for s in Thread.callStackSymbols.prefix(45) { NSLog("DBG   \(s)") }
                }
                switch variant {
                case "can": side.canCollapse = false
                case "spring": side.isSpringLoaded = false
                case "inline": c.minimumThicknessForInlineSidebars = 0
                case "track": for t in split.trackingAreas { split.removeTrackingArea(t) }
                default: break
                }
            }
        }
    }
}
