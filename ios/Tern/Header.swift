#if os(iOS)
import SwiftUI

// The top of the phone's screen: a row of icons, a big title and the thick line under it. The line stays
// while the pages turn below it. On Today it's your day, and the bird stands on it at the time it is; in a
// list the bird waits in the corner, and takes you back to Today.

/// What moves the header. Held by reference, so only the header redraws as you scroll.
@Observable
final class HeaderMotion {
    /// How far the page has been scrolled, up to where the title is folded away.
    fileprivate(set) var scrolled: CGFloat = 0
    /// The time the bird has been dragged to.
    fileprivate(set) var time: Date?

    func reset() {
        scrolled = 0
        time = nil
    }
}

enum Header {
    /// The row of icons.
    static let row: CGFloat = 52
    /// The title and the room under it.
    static let title: CGFloat = 90
    /// Where the bird stands, over the line.
    static let perch: CGFloat = 46
    static let bird: CGFloat = 32

    /// How far the line is below the status bar.
    static func height(today: Bool) -> CGFloat { row + title + (today ? perch : 0) }
}

extension View {
    /// Makes room for the header over a page that scrolls, and folds the header as it does.
    func underHeader(_ motion: HeaderMotion, today: Bool = false) -> some View { modifier(UnderHeader(motion: motion, today: today)) }

