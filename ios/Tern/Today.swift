import SwiftUI

// Today, the screen Tern opens to: the rest of your day in order, with the emails that need a reply
// placed in the free time between events (DayRoute.swift). The phone answers them in place
// (TodayView.swift), the Mac in the pane beside the day (MacToday.swift).

/// A reply you've sent to an email that waited for one.
nonisolated struct AnsweredMail: Equatable {
    let draft: Int
    /// How many emails the thread had. Yours makes one more, so any beyond that are news.
    let messages: Int
    /// It can still be undone.
    var held: Bool
}

extension AppModel {
    /// What the bar, the tabs and the sidebar call it. Not a mailbox, so the server isn't asked for it.
    static let todayPlace = "tern:today"

    // ---------- what waits for a reply ----------

    /// Picks the mail that needs a reply out of the inbox, with your latest changes to it.
    func gatherNeedsReply() {
        guard let label = categories.first(where: { $0.value == .needsReply })?.key else {
            if !needsReply.isEmpty { needsReply = [] }
            return
        }
        Self.setOpensToToday(true, accountId)
        let tabs = lists.filter { $0.key.hasPrefix("split:") }.values.joined()
        let inbox = splits.isEmpty ? lists["inbox"] ?? [] : Array(tabs)
        var seen: Set<String> = []
        let found = shown(inbox, in: "inbox")
            .filter { $0.inInbox && $0.labels.contains(label) && seen.insert($0.id).inserted }
            .sorted { $0.lastMessageAt > $1.lastMessageAt }
        guard found != needsReply else { return }
        withAnimation(needsReply.isEmpty ? nil : Motion.move) { needsReply = found }
    }

    /// The mail on Today: what needs a reply, without what you've just answered. One you can still undo stays.
    var todayMail: [ThreadSummary] {
        let leaving = Set(scheduled.filter { $0.forwardOfMessageId == nil }.compactMap(\.threadId))
            .union(waitingEmails.filter { $0.sending && $0.forwardOf == nil }.compactMap(\.threadId))
        return needsReply.filter { thread in
            guard let answer = answered[thread.id] else { return !leaving.contains(thread.id) }
            return answer.held || thread.messageCount > answer.messages + 1
        }
    }

    /// Whether the thread shows as sent, with Undo.
    func justAnswered(_ threadId: String) -> Bool { answered[threadId]?.held == true }

    func noteAnswer(to threadId: String, draft: Int, held: Bool) {
        guard let thread = needsReply.first(where: { $0.id == threadId }) else { return }
        answered[threadId] = AnsweredMail(draft: draft, messages: thread.messageCount, held: held)
    }

    /// The time to undo it is over, so it leaves the day.
    func settleAnswer(_ draft: Int) {
        guard let thread = answered.first(where: { $0.value.draft == draft })?.key else { return }
        withAnimation(Motion.move) { answered[thread]?.held = false }
    }

    /// It isn't going out after all, so the email waits for a reply again.
    func forgetAnswer(_ draft: Int) {
        guard let thread = answered.first(where: { $0.value.draft == draft })?.key else { return }
        withAnimation(Motion.move) { answered[thread] = nil }
    }

    /// The thread you answered last, while that can be undone.
    var lastHeldAnswer: String? { answered.filter(\.value.held).max { $0.value.draft < $1.value.draft }?.key }

    /// Takes back the reply to a thread, while it's held.
    func undoAnswer(to threadId: String) async {
        if let answer = answered[threadId], answer.held { await takeBack(answer.draft) }
    }

    /// Whether a message just taken back is the reply to an email on Today, so it opens there again.
    func answersToday(_ context: ComposeContext) -> Bool {
        context.forwardOf == nil && todayMail.contains { $0.id == context.threadId && !justAnswered($0.id) }
    }

    /// Whether a reply to it is already there: written ahead for you, or one you started.
    func replyStarted(in threadId: String) -> (ready: Bool, yours: Bool) {
        let yours = yourDrafts.contains { $0.threadId == threadId && $0.forwardOfMessageId == nil }
            || waitingEmails.contains { $0.threadId == threadId && $0.forwardOf == nil && !$0.sending }
        return (waitingReply(in: threadId) != nil, yours)
    }

    // ---------- opening to it ----------

    /// Whether Tern opens to it: once there's something to show there, which takes the sorter or a calendar.
    static func opensToToday(_ account: Int) -> Bool {
        debugOpensToToday() ?? UserDefaults.standard.bool(forKey: opensKey(account))
    }

    static func setOpensToToday(_ on: Bool, _ account: Int) {
        guard UserDefaults.standard.bool(forKey: opensKey(account)) != on else { return }
        UserDefaults.standard.set(on, forKey: opensKey(account))
    }

    private static func opensKey(_ account: Int) -> String { account == Accounts.first ? "opensToToday" : "opensToToday \(account)" }
}

/// The day as both apps show it, with what each stop stands for.
struct TodayPage {
    /// Whether it's the free time or the event you're in, which the headline tells about.
    func isNow(_ stop: DayRoute.Stop, _ now: Date) -> Bool {
        switch stop {
        case .free(let from, _): from == now
        case .event(_, let isNow): isNow
        default: false
        }
    }

