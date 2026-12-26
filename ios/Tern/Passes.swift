import SwiftUI

// What you've booked, on the Mac and the phone, as passes: where from and to and when, or the hotel and its
// day, with a stub under it. Each has its steps, with a line for every email about it.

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
            let middle = model.bookings.first { $0.id == shown } ?? model.nextBooking
            VStack(spacing: 0) {
                if let middle { trip(middle.trip) }
                Belt(items: model.bookings, shown: Binding(get: { middle?.id }, set: { shown = $0 }), size: PassCard.size, color: .brightSea) { booking, current in
                    PassCard(booking: booking, current: current, now: now)
                } slip: { booking in
                    PackingSlip(steps: booking.steps(now: now), color: .brightSea, reference: booking.code, action: action(booking, now: now), reading: reading, openEmail: openEmail)
                } menu: { booking in
                    menu(booking)
                }
            }
        }
    }

    private func trip(_ trip: Booking.Trip) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(trip.name)
                .heading()
            Text(trip.dates)
                .foregroundStyle(.softer)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .id(trip)
        .transition(.opacity)
        .animation(Motion.fade, value: trip)
        .padding(.horizontal, Look.margin)
        .padding(.top, 20)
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
        if let page = booking.checkInPage { Link(destination: page) { Label("Check In", icon: "checkmark.circle") } }
        if let page = booking.statusPage { Link(destination: page) { Label("Flight Status", icon: "airplane") } }
        if let page = booking.directions { Link(destination: page) { Label("Directions", icon: "arrow.triangle.turn.up.right.diamond") } }
        Button("Show Latest Email", icon: "envelope") { openEmail(booking.thread) }
        if let code = booking.code {
            Button("Copy Confirmation Code", icon: "doc.on.doc") { copyText(code) }
        }
    }

    static var none: some View {
        EmptyNote("No trips", "When an airline or a hotel emails you a booking, it shows up here.")
    }
}

/// One booking as the thing you'd hold: a card with a stub, which tears off once it's under way.
struct PassCard: View {
    let booking: Booking
    /// It's the one in the middle.
    let current: Bool
    let now: Date

    #if os(iOS)
    static let size = CGSize(width: 326, height: 246)
    #else
    static let size = CGSize(width: 296, height: 224)
    #endif
    private static let stub: CGFloat = 74
    /// Two of the widest codes, such as MDW, fit side by side with the bill between them.
    #if os(iOS)
    private static let code: CGFloat = 38
    #else
    private static let code: CGFloat = 38
    #endif

