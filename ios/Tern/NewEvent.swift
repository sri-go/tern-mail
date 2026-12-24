import SwiftUI

// Adding an event to Google Calendar. The Mac writes it beside the week, where it shows as it's
// planned (MacCalendar.swift), and the phone on a sheet of its own (CalendarScreen.swift).

/// One of your own calendars, which can take a new event.
nonisolated struct OwnCalendar: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    /// As #rrggbb.
    let color: String
}

/// What adding one did: the event as Google has it, and the change to undo.
nonisolated struct AddedEvent: Codable {
    let event: CalendarEvent
    let actionId: Int
}

/// An event you're planning, before it's on your calendar.
nonisolated struct EventDraft: Identifiable, Equatable {
    /// What the draft is called where the week shows it among real events.
    static let eventId = "new"

    /// Becomes the event's own id, so a second try after a lost connection can't add it twice.
    /// Google takes only 0-9 and a-v.
    let id = UUID().uuidString.lowercased().filter { $0 != "-" }
    var title = ""
    var allDay = false
    /// The end moves along, so the event stays as long as it was.
    var start: Date { didSet { end = end.addingTimeInterval(start.timeIntervalSince(oldValue)) } }
    /// For an all-day event, some time on its last day.
    var end: Date
    var calendar: OwnCalendar
    var location = ""
    var notes = ""

    /// Nothing has been typed yet, so it can go without a thought.
    var isBlank: Bool { [title, location, notes].allSatisfy { Self.trimmed($0).isEmpty } }
    var isReady: Bool { !Self.trimmed(title).isEmpty && (allDay ? lastDay >= firstDay : end > start) }

    private var firstDay: Date { Calendar.current.startOfDay(for: start) }
    private var lastDay: Date { Calendar.current.startOfDay(for: end) }
    /// The day after the last, which is how calendars write the end of an all-day event.
    private var dayAfter: Date { Calendar.current.date(byAdding: .day, value: 1, to: max(firstDay, lastDay)) ?? lastDay }

    /// The draft as the week shows it: outlined with dashes, like an invitation you haven't answered.
    var event: CalendarEvent {
        CalendarEvent(
            id: Self.eventId,
            title: Self.trimmed(title).isEmpty ? "New event" : Self.trimmed(title),
            start: allDay ? nil : start.timeIntervalSince1970 * 1000,
            end: allDay ? nil : end.timeIntervalSince1970 * 1000,
            startDate: allDay ? CalendarEvent.dateText(firstDay) : nil,
            endDate: allDay ? CalendarEvent.dateText(dayAfter) : nil,
            location: Self.trimmed(location),
            description: Self.trimmed(notes),
            organizer: "",
            guests: [],
            myResponse: "needsAction",
            calendar: calendar.name,
            color: calendar.color
        )
    }

    var json: [String: Any] {
        var json: [String: Any] = [
            "id": id, "calendarId": calendar.id, "title": Self.trimmed(title), "timeZone": TimeZone.current.identifier,
            "location": Self.trimmed(location), "description": Self.trimmed(notes),
        ]
        if allDay {
            json["startDate"] = CalendarEvent.dateText(firstDay)
            json["endDate"] = CalendarEvent.dateText(dayAfter)
        } else {
            json["start"] = start.serverMillis
            json["end"] = end.serverMillis
        }
        return json
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// In place of the button that adds it, for someone who connected before Tern could.
struct AllowAdding: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Google hasn't let Tern add events yet.")
                .foregroundStyle(.secondary)
            ConnectCalendarButton(allowing: "Allow Adding Events")
        }
    }
}
