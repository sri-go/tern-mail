#if os(iOS)
import SwiftUI

// The top of the phone's screen: a row of icons, a big title and the line under it. The line stays
// while the pages turn below it. In a list the bird waits in the corner, and takes you back to Today.

/// What moves the header. Held by reference, so only the header redraws as you scroll.
@Observable
final class HeaderMotion {
    /// How far the page has been scrolled, up to where the title is folded away.
    fileprivate(set) var scrolled: CGFloat = 0

    func reset() { scrolled = 0 }
}

enum Header {
    /// The row of icons.
    static let row: CGFloat = 52
    /// The title and the room under it.
    static let title: CGFloat = 90
    /// How far the line is below the status bar.
    static let height = row + title
}

extension View {
    /// Makes room for the header over a page that scrolls, and folds the header as it does.
    func underHeader(_ motion: HeaderMotion) -> some View { modifier(UnderHeader(motion: motion)) }

    /// The phone's own bar is off, so its swipe back from the edge has to be asked for.
    func ownTopRow() -> some View {
        toolbar(.hidden, for: .navigationBar)
            .background(EdgeSwipeBack().allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct UnderHeader: ViewModifier {
    let motion: HeaderMotion
    @State private var there = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: Header.height + Look.line)
                    .allowsHitTesting(false)
            }
            .onScrollGeometryChange(for: CGFloat.self) { area in
                min(max(area.contentOffset.y + area.contentInsets.top, 0), Header.title)
            } action: { _, now in
                // Not from a page on its way out.
                if there { motion.scrolled = now }
            }
            .onAppear { there = true }
            .onDisappear { there = false }
    }
}

struct MailHeader<Leading: View, Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    let subtitle: String
    /// It's Today, where the bird has nowhere to take you.
    let today: Bool
    let motion: HeaderMotion
    let pull: SearchPull
    let openToday: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var width: CGFloat = 390
    @State private var titleWidth: CGFloat = 100

    var body: some View {
        let gone = min(max(motion.scrolled, 0), Header.title)
        let folded = gone / Header.title
        let pulled = pull.distance
        let line = Header.height - gone + pulled
        ZStack(alignment: .topLeading) {
            Color.paper
                .frame(height: line)
                .background(Color.paper.ignoresSafeArea(edges: .top))
            name(folded: folded, pulled: pulled)
            if pulled > 0 { caret(pulled) }
            HStack(spacing: 0) {
                leading
                if !today {
                    Button(action: openToday) { BirdMark(height: 25, bill: needsYou ? .needsYou : .ink) }
                        .buttonStyle(IconButtonStyle())
                        .accessibilityLabel("Today")
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, Look.margin - 9)
            .frame(height: Header.row)
            Rule().offset(y: line)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var needsYou: Bool { !model.todayMail.isEmpty || model.pendingCount > 0 }

    private func name(folded: CGFloat, pulled: CGFloat) -> some View {
        // Small enough to sit between the icons.
        let small = min(0.4, max(width - 280, 80) / max(titleWidth, 1))
        let scale = 1 - (1 - small) * folded
        let height: CGFloat = 72
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .bigTitle()
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                .scaleEffect(scale, anchor: .topLeading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.tern(.footnote))
                    .foregroundStyle(Color.soft)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(1 - Double(folded) * 3)
            }
        }
        .frame(height: height)
        .padding(.leading, Look.margin - 3)
        .padding(.trailing, Look.margin)
        .offset(x: folded * 96, y: Header.row + 2 + (( Header.row - height * small) / 2 - Header.row - 2) * folded + pulled * 0.75)
        .opacity(1 - Double(min(max((pulled - 16) / 28, 0), 1)))
        .allowsHitTesting(false)
    }

    /// Pull a list down and its title gives way to a caret: type to search.
    private func caret(_ pulled: CGFloat) -> some View {
        Rectangle()
            .fill(Color.ink)
            .frame(width: 2, height: 50)
            .scaleEffect(y: min(max((pulled - 16) / (SearchPull.enough - 16), 0), 1), anchor: .bottom)
            .offset(x: Look.margin, y: Header.row + 12 + pulled * 0.75)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// The swipe back from the left edge, which iOS turns off along with its own bar.
private struct EdgeSwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> Keeper { Keeper() }
    func updateUIViewController(_: Keeper, context _: Context) {}

    final class Keeper: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer else { return }
            swipe.isEnabled = true
            swipe.delegate = self
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController else { return false }
            return stack.viewControllers.count > 1 && stack.transitionCoordinator == nil
        }

        /// On the first screen the side menu has the edge. Its swipe is on the window, and the two waiting for each
        /// other would leave neither to start.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive _: UITouch) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other.view is UIWindow)
        }
    }
}

// ---------- the top of every other screen ----------

/// The row of icons on a screen of its own, with what it says pinned over what scrolls.
struct TopRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, Look.margin - 9)
        .frame(height: Header.row)
        .background(Color.paper.ignoresSafeArea(edges: .top))
    }
}

/// The title of a screen of its own and the line under it, which scroll with the rest.
struct ScreenTitle: View {
    let title: String
    var line = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .bigTitle()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.leading, Look.margin - 3)
                .padding(.trailing, Look.margin)
                .padding(.top, 2)
                .padding(.bottom, 16)
                .accessibilityAddTraits(.isHeader)
            if line { Rule() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// A sheet as a sheet of paper: square, in Tern's colors.
    func paperSheet() -> some View {
        ternLook()
            .presentationCornerRadius(0)
            .presentationBackground(Color.paper)
    }

    /// Asks until when, from the bottom of the screen. Nothing is snoozed until you pick.
    func snoozeSheet(_ shown: Binding<Bool>, pick: @escaping (Date) -> Void) -> some View {
        sheet(isPresented: shown) { SnoozeChoices(pick: pick) }
    }

    /// The same for one of several emails. The sheet holds on to which, since closing it clears `thread` before the
    /// time you picked gets here.
    func snoozeSheet(_ thread: Binding<ThreadSummary?>, pick: @escaping (ThreadSummary, Date) -> Void) -> some View {
        sheet(item: thread) { thread in SnoozeChoices { pick(thread, $0) } }
    }
}

private struct SnoozeChoices: View {
    @Environment(\.dismiss) private var dismiss
    let pick: (Date) -> Void

    var body: some View {
        let options = Snooze.options()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Snooze until").heading()
                Spacer()
                IconButton("xmark", "Cancel") { dismiss() }
            }
            .padding(.leading, Look.margin)
            .padding(.trailing, Look.margin - 9)
            .padding(.vertical, 14)
            ForEach(options) { option in
                Button {
                    dismiss()
                    pick(option.date)
                } label: {
                    HStack {
                        Text(option.label)
                        Spacer()
                        Text(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    }
                    .padding(.horizontal, Look.margin)
                    .frame(minHeight: 56)
                }
                .buttonStyle(RowButtonStyle())
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .top) { Rule() }
        .paperSheet()
        .presentationDetents([.height(CGFloat(options.count) * 56 + 96)])
    }
}
#endif