    let stops: [DayRoute.Stop]
    let events: [String: CalendarEvent]
    let mail: [String: ThreadSummary]
    /// What lasts all day, or for several.
    let allDay: [CalendarEvent]
    /// The next event that isn't over, if it's near enough to join.
    let joinable: String?
    /// The ones that come today.
    let packages: [String: Package]
    /// Tomorrow's, once today has no more.
    let tomorrow: [CalendarEvent]
    /// The day's events are here, so the gaps between them are free time.
    let knowsDay: Bool

    /// `keeping` is the email being answered, which stays however long the list and whatever happens to it.
    init(_ model: AppModel, now: Date, keeping kept: ThreadSummary? = nil) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let next = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let onDay = model.calendar.events(on: today).filter { !$0.declined }
        let timed = onDay.filter { !$0.isBanner && $0.to > now }
        var waiting = model.todayMail
        if let kept, !waiting.contains(where: { $0.id == kept.id }) { waiting.insert(kept, at: 0) }
        events = Dictionary(timed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        mail = Dictionary(waiting.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        allDay = onDay.filter(\.isBanner)
        knowsDay = model.calendar.knowsToday
        let coming = model.comingPackages.filter { $0.status == .out || $0.day(now: now) == "Today" }
        packages = Dictionary(coming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        stops = DayRoute(events: events.values.map { .init(id: $0.id, start: $0.from, end: $0.to) }, mail: waiting.map(\.id),
                         packages: coming.map { package in .init(id: package.id, by: package.hours.flatMap { DayRoute.end(of: $0, now: now) }) },
                         keeping: kept?.id, now: now).stops
        joinable = timed.min { $0.from < $1.from }.flatMap { $0.from.timeIntervalSince(now) <= 3600 ? $0.id : nil }
        tomorrow = timed.isEmpty ? model.calendar.events(on: next).filter { !$0.declined && !$0.isBanner && $0.from >= next } : []
    }
}

// ---------- the day's rows ----------

/// One row of the day: when it is on the left, or the red mark of an email that waits, and what it is beside it.
struct DayRow<Content: View>: View {
    enum Side { case none, at(Date), needsYou, icon(String) }

    var side = Side.none
    @ViewBuilder let content: Content

    #if os(iOS)
    static var side: CGFloat { 64 }
    static var room: CGFloat { 10 }
    #else
    static var side: CGFloat { 52 }
    static var room: CGFloat { 8 }
    #endif

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Group {
                switch side {
                case .none: Color.clear.frame(height: 1)
                case .at(let date):
                    Text(Self.clock(date))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.trailing, 6)
                case .needsYou:
                    LineIcon("needs", size: 18)
                        .foregroundStyle(Color.needsYou)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        .accessibilityLabel("Needs a reply")
                case .icon(let name):
                    LineIcon(name)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                        .accessibilityHidden(true)
                }
            }
            .frame(width: Self.side, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Self.room)
    }

    /// "9:30", or "14:30" where that's how it's written. The day is in order, so it doesn't say AM or PM.
    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }
}

/// Whether you're free at a time of today, or what you're in, and until when.
struct DayStatus {
    let title: String
    let detail: String
    /// What's under way.
    var event: CalendarEvent?

    init(_ model: AppModel, at time: Date, now: Date) {
        let events = model.calendar.events(on: Calendar.current.startOfDay(for: now)).filter { !$0.declined && !$0.isBanner }
        if let current = events.filter({ $0.from <= time && $0.to > time }).max(by: { $0.from < $1.from }) {
            event = current
            title = current.title.isEmpty ? "(no title)" : current.title
            detail = "until \(DayRow<EmptyView>.clock(current.to))"
        } else if let next = events.filter({ $0.from > time }).min(by: { $0.from < $1.from }) {
            title = "\(DayRoute.length(from: time, to: next.from)) free"
            detail = "until \(DayRow<EmptyView>.clock(next.from))"
        } else if model.calendar.knowsToday {
            (title, detail) = ("Free", "for the rest of the day")
        } else {
            // Without a calendar there's no telling whether it's free.
            (title, detail) = ("Now", "")
        }
    }
}

