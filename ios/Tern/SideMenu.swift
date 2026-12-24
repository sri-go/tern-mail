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
    var takesTaps: Bool { start == nil && dropped.timeIntervalSinceNow < -0.15 }

    func open() { settle(true) }
    func close() { settle(false) }

    /// The finger has moved this far to the right.
    func drag(_ x: CGFloat) {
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
/// splits, the other mailboxes, your accounts and Settings.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            account
                .padding(EdgeInsets(top: 16, leading: 18, bottom: 10, trailing: 14))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    places(model.todayPlaces)
                    if chosen == SectionBar.review || model.offersReview() {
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
                    places(model.inboxPlaces + model.otherPlaces.filter(\.inInbox))
                    heading("Mailboxes")
                    places(model.otherPlaces.filter { !$0.inInbox })
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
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

    private func row(_ title: String, icon: String, count: Int = 0, on: Bool = false, action: @escaping () -> Void) -> some View {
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
        .buttonStyle(PressStyle(shrinks: false))
        .accessibilityAddTraits(on ? .isSelected : [])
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