    /// The phone's own bar is off, so its swipe back from the edge has to be asked for.
    func ownTopRow() -> some View {
        toolbar(.hidden, for: .navigationBar)
            .background(EdgeSwipeBack().allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct UnderHeader: ViewModifier {
    let motion: HeaderMotion
    let today: Bool
    @State private var there = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear
                    .frame(height: Header.height(today: today) + Look.line)
                    .allowsHitTesting(false)
            }
            .onScrollGeometryChange(for: CGFloat.self) { area in
                min(max(area.contentOffset.y + area.contentInsets.top, 0), Header.title + Header.perch)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let subtitle: String
    /// The day is on the line.
    let today: Bool
    let motion: HeaderMotion
    let pull: SearchPull
    let openToday: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var width: CGFloat = 390
    @State private var titleWidth: CGFloat = 100

    var body: some View {
        let tall = Header.title + (today ? Header.perch : 0)
        let gone = min(max(motion.scrolled, 0), tall)
        let folded = gone / tall
        let pulled = pull.distance
        let line = Header.row + tall - gone + pulled
        ZStack(alignment: .topLeading) {
            Color.paper
                .frame(height: line)
                .background(Color.paper.ignoresSafeArea(edges: .top))
            name(folded: folded, pulled: pulled)
            if pulled > 0 { caret(pulled) }
            HStack(spacing: 0) {
                leading
                // The bird's place in a list.
                if !today {
                    Button(action: openToday) { Color.clear }
                        .buttonStyle(IconButtonStyle())
                        .accessibilityLabel("Today")
                }
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, Look.margin - 9)
            .frame(height: Header.row)
            TimelineView(.everyMinute) { clock in
                let now = debugClock(clock.date)
                DayLine(shown: today, folded: folded, now: now, motion: motion, line: line, width: width, needsYou: needsYou,
                        reduceMotion: reduceMotion)
            }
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
        let shown = motion.time.map { $0.formatted(date: .omitted, time: .shortened) } ?? title
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(shown)
                .bigTitle()
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                .scaleEffect(scale, anchor: .topLeading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.footnote)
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
        .animation(nil, value: motion.time)
        .allowsHitTesting(false)
    }

    /// Pull a list down and its title gives way to a caret: type to search.
    private func caret(_ pulled: CGFloat) -> some View {
        Rectangle()
            .fill(Color.ink)
            .frame(width: 4, height: 50)
            .scaleEffect(y: min(max((pulled - 16) / (SearchPull.enough - 16), 0), 1), anchor: .bottom)
            .offset(x: Look.margin, y: Header.row + 12 + pulled * 0.75)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// The thick line, the day that hangs from it, and the bird.
private struct DayLine: View {
    @Environment(AppModel.self) private var model
    let shown: Bool
    let folded: CGFloat
    let now: Date
    let motion: HeaderMotion
    /// Where the line is, from the top.
    let line: CGFloat
    let width: CGFloat
    let needsYou: Bool
    let reduceMotion: Bool

    private static let first = 8.0, last = 22.0

    private func x(_ hour: Double) -> CGFloat {
        Look.margin + CGFloat((min(max(hour, Self.first), Self.last) - Self.first) / (Self.last - Self.first)) * (width - Look.margin * 2)
    }

    private func hour(_ date: Date) -> Double {
        let start = Calendar.current.startOfDay(for: now)
        return date.timeIntervalSince(start) / 3600
    }

    private func time(at x: CGFloat) -> Date {
        let part = min(max((x - Look.margin) / max(width - Look.margin * 2, 1), 0), 1)
        // To five minutes, which is as fine as a finger is.
        let minutes = ((Self.first + Double(part) * (Self.last - Self.first)) * 12).rounded() * 5
        return Calendar.current.startOfDay(for: now).addingTimeInterval(minutes * 60)
    }

    var body: some View {
        let events = model.calendar.events(on: Calendar.current.startOfDay(for: now)).filter { !$0.declined && !$0.isBanner }
        let day = shown ? 1 - Double(min(folded * 2, 1)) : 0
        ZStack(alignment: .topLeading) {
            Rule().offset(y: line)
            Group {
                ForEach(events) { event in
                    let from = x(hour(event.from)), to = x(hour(event.to))
                    Rectangle()
                        .fill(Color.ink)
                        .frame(width: max(4, to - from), height: lit(event) ? 17 : 9)
                        .offset(x: from, y: line + Look.line)
                        .animation(Motion.quick, value: lit(event))
                }
                ForEach([8, 12, 16, 20], id: \.self) { hour in
                    Text("\((hour + 11) % 12 + 1)")
                        .font(.footnote)
                        .foregroundStyle(Color.soft)
                        .offset(x: x(Double(hour)), y: line + 18)
                        .opacity(motion.time == nil ? 1 : 0)
                }
            }
            .opacity(day)
            .accessibilityHidden(true)
            if shown {
                Color.clear
                    .frame(height: 84)
                    .contentShape(.rect)
                    .gesture(drag)
                    .offset(y: line - 48)
                    .allowsHitTesting(folded < 0.2)
                    .accessibilityElement()
                    .accessibilityLabel("Time of day")
                    .accessibilityValue((motion.time ?? now).formatted(date: .omitted, time: .shortened))
                    .accessibilityAdjustableAction { way in
                        let from = motion.time ?? now
                        motion.time = from.addingTimeInterval(way == .increment ? 1800 : -1800)
                    }
            }
            BirdMark(height: Header.bird, bill: needsYou ? .needsYou : .ink)
                .modifier(Flight(home: shown ? 0 : 1, line: CGPoint(x: x(hour(motion.time ?? now)) - 5, y: line - Header.bird), corner: Self.corner, leaps: !reduceMotion))
                .opacity(shown ? day : 1)
                .animation(Motion.page, value: shown)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .sensoryFeedback(.selection, trigger: motion.time.map { hour($0).rounded(.down) }) { _, now in now != nil }
    }

    /// In the row of icons, after the menu.
    private static let corner = CGPoint(x: Look.margin - 9 + 44 + 10, y: (Header.row - Header.bird * 0.78) / 2)

    private func lit(_ event: CalendarEvent) -> Bool { motion.time.map { event.from <= $0 && event.to > $0 } ?? false }

    /// The bird follows the finger along the day, and goes back to now when you let go.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { motion.time = time(at: $0.location.x) }
            .onEnded { _ in withAnimation(Motion.menu) { motion.time = nil } }
    }
}

/// From the line to the corner and back, over a small arc.
private struct Flight: ViewModifier, Animatable {
    var home: CGFloat
    var line: CGPoint
    let corner: CGPoint
    let leaps: Bool

    var animatableData: AnimatablePair<CGFloat, CGPoint.AnimatableData> {
        get { AnimatablePair(home, line.animatableData) }
        set {
            home = newValue.first
            line.animatableData = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let arc = leaps ? sin(.pi * home) * -30 : 0
        content
            .scaleEffect(1 - 0.22 * home, anchor: .topLeading)
            .offset(x: line.x + (corner.x - line.x) * home, y: line.y + (corner.y - line.y) * home + arc)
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