/// How the day stands: "25 min free", until when, and a way into a call that's on.
struct DayHeadline: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let page: TodayPage
    let now: Date
    /// Another time to tell about, while the bird is dragged there.
    var at: Date?
    let open: (CalendarEvent) -> Void

    var body: some View {
        let status = DayStatus(model, at: at ?? now, now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if let event = status.event {
                        Button { open(event) } label: {
                            Text(status.title)
                                .heading()
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityHint("Shows the event")
                    } else {
                        Text(status.title)
                            .heading()
                    }
                    if !status.detail.isEmpty { words(status.detail) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if at == nil, let event = status.event, page.joinable == event.id, let call = event.meetUrl.flatMap({ URL(string: $0) }) {
                    Spacer(minLength: 0)
                    Button("Join") { openURL(call) }
                        .buttonStyle(.filled)
                        .fixedSize()
                        .help(call.absoluteString)
                }
            }
            if at == nil {
                if !page.allDay.isEmpty {
                    words("All day: \(page.allDay.map(\.title).joined(separator: ", "))")
                        .lineLimit(2)
                }
                if model.nobodyWaits { words("Nobody's waiting on you") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(nil, value: at)
    }

    private func words(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.soft)
    }
}

struct TodayEventRow: View {
    let event: CalendarEvent
    /// Whether to offer its call.
    let joinable: Bool
    let open: () -> Void
    @Environment(\.openURL) private var openURL

    private var call: URL? { joinable ? event.meetUrl.flatMap { URL(string: $0) } : nil }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title.isEmpty ? "(no title)" : event.title)
                        .lineLimit(2)
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Shows the event")
            if let call {
                Button("Join") { openURL(call) }
                    .buttonStyle(.square(small: true))
                    .fixedSize()
                    .help(call.absoluteString)
            }
        }
    }

    /// Where, or how long it takes.
    private var detail: String {
        event.location.split(separator: "\n").first.map(String.init) ?? DayRoute.length(from: event.from, to: event.to)
    }
}

/// An email that needs a reply, as it waits on the line.
struct TodayMailRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary

    var body: some View {
        let reply = model.replyStarted(in: thread.id)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(thread.correspondent)
                    .fontWeight(thread.unread ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if reply.yours || reply.ready {
                    Text(reply.yours ? "Your draft" : "Draft ready")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// In the email's place once it's answered, for as long as you can undo it.
struct TodaySentRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    @State private var undoing = false

    var body: some View {
        HStack(spacing: 10) {
            Text("Replied to \(thread.sender)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Undo") {
                undoing = true
                Task {
                    await model.undoAnswer(to: thread.id)
                    undoing = false
                }
            }
            .buttonStyle(.square(small: true))
            .disabled(undoing)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A package that comes today.
struct TodayPackageRow: View {
    let package: Package
    let open: () -> Void

    /// "By 6:15 PM", from the hours it's expected in.
    private var when: String {
        if let last = package.hours?.split(separator: "–").last { return "By \(last.trimmingCharacters(in: .whitespaces))" }
        return package.status == .out ? "Out for delivery" : "Today"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(package.store) package")
                    .lineLimit(1)
                Text(when)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Shows your packages")
    }
}

/// What comes after the line: tomorrow, what's missing, and the way to the inbox.
struct TodayFoot: View {
    @Environment(AppModel.self) private var model
    let page: TodayPage
    /// The wait for the calendar is over.
    let settled: Bool
    let openCalendar: (CalendarEvent?) -> Void
    let openSettings: () -> Void
    let openInbox: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = page.tomorrow.min(by: { $0.from < $1.from }) {
                row(first.title.isEmpty ? "(no title)" : first.title, icon: "sunrise", detail: tomorrow(first)) { openCalendar(first) }
            }
            if settled, !model.calendar.hasCalendar {
                if model.calendar.status == nil {
                    note(Connection.shared.offline ? "You're offline, so your calendar isn't here." : "Your calendar hasn't loaded yet.")
                } else {
                    row("Connect your calendar", icon: "calendar", detail: "To see your day here") { openCalendar(nil) }
                }
            }
            if model.sorter?.enabled == false {
                row("Turn on Sort new mail", icon: "tag", detail: "To see who's waiting for a reply", action: openSettings)
            }
            row("Inbox", icon: "tray", detail: unread > 0 ? "\(unread.formatted()) unread" : "", action: openInbox)
        }
        .task(id: model.needsReplyLabel) {
            // Without the label the sorter may be off, which is worth saying.
            if !model.needsReplyLabel { await model.loadSorter() }
        }
    }

    private var unread: Int { model.splits.first(where: \.isOther)?.unread ?? model.sections.first { $0.id == "inbox" }?.unread ?? 0 }

    private func tomorrow(_ first: CalendarEvent) -> String {
        "Tomorrow \(first.from.formatted(date: .omitted, time: .shortened))"
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(.leading, DayRow<EmptyView>.side)
            .padding(.vertical, DayRow<EmptyView>.room)
    }

    private func row(_ title: String, icon: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DayRow(side: .icon(icon)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

extension AppModel {
    /// Whether the sorter has made its label for mail that needs a reply.
    var needsReplyLabel: Bool { categories.values.contains(.needsReply) }

    /// The list with all the mail that needs a reply: the split or the label, whichever this inbox has.
    var needsReplyPlace: String? {
        guard let label = categories.first(where: { $0.value == .needsReply })?.key else { return nil }
        if let split = splits.first(where: { $0.labels.contains(label) }) { return "split:\(split.id)" }
        return splits.isEmpty ? "label:\(label)" : nil
    }

    /// Whether to say that nobody waits: the mail is here, and it's sorted.
    var nobodyWaits: Bool { needsReplyLabel && !sections.isEmpty && todayMail.isEmpty }
}
