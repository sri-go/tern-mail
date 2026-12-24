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
        .frame(maxWidth: size.width + 64)
        // Room for its shadow, as everything above the edge is cut off.
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .clipped()
        .padding(.top, -PackingSlip.tucked)
        .animation(Motion.feed, value: middle.id)
        .animation(Motion.feed, value: fed)
    }

    private func dots(_ middle: Item) -> some View {
        HStack(spacing: 0) {
            ForEach(items) { each in
                let current = each.id == middle.id
                Button { withAnimation(Motion.page) { shown = each.id } } label: {
                    Capsule()
                        .fill(Color.accentColor.opacity(current ? 1 : 0.3))
                        .frame(width: current ? 18 : 7, height: 7)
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

/// The tint behind the top of a page, as on Today.
struct PageSky: View {
    var body: some View {
        LinearGradient(colors: [.accentColor.opacity(0.13), .accentColor.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 340)
            .ignoresSafeArea()
    }
}

// ---------- the stamp ----------

/// What's stamped on something, once. The id says which stamp it is, so another comes down with a new one.
struct Stamp: Equatable {
    let id: String
    let text: String
    let color: Color
    let paper: Color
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
            .font(.system(size: 17, weight: .heavy))
            .foregroundStyle(stamp.color)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(stamp.paper.opacity(0.9), in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(stamp.color, lineWidth: 3) }
            .rotationEffect(.degrees(-11))
    }

    /// The stamp before it comes down.
    private struct Lifted: ViewModifier {
        let up: Bool

        func body(content: Content) -> some View {
            content
                .scaleEffect(up ? 2.8 : 1)
                .rotationEffect(.degrees(up ? -13 : 0))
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

/// Bars drawn from a number. Only for looks: nothing can scan them.
struct Barcode: View {
    let text: String
    let ink: Color

    var body: some View {
        Canvas { context, size in
            let widths = text.utf8.flatMap { [CGFloat($0 & 3) + 1, CGFloat($0 >> 2 & 3) + 1.5] }
            guard !widths.isEmpty else { return }
            var x: CGFloat = 0
            var i = 0
            while x < size.width {
                let width = min(widths[i % widths.count], size.width - x)
                if i.isMultiple(of: 2) { context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)), with: .color(ink)) }
                x += width
                i += 1
            }
        }
        .accessibilityHidden(true)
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
    let reference: String?
    let action: Action
    var reading: String?
    let openEmail: (ThreadSummary) -> Void
    @State private var printed = false

    /// How much of it stays under the box.
    static let tucked: CGFloat = 34
    private static let paper = Looks.ColorChoice("slip", 0xF8F4EA, 0x35312B).shown

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                line(step, first: i == 0, last: i == steps.count - 1)
                    .opacity(printed ? 1 : 0)
                    .animation(Motion.print(i), value: printed)
            }
            HStack(spacing: 12) {
                button(action.title, action: action.run)
                    .help(action.help)
                Spacer(minLength: 0)
                if let reference {
                    Text(reference)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.top, 12)
        }
        .padding(EdgeInsets(top: Self.tucked + 12, leading: 14, bottom: 26, trailing: 14))
        .background {
            TornPaper()
                .fill(Self.paper)
                .shadow(color: .black.opacity(0.13), radius: 6, y: 4)
        }
        .onAppear { printed = true }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .fontWeight(.semibold)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            #if os(iOS)
            .controlSize(.large)
            // Dark on the lighter accent of dark mode.
            .foregroundStyle(Color(.systemBackground))
            #endif
    }

    @ViewBuilder
    private func line(_ step: Package.Step, first: Bool, last: Bool) -> some View {
        let row = HStack(spacing: 10) {
            StepRail(mark: step.mark, first: first, last: last)
                .frame(width: 14)
            Text(step.title)
                .foregroundStyle(step.mark == .ahead ? .secondary : .primary)
                .padding(.vertical, 6)
            Spacer(minLength: 4)
            if let time = step.time {
                Text(time)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(minHeight: Self.lineHeight)
        .contentShape(.rect)
        if let thread = step.thread {
            Button { openEmail(thread) } label: { row }
                .buttonStyle(PressStyle(shrinks: false))
                .accessibilityHint("Opens the email")
                .background {
                    if reading == thread.id { RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.07)).padding(.horizontal, -6) }
                }
        } else {
            row.accessibilityElement(children: .combine)
        }
    }

    #if os(iOS)
    private static let lineHeight: CGFloat = 42
    #else
    private static let lineHeight: CGFloat = 32
    #endif
}

/// The line down a slip: solid as far as it has come, dotted for what's ahead.
private struct StepRail: View {
    let mark: Package.Step.Mark
    let first: Bool
    let last: Bool

    var body: some View {
        Canvas { context, size in
            let x = size.width / 2, y = size.height / 2, radius: CGFloat = 5
            func line(_ from: CGFloat, _ to: CGFloat, dotted: Bool) {
                let path = Path { $0.move(to: CGPoint(x: x, y: from)); $0.addLine(to: CGPoint(x: x, y: to)) }
                context.stroke(path, with: .color(.accentColor.opacity(dotted ? 0.6 : 1)), style: StrokeStyle(lineWidth: 2, lineCap: dotted ? .round : .butt, dash: dotted ? [0, 5] : []))
            }
            if !first { line(0, y - radius, dotted: mark == .ahead) }
            if !last { line(y + radius, size.height, dotted: mark == .latest) }
            let ring = Path(ellipseIn: CGRect(x: x - radius + 1, y: y - radius + 1, width: radius * 2 - 2, height: radius * 2 - 2))
            if mark == .latest { context.fill(ring, with: .color(.accentColor)) }
            context.stroke(ring, with: .color(.accentColor.opacity(mark == .ahead ? 0.6 : 1)), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }
}

/// Paper torn off along the bottom.
private struct TornPaper: Shape {
    func path(in rect: CGRect) -> Path {
        let teeth = max(1, (rect.width / 16).rounded()), step = rect.width / teeth, depth: CGFloat = 6
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - depth))
        for i in 0 ..< Int(teeth) {
            let x = rect.maxX - CGFloat(i) * step
            path.addLine(to: CGPoint(x: x - step / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: x - step, y: rect.maxY - depth))
        }
        path.closeSubpath()
        return path
    }
}
