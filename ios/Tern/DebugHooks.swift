import EventKit
import Foundation

/// Hooks for automated screenshots on the build machine. They do nothing in Release builds.
/// Launch with `-demoSignIn YES` to sign in to a demo server without the browser sheet,
/// and `-startTab review|packages|delivered|travel|flown|landed|hotel|cab|cleanup|cleaned|sender-mail|sender-email|settings|search|compose|new|calendar|calendars|newevent|addedevent|invite|pictures|write|draft|select|sections|menu|offline|today|todayreply|todaytype|todaysent|todayundo` to open on another tab.
func debugStartScreen() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "startTab")
    #else
    return nil
    #endif
}

/// `-startPlace` opens the mail on a split ("split:<id>") or mailbox, once the splits have loaded.
func debugStartPlace() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "startPlace")
    #else
    return nil
    #endif
}

/// What `-startTab` calls Travel: on the next booking, or with the clock moved past the first flight's landing (`flown`
/// stays on it, `landed` opens on what comes next), or on the hotel or the cab.
let debugTravelScreens = ["travel", "flown", "landed", "hotel", "cab"]
/// The ones that open Clean Up.
let debugCleanupScreens = ["cleanup", "cleaned", "sender-mail", "sender-email"]

func debugTravelClock(_ now: Date, _ bookings: [Booking]) -> Date {
    #if DEBUG
    guard ["flown", "landed"].contains(debugStartScreen()), let first = bookings.first else { return now }
    return max(now, first.ends.serverDate.addingTimeInterval(60))
    #else
    return now
    #endif
}

/// The booking such a screen asks for, once they've loaded.
func debugBooking(_ model: AppModel) async -> String? {
    #if DEBUG
    let screen = debugStartScreen()
    guard let screen, ["flown", "hotel", "cab"].contains(screen) else { return nil }
    while model.bookings.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    return model.bookings.first { screen == "flown" || $0.kind == (screen == "hotel" ? .stay : .ride) }?.id
    #else
    return nil
    #endif
}

/// Tern opens to Today, but launches by the build machine open to the inbox unless they ask for it with `-startTab today`,
/// `todayreply` (an email open, with an answer typed), `todaytype` (the same with the cursor in it, on the phone),
/// `todaysent` (the answer sent) or `todayundo` (sent and taken back). Nil when you launched it.
func debugOpensToToday() -> Bool? {
    #if DEBUG
    if debugStartScreen()?.hasPrefix("today") == true { return true }
    let defaults = UserDefaults.standard
    return defaults.bool(forKey: "demoSignIn") || debugToken() != nil || debugStartScreen() != nil || debugStartPlace() != nil ? false : nil
    #else
    return nil
    #endif
}

/// `-clock 9:00` has Today show the day as it is at that time.
func debugClock(_ now: Date) -> Date {
    #if DEBUG
    let parts = (UserDefaults.standard.string(forKey: "clock") ?? "").split(separator: ":").compactMap { Int($0) }
    guard parts.count == 2 else { return now }
    return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now) ?? now
    #else
    return now
    #endif
}

/// `-startTab todayreply` and the like answer the first email on Today. `open` opens it and gives its writer.
func debugAnswerToday(_ model: AppModel, open: (ThreadSummary) -> DraftWriter?, send: (DraftWriter) -> Void) async {
    #if DEBUG
    guard let screen = debugStartScreen(), screen.hasPrefix("today"), screen != "today" else { return }
    while model.todayMail.isEmpty {
        if Task.isCancelled { return }
        try? await Task.sleep(for: .milliseconds(200))
    }
    try? await Task.sleep(for: .seconds(1))
    let thread = model.todayMail[0]
    guard let writer = open(thread) else { return }
    try? await Task.sleep(for: .seconds(2))
    writer.fields.body = "Yes! See you there at 7:30."
    guard screen == "todaysent" || screen == "todayundo" else { return }
    // Held for longer, so the picture has it.
    await model.setUndoSend(20)
    try? await Task.sleep(for: .milliseconds(500))
    send(writer)
    guard screen == "todayundo" else { return }
    try? await Task.sleep(for: .seconds(2))
    await model.undoAnswer(to: thread.id)
    #endif
}

