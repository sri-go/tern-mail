import SwiftUI

// The parts of the calendar the Mac and the phone share.

extension CalendarEvent {
    /// The calendar's own color, from Google Calendar or Apple's.
    var tint: Color { Color(hex: color) }
}

private extension Color {
    /// From "#rrggbb".
    init(hex: String) {
        let hex = UInt32(hex.dropFirst(), radix: 16) ?? 0x4285F4
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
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
                Text("See your events beside your mail. With Google Calendar you can add events and answer invitations too.")
            } actions: {
                ConnectCalendarButton()
                ShowAppleCalendarButton()
            }
        case .apiOff(let url):
            ContentUnavailableView {
                Label("One switch left in Google Cloud", systemImage: "switch.2")
            } description: {
                Text("The Google Calendar API is off in your Google Cloud project. Turn it on, wait a minute, then try again.")
            } actions: {
                if let url { Link("Open Google Cloud", destination: url) }
                tryAgain
                ShowAppleCalendarButton()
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
struct ConnectCalendarButton: View {
    /// For someone whose calendar shows already, what the button says it allows: changing it is all
    /// that's missing.
    var allowing: String?
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 10) {
            Button {
                Task { await connect() }
            } label: {
                BusyLabel(title: allowing ?? "Connect Google Calendar", busy: busy)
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
            error = "Google didn't share your calendar. Connect again and tick the Calendar boxes on its screen."
        } else if allowing != nil, !model.calendar.canAnswer {
            error = "Google didn't let Tern do that. Try again and tick every Calendar box on its screen."
        }
        model.calendar.invitationsStale()
    }
}

/// Turns Apple Calendar on, or says what's in the way.
private struct ShowAppleCalendarButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let apple = model.calendar.apple
        if apple.refused {
            AppleCalendarRefused()
        } else {
            Button("Show Apple Calendar") { Task { await apple.show(true) } }
        }
    }
}

/// The system only asks once, so after a no the way back is through its settings.
private struct AppleCalendarRefused: View {
    #if os(macOS)
    private static let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars")
    private static let words = "macOS isn't letting Tern see your calendars. Turn on Full Access for Tern in System Settings, under Privacy & Security → Calendars."
    #else
    private static let settings = URL(string: UIApplication.openSettingsURLString)
    private static let words = "iOS isn't letting Tern see your calendars. In Settings, choose Calendars and then Full Access."
    #endif

    var body: some View {
        Text(Self.words)
            .font(.callout)
            .foregroundStyle(.secondary)
        if let url = Self.settings { Link("Open Settings", destination: url) }
    }
}

