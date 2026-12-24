import SwiftUI

// Today, the screen Tern opens to: one line down the rest of your day, with the emails that need a reply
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

// ---------- the line down the day ----------

/// The app's bird, which marks now.
nonisolated struct TernShape: Shape {
    func path(in rect: CGRect) -> Path {
        var bird = Path()
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        bird.move(to: at(210, 429))
        bird.addCurve(to: at(512, 552), control1: at(330, 418), control2: at(430, 450))
        bird.addCurve(to: at(814, 402), control1: at(590, 440), control2: at(690, 402))
        bird.addCurve(to: at(622, 622), control1: at(720, 452), control2: at(660, 520))
        bird.addLine(to: at(512, 581))
        bird.addLine(to: at(402, 690))
        bird.addLine(to: at(429, 540))
        bird.addCurve(to: at(210, 429), control1: at(350, 492), control2: at(290, 455))
        bird.closeSubpath()
        let box = CGRect(x: 210, y: 402, width: 604, height: 288)
        let scale = min(rect.width / box.width, rect.height / box.height)
        return bird.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale).translatedBy(x: -box.midX, y: -box.midY))
    }
}

enum RouteMark { case none, now, stop }

/// One stop: its mark on the dotted line, and what's there beside it.
struct RouteStop<Content: View>: View {
    var mark = RouteMark.none
    /// The line ends here.
    var last = false
    var top: CGFloat = 10
    var bottom: CGFloat = 10
    @ViewBuilder let content: Content
    /// Half a line of text, so the mark sits beside the first one.
    @ScaledMetric(relativeTo: .body) private var half: CGFloat = RouteRail.halfLine

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .padding(.leading, RouteRail.width + RouteRail.gap)
            .background(alignment: .topLeading) {
                RouteRail(mark: mark, center: top + half, last: last)
                    .frame(width: RouteRail.width)
                    .accessibilityHidden(true)
            }
    }
}

struct RouteRail: View {
    #if os(iOS)
    static let width: CGFloat = 40
    static let halfLine: CGFloat = 11
    #else
    static let width: CGFloat = 32
    static let halfLine: CGFloat = 8
    #endif
    static let gap: CGFloat = 10

    let mark: RouteMark
    /// How far down the mark is.
    let center: CGFloat
    let last: Bool

    var body: some View {
        Canvas { context, size in
            let x = size.width / 2
            // Whole steps from the top, so the dots of one stop carry on from those of the last.
            func dots(from: CGFloat, to: CGFloat) {
                var y = from
                while y < to {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.accentColor.opacity(0.5)))
                    y += 5
                }
            }
            let end = last ? center : size.height
            switch mark {
            case .none:
                dots(from: 2, to: end)
            case .now:
                // It starts here.
                dots(from: center + 16, to: size.height)
                let wing = size.width * 0.95
                context.fill(TernShape().path(in: CGRect(x: x - wing / 2, y: center - wing / 4, width: wing, height: wing / 2)), with: .color(.accentColor))
            case .stop:
                dots(from: 2, to: center - 8)
                if !last { dots(from: center + 10, to: size.height) }
                context.stroke(Path(ellipseIn: CGRect(x: x - 5, y: center - 5, width: 10, height: 10)), with: .color(.accentColor), lineWidth: 2)
            }
        }
    }
}

// ---------- what's at each stop ----------

/// "25 min free until 11:00 AM".
struct FreeTimeLabel: View {
    let from: Date
    let until: Date?
    let now: Date
    let knowsDay: Bool

    var body: some View {
        let isNow = from == now
        Group {
            if let until {
                Text("\(DayRoute.length(from: from, to: until)) free").fontWeight(.semibold)
                    + Text(" until \(until.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
            } else if !knowsDay {
                // Without a calendar there's no telling whether it's free.
                Text("Now").fontWeight(.semibold)
            } else if isNow {
                Text("Free").fontWeight(.semibold) + Text(" for the rest of the day").foregroundStyle(.secondary)
            } else {
                Text("Free").fontWeight(.semibold) + Text(" after \(from.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// Under the first stop: what lasts all day, and that nobody waits when nobody does.
struct TodayAside: View {
    @Environment(AppModel.self) private var model
    let page: TodayPage

    var body: some View {
        Group {
            if !page.allDay.isEmpty {
                Text("All day: \(page.allDay.map(\.title).joined(separator: ", "))")
                    .lineLimit(2)
            }
            if model.nobodyWaits { Text("Nobody's waiting on you") }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct TodayEventRow: View {
    let event: CalendarEvent
    /// It's under way.
    let isNow: Bool
    /// Whether to offer its call.
    let joinable: Bool
    let open: () -> Void
    @Environment(\.openURL) private var openURL

    private var call: URL? { joinable ? event.meetUrl.flatMap { URL(string: $0) } : nil }

    var body: some View {
        // Centered, so a tall button doesn't push the title down from its mark.
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title.isEmpty ? "(no title)" : event.title)
                            .fontWeight(.semibold)
                            .lineLimit(2)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if !isNow, call == nil {
                        Text(event.from.formatted(date: .omitted, time: .shortened))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(shrinks: false))
            .accessibilityHint("Shows the event")
            if let call {
                Button("Join") { openURL(call) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .fixedSize()
                    .help(call.absoluteString)
            }
        }
    }

    /// When, if the time isn't beside it, and where.
    private var detail: String {
        let when = isNow ? "Now, until \(event.to.formatted(date: .omitted, time: .shortened))" : call == nil ? nil : event.time
        let place = event.location.split(separator: "\n").first.map(String.init)
        return [when, place].compactMap(\.self).joined(separator: " · ")
    }
}

/// An email that needs a reply, as it waits on the line.
struct TodayMailRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary

    var body: some View {
        let reply = model.replyStarted(in: thread.id)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(thread.correspondent)
                    .fontWeight(thread.unread ? .semibold : .medium)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(Fmt.short(thread.lastMessageAt))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if reply.yours || reply.ready {
                    Label(reply.yours ? "Your draft" : "Draft ready", systemImage: "pencil")
                        .labelStyle(DraftTag())
                        .foregroundStyle(Color.accentColor)
                        .fixedSize()
                }
            }
            .font(.callout)
            Text(thread.snippet)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct DraftTag: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
        .font(.footnote.weight(.semibold))
    }
}

/// In the email's place once it's answered, for as long as you can undo it.
struct TodaySentRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    @State private var undoing = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.accentColor)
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
            .fontWeight(.semibold)
            .foregroundStyle(Color.accentColor)
            .buttonStyle(PressStyle())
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
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(package.store) package")
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(when)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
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
        .overlay(alignment: .top) { Divider() }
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
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 12)
    }

    private func row(_ title: String, icon: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
    }
}

extension AppModel {
    /// Whether the sorter has made its label for mail that needs a reply.
    var needsReplyLabel: Bool { categories.values.contains(.needsReply) }

    /// Whether to say that nobody waits: the mail is here, and it's sorted.
    var nobodyWaits: Bool { needsReplyLabel && !sections.isEmpty && todayMail.isEmpty }
}
