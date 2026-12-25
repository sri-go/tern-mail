import SwiftUI

// Things you swipe through one at a time, each with a slip that comes out from under it: packages
// (Parcels.swift) and what you've booked (Passes.swift).

/// Something several emails are about.
nonisolated protocol Followed: Identifiable where ID == String {
    /// The latest of them.
    var thread: ThreadSummary { get }
    var emails: [ThreadSummary] { get }
    /// Shows an email of its as it is now.
    mutating func take(_ thread: ThreadSummary)
}

nonisolated extension Followed {
    func holds(_ threadId: String?) -> Bool { emails.contains { $0.id == threadId } }
}

/// The things side by side, and the slip of the one in the middle.
struct Belt<Item: Identifiable, Face: View, Slip: View, Choices: View>: View where Item.ID == String {
    let items: [Item]
    /// The one in the middle. The first when nil.
    @Binding var shown: String?
    let size: CGSize
    /// What says which one you're on.
    let color: Color
    /// Draws one, and whether it's the one in the middle.
    @ViewBuilder let face: (Item, Bool) -> Face
    @ViewBuilder let slip: (Item) -> Slip
    @ViewBuilder let menu: (Item) -> Choices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    /// They have come in from the side.
    @State private var arrived = false
    /// There's something for the slip to come out of.
    @State private var fed = false

    private var middle: Item? { items.first { $0.id == shown } ?? items.first }

    var body: some View {
        VStack(spacing: 0) {
            if width > 0, let middle {
                row(middle)
                    .zIndex(1)
                paper(middle)
                if items.count > 1 { dots(middle) }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(Motion.move, value: middle?.id)
    }

    private func row(_ middle: Item) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, each in
                    let current = each.id == middle.id
                    Button { withAnimation(Motion.page) { shown = each.id } } label: { face(each, current) }
                        .buttonStyle(PressStyle())
                        .contextMenu { menu(each) }
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .scaleEffect(current ? 1 : 0.88)
                        .offset(x: arrived || reduceMotion ? 0 : width)
                        .animation(Motion.arrive(i), value: arrived)
                }
            }
            .scrollTargetLayout()
            .padding(.top, 22)
        }
        .contentMargins(.horizontal, max(16, (width - size.width) / 2), for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        // Nil comes while it settles, and there's always one in the middle.
        .scrollPosition(id: Binding(get: { middle.id }, set: { if let id = $0, id != shown { shown = id } }), anchor: .center)
        // Hidden isn't enough on a Mac with a mouse, which keeps its scroll bars.
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .onAppear { arrived = true }
        .task {
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(380)) }
            fed = true
        }
    }

    private func paper(_ middle: Item) -> some View {
        ZStack(alignment: .top) {
            if fed {
                slip(middle)
                    .id(middle.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .top), removal: .opacity))
            }
        }
        .frame(maxWidth: size.width)
        .padding(.bottom, 16)
        // It comes out from behind the edge.
        .clipped()
        .animation(Motion.feed, value: middle.id)
        .animation(Motion.feed, value: fed)
    }

    private func dots(_ middle: Item) -> some View {
        HStack(spacing: 0) {
            ForEach(items) { each in
                let current = each.id == middle.id
                Button { withAnimation(Motion.page) { shown = each.id } } label: {
                    Rectangle()
                        .fill(current ? color : Color.soft)
                        .frame(width: current ? 20 : 7, height: 7)
                        .frame(minWidth: 24, minHeight: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        // The things themselves are the way to choose one without seeing them.
        .accessibilityHidden(true)
    }
}

// ---------- the stamp ----------

/// What's stamped on something, once. The id says which stamp it is, so another comes down with a new one.
struct Stamp: Equatable {
    let id: String
    let text: String
}

extension View {
    /// Stamps it the first time you're looking at it, and shows the stamp from then on.
    func stamped(_ stamp: Stamp?, current: Bool, inset: EdgeInsets) -> some View { modifier(Stamping(stamp: stamp, current: current, inset: inset)) }
}

private struct Stamping: ViewModifier {
    let stamp: Stamp?
    /// It's the one in the middle.
    let current: Bool
    let inset: EdgeInsets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The stamp that has come down.
    @State private var down: String?
    @State private var hits = 0

    init(stamp: Stamp?, current: Bool, inset: EdgeInsets) {
        self.stamp = stamp
        self.current = current
        self.inset = inset
        _down = State(initialValue: stamp.flatMap { Stamps.has($0.id) ? $0.id : nil })
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if let stamp, down == stamp.id {
                    face(stamp)
                        .transition(reduceMotion ? .opacity : .modifier(active: Lifted(up: true), identity: Lifted(up: false)))
                        .padding(inset)
                }
            }
            // The stamp knocks what's under it as it lands.
            .keyframeAnimator(initialValue: 0.0, trigger: hits) { box, y in
                box.offset(y: y)
            } keyframes: { _ in
                CubicKeyframe(5, duration: 0.07)
                CubicKeyframe(-3, duration: 0.1)
                CubicKeyframe(0, duration: 0.14)
            }
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .heavy), trigger: hits)
            #endif
            .task(id: current ? stamp?.id : nil) {
                guard current, let stamp, down != stamp.id else { return }
                // Once you're looking at it.
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                Stamps.add(stamp.id)
                withAnimation(Motion.stamp) { down = stamp.id }
                guard !reduceMotion else { return }
                try? await Task.sleep(for: .milliseconds(170))
                hits += 1
            }
    }

    private func face(_ stamp: Stamp) -> some View {
        Text(stamp.text)
            .font(.tern(.body, .medium))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.paper)
            .overlay { Rectangle().strokeBorder(Color.ink, lineWidth: Look.line) }
    }

    /// The stamp before it comes down.
    private struct Lifted: ViewModifier {
        let up: Bool

        func body(content: Content) -> some View {
            content
                .scaleEffect(up ? 2.4 : 1)
                .opacity(up ? 0 : 1)
        }
    }
}

