import SwiftUI

// The parts of the calendar the Mac and the phone share.

extension CalendarEvent {
    /// The calendar's own color from Google Calendar.
    var tint: Color {
        let hex = UInt32(color.dropFirst(), radix: 16) ?? 0x4285F4
        return Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// What stands in for the week until there is one: connecting, a setting to change, or an error.
struct CalendarSetup: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.calendar.status {
        case .notConnected:
            ContentUnavailableView {
                Label("Connect your calendar", systemImage: "calendar")
            } description: {
                Text("See your Google Calendar beside your mail. Tern can look at it but can't change it.")
            } actions: {
                ConnectCalendarButton()
            }
        case .apiOff(let url):
            ContentUnavailableView {
                Label("One switch left in Google Cloud", systemImage: "switch.2")
            } description: {
                Text("The Google Calendar API is off in your Google Cloud project. Turn it on, wait a minute, then try again.")
            } actions: {
                if let url { Link("Open Google Cloud", destination: url) }
                tryAgain
            }
        case .connected, nil:
            if let problem = model.calendar.problem {
                ContentUnavailableView {
                    Label("Couldn't load your calendar", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem)
                } actions: {
                    tryAgain
                }
            } else {
                LoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var tryAgain: some View {
        Button("Try Again") { Task { await model.refreshCalendar() } }
    }
}

/// Signs in to Google again, this time asking for the calendar too.
private struct ConnectCalendarButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 10) {
            Button {
                Task { await connect() }
            } label: {
                if busy { ProgressView().controlSize(.small) } else { Text("Connect Google Calendar") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func connect() async {
        error = nil
        busy = true
        defer { busy = false }
        let before = model.token
        do {
            try await model.signIn(through: webAuthenticationSession, calendar: true)
        } catch {
            self.error = error.localizedDescription
            return
        }
        // The same session means the sheet was closed.
        guard model.token != before else { return }
        await model.refreshCalendar()
        if model.calendar.status == .notConnected {
            error = "Google didn't share your calendar. Connect again and tick the Calendar box on its screen."
        }
    }
}

/// Says which calendars are missing, or that the week showing is from earlier.
struct CalendarNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(model.calendar.problem ?? text)
        }
    }

    private var text: String? {
        if model.calendar.problem != nil { return "Couldn't refresh" }
        let missing = model.calendar.unavailable
        return missing.isEmpty ? nil : "Couldn't load \(missing.joined(separator: ", "))"
    }
}

/// An event on one line of a day's list.
struct EventRow: View {
    let event: CalendarEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Capsule()
                .fill(event.tint)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .fontWeight(.medium)
                    .strikethrough(event.declined)
                    .lineLimit(2)
                Text(event.location.isEmpty ? event.time : "\(event.time) · \(event.location)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .opacity(event.declined ? 0.5 : 1)
        .contentShape(.rect)
    }
}

/// Everything about one event. What others wrote in it is shown as plain text.
struct EventDetail: View {
    let event: CalendarEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(event.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Text(event.when)
                HStack(spacing: 6) {
                    Circle().fill(event.tint).frame(width: 8, height: 8)
                    Text(event.calendar)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            if let meet = event.meetUrl.flatMap({ URL(string: $0) }) {
                Link(destination: meet) { Label("Join call", systemImage: "video") }
                    .buttonStyle(.borderedProminent)
                    .help(meet.absoluteString)
            }
            if !event.location.isEmpty {
                Label(event.location, systemImage: "mappin.and.ellipse")
                    .textSelection(.enabled)
            }
            if !event.guests.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(event.guests.count == 1 ? "1 guest" : "\(event.guests.count) guests")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(event.guests, id: \.self) { guest in
                        Label {
                            Text(guest.isYou ? "\(guest.label) (you)" : guest.label)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: icon(guest.response))
                                .foregroundStyle(guest.response == "accepted" ? Color.green : .secondary)
                                .accessibilityLabel(answer(guest.response))
                        }
                        .help(answer(guest.response))
                    }
                }
            }
            if !notes.isEmpty {
                Text(notes)
                    .textSelection(.enabled)
            }
            if let page = event.url.flatMap({ URL(string: $0) }) {
                Link("Open in Google Calendar", destination: page)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var notes: String {
        event.description.contains("<") ? PlainText.fromHTML(event.description) : event.description.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func icon(_ response: String) -> String {
        switch response {
        case "accepted": "checkmark.circle.fill"
        case "declined": "xmark.circle"
        case "tentative": "questionmark.circle"
        default: "circle"
        }
    }

    private func answer(_ response: String) -> String {
        switch response {
        case "accepted": "Going"
        case "declined": "Not going"
        case "tentative": "Maybe"
        default: "No answer yet"
        }
    }
}
