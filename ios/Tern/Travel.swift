import SwiftUI

// What you've booked, as the server reads it from the emails that confirm it. It asks no airline or
// travel service, so a delay or a gate shows once there's an email about it.

/// A flight, train, stay or ride. Days are YYYY-MM-DD and times HH:MM, as the clock there shows them.
nonisolated struct Booking: Codable, Identifiable, Hashable, Followed {
    enum Kind: String, Codable {
        case flight, train, stay, ride

        init(from decoder: any Decoder) throws {
            self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .ride
        }
    }

    enum Status: String, Codable {
        case booked, delayed, canceled

        init(from decoder: any Decoder) throws {
            self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .booked
        }
    }

    struct Place: Codable, Hashable {
        /// An airport's.
        var code: String?
        var name: String
    }

    struct Trip: Codable, Hashable {
        var name: String
        var start: String
        var end: String
    }

    /// What one email said.
    struct Update: Codable, Hashable {
        /// booked, changed, checkin, delayed or canceled.
        let what: String
        let at: Double
        /// When it was to start from then on.
        var day: String
        var time: String?
        /// The email itself, unless it's in the trash.
        var thread: ThreadSummary?
    }

    let id: String
    var kind: Kind
    /// The airline or the hotel.
    var company: String
    var number: String?
    /// The confirmation code.
    var code: String?
    var from: Place?
    var to: Place?
    var day: String
    var time: String?
    var endDay: String?
    var endTime: String?
    /// The same two moments anywhere.
    var starts: Double
    var ends: Double
    /// When it was to leave, if it's late.
    var wasTime: String?
    var seat: String?
    var terminal: String?
    var gate: String?
    var address: String?
    var status: Status
    /// The server makes both from the flight number, never from an email's own links.
    var statusUrl: String?
    var checkInUrl: String?
    var trip: Trip
    /// The latest email about it.
    var thread: ThreadSummary
    var updates: [Update]
}

nonisolated extension Booking {
    var emails: [ThreadSummary] { [thread] + updates.compactMap(\.thread) }

    mutating func take(_ thread: ThreadSummary) {
        if self.thread.id == thread.id { self.thread = thread }
        for i in updates.indices where updates[i].thread?.id == thread.id { updates[i].thread = thread }
    }

    var statusPage: URL? { statusUrl.flatMap(URL.init(string:)) }
    var checkInPage: URL? { checkInUrl.flatMap(URL.init(string:)) }
    /// The way there, in Apple Maps.
    var directions: URL? {
        guard let address else { return nil }
        var maps = URLComponents(string: "https://maps.apple.com/")
        maps?.queryItems = [URLQueryItem(name: "daddr", value: address)]
        return maps?.url
    }

    func started(_ now: Date) -> Bool { status != .canceled && now >= starts.serverDate }
    func over(_ now: Date) -> Bool { status != .canceled && now >= ends.serverDate }

    /// "7:10 PM", or "3 PM" for a time that's only roughly meant.
    static func clock(_ time: String?, short: Bool = false) -> String? {
        let parts = (time ?? "").split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 4, hour: parts[0], minute: parts[1])) else { return nil }
        return short && parts[1] == 0 ? date.formatted(.dateTime.hour()) : date.formatted(date: .omitted, time: .shortened)
    }

    /// Today, Tomorrow, or the weekday and date.
    static func dayName(_ day: String, now: Date) -> String {
        if let name = Package.name(day, now: now), ["Today", "Tomorrow", "Yesterday"].contains(name) { return name }
        return Package.date(day)?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) ?? day
    }

    /// The same inside a sentence.
    private static func on(_ day: String, now: Date) -> String {
        let name = dayName(day, now: now)
        return ["Today", "Tomorrow", "Yesterday"].contains(name) ? name.lowercased() : name
    }

    /// "Lisbon", or the hotel.
    var headline: String { kind == .stay || kind == .ride ? company : to?.name ?? company }

    /// The next thing to happen: "tomorrow, 7:10 PM".
    func when(now: Date) -> String {
        let leaving = kind == .stay && started(now)
        return [Self.on(leaving ? endDay ?? day : day, now: now), Self.clock(leaving ? endTime : time)].compactMap(\.self).joined(separator: ", ")
    }

    /// How many days after it leaves it arrives, when that isn't the same day.
    var daysLater: Int? {
        guard let start = Package.date(day), let end = endDay.flatMap(Package.date),
              let days = Calendar(identifier: .gregorian).dateComponents([.day], from: start, to: end).day, days > 0 else { return nil }
        return days
    }

    var nights: Int? {
        guard kind == .stay, let start = Package.date(day), let end = endDay.flatMap(Package.date) else { return nil }
        return Calendar(identifier: .gregorian).dateComponents([.day], from: start, to: end).day
    }

    /// Seats in one row share its number: "22C, D, F".
    var seats: String? {
        guard let seat else { return nil }
        var row: Substring = ""
        return seat.split(separator: ", ").map { each in
            let number = each.prefix(while: \.isNumber)
            defer { row = number }
            return !number.isEmpty && number == row ? String(each.dropFirst(number.count)) : String(each)
        }.joined(separator: ", ")
    }

    /// Every step so far, then what comes next.
    func steps(now: Date) -> [Package.Step] {
        let next = nextLine(now: now)
        let done = over(now)
        var steps = updates.enumerated().map { i, update in
            Package.Step(title: title(of: update, after: i > 0 ? updates[i - 1] : nil, now: now), time: Package.time(update.at.serverDate, now: now),
                         mark: i == updates.count - 1 && !done ? .latest : .past, thread: update.thread)
        }
        if let next { steps.append(.init(title: next, mark: done ? .latest : .ahead)) }
        return steps
    }

    private func title(of update: Update, after last: Update?, now: Date) -> String {
        let time = Self.clock(update.time)
        switch update.what {
        case "booked": return "Booked"
        case "checkin": return "Time to check in"
        case "delayed": return time.map { "Delayed to \($0)" } ?? "Delayed"
        case "canceled": return "Canceled"
        default:
            guard let last, last.day != update.day || last.time != update.time else { return "Changed" }
            return "Moved to " + [last.day == update.day ? nil : Self.on(update.day, now: now), time].compactMap(\.self).joined(separator: ", ")
        }
    }

    private func nextLine(now: Date) -> String? {
        guard status != .canceled else { return nil }
        switch kind {
        case .flight, .train:
            let flies = kind == .flight
            if over(now) { return [flies ? "Landed" : "Arrived", to.map { "in \($0.name)" }].compactMap(\.self).joined(separator: " ") }
            if started(now) { return [flies ? "Lands" : "Arrives", Self.clock(endTime)].compactMap(\.self).joined(separator: " ") }
            return "Leaves \(when(now: now))"
        case .stay:
            if over(now) { return "Checked out" }
            if started(now) { return "Check out " + [Self.on(endDay ?? day, now: now), Self.clock(endTime, short: true).map { "by \($0)" }].compactMap(\.self).joined(separator: " ") }
            return "Check in " + [Self.on(day, now: now), Self.clock(time, short: true).map { "from \($0)" }].compactMap(\.self).joined(separator: " ")
        case .ride:
            return started(now) ? "Picked you up" : "Picks you up \(when(now: now))"
        }
    }
}

