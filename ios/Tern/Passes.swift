import SwiftUI

// What you've booked as the things you'd hold, on the Mac and the phone: a boarding pass, a train ticket,
// a hotel's key card, a cab card. Each has a slip with a line for every email about it.

/// The passes side by side, the trip the middle one belongs to, and its slip.
struct PassesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    /// The pass in the middle. The next one up when nil.
    @Binding var shown: String?
    /// The email open beside the passes, on the Mac.
    var reading: String?
    let openEmail: (ThreadSummary) -> Void

    var body: some View {
        // A stub tears off when the flight leaves, email or not.
        TimelineView(.everyMinute) { clock in
            let now = debugTravelClock(clock.date, model.bookings)
            let middle = model.bookings.first { $0.id == shown } ?? model.nextBooking(now: now)
            VStack(spacing: 0) {
                if let middle { trip(middle.trip) }
                Belt(items: model.bookings, shown: Binding(get: { middle?.id }, set: { shown = $0 }), size: PassCard.size) { booking, current in
                    PassCard(booking: booking, current: current, now: now)
                } slip: { booking in
                    PackingSlip(steps: booking.steps(now: now), reference: booking.code, action: action(booking, now: now), reading: reading, openEmail: openEmail)
                } menu: { booking in
                    menu(booking)
                }
            }
        }
    }

    private func trip(_ trip: Booking.Trip) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(trip.name)
                .fontWeight(.semibold)
            Text(trip.dates)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(.title3)
        .lineLimit(1)
        .id(trip)
        .transition(.opacity)
        .animation(Motion.fade, value: trip)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// What you'd want next: to check in the day before, how the flight is doing after that, the way to the hotel.
    private func action(_ booking: Booking, now: Date) -> PackingSlip.Action {
        let left = booking.starts.serverDate.timeIntervalSince(now) / 3600
        if booking.status != .canceled, !booking.over(now) {
            if let page = booking.checkInPage, (2 ... 24).contains(left) {
                return .init(title: "Check In", help: "Open \(booking.company)'s site") { openURL(page) }
            }
            if let page = booking.statusPage { return .init(title: "Flight Status", help: "Open the flight on FlightAware") { openURL(page) } }
            if let page = booking.directions { return .init(title: "Directions", help: "Open Apple Maps") { openURL(page) } }
        }
        return .init(title: "Open Email") { openEmail(booking.thread) }
    }

    @ViewBuilder
    private func menu(_ booking: Booking) -> some View {
        if let page = booking.checkInPage { Link(destination: page) { Label("Check In", systemImage: "checkmark.circle") } }
        if let page = booking.statusPage { Link(destination: page) { Label("Flight Status", systemImage: "airplane") } }
        if let page = booking.directions { Link(destination: page) { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") } }
        Button("Show Latest Email", systemImage: "envelope") { openEmail(booking.thread) }
        if let code = booking.code {
            Button("Copy Confirmation Code", systemImage: "doc.on.doc") { copyText(code) }
        }
    }

    static var none: some View {
        ContentUnavailableView("No trips", systemImage: "airplane", description: Text("When an airline or a hotel emails you a booking, it shows up here."))
    }
}

/// Paper and plastic look the same in the dark.
private enum Pass {
    static let paper = Color(red: 1, green: 0.996, blue: 0.984)
    static let ink = Color(red: 0.114, green: 0.09, blue: 0.063)
    static let faded = Color(red: 0.4, green: 0.37, blue: 0.33)
    static let late = Color(red: 0.702, green: 0.259, blue: 0.059)
    static let gone = Color(red: 0.69, green: 0.13, blue: 0.13)
    static let flown = Color(red: 0.071, green: 0.478, blue: 0.447)
    static let brick = Color(red: 0.635, green: 0.29, blue: 0.184)
    static let yellow = Color(red: 0.965, green: 0.79, blue: 0.27)
    static let amber = Color(red: 0.96, green: 0.69, blue: 0.3)

    /// The band across the top. An airline keeps its color, whichever it got.
    static func band(_ booking: Booking) -> Color {
        guard booking.kind == .flight else { return brick }
        let colors = [Color(red: 0.05, green: 0.42, blue: 0.4), Color(red: 0.13, green: 0.3, blue: 0.53), Color(red: 0.36, green: 0.24, blue: 0.48), Color(red: 0.55, green: 0.2, blue: 0.27)]
        return colors[booking.company.utf8.reduce(0) { $0 + Int($1) } % colors.count]
    }
}

/// One booking as the thing you'd hold.
struct PassCard: View {
    let booking: Booking
    /// It's the one in the middle.
    let current: Bool
    let now: Date

    #if os(iOS)
    static let size = CGSize(width: 316, height: 200)
    #else
    static let size = CGSize(width: 296, height: 190)
    #endif

    var body: some View {
        Group {
            switch booking.kind {
            case .flight, .train: BoardingPass(booking: booking, now: now)
            case .stay: KeyCard(booking: booking, now: now)
            case .ride: CabCard(booking: booking, now: now)
            }
        }
        .lineLimit(1)
        // A pass doesn't grow, so its words stop too.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .frame(width: Self.size.width, height: Self.size.height)
        .shadow(color: .black.opacity(0.26), radius: 9, y: 8)
        .stamped(stamp, current: current, inset: EdgeInsets(top: 0, leading: 0, bottom: 18, trailing: travels ? BoardingPass.stub + 10 : 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var travels: Bool { booking.kind == .flight || booking.kind == .train }

    private var stamp: Stamp? {
        func stamp(_ text: String, _ color: Color, _ which: String = "") -> Stamp { Stamp(id: "\(booking.id) \(text)\(which)", text: text, color: color, paper: Pass.paper) }
        if booking.status == .canceled { return stamp("Canceled", Pass.gone) }
        if travels, booking.over(now) { return stamp(booking.kind == .flight ? "Flown" : "Arrived", Pass.flown) }
        // Later still is another stamp.
        return booking.status == .delayed && !booking.started(now) ? stamp("Delayed", Pass.late, booking.time ?? "") : nil
    }

    private var spoken: String {
        let route = travels ? [booking.from?.name, booking.to?.name].compactMap(\.self).joined(separator: " to ") : nil
        let seat = booking.seat.map { "seat \($0)" }
        let gate = booking.gate.map { "gate \($0)" }
        let state = booking.status == .booked ? nil : booking.status.rawValue
        return [booking.company, booking.number, route, booking.when(now: now), state, seat, gate].compactMap(\.self).joined(separator: ", ")
    }
}

// ---------- the boarding pass ----------

private struct BoardingPass: View {
    let booking: Booking
    let now: Date

    static let stub: CGFloat = 84
    private static let band: CGFloat = 32

    var body: some View {
        let torn = booking.started(now)
        let color = Pass.band(booking)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(booking.company).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    if let number = booking.number { Text(number).monospacedDigit() }
                }
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: Self.band)
                .background(color)
                route(color)
                    .padding(EdgeInsets(top: 12, leading: 14, bottom: 0, trailing: 14))
                Spacer(minLength: 0)
                leaving
                    .padding(EdgeInsets(top: 0, leading: 14, bottom: 13, trailing: 14))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Pass.paper)
            .overlay(alignment: .trailing) {
                Perforation()
                    .stroke(Pass.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .frame(width: 1)
                    .padding(.vertical, 12)
            }
            .clipShape(PassHalf(stub: false))
            VStack(alignment: .leading, spacing: 7) {
                ForEach(fields, id: \.0) { name, value in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name)
                            .font(.caption2)
                            .foregroundStyle(Pass.faded)
                        Text(value)
                            .font(.headline)
                            .minimumScaleFactor(0.5)
                    }
                }
                Spacer(minLength: 0)
                Barcode(text: booking.id, ink: Pass.ink)
                    .frame(height: 26)
            }
            .padding(EdgeInsets(top: Self.band + 12, leading: 12, bottom: 14, trailing: 12))
            .frame(width: Self.stub)
            .frame(maxHeight: .infinity, alignment: .leading)
            .background(alignment: .top) { color.frame(height: Self.band) }
            .background(Pass.paper)
            .clipShape(PassHalf(stub: true))
            .rotationEffect(.degrees(torn ? 8 : 0), anchor: .topLeading)
            .offset(x: torn ? 9 : 0, y: torn ? 5 : 0)
            .animation(Motion.move, value: torn)
        }
        .foregroundStyle(Pass.ink)
    }

    /// The two that matter most of what's known.
    private var fields: [(String, String)] {
        [(booking.kind == .train ? "Place" : "Seat", booking.seats), (booking.kind == .train ? "Platform" : "Gate", booking.gate), ("Terminal", booking.terminal), ("Code", booking.code)]
            .compactMap { name, value in value.map { (name, $0) } }
            .prefix(2).map(\.self)
    }

    private func route(_ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            end(booking.from, .leading)
            Group {
                if booking.kind == .flight {
                    TernShape().fill(color).frame(width: 34, height: 17)
                } else {
                    Image(systemName: "arrow.right").font(.headline).foregroundStyle(color)
                }
            }
            .frame(height: 38)
            end(booking.to, .trailing)
        }
    }

    @ViewBuilder
    private func end(_ place: Booking.Place?, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 0) {
            if let code = place?.code {
                Text(code)
                    .font(.system(size: 32, weight: .heavy))
                    .frame(height: 38)
                Text(place?.name ?? "")
                    .font(.caption)
                    .foregroundStyle(Pass.faded)
                    .minimumScaleFactor(0.75)
            } else {
                Text(place?.name ?? "")
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(side == .leading ? .leading : .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: side, vertical: .top))
    }

    private var leaving: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(Booking.dayName(booking.day, now: now))
                    .fontWeight(.medium)
                if let was = Booking.clock(booking.wasTime) {
                    Text(was)
                        .strikethrough()
                        .foregroundStyle(Pass.faded)
                }
            }
            .font(.footnote)
            Text(Booking.clock(booking.time) ?? "")
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(booking.status == .delayed ? Pass.late : Pass.ink)
                .contentTransition(.numericText())
        }
    }
}