/// Which calendars show: Google's, as ticked there, and those in Apple Calendar, picked here.
struct CalendarChoices: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    private static let device = "this Mac"
    #else
    private static let device = "this iPhone"
    #endif

    var body: some View {
        let apple = model.calendar.apple
        Form {
            Section("Google Calendar") { google }
            Section {
                Toggle("Show Apple Calendar", isOn: Binding(
                    // Off again on a device that hasn't been asked yet, so turning it on asks.
                    get: { apple.isOn || apple.refused },
                    set: { on in Task { await apple.show(on) } }
                ))
                if apple.refused { AppleCalendarRefused() }
            } header: {
                Text("Apple Calendar")
            } footer: {
                Text("Read on \(Self.device) and never sent anywhere, not even to your Tern server. An event that's also in Google Calendar shows once.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if apple.isOn {
                ForEach(apple.accounts) { account in
                    Section(account.title) {
                        ForEach(account.calendars) { calendar in
                            Toggle(isOn: Binding(
                                get: { !apple.hidden.contains(calendar.id) },
                                set: { on in apple.show(on, calendar: calendar.id) }
                            )) {
                                HStack(spacing: 8) {
                                    Circle().fill(Color(hex: calendar.color)).frame(width: 9, height: 9)
                                    Text(calendar.title)
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        // Settings can open before the calendar has.
        .task { if model.calendar.status == nil || apple.isOn { await model.refreshCalendar() } }
    }

    @ViewBuilder
    private var google: some View {
        switch model.calendar.status {
        case .connected:
            Text("Connected. The calendars ticked in Google Calendar show here.")
        case .notConnected:
            ConnectCalendarButton()
        case .apiOff(let url):
            Text("The Google Calendar API is off in your Google Cloud project.")
            if let url { Link("Open Google Cloud", destination: url) }
        case nil:
            Text(model.calendar.problem ?? "Checking…")
                .foregroundStyle(.secondary)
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
        if model.calendar.lostGoogle { return "Google Calendar isn't connected" }
        let missing = model.calendar.unavailable
        return missing.isEmpty ? nil : "Couldn't load \(missing.joined(separator: ", "))"
    }
}

/// "Today Mon, Dec 21", or "Wednesday Dec 23" for a day further off.
struct DayTitle: View {
    let day: Date

    var body: some View {
        let near = Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInTomorrow(day) ? "Tomorrow" : nil
        let date = Date.FormatStyle.dateTime.month(.abbreviated).day()
        HStack(spacing: 6) {
            Text(near ?? day.formatted(.dateTime.weekday(.wide)))
                .fontWeight(.semibold)
                // Colors by name: a list's section header fades the plain styles.
                .foregroundStyle(Color.primary)
            Text(day.formatted(near == nil ? date : date.weekday(.abbreviated)))
                .foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An event on one line of a day's list.
struct EventRow: View {
    let event: CalendarEvent
    /// Fades it once it's over.
    var now = Date.now

    var body: some View {
        HStack(spacing: 10) {
            Capsule()
                .fill(event.tint)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .strikethrough(event.declined)
                    .lineLimit(2)
                if !event.location.isEmpty {
                    Text(event.location)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(event.isBanner ? event.time : event.from.formatted(date: .omitted, time: .shortened))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
        .opacity(event.declined || event.to <= now ? 0.5 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Yes, Maybe and No for an event someone invited you to, with your answer lit.
private struct AnswerButtons: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent
    /// Whether Google lets Tern answer.
    let allowed: Bool
    /// The email it's being answered from, if any.
    var threadId: String?
    @State private var wholeSeries = false

    var body: some View {
        if allowed {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Going?")
                        .foregroundStyle(.secondary)
                    ForEach(InviteAnswer.allCases, id: \.self) { choice in
                        if event.myResponse == choice.rawValue, !wholeSeries {
                            // The check still shows once the window is in the background and the tint is gone.
                            Button { answer(choice) } label: { Label(choice.label, systemImage: "checkmark") }
                                .labelStyle(.titleAndIcon)
                                .buttonStyle(.borderedProminent)
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button(choice.label) { answer(choice) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if event.seriesId != nil {
                    Toggle("Answer for every one in the series", isOn: $wholeSeries)
                        .font(.callout)
                } else if event.repeats == true {
                    Text("This event repeats. Your answer covers every one.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Google hasn't let Tern answer invitations yet.")
                    .foregroundStyle(.secondary)
                ConnectCalendarButton(allowing: "Allow Answering")
            }
        }
    }

    private func answer(_ choice: InviteAnswer) {
        let id = wholeSeries ? event.seriesId ?? event.id : event.id
        Task.immediate { await model.answer(id, choice, threadId: threadId) }
    }
}

/// On an email that invites you to something: the event as it stands on your calendar, and your answer.
struct InvitationCard: View {
    @Environment(AppModel.self) private var model
    let message: Message
    @State private var problem: String?

    private struct Reading: Hashable {
        let message: String
        let round: Int
    }

    var body: some View {
        let reply = model.calendar.invitations[message.id]
        Group {
            if reply?.status != "none" {
                HStack(alignment: .top, spacing: 12) {
                    Capsule()
                        .fill(reply?.event?.tint ?? Color.secondary.opacity(0.4))
                        .frame(width: 4)
                    VStack(alignment: .leading, spacing: 10) {
                        content(reply)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 12))
            }
        }
        .task(id: Reading(message: message.id, round: model.calendar.invitationRound)) { await load() }
    }

    @ViewBuilder
    private func content(_ reply: InvitationReply?) -> some View {
        if let event = reply?.event {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title)
                    .font(.headline)
                Text(event.when)
                if !event.location.isEmpty {
                    Text(event.location)
                        .foregroundStyle(.secondary)
                }
            }
            if event.answerable == true {
                AnswerButtons(event: event, allowed: reply?.canAnswer == true, threadId: message.threadId)
            }
        } else if let reply {
            switch reply.status {
            case "not_connected":
                Text("Connect your calendar to see this event and answer it here.")
                ConnectCalendarButton()
            case "api_off":
                Text("The Google Calendar API is off in your Google Cloud project. Turn it on to answer here.")
                if let url = reply.setupUrl.flatMap({ URL(string: $0) }) { Link("Open Google Cloud", destination: url) }
                tryAgain
            default:
                Text("This event isn't on your calendar, so Tern can't answer it. It may have been cancelled, or Google may be waiting because it doesn't know the sender.")
                    .foregroundStyle(.secondary)
                if let url = URL(string: "https://mail.google.com/mail/#all/\(message.threadId)") { Link("Open in Gmail", destination: url) }
            }
        } else if let problem {
            Text("Couldn't look up this event. \(problem)")
                .foregroundStyle(.secondary)
            tryAgain
        } else {
            Text("Looking up this event…")
                .foregroundStyle(.secondary)
        }
    }

    private var tryAgain: some View {
        Button("Try Again") { Task { await load() } }
    }

    private func load() async {
        do {
            try await model.loadInvitation(message.id)
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

/// Everything about one event. What others wrote in it is shown as plain text.
struct EventDetail: View {
    @Environment(AppModel.self) private var model
    private let shown: CalendarEvent

    init(event: CalendarEvent) { shown = event }

    private var event: CalendarEvent { model.calendar.latest(shown) }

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
            if event.answerable == true {
                AnswerButtons(event: event, allowed: model.calendar.canAnswer)
                    .id(event.id)
            } else if event.isApple, event.unanswered {
                // Apple lets no other app answer.
                Text("Answer this invitation in Apple's Calendar app.")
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
                Link(event.isApple ? page.host() ?? "Open link" : "Open in Google Calendar", destination: page)
                    .help(page.absoluteString)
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
