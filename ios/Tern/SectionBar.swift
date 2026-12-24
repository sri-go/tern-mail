import SwiftUI

/// The bar along the bottom: a faint dot for each list you keep up with, and for Review when it has something in it, until
/// you touch there. The dot of a list in the inbox lights up while it has unread mail. Slide a finger along
/// the bottom and the dots open into icons under it, while the mail turns page by page; or tap for the
/// icons, and again to choose one. It folds back into dots by itself.
/// The icons near your finger grow and push the others aside, as in the Mac's Dock.
struct SectionBar: View {
    static let review = "tern:review"

    @Environment(AppModel.self) private var model
    /// The list on screen: a `MailPlace`'s id, or `review`.
    let chosen: String
    /// Opens a list. True while the finger is still sliding, so it may be on its way to another.
    let open: (String, Bool) -> Void

    /// The icons are showing.
    @State private var out = false
    @State private var sliding = false
    /// It has shown itself once, to say what the dots are.
    @AppStorage("sectionBarSeen") private var seen = false
    /// Where the finger is or last was, from the bar's left edge.
    @State private var finger: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var nameWidth: CGFloat = 0
    /// The strip under the bar that holds the home indicator, on phones that have one.
    @State private var home: CGFloat = 0
    /// Review is on the bar. It comes when there's something in it, and goes once the bar has folded:
    /// the icons mustn't move from under your finger.
    @State private var showsReview = false
    @State private var touch = Touch()
    @GestureState private var touching = false

    /// What one touch has done so far. Held by reference, as none of it shows.
    private final class Touch {
        var down = false
        var slid = false
        /// The icons were already out when it began, so a tap chooses one.
        var choosing = false
        var rest: Task<Void, Never>?
        var close: Task<Void, Never>?
    }

    private struct Item: Identifiable {
        let id: String
        let name: String
        let icon: String
        /// Only for the lists you clear.
        var count = 0
        var unread = 0
        /// Lit when something there is new to you: unread mail, or a draft waiting in Review.
        var light: Color?
    }

    private var items: [Item] {
        let waiting = model.pendingCount
        var items = model.barPlaces.map { place -> Item in
            // Starred, Snoozed and Sent hold mail you've dealt with, so they stay plain.
            guard place.inInbox else { return Item(id: place.id, name: place.name, icon: place.icon) }
            return Item(id: place.id, name: place.name, icon: place.icon, count: place.count, unread: place.unread, light: place.unread > 0 ? .accentColor : nil)
        }
        if showsReview {
            items.append(Item(id: Self.review, name: "Review", icon: waiting > 0 ? "text.bubble.fill" : "text.bubble", count: waiting, light: waiting > 0 ? .orange : nil))
        }
        return items
    }

    /// While you're on it Review stays, even if you've just cleared it.
    private var wantsReview: Bool { chosen == Self.review || model.offersReview() || showsReview && out }