nonisolated extension Booking.Trip {
    /// "Feb 14 – 21".
    var dates: String {
        guard let from = Package.date(start), let to = Package.date(end), from <= to else { return "" }
        return from == to ? from.formatted(.dateTime.month(.abbreviated).day()) : (from ..< to).formatted(.interval.month(.abbreviated).day())
    }
}

extension AppModel {
    /// What the side menu and the sidebar call the page. Not a mailbox, so the server isn't asked for it.
    static let travelPlace = "tern:travel"

    /// Those still to come or under way.
    var comingBookings: [Booking] { bookings.filter { $0.status != .canceled && !$0.over(.now) } }

    /// The one to open on.
    var nextBooking: Booking? {
        let now = debugTravelClock(.now, bookings)
        return bookings.first { $0.status != .canceled && !$0.over(now) } ?? bookings.first
    }

    /// Whether a list ("split:<id>" or "label:<id>") holds the mail sorted as travel.
    func isTravelMail(_ place: String) -> Bool {
        if place.hasPrefix("label:") { return categories[String(place.dropFirst(6))] == .travel }
        guard place.hasPrefix("split:"), let tab = splits.first(where: { $0.id == place.dropFirst(6) }) else { return false }
        return tab.labels.contains { categories[$0] == .travel } || tab.name.lowercased() == "travel"
    }
}

/// Over the mail sorted as travel: what's next, and the way to the passes.
struct TravelHint: View {
    @Environment(AppModel.self) private var model
    let open: () -> Void

    var body: some View {
        if let next = model.comingBookings.first {
            Button(action: open) {
                HStack(spacing: 0) {
                    LineIcon("airplane.departure", size: 22)
                        .foregroundStyle(Color.brightSea)
                        .frame(width: 32, alignment: .leading)
                        .accessibilityHidden(true)
                    Text("\(next.headline), \(next.when(now: .now))")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    LineIcon("chevron.right", size: 16)
                        .foregroundStyle(.softer)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Look.margin)
                .padding(.vertical, 14)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Shows what you've booked")
        }
    }
}

#if os(iOS)
/// What you've booked, on the phone, one pass at a time. Swipe for the next, and tap a line on the slip for its email.
struct TravelView: View {
    @Environment(AppModel.self) private var model
    let openEmail: (ThreadSummary) -> Void
    @State private var shown: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                OfflineNote()
                PassesPage(shown: $shown, openEmail: openEmail)
            }
            .padding(.bottom, 24)
        }
        .scrollEdgeEffectHidden(true, for: .all)
        .overlay {
            // The empty page under it can still be pulled down.
            if model.bookings.isEmpty { PassesPage.none.padding(.top, Header.title).allowsHitTesting(false) }
        }
        .task { await model.refreshAll(quietly: true) }
        .task { if let id = await debugBooking(model) { shown = id } }
    }
}
#endif
