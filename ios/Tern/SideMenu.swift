#if os(iOS)
import SwiftUI

/// Whether the side menu is out, and how far. The menu follows your finger, so only it reads `out`.
@Observable
final class SideMenuPull {
    static let width: CGFloat = 296
    /// 0 is off the edge and 1 all the way out.
    private(set) var out: CGFloat = 0
    /// On screen, if only partly.
    private(set) var shown = false
    @ObservationIgnored private var start: CGFloat?
    @ObservationIgnored private var dropped = Date.distantPast
    /// A finger lifted off after a drag is still on the row it began on, and that's no tap.
    var takesTaps: Bool { start == nil && !holding && dropped.timeIntervalSinceNow < -0.15 }

    /// A split in it is being moved, so it stays where it is.
    @ObservationIgnored var holding = false {
        didSet { if !holding { dropped = .now } }
    }

    func open() { settle(true) }
    func close() { settle(false) }

    /// The finger has moved this far to the right.
    func drag(_ x: CGFloat) {
        guard !holding else { return }
        appear()
        let from = start ?? out
        start = from
        out = min(max(from + x / Self.width, 0), 1)
    }

    /// The finger is gone, and it was heading this much further.
    func drop(heading: CGFloat) {
        guard start != nil else { return }
        start = nil
        dropped = .now
        settle(out + heading / Self.width > 0.5)
    }

    private func appear() {
        guard !shown else { return }
        shown = true
        // The menu takes the keyboard's place.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func settle(_ open: Bool) {
        if open { appear() }
        withAnimation(Motion.menu) { out = open ? 1 : 0 } completion: { [self] in
            // Unless it's been caught again on the way.
            if out == 0, start == nil { shown = false }
        }
    }
}

/// Everywhere in Tern, in a panel from the left edge: the views that aren't lists of mail, the inbox and its
/// splits, the other mailboxes, your accounts and Settings. Hold a split and drag it to move it among the others.
struct SideMenu: View {
    enum Screen { case calendar, cleanup, settings }

    let pull: SideMenuPull
    /// The page on screen.
    let chosen: String
    let open: (String) -> Void
    let show: (Screen) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            if pull.shown {
                Color.black.opacity(0.28 * pull.out)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { pull.close() }
                    .accessibilityHidden(true)
                SideMenuPanel(pull: pull, chosen: chosen, open: open, show: show)
                    .frame(width: SideMenuPull.width)
                    .padding(.leading, 8)
                    .padding(.bottom, 8)
                    // Down past the home indicator, as the panel floats over the whole screen.
                    .ignoresSafeArea(.container, edges: .bottom)
                    .offset(x: reduceMotion ? 0 : (pull.out - 1) * (SideMenuPull.width + 24))
                    .opacity(reduceMotion ? pull.out : 1)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { pull.close() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .simultaneousGesture(
            DragGesture(minimumDistance: 14, coordinateSpace: .global)
                .onChanged { drag in
                    // Up and down is for the list in it.
                    if pull.out == 1, abs(drag.translation.width) < abs(drag.translation.height) { return }
                    pull.drag(drag.translation.width)
                }
                .onEnded { pull.drop(heading: $0.predictedEndTranslation.width - $0.translation.width) },
            isEnabled: pull.shown
        )
    }
}

private struct SideMenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(\.colorScheme) private var scheme
    let pull: SideMenuPull
    let chosen: String
    let open: (String) -> Void
    let show: (SideMenu.Screen) -> Void
    /// The split being moved.
    @State private var lift: SplitLift?
    @State private var rowHeight: CGFloat = 44
    private static let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            account
                .padding(EdgeInsets(top: 16, leading: 18, bottom: 10, trailing: 14))
            ScrollView {
                VStack(alignment: .leading, spacing: Self.gap) {
                    places(model.todayPlaces)
                    if chosen == SectionBar.review || model.offersReview {
                        row("Review", icon: "text.bubble", count: model.pendingCount, on: chosen == SectionBar.review) { open(SectionBar.review) }
                    }
                    row("Calendar", icon: "calendar") { show(.calendar) }
                    // Only while there are any, or while you're there.
                    if chosen == AppModel.packagesPlace || !model.packages.isEmpty {
                        row("Packages", icon: "shippingbox", count: model.comingPackages.count, on: chosen == AppModel.packagesPlace) { open(AppModel.packagesPlace) }
                    }
                    if chosen == AppModel.travelPlace || !model.bookings.isEmpty {
                        row("Travel", icon: "airplane.departure", count: model.comingBookings.count, on: chosen == AppModel.travelPlace) { open(AppModel.travelPlace) }
                    }
                    if let count = model.cleanupCount, count > 0 {
                        row("Clean Up", icon: "archivebox", count: count) { show(.cleanup) }
                    }
                    // Apart, since a split and a mailbox can share a name.
                    heading("Inbox")
                    inbox
                    heading("Mailboxes")
                    places(model.otherPlaces.filter { !$0.inInbox })
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .sensoryFeedback(.impact, trigger: lift?.id) { _, now in now != nil }
            .sensoryFeedback(.selection, trigger: lift?.to) { was, now in was != nil && now != nil }
            // One that comes or goes meanwhile leaves the places wrong, so it's put back.
            .onChange(of: model.inboxPlaces.map(\.id)) { lift = nil }
            Divider()
                .padding(.horizontal, 18)
            row("Settings", icon: "gearshape") { show(.settings) }
                .padding(EdgeInsets(top: 8, leading: 8, bottom: 14, trailing: 8))
        }
        // Lighter than the page under it in the dark, as a sheet is.
        .background(Color(scheme == .dark ? .secondarySystemBackground : .systemBackground).opacity(0.82), in: Self.shape)
        .glassEffect(.regular, in: Self.shape)
        .clipShape(Self.shape)
    }

