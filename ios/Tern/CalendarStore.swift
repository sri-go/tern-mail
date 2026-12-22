import Foundation
import Observation

// The calendar both apps show: the person's Google Calendar, a week at a time, and the events that
// emails invite them to. The server reads both live from Google, and nothing is kept once the app
// closes. The only thing to change is your own answer to an invitation.

nonisolated struct CalendarReply: Codable {
    /// "connected", "not_connected" or "api_off".
    var status: String
    var events: [CalendarEvent]
    /// Whether Google lets Tern answer invitations. Nil from an older server, which can't.
    var canAnswer: Bool?
    /// Calendars Google didn't answer for, by name.
    var unavailable: [String]
    /// Where to turn the Calendar API on, while it's off.
    var setupUrl: String?
}

/// The event an email invites you to.
nonisolated struct InvitationReply: Codable, Equatable {
    /// "found", "missing" when it isn't on your calendar, "none" when the file is no invitation,
    /// "not_connected" or "api_off".
    var status: String
    var event: CalendarEvent?
    var canAnswer: Bool
    var setupUrl: String?
}

nonisolated struct AnswerResult: Codable {
    /// Nil when that was your answer already.
    var actionId: Int?
}

/// The answers to an invitation, by the names Google gives them.
enum InviteAnswer: String, CaseIterable {
    case accepted, tentative, declined

    var label: String {
        switch self {
        case .accepted: "Yes"
        case .tentative: "Maybe"
        case .declined: "No"
        }
    }
}

nonisolated struct CalendarGuest: Codable, Hashable {
    var name: String
    var email: String
    var response: String
    var isYou: Bool

    enum CodingKeys: String, CodingKey {
        case name, email, response
        case isYou = "self"
    }

    var label: String { name.isEmpty ? email : name }
}