/// `-searchText` is already typed when search opens.
func debugSearchText() -> String {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "searchText") ?? ""
    #else
    return ""
    #endif
}

/// `-debugToken` starts signed in, so a relaunch without a connection needs no saved sign-in.
func debugToken() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "debugToken")
    #else
    return nil
    #endif
}

/// `-startTab offline`, with the server off: marks an email done, stars one and answers one.
func debugWorkOffline(_ model: AppModel) async {
    #if DEBUG
    guard debugStartScreen() == "offline" else { return }
    try? await Task.sleep(for: .seconds(3))
    if let thread = model.threads.first(where: { $0.id == "demo-invoice" }) { await model.perform(.star, on: thread) }
    if let thread = model.threads.first(where: { $0.id == "demo-recruiter" }) { await model.perform(.archive, on: thread) }
    // The one in the second account.
    if let thread = model.threads.first(where: { $0.id == "home-bike" }) { await model.perform(.archive, on: thread) }
    guard var reply = try? await model.replyContext(for: "demo-landlord", all: false) else { return }
    reply.body = "Written without a connection."
    let writer = DraftWriter(reply, model: model)
    _ = await writer.send()
    #endif
}

/// `-secondAccount add` also adds the demo's second account, and `-secondAccount open` switches to it.
private func debugSecondAccount(_ accounts: Accounts) async throws {
    #if DEBUG
    guard let wanted = UserDefaults.standard.string(forKey: "secondAccount") else { return }
    let api = accounts.current.api
    guard let url = api.linkURL(try await api.accountLink(for: nil)) else { return }
    let (_, response) = try await URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil).data(from: url)
    guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), let callback = URL(string: location),
          let id = Accounts.account(in: callback) else { return }
    accounts.take(try await api.changes().accounts)
    if wanted == "open" { accounts.open(id) }
    #endif
}

func debugDemoSignIn(_ accounts: Accounts) async {
    #if DEBUG
    let model = accounts.current
    guard !model.signedIn, UserDefaults.standard.bool(forKey: "demoSignIn") else { return }
    let pkce = PKCE()
    guard let url = model.api.signInURL(challenge: pkce.challenge) else { return }
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    do {
        let (_, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              let code = URLComponents(string: location)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return }
        try await model.signIn(code: code, verifier: pkce.verifier)
        try await debugSecondAccount(accounts)
    } catch {
        return
    }
    #endif
}

