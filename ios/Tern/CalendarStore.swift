import Foundation
import Observation
import SwiftUI

// The calendar both apps show: the person's Google Calendar, a week at a time, and the events that
// emails invite them to. The server reads both live from Google, and nothing is kept once the app
// closes. You can add events (NewEvent.swift) and answer invitations. Apple Calendar can show
// among it: that part is read on this device, and stays on it (AppleCalendar.swift).

nonisolated struct CalendarReply: Codable {
    /// "connected", "not_connected" or "api_off".
    var status: String
    var events: [CalendarEvent]
    /// Whether Google lets Tern answer invitations. Nil from an older server, which can't.
    var canAnswer: Bool?
    /// Your own calendars that show. Nil from an older server, which can't add events.
    var calendars: [OwnCalendar]?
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
    /// The same on every calendar that holds the event, whoever runs it. Nil from an older server.
    var uid: String?

    static let applePrefix = "apple/"
    /// From Apple Calendar on this device, not from Google through the server.
    var isApple: Bool { id.hasPrefix(Self.applePrefix) }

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

    /// A day as YYYY-MM-DD, the way all-day events name theirs.
    static func dateText(_ day: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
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
        guard isBanner else { return (from..<to).formatted(.interval.hour().minute()) }
        return lastDay > Calendar.current.startOfDay(for: from) ? "Until \(lastDay.formatted(.dateTime.weekday(.abbreviated)))" : "All day"
    }

    /// The last day any of it falls on, as that day's midnight.
    var lastDay: Date {
        Calendar.current.startOfDay(for: to > from ? to.addingTimeInterval(-1) : from)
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

/// An all-day event's place above a week: one bar across the days it lasts, on the first row with room.
nonisolated struct PlacedBanner: Identifiable {
    let event: CalendarEvent
    /// Days into the week, both included.
    let first: Int
    let last: Int
    let row: Int
    /// Whether it began before this week, or goes on after it.
    let fromBefore: Bool
    let goesOn: Bool

    var id: String { event.id }

    static func place(_ events: [CalendarEvent], on days: [Date]) -> [PlacedBanner] {
        let spans = events.compactMap { event -> (event: CalendarEvent, first: Int, last: Int)? in
            guard let first = days.firstIndex(where: event.isOn), let last = days.lastIndex(where: event.isOn) else { return nil }
            return (event, first, last)
        }
        /// The last day taken in each row.
        var taken: [Int] = []
        return spans.sorted { $0.first != $1.first ? $0.first < $1.first : $0.last > $1.last }.map { span in
            let row = taken.firstIndex { $0 < span.first } ?? taken.count
            if row == taken.count { taken.append(span.last) } else { taken[row] = span.last }
            return PlacedBanner(
                event: span.event, first: span.first, last: span.last, row: row,
                fromBefore: span.event.from < days[span.first], goesOn: span.event.lastDay > days[span.last]
            )
        }
    }
}

/// A day and what's on it, for the list beside the week.
nonisolated struct DayAgenda: Identifiable {
    let day: Date
    let events: [CalendarEvent]
    var id: Date { day }
}

@Observable
final class CalendarStore {
    enum Status: Equatable {
        case connected, notConnected
        case apiOff(URL?)
    }

    /// Apple Calendar on this device, and what to show of it.
    let apple = AppleCalendar.shared
    /// How Google Calendar stands. Nil until the server first answers.
    private(set) var status: Status?
    /// Whether Google lets Tern answer invitations and add events.
    private(set) var canAnswer = false
    /// Your own Google calendars that show, your main one first. A new event goes on one of them.
    private(set) var own: [OwnCalendar] = []
    /// The event you're planning, until it's added or dropped.
    var draft: EventDraft?
    /// Goes up each time you ask for a new event, so the form takes the keyboard back.
    private(set) var plans = 0
    /// The event each open email invites you to, by the email's id.
    private(set) var invitations: [String: InvitationReply] = [:]
    /// Goes up when the invitations on screen should be read again.
    private(set) var invitationRound = 0
    /// The logged answers given here, so undoing one shows in the calendar too.
    @ObservationIgnored var answers: Set<Int> = []
    /// The same for the events added here, each with its id.
    @ObservationIgnored var added: [Int: String] = [:]
    /// Calendars missing from the week on screen, by name.
    private(set) var unavailable: [String] = []
    /// Why the last refresh failed, until one works.
    private(set) var problem: String?
    /// The day picked. The week around it is the one on screen.
    private(set) var day = Calendar.current.startOfDay(for: .now)
    /// The first of the month on show beside the week. It follows the day picked, and can be leafed
    /// through on its own.
    private(set) var month = CalendarStore.month(of: .now)
    /// The event picked, by id.
    var selected: String?
    /// Each week's events by when the week starts: Google's, and Apple Calendar's that aren't in Google's.
    private var weeks: [Date: [CalendarEvent]] = [:]
    /// Google's alone, kept while the app is open so going back is instant.
    private var googleWeeks: [Date: [CalendarEvent]] = [:] { didSet { merge() } }
    /// Apple Calendar's alone, for the weeks around the one on screen.
    @ObservationIgnored private var appleWeeks: [Date: [CalendarEvent]] = [:] { didSet { merge() } }
    /// The month being loaded, so it's asked for once.
    @ObservationIgnored private var filling: Date?
    /// Counts sign-outs, so an answer to the last account's request is dropped.
    @ObservationIgnored private var generation = 0
    /// Whether Google Calendar has shown here, so losing it is worth saying while Apple's still does.
    private(set) var hadGoogle: Bool { didSet { UserDefaults.standard.set(hadGoogle, forKey: hadGoogleKey) } }
    @ObservationIgnored private let hadGoogleKey: String

    init(account: Int) {
        hadGoogleKey = account == Accounts.first ? "googleCalendarShown" : "googleCalendarShown \(account)"
        hadGoogle = UserDefaults.standard.bool(forKey: hadGoogleKey)
        apple.onChange { [weak self] in Task { await self?.readApple() } }
    }

    var week: Date { Self.week(of: day) }
    var days: [Date] { Self.days(of: week) }

    static func month(of day: Date) -> Date { Calendar.current.dateInterval(of: .month, for: day)?.start ?? day }
    /// The six weeks that hold the month on show, by when each starts.
    var monthWeeks: [Date] {
        let first = Self.week(of: month)
        return (0..<6).compactMap { Calendar.current.date(byAdding: .day, value: 7 * $0, to: first) }
    }

    static func week(of day: Date) -> Date { Calendar.current.dateInterval(of: .weekOfYear, for: day)?.start ?? day }
    /// Seven days from the one given.
    static func days(of week: Date) -> [Date] {
        (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: week) }
    }
    /// Whether there's a calendar to show at all.
    var hasCalendar: Bool { status == .connected || apple.isOn }
    var canAdd: Bool { status == .connected && !own.isEmpty }
    /// Google Calendar showed here before and doesn't now, though Apple's does.
    var lostGoogle: Bool { hadGoogle && googleIsOut }
    private var googleIsOut: Bool { status != nil && status != .connected }
    /// Whether the week on screen has its events, which may still be from a moment ago. Apple's alone
    /// will do once it's known that Google's aren't coming.
    var ready: Bool {
        guard weeks[week] != nil else { return false }
        return googleWeeks[week] != nil || googleIsOut || problem != nil
    }

    func events(on day: Date) -> [CalendarEvent] {
        (weeks[Self.week(of: day)] ?? []).filter { $0.isOn(day) }
    }

    /// The day's events with the one you're planning among them.
    func eventsAndDraft(on day: Date) -> [CalendarEvent] {
        let planned = draft.map(\.event).flatMap { $0.isOn(day) ? $0 : nil }
        return events(on: day) + (planned.map { [$0] } ?? [])
    }

    /// Whether to mark the day in the month.
    func isBusy(_ day: Date) -> Bool { events(on: day).contains { !$0.declined } }

    /// The day picked and the days after it that have something, a week ahead.
    var comingUp: [DayAgenda] { agenda(for: Self.days(of: day)) }
    /// The same for the week on screen, from its first day.
    var weekAgenda: [DayAgenda] { agenda(for: days) }

    /// Days with nothing are left out, but for the one picked. A stay of several days is listed
    /// once, on the first of them.
    private func agenda(for days: [Date]) -> [DayAgenda] {
        days.compactMap { next in
            let events = events(on: next).filter { next == days.first || $0.from >= next }
            return events.isEmpty && next != day ? nil : DayAgenda(day: next, events: events)
        }
    }

    var selectedEvent: CalendarEvent? {
        selected.flatMap { id in weeks[week]?.first { $0.id == id } }
    }

    /// "December", or "Dec – Jan" for a week that's in both, and the year.
    var monthTitle: (month: String, year: String) {
        let last = days.last ?? week
        let year = last.formatted(.dateTime.year())
        if Calendar.current.isDate(week, equalTo: last, toGranularity: .month) { return (week.formatted(.dateTime.month(.wide)), year) }
        return ("\(week.formatted(.dateTime.month(.abbreviated))) – \(last.formatted(.dateTime.month(.abbreviated)))", year)
    }

    /// Which way the last move between weeks went, for the side the new one comes in from.
    @ObservationIgnored private(set) var movedBack = false

    func pick(_ date: Date) {
        movedBack = date < day
        day = Calendar.current.startOfDay(for: date)
        month = Self.month(of: day)
        selected = nil
    }

    /// Starts planning an event of an hour, or goes back to the one you'd started. `time` is where it
    /// goes; otherwise it's the next full hour today, or 9 AM on another day picked.
    func plan(at time: Date? = nil) {
        guard canAdd, let main = own.first else { return }
        selected = nil
        plans += 1
        if draft != nil {
            guard let time else { return }
            draft?.allDay = false
            draft?.start = time
            return
        }
        let calendar = Calendar.current
        let nextHour = calendar.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime)
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
        let start = time ?? (calendar.isDateInToday(day) ? nextHour : morning) ?? day
        draft = EventDraft(start: start, end: start.addingTimeInterval(3600), calendar: main)
    }

    /// The draft, for its form to change. The form can still be on its way out when the draft is gone,
    /// and then shows it as it last knew it.
    func editing(_ known: EventDraft) -> Binding<EventDraft> {
        Binding(get: { self.draft ?? known }, set: { if self.draft != nil { self.draft = $0 } })
    }

    /// Shows an event Google has just added, in place of its draft.
    func finish(_ planned: EventDraft, as event: CalendarEvent) {
        if draft?.id == planned.id { draft = nil }
        var weeks = googleWeeks
        for (week, events) in weeks where Self.days(of: week).contains(where: event.isOn) {
            weeks[week] = (events.filter { $0.id != event.id } + [event]).sorted { $0.from < $1.from }
        }
        googleWeeks = weeks
        pick(event.from)
        selected = event.id
    }

    /// Takes an event off the screen, once it's off the calendar.
    func remove(_ id: String) {
        if selected == id { selected = nil }
        googleWeeks = googleWeeks.mapValues { $0.filter { $0.id != id } }
    }

    func leaf(months count: Int) {
        month = Calendar.current.date(byAdding: .month, value: count, to: month) ?? month
    }

    func move(weeks count: Int) {
        pick(Calendar.current.date(byAdding: .day, value: 7 * count, to: day) ?? day)
    }

    /// Loads the month on show, if any week of it isn't here yet.
    func fillMonth(_ api: API) async throws {
        let wanted = monthWeeks
        if wanted.contains(where: { appleWeeks[$0] == nil }) { await readApple() }
        guard status == .connected, filling != month, wanted.contains(where: { googleWeeks[$0] == nil }), let first = wanted.first else { return }
        filling = month
        defer { filling = nil }
        try await load(first, weeks: wanted.count, api)
    }

    /// The two weeks that hold today and tomorrow, whichever one is on screen.
    private var weeksNow: [Date] {
        let week = Self.week(of: .now)
        return [week, Calendar.current.date(byAdding: .day, value: 7, to: week) ?? week]
    }

    /// Whether today's events are here, as `ready` is for the week on screen.
    var knowsToday: Bool {
        let week = Self.week(of: .now)
        return weeks[week] != nil && (googleWeeks[week] != nil || googleIsOut)
    }

    /// Loads today's events and tomorrow's.
    func refreshToday(_ api: API) async throws {
        await readApple()
        let weeks = weeksNow
        try await load(weeks[0], weeks: weeks.count, api)
    }

    /// Loads the week on screen, then the month around it and the weeks either side if they aren't
    /// here yet.
    func refresh(_ api: API) async throws {
        await readApple()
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
        try? await fillMonth(api)
        for step in [7, -7] {
            guard !Task.isCancelled, let near = Calendar.current.date(byAdding: .day, value: step, to: week), googleWeeks[near] == nil else { continue }
            try? await load(near, api)
        }
    }

    private func load(_ start: Date, weeks count: Int = 1, _ api: API) async throws {
        let asked = generation
        let end = Calendar.current.date(byAdding: .day, value: 7 * count, to: start) ?? start.addingTimeInterval(Double(7 * count) * 86_400)
        let reply = try await api.calendar(from: start, to: end)
        guard asked == generation else { return }
        switch reply.status {
        case "connected":
            if status != .connected { status = .connected }
            if !hadGoogle { hadGoogle = true }
            var loaded = googleWeeks
            for i in 0..<count {
                guard let week = Calendar.current.date(byAdding: .day, value: 7 * i, to: start) else { continue }
                loaded[week] = count == 1 ? reply.events : Self.events(in: week, of: reply.events)
            }
            if googleWeeks != loaded { googleWeeks = loaded }
            if start == week { unavailable = reply.unavailable }
            canAnswer = reply.canAnswer ?? false
            if own != reply.calendars ?? [] { own = reply.calendars ?? [] }
        case "api_off":
            googleWeeks = [:]
            status = .apiOff(reply.setupUrl.flatMap { URL(string: $0) })
        default:
            googleWeeks = [:]
            status = .notConnected
        }
    }

    /// Reads Apple Calendar for the week on screen, the ones either side and the month on show.
    private func readApple() async {
        let asked = generation
        let near = [-7, 0, 7].compactMap { Calendar.current.date(byAdding: .day, value: $0, to: week) }
        var read: [Date: [CalendarEvent]] = [:]
        for weeks in [near, monthWeeks, weeksNow] {
            guard let first = weeks.first, let last = weeks.last, let end = Calendar.current.date(byAdding: .day, value: 7, to: last) else { continue }
            let events = await apple.events(from: first, to: end)
            for week in weeks { read[week] = Self.events(in: week, of: events) }
        }
        // Signed out, or moved on, and the read for where you are now is on its way.
        guard asked == generation, read[week] != nil else { return }
        if !apple.isOn { read = [:] }
        if appleWeeks != read { appleWeeks = read }
    }

    private static func events(in week: Date, of events: [CalendarEvent]) -> [CalendarEvent] {
        let days = Self.days(of: week)
        return events.filter { event in days.contains(where: event.isOn) }
    }

    private func merge() {
        var merged = googleWeeks
        for (week, events) in appleWeeks { merged[week] = Self.adding(events, to: googleWeeks[week] ?? []) }
        if weeks != merged { weeks = merged }
    }

    /// A Google account that's also in Apple Calendar brings the same events. Google's copy is the one
    /// that shows, as it can be answered here.
    private static func adding(_ apple: [CalendarEvent], to google: [CalendarEvent]) -> [CalendarEvent] {
        /// By name and time too: a holiday, say, is another event on each calendar that lists it.
        func keys(_ event: CalendarEvent) -> [String] {
            let time = "\(event.from.timeIntervalSince1970)/\(event.to.timeIntervalSince1970)/\(event.allDay)"
            return ["\(event.title)/\(time)"] + (event.uid.map { ["\($0)/\(event.from.timeIntervalSince1970)"] } ?? [])
        }
        let known = Set(google.flatMap(keys))
        let new = apple.filter { event in !keys(event).contains(where: known.contains) }
        return new.isEmpty ? google : (google + new).sorted { $0.from < $1.from }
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
        googleWeeks = googleWeeks.mapValues { $0.map(answered) }
        for (message, reply) in invitations {
            invitations[message]?.event = reply.event.map(answered)
        }
    }

    func clear() {
        generation += 1
        invitations = [:]
        answers = []
        added = [:]
        canAnswer = false
        own = []
        draft = nil
        googleWeeks = [:]
        appleWeeks = [:]
        hadGoogle = false
        status = nil
        problem = nil
        unavailable = []
        selected = nil
    }
}