nonisolated struct CalendarEvent: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var start: Double?
    var end: Double?
    /// Set on all-day events instead of times, as YYYY-MM-DD. The end is the day after the last.
    var startDate: String?
    var endDate: String?
    var location: String
    /// Written by whoever made the event. Shown as plain text only.
    var description: String
    var meetUrl: String?
    var url: String?
    var organizer: String
    var guests: [CalendarGuest]
    var myResponse: String?
    /// Someone else invited you, so the answer is yours to give.
    var answerable: Bool?
    /// For one of a repeating event, the id that stands for all of them.
    var seriesId: String?
    /// This stands for a whole repeating event.
    var repeats: Bool?
    var calendar: String
    var color: String

    var allDay: Bool { startDate != nil }
    var declined: Bool { myResponse == "declined" }
    var unanswered: Bool { myResponse == "needsAction" }

    var from: Date { start?.serverDate ?? Self.midnight(startDate) ?? .distantPast }
    var to: Date { max(from, end?.serverDate ?? Self.midnight(endDate) ?? from) }

    /// Shown above the hours: all-day events, and ones that last a day or more.
    var isBanner: Bool { allDay || to.timeIntervalSince(from) >= 86_400 }

    /// Whether any of it falls on the day that starts at `day`.
    func isOn(_ day: Date) -> Bool {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        return from < next && (to > day || from >= day)
    }

    /// The date an all-day event names, as midnight wherever the person is now.
    private static func midnight(_ text: String?) -> Date? {
        let parts = (text ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// "Tuesday, December 22, 2:00 – 3:00 PM", or the days alone for an all-day event.
    var when: String {
        if allDay {
            let last = Calendar.current.date(byAdding: .day, value: -1, to: to) ?? from
            let day = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
            return last > from ? "\(from.formatted(day)) – \(last.formatted(day))" : from.formatted(day)
        }
        return (from..<to).formatted(.interval.weekday(.wide).month(.wide).day().hour().minute())
    }

    /// "2:00 – 3:00 PM", for rows that sit under their day.
    var time: String {
        isBanner ? "All day" : (from..<to).formatted(.interval.hour().minute())
    }
}

/// An event's place in a day column. Events at the same time share the width, each in its own lane.
nonisolated struct PlacedEvent: Identifiable {
    let event: CalendarEvent
    /// Hours into the day, by the clock.
    let top: Double
    let bottom: Double
    let lane: Int
    var lanes: Int

    var id: String { event.id }

    /// The shortest an event is drawn, in hours, so its title fits.
    private static let shortest = 0.4

    static func place(_ events: [CalendarEvent], on day: Date) -> [PlacedEvent] {
        let calendar = Calendar.current
        func hours(_ date: Date) -> Double {
            if date <= day { return 0 }
            guard calendar.isDate(date, inSameDayAs: day) else { return 24 }
            let clock = calendar.dateComponents([.hour, .minute], from: date)
            return Double(clock.hour ?? 0) + Double(clock.minute ?? 0) / 60
        }
        var placed: [PlacedEvent] = []
        /// Where the events that overlap each other, directly or through another, begin in `placed`.
        var group = 0
        /// When each lane of that group is free again.
        var free: [Double] = []
        func closeGroup() {
            for i in group..<placed.count { placed[i].lanes = free.count }
            group = placed.count
            free = []
        }
        let spans = events.map { event in
            let top = min(hours(event.from), 24 - shortest)
            return (event: event, top: top, bottom: max(hours(event.to), top + shortest))
        }
        for span in spans.sorted(by: { $0.top != $1.top ? $0.top < $1.top : $0.bottom > $1.bottom }) {
            if let latest = free.max(), span.top >= latest { closeGroup() }
            let lane = free.firstIndex { $0 <= span.top } ?? free.count
            if lane == free.count { free.append(span.bottom) } else { free[lane] = span.bottom }
            placed.append(PlacedEvent(event: span.event, top: span.top, bottom: span.bottom, lane: lane, lanes: 1))
        }
        closeGroup()
        return placed
    }
}

@Observable
final class CalendarStore {
    enum Status: Equatable {
        case connected, notConnected
        case apiOff(URL?)
    }

    /// Nil until the server first answers.
    private(set) var status: Status?
    /// Whether Google lets Tern answer invitations.
    private(set) var canAnswer = false
    /// The event each open email invites you to, by the email's id.
    private(set) var invitations: [String: InvitationReply] = [:]
    /// Goes up when the invitations on screen should be read again.
    private(set) var invitationRound = 0
    /// The logged answers given here, so undoing one shows in the calendar too.
    @ObservationIgnored var answers: Set<Int> = []
    /// Calendars missing from the week on screen, by name.
    private(set) var unavailable: [String] = []
    /// Why the last refresh failed, until one works.
    private(set) var problem: String?
    /// The day picked. The week around it is the one on screen.
    var day = Calendar.current.startOfDay(for: .now)
    /// The event picked, by id.
    var selected: String?
    /// Each week's events by when the week starts, kept while the app is open so going back is instant.
    private var weeks: [Date: [CalendarEvent]] = [:]
    /// Counts sign-outs, so an answer to the last account's request is dropped.
    @ObservationIgnored private var generation = 0

    var week: Date { Self.week(of: day) }
    var days: [Date] { Self.days(of: week) }

    static func week(of day: Date) -> Date { Calendar.current.dateInterval(of: .weekOfYear, for: day)?.start ?? day }
    static func days(of week: Date) -> [Date] {
        (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: week) }
    }
    /// Whether the week on screen has its events, which may still be from a moment ago.
    var ready: Bool { weeks[week] != nil }

    func events(on day: Date) -> [CalendarEvent] {
        (weeks[Self.week(of: day)] ?? []).filter { $0.isOn(day) }
    }

    var selectedEvent: CalendarEvent? {
        selected.flatMap { id in weeks[week]?.first { $0.id == id } }
    }

    /// "December 20 – 26", with the year when it isn't this one.
    var weekTitle: String {
        guard let last = days.last, last > week else { return "" }
        let style = Date.IntervalFormatStyle().month(.wide).day()
        let thisYear = Calendar.current.isDate(last, equalTo: .now, toGranularity: .year)
        return (week..<last).formatted(thisYear ? style : style.year())
    }

    /// Which way the last move between weeks went, for the side the new one comes in from.
    @ObservationIgnored private(set) var movedBack = false

    func pick(_ date: Date) {
        movedBack = date < day
        day = Calendar.current.startOfDay(for: date)
        selected = nil
    }

    func move(weeks count: Int) {
        pick(Calendar.current.date(byAdding: .day, value: 7 * count, to: day) ?? day)
    }

    /// Loads the week on screen, then the ones either side if they aren't here yet.
    func refresh(_ api: API) async throws {
        let week = self.week
        do {
            try await load(week, api)
            if week == self.week { problem = nil }
        } catch {
            // Moved on to another week, or the calendar was closed.
            if Task.isCancelled { return }
            if week == self.week { problem = error.localizedDescription }
            throw error
        }
        guard status == .connected else { return }
        for step in [7, -7] {
            guard !Task.isCancelled, let near = Calendar.current.date(byAdding: .day, value: step, to: week), weeks[near] == nil else { continue }
            try? await load(near, api)
        }
    }

    private func load(_ start: Date, _ api: API) async throws {
        let asked = generation
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        let reply = try await api.calendar(from: start, to: end)
        guard asked == generation else { return }
        switch reply.status {
        case "connected":
            if status != .connected { status = .connected }
            if weeks[start] != reply.events { weeks[start] = reply.events }
            if start == week { unavailable = reply.unavailable }
            canAnswer = reply.canAnswer ?? false
        case "api_off":
            weeks = [:]
            status = .apiOff(reply.setupUrl.flatMap { URL(string: $0) })
        default:
            weeks = [:]
            status = .notConnected
        }
    }

    /// An event as it is now, for a screen that was handed it earlier.
    func latest(_ event: CalendarEvent) -> CalendarEvent {
        for events in weeks.values {
            if let now = events.first(where: { $0.id == event.id }) { return now }
        }
        return event
    }

    func hold(_ reply: InvitationReply, for messageId: String) {
        if invitations[messageId] != reply { invitations[messageId] = reply }
    }

    func invitationsStale() { invitationRound += 1 }

    /// Shows an answer before the server has it, on the event or on every one of its series.
    func apply(_ response: String, to id: String) {
        func answered(_ event: CalendarEvent) -> CalendarEvent {
            guard event.id == id || event.seriesId == id else { return event }
            var event = event
            event.myResponse = response
            for i in event.guests.indices where event.guests[i].isYou { event.guests[i].response = response }
            return event
        }
        weeks = weeks.mapValues { $0.map(answered) }
        for (message, reply) in invitations {
            invitations[message]?.event = reply.event.map(answered)
        }
    }

    func clear() {
        generation += 1
        invitations = [:]
        answers = []
        canAnswer = false
        weeks = [:]
        status = nil
        problem = nil
        unavailable = []
        selected = nil
    }
}