/// Which have had their stamp, so each gets it once, the first time you see it's there.
private enum Stamps {
    private static let key = "stampedParcels"

    static func has(_ id: String) -> Bool { UserDefaults.standard.stringArray(forKey: key)?.contains(id) == true }

    static func add(_ id: String) {
        let known = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !known.contains(id) { UserDefaults.standard.set(Array((known + [id]).suffix(60)), forKey: key) }
    }
}

/// The slip under a box or a pass: a line for each email, what comes next, and a button for it.
struct PackingSlip: View {
    struct Action {
        let title: String
        var help = ""
        let run: () -> Void
    }

    let steps: [Package.Step]
    /// Of the steps that are done.
    let color: Color
    let reference: String?
    let action: Action
    var reading: String?
    let openEmail: (ThreadSummary) -> Void
    @State private var printed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                line(step, first: i == 0, last: i == steps.count - 1)
                    .opacity(printed ? 1 : 0)
                    .animation(Motion.print(i), value: printed)
            }
            HStack(spacing: 12) {
                Button(action.title, action: action.run)
                    .buttonStyle(.outlined)
                    .help(action.help)
                Spacer(minLength: 0)
                if let reference {
                    Text(reference)
                        .font(.tern(.footnote))
                        .foregroundStyle(.softer)
                        .lineLimit(1)
                }
            }
            .padding(.top, 18)
        }
        .padding(.top, 20)
        .onAppear { printed = true }
    }

    @ViewBuilder
    private func line(_ step: Package.Step, first: Bool, last: Bool) -> some View {
        let row = HStack(spacing: 14) {
            StepRail(mark: step.mark, color: color, first: first, last: last)
                .frame(width: 14)
            Text(step.title)
                .foregroundStyle(step.mark == .ahead ? .secondary : .primary)
                .padding(.vertical, 6)
            Spacer(minLength: 4)
            if let time = step.time {
                Text(time)
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(minHeight: Self.lineHeight)
        .contentShape(.rect)
        if let thread = step.thread {
            Button { openEmail(thread) } label: { row }
                .buttonStyle(PressStyle())
                .accessibilityHint("Opens the email")
                .background {
                    if reading == thread.id { Rectangle().fill(Color.wash).padding(.horizontal, -8) }
                }
        } else {
            row.accessibilityElement(children: .combine)
        }
    }

    #if os(iOS)
    private static let lineHeight: CGFloat = 44
    #else
    private static let lineHeight: CGFloat = 34
    #endif
}

/// The line down the steps: a filled square for each that's done, and an empty one for what's ahead.
private struct StepRail: View {
    let mark: Package.Step.Mark
    let color: Color
    let first: Bool
    let last: Bool

    var body: some View {
        Canvas { context, size in
            let x = size.width / 2, y = size.height / 2, side: CGFloat = 14
            func line(_ from: CGFloat, _ to: CGFloat) {
                context.fill(Path(CGRect(x: x - 0.5, y: from, width: Look.line, height: to - from)), with: .color(.soft.opacity(0.4)))
            }
            if !first { line(0, y - side / 2) }
            if !last { line(y + side / 2, size.height) }
            let box = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
            if mark == .ahead {
                context.stroke(Path(box.insetBy(dx: 0.5, dy: 0.5)), with: .color(.soft.opacity(0.4)), lineWidth: Look.line)
            } else {
                context.fill(Path(box), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