    var body: some View {
        let items = items
        let row = Row(count: items.count, width: width, out: out, finger: sliding ? finger : nil, home: home)
        ZStack(alignment: .bottom) {
            Color.clear
            Capsule()
                .fill(.clear)
                .glassEffect(out ? .regular : .identity, in: .capsule)
                .frame(width: row.size.width, height: row.size.height)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                mark(item, under: sliding && row.index(at: finger) == i)
                    .scaleEffect(row.scale(i))
                    .position(x: row.x(i), y: Row.height - row.rise(i))
            }
            if sliding, items.indices.contains(row.index(at: finger)) {
                let i = row.index(at: finger)
                name(items[i])
                    .position(x: min(max(row.x(i), nameWidth / 2), max(width - nameWidth / 2, nameWidth / 2)), y: -34)
                    .transition(.opacity)
            }
        }
        .frame(height: Row.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.bottom, 8)
        .background {
            // The mail fades out towards the edge, so the dots and icons don't sit on its text.
            let paper = Color(chosen == Self.review && !model.nothingToReview ? .systemGroupedBackground : .systemBackground)
            LinearGradient(stops: [.init(color: paper.opacity(0), location: 0), .init(color: paper.opacity(0.9), location: 0.6), .init(color: paper, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -16)
                .padding(.horizontal, -16)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { home = $0 }
        .overlay {
            // On down to the edge of the screen, where a thumb often lands.
            Color.clear
                .contentShape(.rect)
                .gesture(slide(items, row))
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .coordinateSpace(.named("bar"))
        .onChange(of: wantsReview, initial: true) { was, wants in
            withAnimation(was == wants ? nil : Motion.move) { showsReview = wants }
        }
        .onChange(of: touching) { if !touching { lifted() } }
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Section")
        .accessibilityValue(items.first { $0.id == chosen }.map { Self.title($0) + ($0.unread > 0 ? ", \($0.unread.formatted()) unread" : "") } ?? "")
        .accessibilityAdjustableAction { step in
            guard let i = items.firstIndex(where: { $0.id == chosen }) else { return }
            let next = step == .increment ? i + 1 : i - 1
            if items.indices.contains(next) { open(items[next].id, false) }
        }
        .task {
            guard debugStartScreen() == "sections" else {
                if !seen, !UIAccessibility.isVoiceOverRunning {
                    seen = true
                    try? await Task.sleep(for: .seconds(1))
                    show()
                    close(after: .seconds(2.6))
                }
                return
            }
            try? await Task.sleep(for: .seconds(4))
            finger = width * 0.6
            out = true
            sliding = true
        }
    }

    private static func title(_ item: Item) -> String {
        item.count > 0 ? "\(item.name) \(item.count.formatted())" : item.name
    }

    /// A dot, and the icon it opens into.
    private func mark(_ item: Item, under: Bool) -> some View {
        let on = item.id == chosen
        let lit = item.light != nil
        // Both are drawn at the icon's largest size and scaled down, so it's sharp at every size.
        return ZStack {
            // The list you're on is the long one, since color says what's new.
            Capsule()
                .fill(item.light ?? .secondary)
                .frame(width: on ? 60 : lit ? 30 : 24, height: on || lit ? 30 : 24)
                .opacity(out ? 0 : lit ? 1 : on ? 0.8 : 0.45)
            RoundedRectangle(cornerRadius: 13)
                .fill((item.light ?? .primary).opacity(0.14))
                .frame(width: 48, height: 48)
                .opacity(out && on && !sliding ? 1 : 0)
            Image(systemName: item.icon)
                .font(.system(size: Row.largest, weight: .medium))
                .foregroundStyle(item.light.map { AnyShapeStyle($0) } ?? (on || under ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                .opacity(out ? 1 : 0)
        }
        .animation(Motion.quick, value: on)
        .animation(Motion.quick, value: lit)
    }

    private func name(_ item: Item) -> some View {
        Text(Self.title(item))
            .font(.headline)
            .monospacedDigit()
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 18)
            .frame(height: 42)
            .background(Color.accentColor, in: .capsule)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0 }
    }

    // ---------- touch ----------

    private func slide(_ items: [Item], _ row: Row) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("bar"))
            .updating($touching) { _, on, _ in on = true }
            .onChanged { drag in
                if !touch.down { began() }
                if touch.slid {
                    finger = drag.location.x
                } else {
                    // Up from here is the swipe that goes home, which isn't a touch on the bar.
                    if abs(drag.translation.height) > 7 { touch.rest?.cancel() }
                    guard abs(drag.translation.width) > 7, abs(drag.translation.width) > abs(drag.translation.height) else { return }
                    touch.slid = true
                    finger = drag.location.x
                    show()
                    withAnimation(Motion.quick) { sliding = true }
                }
                // Where it will be once open, which is where the finger is aiming.
                let i = row.index(at: drag.location.x)
                if items.indices.contains(i) { open(items[i].id, true) }
            }
            .onEnded { drag in
                guard !touch.slid, hypot(drag.translation.width, drag.translation.height) < 12 else { return }
                if touch.choosing {
                    let i = row.index(at: drag.location.x)
                    if items.indices.contains(i) { open(items[i].id, false) }
                    close(after: .seconds(0.7))
                } else {
                    show()
                    close(after: .seconds(2.6))
                }
            }
    }

    private func began() {
        touch.down = true
        touch.slid = false
        touch.choosing = out
        touch.close?.cancel()
        // Resting a finger here brings the icons out too.
        touch.rest = Task {
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled { show() }
        }
    }

    /// The finger is gone, or the system took the touch.
    private func lifted() {
        touch.down = false
        touch.rest?.cancel()
        if sliding { withAnimation(Motion.quick) { sliding = false } }
        // A tap has its own, longer wait.
        if out { close(after: .seconds(touch.slid ? 0.7 : 2.6)) }
    }

    private func show() {
        touch.rest?.cancel()
        touch.close?.cancel()
        if !out { withAnimation(Motion.move) { out = true } }
    }

    private func close(after wait: Duration) {
        touch.close?.cancel()
        touch.close = Task {
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { withAnimation(Motion.move) { out = false } }
        }
    }
}

/// Where everything on the bar goes, for the finger's place on it.
private struct Row {
    static let height: CGFloat = 54
    static let largest: CGFloat = 34
    /// From one icon to the next while hidden, as dots.
    private static let folded: CGFloat = 14
    /// How far the icons beside the finger move apart.
    private static let push: CGFloat = 14

