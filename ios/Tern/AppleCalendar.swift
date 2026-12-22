import EventKit
import Foundation
import Observation

// Apple Calendar: whatever accounts this device's own Calendar app holds, such as iCloud or Exchange.
// It's read here, through EventKit, and never leaves the device: nothing in this file knows the
// server. Tern only reads. Apple's permission has no read-only kind, so it asks for full access.

/// One of the accounts in Apple Calendar, with its calendars.
nonisolated struct AppleCalendarAccount: Identifiable, Equatable {
    nonisolated struct List: Identifiable, Equatable {
        let id: String
        let title: String
        /// As #rrggbb.
        let color: String
    }

    let id: String
    let title: String
    let calendars: [List]
}

/// Whether Apple Calendar shows, and which of its calendars. Kept on this device alone.
@Observable
final class AppleCalendar {
    /// Whether you asked to see it. macOS or iOS may still refuse; see `refused`.
    private(set) var wanted = UserDefaults.standard.bool(forKey: "appleCalendar")
    private(set) var allowed = AppleCalendar.isAllowed
    /// You asked for it, and the system said no.
    var refused: Bool { wanted && asked && !allowed }
    private(set) var accounts: [AppleCalendarAccount] = []
    /// The calendars you've turned off, by id, so a new one shows by itself.
    private(set) var hidden = Set(UserDefaults.standard.stringArray(forKey: "appleCalendarHidden") ?? [])
    /// Called when something in Apple Calendar changed, or in what to show of it.
    @ObservationIgnored var changed: () -> Void = {}
    /// Whether the system's question has been answered.
    private var asked = EKEventStore.authorizationStatus(for: .event) != .notDetermined
    @ObservationIgnored private let reader = AppleCalendarReader()
    @ObservationIgnored private var settling: Task<Void, Never>?

    var isOn: Bool { wanted && allowed }

    init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
    }

    private static var isAllowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func show(_ on: Bool) async {
        wanted = on
        UserDefaults.standard.set(on, forKey: "appleCalendar")
        if on {
            await reader.ask()
            asked = true
        }
        changed()
    }

    func show(_ on: Bool, calendar id: String) {
        if on { hidden.remove(id) } else { hidden.insert(id) }
        UserDefaults.standard.set(hidden.sorted(), forKey: "appleCalendarHidden")
        changed()
    }

    /// What's on between two times. Also notices access being given or taken away in System Settings.
    func events(from: Date, to: Date) async -> [CalendarEvent] {
        if allowed != Self.isAllowed { allowed = Self.isAllowed }
        guard isOn else { return [] }
        let found = await reader.accounts()
        if accounts != found { accounts = found }
        return await reader.events(from: from, to: to, hidden: hidden)
    }

    /// A sync can report many changes in a row, so it waits for them to stop.
    private func storeChanged() {
        guard wanted else { return }
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { changed() }
        }
    }
}

/// Reads EventKit away from the main thread, as a busy month can take a moment.
private actor AppleCalendarReader {
    private lazy var store = EKEventStore()

    /// Asks the person, the first time. After that the system answers for them.
    func ask() async {
        guard (try? await store.requestFullAccessToEvents()) == true else { return }
        // One made before access was given can stay empty.
        store = EKEventStore()
    }

    func accounts() -> [AppleCalendarAccount] {
        Dictionary(grouping: store.calendars(for: .event)) { $0.source?.sourceIdentifier ?? "" }
            .map { id, calendars in
                AppleCalendarAccount(
                    id: id,
                    title: calendars.first?.source?.title ?? "Other",
                    calendars: calendars
                        .map { .init(id: $0.calendarIdentifier, title: $0.title, color: Self.hex($0.cgColor)) }
                        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                )
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func events(from: Date, to: Date, hidden: Set<String>) -> [CalendarEvent] {
        let calendars = store.calendars(for: .event).filter { !hidden.contains($0.calendarIdentifier) }
        // EventKit takes an empty list to mean all of them.
        guard !calendars.isEmpty else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: calendars))
            .filter { $0.status != .canceled }
            .map(Self.event)
    }

    private static func event(_ item: EKEvent) -> CalendarEvent {
        let people = (item.attendees ?? []).filter { $0.participantType != .room && $0.participantType != .resource }
        let me = people.first(where: \.isCurrentUser)
        let start: Date = item.startDate
        let end: Date = item.endDate
        let first = Calendar.current.startOfDay(for: start)
        // An all-day event ends in the last second of its last day.
        let last = max(first, Calendar.current.startOfDay(for: end.addingTimeInterval(-1)))
        let after = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
        let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let link = item.url.flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        let call = callLink(in: [item.url?.absoluteString, item.location, item.notes])
        return CalendarEvent(
            // Every one of a repeating event has the same identifier.
            id: "\(CalendarEvent.applePrefix)\(item.calendarItemIdentifier)/\(Int(start.timeIntervalSince1970))",
            title: title.isEmpty ? "Untitled" : title,
            start: item.isAllDay ? nil : start.timeIntervalSince1970 * 1000,
            end: item.isAllDay ? nil : end.timeIntervalSince1970 * 1000,
            startDate: item.isAllDay ? date(first) : nil,
            endDate: item.isAllDay ? date(after) : nil,
            // An address from Maps comes over several lines.
            location: (item.location ?? "").split(whereSeparator: \.isNewline).joined(separator: ", "),
            description: item.notes ?? "",
            meetUrl: call?.absoluteString,
            url: link == call ? nil : link?.absoluteString,
            organizer: item.organizer?.name ?? "",
            guests: people.map { person in
                CalendarGuest(name: person.name ?? "", email: email(person.url), response: response(person.participantStatus), isYou: person.isCurrentUser)
            },
            myResponse: me.map { response($0.participantStatus) },
            calendar: item.calendar?.title ?? "",
            color: hex(item.calendar?.cgColor),
            // The one of a repeating event that was moved has its old time on the end.
            uid: item.calendarItemExternalIdentifier?.components(separatedBy: "/RID=").first
        )
    }

    /// The first link to a video call. Anyone can write in an event, so only calls by the usual
    /// companies get the Join button.
    private static func callLink(in texts: [String?]) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap({ $0 }) where text.contains("https://") {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url, url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { continue }
                if hosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return url }
            }
        }
        return nil
    }

    private static func response(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted, .completed, .inProcess: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        default: "needsAction"
        }
    }

    private static func email(_ url: URL) -> String {
        let text = url.absoluteString
        guard text.lowercased().hasPrefix("mailto:") else { return "" }
        let address = String(text.dropFirst(7))
        return address.removingPercentEncoding ?? address
    }

    private static func date(_ day: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func hex(_ color: CGColor?) -> String {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let parts = color?.converted(to: space, intent: .defaultIntent, options: nil)?.components, parts.count >= 3
        else { return "#8e8e93" }
        let bytes = parts.prefix(3).map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", bytes[0], bytes[1], bytes[2])
    }
}
