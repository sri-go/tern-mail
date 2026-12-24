import SwiftUI

// Packages as the things themselves, on the Mac and the phone: a box with its day on the label, and the
// packing slip that comes out from under it with a line for every email.

/// The boxes side by side, and the slip of the one in the middle.
struct ParcelsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The box in the middle. The first when nil.
    @Binding var shown: String?
    /// The email open beside the boxes, on the Mac.
    var reading: String?
    let openEmail: (ThreadSummary) -> Void
    @State private var width: CGFloat = 0
    /// The boxes have come in from the side.
    @State private var arrived = false
    /// There's a box for the slip to come out of.
    @State private var fed = false

    private var package: Package? { model.packages.first { $0.id == shown } ?? model.packages.first }

    var body: some View {
        VStack(spacing: 0) {
            if width > 0, let package {
                belt(package)
                    .zIndex(1)
                slip(package)
                if model.packages.count > 1 { dots(package) }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(Motion.move, value: package?.id)
    }

    private func belt(_ package: Package) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(Array(model.packages.enumerated()), id: \.element.id) { i, each in
                    let current = each.id == package.id
                    Button { withAnimation(Motion.page) { shown = each.id } } label: { ParcelBox(package: each, current: current) }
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
        .contentMargins(.horizontal, max(16, (width - ParcelBox.size.width) / 2), for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        // Nil comes while it settles, and there's always a box in the middle.
        .scrollPosition(id: Binding(get: { package.id }, set: { if let id = $0, id != shown { shown = id } }), anchor: .center)
        // Hidden isn't enough on a Mac with a mouse, which keeps its scroll bars.
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .onAppear { arrived = true }
        .task {
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(380)) }
            fed = true
        }
    }

    private func slip(_ package: Package) -> some View {
        ZStack(alignment: .top) {
            if fed {
                PackingSlip(package: package, reading: reading, openEmail: openEmail)
                    .id(package.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .top), removal: .opacity))
            }
        }
        .frame(maxWidth: ParcelBox.size.width + 64)
        // Room for its shadow, as everything above the box's edge is cut off.
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .clipped()
        .padding(.top, -PackingSlip.tucked)
        .animation(Motion.feed, value: package.id)
        .animation(Motion.feed, value: fed)
    }

    private func dots(_ package: Package) -> some View {
        HStack(spacing: 0) {
            ForEach(model.packages) { each in
                let current = each.id == package.id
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
        // The boxes themselves are the way to choose one without seeing them.
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func menu(_ package: Package) -> some View {
        if let page = package.trackingPage {
            Link(destination: page) { Label("Track Package", systemImage: "arrow.up.right") }
        }
        Button("Show Latest Email", systemImage: "envelope") { openEmail(package.thread) }
        CopyTrackingButton(package: package)
    }

    /// The tint behind the top of the page, as on Today.
    static var sky: some View {
        LinearGradient(colors: [.accentColor.opacity(0.13), .accentColor.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 340)
            .ignoresSafeArea()
    }

    static var none: some View {
        ContentUnavailableView("No packages", systemImage: "shippingbox", description: Text("When a store or carrier emails you that something shipped, it shows up here."))
    }
}

/// Cardboard, tape and paper. The label is the same in the dark: it's a sticker.
private enum Card {
    static let front = shade(0xDCB988, 0xC39A63)
    static let flap = shade(0xC99F69, 0xA17A47)
    static let tape = shade(0xF3E3CB, 0xECD3AB)
    static let paper = shade(0xF8F4EA, 0x35312B)
    static let label = shade(0xFFFDF7, 0xFFFDF7)
    static let ink = shade(0x1D1710, 0x1D1710)
    static let faded = shade(0x5D564D, 0x5D564D)
    static let stamp = shade(0x127A72, 0x127A72)

    private static func shade(_ light: UInt32, _ dark: UInt32) -> Color { Looks.ColorChoice("card", light, dark).shown }
}

/// One package as a box, with the store and the day on its label.
struct ParcelBox: View {
    let package: Package
    /// It's the one in the middle.
    let current: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stamped: Bool
    @State private var hits = 0

    #if os(iOS)
    static let size = CGSize(width: 270, height: 196)
    #else
    static let size = CGSize(width: 244, height: 176)
    #endif

    init(package: Package, current: Bool) {
        self.package = package
        self.current = current
        _stamped = State(initialValue: package.status == .delivered && Stamps.has(package.id))
    }

    private var day: String { package.day() ?? (package.status == .delivered ? "Delivered" : "On its way") }

    /// Under the day: the hours it should come between, or else where it is.
    private var note: String {
        if package.status == .delivered, let place = package.place, !place.isEmpty { return place }
        if package.status != .delayed, let hours = package.hours { return hours }
        return day == package.progress ? package.reference ?? "" : package.progress
    }

    var body: some View {
        ZStack(alignment: .top) {
            Card.front
            Card.flap.frame(height: Self.size.height * 0.21)
            Card.tape.opacity(0.85).frame(width: 46, height: Self.size.height * 0.4)
            label
                .padding(EdgeInsets(top: Self.size.height * 0.275, leading: 18, bottom: 16, trailing: 18))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) {
            if stamped {
                stamp
                    .transition(reduceMotion ? .opacity : .modifier(active: Lifted(up: true), identity: Lifted(up: false)))
                    .padding(EdgeInsets(top: 0, leading: 0, bottom: 24, trailing: 10))
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 9, y: 9)
        // The stamp knocks the box as it lands.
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
        .task(id: current && package.status == .delivered && !stamped) {
            guard current, package.status == .delivered, !stamped else { return }
            // Once you're looking at it.
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            Stamps.add(package.id)
            withAnimation(Motion.stamp) { stamped = true }
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(170))
            hits += 1
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([package.store, package.day(), package.progress].compactMap(\.self).joined(separator: ", "))
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(package.store)
                .font(.subheadline.weight(.semibold))
            Text(day)
                .font(.title.weight(.bold))
                .minimumScaleFactor(0.6)
            Text(note)
                .font(.footnote)
                .foregroundStyle(Card.faded)
            Spacer(minLength: 4)
            Barcode(text: package.id)
                .frame(height: 20)
        }
        .lineLimit(1)
        .foregroundStyle(Card.ink)
        // The box doesn't grow, so its words stop too.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Card.label, in: .rect(cornerRadius: 4))
    }

    private var stamp: some View {
        Text("Delivered")
            .font(.system(size: 17, weight: .heavy))
            .foregroundStyle(Card.stamp)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Card.label.opacity(0.9), in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Card.stamp, lineWidth: 3) }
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

/// Which boxes have had their stamp, so each gets it once, the first time you see it's there.
private enum Stamps {
    private static let key = "stampedParcels"

    static func has(_ id: String) -> Bool { UserDefaults.standard.stringArray(forKey: key)?.contains(id) == true }

    static func add(_ id: String) {
        let known = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !known.contains(id) { UserDefaults.standard.set(Array((known + [id]).suffix(60)), forKey: key) }
    }
}

/// Bars drawn from a package's number. Only for looks: nothing can scan them.
private struct Barcode: View {
    let text: String

    var body: some View {
        Canvas { context, size in
            let widths = text.utf8.flatMap { [CGFloat($0 & 3) + 1, CGFloat($0 >> 2 & 3) + 1.5] }
            guard !widths.isEmpty else { return }
            var x: CGFloat = 0
            var i = 0
            while x < size.width {
                let width = min(widths[i % widths.count], size.width - x)
                if i.isMultiple(of: 2) { context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)), with: .color(Card.ink)) }
                x += width
                i += 1
            }
        }
        .accessibilityHidden(true)
    }
}

/// The slip under a box: a line for each email, the day it's due, and the way to the carrier's page.
struct PackingSlip: View {
    let package: Package
    var reading: String?
    let openEmail: (ThreadSummary) -> Void
    @Environment(\.openURL) private var openURL
    @State private var printed = false

    /// How much of it stays under the box.
    static let tucked: CGFloat = 34

    var body: some View {
        let steps = package.steps()
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                line(step, first: i == 0, last: i == steps.count - 1)
                    .opacity(printed ? 1 : 0)
                    .animation(Motion.print(i), value: printed)
            }
            HStack(spacing: 12) {
                if let page = package.trackingPage {
                    button("Track with \(package.carrier ?? "carrier")") { openURL(page) }
                        .help("Open the \(package.carrier ?? "carrier") tracking page")
                } else {
                    button("Open Email") { openEmail(package.thread) }
                }
                Spacer(minLength: 0)
                if let reference = package.reference {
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
                .fill(Card.paper)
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