/// `-fillAppleCalendar YES -appleCalendar YES` puts a made-up calendar in this machine's Apple
/// Calendar and shows it, so screenshots read the real thing. Only for build machines.
func debugFillAppleCalendar() async {
    #if DEBUG
    guard UserDefaults.standard.bool(forKey: "fillAppleCalendar") else { return }
    var store = EKEventStore()
    if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
        _ = try? await store.requestFullAccessToEvents()
        store = EKEventStore()
    }
    print("Apple Calendar access: \(EKEventStore.authorizationStatus(for: .event).rawValue), of \(EKAuthorizationStatus.fullAccess.rawValue) for full")
    guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
          !store.calendars(for: .event).contains(where: { $0.title == "Family" })
    else { return }
    do {
        let family = EKCalendar(for: .event, eventStore: store)
        family.title = "Family"
        family.cgColor = CGColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)
        family.source = store.defaultCalendarForNewEvents?.source ?? store.sources.first { $0.sourceType == .local }
        try store.saveCalendar(family, commit: true)
        let week = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
        func add(_ title: String, day: Int, from: Double, to: Double, allDay: Bool = false, _ more: (EKEvent) -> Void = { _ in }) throws {
            let event = EKEvent(eventStore: store)
            event.title = title
            event.calendar = family
            let start = Calendar.current.date(byAdding: .day, value: day, to: week) ?? week
            event.startDate = start.addingTimeInterval(from * 3600)
            event.endDate = start.addingTimeInterval(to * 3600)
            event.isAllDay = allDay
            more(event)
            try store.save(event, span: .futureEvents, commit: true)
        }
        try add("Piano lesson", day: 3, from: 17.5, to: 18.5) {
            $0.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
            $0.location = "Oak Street Music\n12 Oak Street"
            $0.notes = "Or online: https://us02web.zoom.us/j/123456789"
        }
        try add("Kids at Grandma's", day: 4, from: 0, to: 24, allDay: true)
        try add("Weekend away", day: 5, from: 0, to: 47, allDay: true)
        // The demo's Google Calendar has this one too, so it should show once.
        try add("Dentist", day: 2, from: 14.5, to: 15.5)
        let read = store.events(matching: store.predicateForEvents(withStart: week, end: week.addingTimeInterval(14 * 86_400), calendars: [family]))
        print("Apple Calendar holds: \(read.map { "\($0.title ?? "") \($0.startDate ?? .now) to \($0.endDate ?? .now)" })")
    } catch {
        print("Couldn't fill Apple Calendar: \(error)")
    }
    #endif
}

/// `-startTab newevent` opens the form for a new event, filled in, and `-startTab addedevent` adds it too.
func debugNewEvent(_ model: AppModel) async {
    #if DEBUG
    guard let screen = debugStartScreen(), screen == "newevent" || screen == "addedevent" else { return }
    while !(model.calendar.ready && model.calendar.canAdd) {
        if Task.isCancelled { return }
        try? await Task.sleep(for: .milliseconds(200))
    }
    model.calendar.plan(at: Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now))
    model.calendar.draft?.title = "Lunch with Maya"
    model.calendar.draft?.location = "Noodle place, 2nd Ave"
    guard screen == "addedevent", let draft = model.calendar.draft else { return }
    try? await Task.sleep(for: .seconds(2))
    if let problem = await model.addEvent(draft) { model.showProblem(problem) }
    #endif
}

/// A message with a signature, Bcc and formatting, for the composer's screenshots.
func debugCompose(_ model: AppModel, open: @escaping (DraftWriter) -> Void) {
    #if DEBUG
    Task {
        _ = await model.setSignature(RichText(text: "Sam Rivera\nNorthpeak", marks: [Mark(start: 0, end: 10, style: .bold), Mark(start: 11, end: 20, style: .link, href: "https://northpeak.example")]))
        let body = "Hi Ana,\n\nTwo things before Friday:\n• Send Leo the new estimates for the mobile work, with the extra week he asked about\n• Book the room\n\nThe plan is here.\n\nSee you there!"
        func mark(_ text: String, _ style: Mark.Style, _ href: String? = nil, value: String? = nil) -> Mark {
            let range = (body as NSString).range(of: text)
            return Mark(start: range.location, end: NSMaxRange(range), style: style, href: href, value: value)
        }
        var context = ComposeContext()
        context.to = "Ana Ruiz <ana@northpeak.example>"
        context.bcc = "Leo Martin <leo@northpeak.example>"
        context.subject = "Before Friday"
        context.body = body
        context.marks = [mark("before Friday", .bold), mark("before Friday", .highlight, value: "yellow"),
                         mark("new estimates", .color, value: "red"), mark("new", .italic), mark("here", .link, "https://northpeak.example/plan"),
                         mark("See you there!", .font, value: "georgia"), mark("See you there!", .size, value: "large")]
        open(DraftWriter(context, model: model))
    }
    #endif
}

/// Stops URLSession from following the redirect, so the tern:// address can be read.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest,
                                completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