private struct Perforation: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.midX, y: rect.minY)); $0.addLine(to: CGPoint(x: rect.midX, y: rect.maxY)) }
    }
}

/// Either side of the perforation, with half a notch at both ends of it.
private struct PassHalf: Shape {
    let stub: Bool

    func path(in rect: CGRect) -> Path {
        let round: CGFloat = 13, notch: CGFloat = 7
        var path = UnevenRoundedRectangle(topLeadingRadius: stub ? 0 : round, bottomLeadingRadius: stub ? 0 : round, bottomTrailingRadius: stub ? round : 0, topTrailingRadius: stub ? round : 0).path(in: rect)
        for y in [rect.minY, rect.maxY] {
            path = path.subtracting(Path(ellipseIn: CGRect(x: (stub ? rect.minX : rect.maxX) - notch, y: y - notch, width: notch * 2, height: notch * 2)))
        }
        return path
    }
}

// ---------- the key card and the cab card ----------

private struct KeyCard: View {
    let booking: Booking
    let now: Date

    var body: some View {
        let inside = booking.started(now)
        VStack(alignment: .leading, spacing: 0) {
            Text(booking.company)
                .font(.headline)
                .lineLimit(2)
                .padding(.trailing, 56)
            Spacer(minLength: 0)
            Text(Booking.dayName(inside ? booking.endDay ?? booking.day : booking.day, now: now))
                .font(.title.weight(.bold))
                .minimumScaleFactor(0.6)
            Text(inside ? hour("Check out", "by", booking.endTime) : hour("Check in", "from", booking.time))
                .font(.subheadline)
            Text([booking.nights.map { $0 == 1 ? "1 night" : "\($0) nights" }, booking.to.flatMap { $0.name.isEmpty ? nil : $0.name }].compactMap(\.self).joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.153, green: 0.337, blue: 0.431), Color(red: 0.09, green: 0.227, blue: 0.31)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Sun()
            }
        }
        .overlay(alignment: .topTrailing) {
            Capsule()
                .fill(.black.opacity(0.3))
                .frame(width: 40, height: 8)
                .padding(18)
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 15))
    }

    private func hour(_ what: String, _ side: String, _ time: String?) -> String {
        Booking.clock(time, short: true).map { "\(what) \(side) \($0)" } ?? what
    }

    /// Going down in the corner.
    private struct Sun: View {
        var body: some View {
            Canvas { context, size in
                let middle = CGPoint(x: size.width - 34, y: size.height + 6)
                func ring(_ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)) }
                context.fill(ring(34), with: .color(Pass.amber))
                for (i, radius) in [CGFloat(50), 68, 88].enumerated() {
                    context.stroke(ring(radius), with: .color(Pass.amber.opacity(0.6 - Double(i) * 0.18)), lineWidth: 5)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private struct CabCard: View {
    let booking: Booking
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(booking.company)
                .font(.headline)
                .padding(EdgeInsets(top: 14, leading: 18, bottom: 10, trailing: 18))
            Checks()
                .frame(height: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(Booking.dayName(booking.day, now: now))
                    .font(.footnote.weight(.medium))
                Text(Booking.clock(booking.time) ?? "")
                    .font(.title.weight(.bold))
                    .monospacedDigit()
                Spacer(minLength: 0)
                if let from = booking.from { stop("circle", from) }
                if let to = booking.to { stop("mappin", to) }
            }
            .padding(EdgeInsets(top: 10, leading: 18, bottom: 14, trailing: 18))
        }
        .foregroundStyle(Pass.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Pass.yellow)
        .clipShape(.rect(cornerRadius: 13))
    }

    private func stop(_ icon: String, _ place: Booking.Place) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
                .frame(width: 12)
            Text(place.name)
                .font(.footnote)
        }
    }

    private struct Checks: View {
        var body: some View {
            Canvas { context, size in
                let side = size.height / 2
                var x: CGFloat = 0, i = 0
                while x < size.width {
                    context.fill(Path(CGRect(x: x, y: i.isMultiple(of: 2) ? 0 : side, width: side, height: side)), with: .color(Pass.ink))
                    x += side
                    i += 1
                }
            }
            .accessibilityHidden(true)
        }
    }
}