    let count: Int
    let width: CGFloat
    let out: Bool
    let finger: CGFloat?
    let home: CGFloat

    /// From one icon to the next. All of them fit, however many there are.
    private var step: CGFloat { min(44, max(1, width - 16 - 2 * Self.push) / CGFloat(max(count, 1))) }

    var size: CGSize {
        out ? CGSize(width: CGFloat(count) * step + 16 + (finger == nil ? 0 : 2 * Self.push), height: Self.height)
            : CGSize(width: CGFloat(count) * Self.folded + 14, height: 26)
    }

    func index(at x: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        return min(max(Int(((x - width / 2) / step + CGFloat(count) / 2).rounded(.down)), 0), count - 1)
    }

    /// How far the icon is from the finger: 0 under it, and 1 or -1 where it has no effect.
    private func reach(_ i: Int) -> CGFloat {
        guard let finger else { return 1 }
        let edge = CGFloat(count) * step / 2 - step / 2
        let held = min(max(finger, width / 2 - edge), width / 2 + edge)
        return min(max((middle(i, step) - held) / (step * 2.6), -1), 1)
    }

    private func middle(_ i: Int, _ step: CGFloat) -> CGFloat { width / 2 + (CGFloat(i) - CGFloat(count - 1) / 2) * step }

    private func growth(_ i: Int) -> CGFloat { finger == nil ? 0 : pow(cos(reach(i) * .pi / 2), 2) }

    func x(_ i: Int) -> CGFloat {
        guard out else { return middle(i, Self.folded) }
        return middle(i, step) + (finger == nil ? 0 : Self.push * sin(reach(i) * .pi / 2))
    }

    func scale(_ i: Int) -> CGFloat {
        guard out else { return 0.2 }
        // Smaller when there are many, so they never touch.
        let resting = min(20, step * 0.68) / Self.largest
        return resting + (1 - resting) * growth(i)
    }

    /// How high its middle is above the bottom of the bar. The dots go below it, just above the home
    /// indicator, where the mail has faded out.
    func rise(_ i: Int) -> CGFloat { out ? Self.height / 2 + 9 * growth(i) : 13 - min(max(home - 7, 0), 27) }
}

// ---------- turning the page ----------

/// Which way the mail goes when you move to another list. Held by reference, so the page on its way
/// out learns the direction as well as the one coming in.
final class PageTurn {
    private(set) var forward = true
    private(set) var fading = false

    func go(from old: String, to new: String, in order: [String], fading: Bool) {
        self.fading = fading
        // One that isn't on the bar, such as Packages or Travel, comes after the rest.
        forward = (order.firstIndex(of: new) ?? order.count) >= (order.firstIndex(of: old) ?? order.count)
    }
}

/// The page you leave slides out one side as the next follows it in from the other.
struct SlidePage: Transition {
    let turn: PageTurn
    let width: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .offset(x: turn.fading ? 0 : side(phase) * width)
            .opacity(turn.fading && !phase.isIdentity ? 0 : 1)
    }

    private func side(_ phase: TransitionPhase) -> CGFloat {
        switch phase {
        case .identity: 0
        case .willAppear: turn.forward ? 1 : -1
        case .didDisappear: turn.forward ? -1 : 1
        }
    }
}