    var body: some View {
        let torn = booking.started(now)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text(travels ? [booking.company, booking.number].compactMap(\.self).joined(separator: " ") : booking.company)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    if travels {
                        Text(Booking.dayName(booking.day, now: now)).fixedSize()
                    } else if let number = booking.number {
                        Text(number)
                    }
                }
                Spacer(minLength: 0)
                switch booking.kind {
                case .flight, .train: route
                case .stay: stay
                case .ride: ride
                }
            }
            .padding(EdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.sea)
            Perforation()
                .stroke(Color.onSea, style: StrokeStyle(lineWidth: Look.line, dash: [7, 5]))
                .frame(height: Look.line)
                .background(Color.sea)
            HStack(alignment: .top, spacing: 18) {
                ForEach(fields, id: \.0) { name, value in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(.tern(.footnote))
                            .foregroundStyle(Color.onSea.opacity(0.7))
                        Text(value)
                            .minimumScaleFactor(0.6)
                    }
                    if name != fields.last?.0 { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.stub)
            .background(Color.sea)
            .rotationEffect(.degrees(torn ? 2.5 : 0), anchor: .topLeading)
            .offset(y: torn ? 7 : 0)
            .animation(Motion.move, value: torn)
        }
        .foregroundStyle(Color.onSea)
        .lineLimit(1)
        // A pass doesn't grow, so its words stop too.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .frame(width: Self.size.width, height: Self.size.height)
        // Both corners over the stub say a time when it's a trip, so the stamp hangs off the end of it instead.
        .stamped(stamp, current: current, inset: EdgeInsets(top: 0, leading: 0, bottom: travels ? -14 : Self.stub + 14, trailing: 14))
        // Where the stub hangs once it's torn.
        .padding(.bottom, torn ? 20 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    // ---------- what's on it ----------

    private var route: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                end(booking.from)
                Spacer(minLength: 0)
                Way()
                    .fill(Color.onSea)
                    .frame(width: 26, height: 15)
                Spacer(minLength: 0)
                end(booking.to)
            }
            .frame(height: 50)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let was = Booking.clock(booking.wasTime) {
                    Text(was)
                        .strikethrough()
                        .foregroundStyle(Color.onSea.opacity(0.7))
                }
                Text(Booking.clock(booking.time) ?? "")
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
                if let lands = Booking.clock(booking.endTime) {
                    Text(lands)
                        .contentTransition(.numericText())
                    if let later = booking.daysLater {
                        Text("+\(later)")
                            .foregroundStyle(Color.onSea.opacity(0.7))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func end(_ place: Booking.Place?) -> some View {
        if let code = place?.code {
            // Every letter, however wide: a cut-off code says nothing.
            Text(code)
                .bigTitle(Self.code)
                .fixedSize()
        } else {
            Text(place?.name ?? "")
                .heading()
                .lineLimit(2)
                .minimumScaleFactor(0.5)
        }
    }

    private var stay: some View {
        let inside = booking.started(now)
        return VStack(alignment: .leading, spacing: 6) {
            Text(Booking.dayName(inside ? booking.endDay ?? booking.day : booking.day, now: now))
                .bigTitle(TypeSize.card)
                .minimumScaleFactor(0.5)
            Text(inside ? hour("Check out", "by", booking.endTime) : hour("Check in", "from", booking.time))
        }
    }

    private func hour(_ what: String, _ side: String, _ time: String?) -> String {
        Booking.clock(time, short: true).map { "\(what) \(side) \($0)" } ?? what
    }

    private var ride: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Booking.clock(booking.time) ?? "")
                .bigTitle(TypeSize.card)
            Text([booking.from?.name, booking.to?.name].compactMap(\.self).joined(separator: " to "))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
    }

    /// What's known of these, on the stub.
    private var fields: [(String, String)] {
        let all: [(String, String?)] = switch booking.kind {
        case .flight: [("Seat", booking.seats), ("Gate", booking.gate), ("Terminal", booking.terminal), ("Code", booking.code)]
        case .train: [("Place", booking.seats), ("Platform", booking.gate), ("Code", booking.code)]
        case .stay: [("Nights", booking.nights.map { "\($0)" }), ("Where", booking.to.flatMap { $0.name.isEmpty ? nil : $0.name }), ("Code", booking.code)]
        case .ride: [("Day", Booking.dayName(booking.day, now: now)), ("Code", booking.code)]
        }
        return all.compactMap { name, value in value.map { (name, $0) } }
    }

    private var travels: Bool { booking.kind == .flight || booking.kind == .train }

    private var stamp: Stamp? {
        func stamp(_ text: String, _ which: String = "") -> Stamp { Stamp(id: "\(booking.id) \(text)\(which)", text: text) }
        if booking.status == .canceled { return stamp("Canceled") }
        if travels, booking.over(now) { return stamp(booking.kind == .flight ? "Flown" : "Arrived") }
        // Later still is another stamp.
        return booking.status == .delayed && !booking.started(now) ? stamp("Delayed", booking.time ?? "") : nil
    }

    private var spoken: String {
        let route = travels ? [booking.from?.name, booking.to?.name].compactMap(\.self).joined(separator: " to ") : nil
        let seat = booking.seat.map { "seat \($0)" }
        let gate = booking.gate.map { "gate \($0)" }
        let state = booking.status == .booked ? nil : booking.status.rawValue
        let lands = travels ? Booking.clock(booking.endTime).map { "arrives \($0)" + (booking.daysLater.map { ", \($0) \($0 == 1 ? "day" : "days") later" } ?? "") } : nil
        return [booking.company, booking.number, route, booking.when(now: now), lands, state, seat, gate].compactMap(\.self).joined(separator: ", ")
    }

    /// The bird's bill, which points the way.
    private struct Way: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.move(to: rect.origin)
                $0.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                $0.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                $0.closeSubpath()
            }
        }
    }
}

private struct Perforation: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}