    private static let shape = RoundedRectangle(cornerRadius: 38, style: .continuous)

    /// Whose mail it is. With several accounts, a tap switches.
    @ViewBuilder
    private var account: some View {
        if accounts.several {
            Menu { AccountChoices() } label: {
                HStack {
                    name
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Switches accounts")
        } else {
            name
        }
    }

    private var name: some View {
        HStack(spacing: 10) {
            if let account = accounts.all.first(where: { $0.id == accounts.openId }) { AccountBadge(account: account, size: 32) }
            Text(model.email ?? "Tern")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(minHeight: 36)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(EdgeInsets(top: 16, leading: 12, bottom: 4, trailing: 12))
            .accessibilityAddTraits(.isHeader)
    }

    private func places(_ places: [MailPlace]) -> some View {
        ForEach(places) { place in
            row(place.name, icon: place.icon, count: place.count, on: place.id == chosen) { open(place.id) }
        }
    }

    /// The inbox, its splits, which can be moved, and the labels.
    private var inbox: some View {
        let splits = model.inboxPlaces.map(\.id).filter { $0.hasPrefix("split:") }
        return ForEach(model.inboxPlaces + model.otherPlaces.filter(\.inInbox)) { place in
            let at = splits.firstIndex(of: place.id)
            let up = lift?.id == place.id
            row(place.name, icon: place.icon, count: place.count, on: place.id == chosen, held: up) { open(place.id) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                .background {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(scheme == .dark ? .tertiarySystemBackground : .systemBackground))
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                        .opacity(up ? 1 : 0)
                }
                .scaleEffect(up ? 1.02 : 1)
                .animation(Motion.quick, value: up)
                .offset(y: at.flatMap { lift?.offset($0) } ?? 0)
                // The one that's held stays under the finger.
                .animation(up ? nil : Motion.move, value: lift?.to)
                .zIndex(up ? 1 : 0)
                .gesture(HoldAndDrag(enabled: at != nil && splits.count > 1) { step in
                    guard let at else { return }
                    switch step {
                    case .began:
                        pull.holding = true
                        lift = SplitLift(id: place.id, from: at, sizes: splits.map { _ in rowHeight }, gap: Self.gap)
                    case .moved(let distance): lift?.move(distance)
                    case .ended:
                        pull.holding = false
                        guard let lift else { return }
                        withAnimation(Motion.move) {
                            self.lift = nil
                            move(place, to: lift.to)
                        }
                    }
                })
                .accessibilityActions {
                    if let at {
                        if at > 0 { Button("Move Up") { move(place, to: at - 1) } }
                        if at < splits.count - 1 { Button("Move Down") { move(place, to: at + 1) } }
                    }
                }
        }
    }

    private func move(_ place: MailPlace, to at: Int) { model.moveSplit(String(place.id.dropFirst("split:".count)), to: at) }

    private func row(_ title: String, icon: String, count: Int = 0, on: Bool = false, held: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            guard pull.takesTaps else { return }
            action()
            pull.close()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                    .frame(width: 26)
                Text(title)
                    .fontWeight(on ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text(count.formatted())
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(Color.accentColor.opacity(on ? 0.14 : 0), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false, dims: !held))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A finger that rests on a row and then moves up or down. One of SwiftUI's own would keep the list from scrolling.
private struct HoldAndDrag: UIGestureRecognizerRepresentable {
    enum Step { case began, moved(CGFloat), ended }

    let enabled: Bool
    let act: (Step) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGFloat = 0

        /// Together with the button's own, which would keep it from starting; `takesTaps` stops the tap at the end.
        /// Not with the list's, which mustn't scroll meanwhile.
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.3
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context _: Context) { press.isEnabled = enabled }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        // On the screen, as the row itself moves.
        let y = press.location(in: nil).y
        switch press.state {
        case .began:
            context.coordinator.start = y
            act(.began)
        case .changed: act(.moved(y - context.coordinator.start))
        case .ended, .cancelled, .failed: act(.ended)
        default: break
        }
    }
}

/// A finger coming in from the left edge of the screen. The swipes on a row start anywhere else on it.
/// It listens on the window, since a gesture of SwiftUI's own gets no touches that land on the list.
struct SideMenuEdge: UIViewRepresentable {
    let pull: SideMenuPull
    let enabled: Bool

    func makeUIView(context _: Context) -> Listener { Listener(pull: pull) }
    func updateUIView(_ view: Listener, context _: Context) { view.edge.isEnabled = enabled }

    final class Listener: UIView, UIGestureRecognizerDelegate {
        let edge = UIScreenEdgePanGestureRecognizer()
        private let pull: SideMenuPull

        init(pull: SideMenuPull) {
            self.pull = pull
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            edge.edges = .left
            edge.delegate = self
            edge.addTarget(self, action: #selector(moved))
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("Not from a storyboard") }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            edge.view?.removeGestureRecognizer(edge)
            window?.addGestureRecognizer(edge)
        }

        @objc private func moved() {
            switch edge.state {
            case .began, .changed: pull.drag(edge.translation(in: nil).x)
            // As far as it would carry on by itself.
            case .ended: pull.drop(heading: edge.velocity(in: nil).x * 0.2)
            case .cancelled, .failed: pull.drop(heading: 0)
            default: break
            }
        }

        /// Not over a sheet, nor on the bar along the bottom, which a finger slides along. Away from the edge it
        /// isn't even asked, so it never holds up a swipe on a row.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, window.rootViewController?.presentedViewController == nil else { return false }
            let place = touch.location(in: window)
            return place.x < 24 && place.y < window.bounds.height - 90
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}
#endif
