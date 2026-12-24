import SwiftUI

/// Today in the middle column: the line down the day, with the chosen email open beside it and its reply
/// box ready. Sending moves on to the next one.
struct MacTodayList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.openWindow) private var openWindow
    @FocusState private var focused: Bool
    /// The calendar has had its chance, so the day shows with or without it.
    @State private var settled = false

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if model.sections.isEmpty {
                        if !model.loading, let problem = model.loadProblem {
                            LoadProblem(problem: problem) { Task { await model.refreshAll() } }
                        } else {
                            waiting
                        }
                    } else if settled || model.calendar.knowsToday {
                        TimelineView(.everyMinute) { time in
                            day(TodayPage(model, now: debugClock(time.date), keeping: ui.openToday(model)), now: debugClock(time.date))
                        }
                        .transition(.opacity)
                    } else {
                        waiting
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .onChange(of: ui.steps) {
                if let id = ui.selectedThread { scroller.scrollTo("mail \(id)") }
            }
        }
        .background(alignment: .top) {
            LinearGradient(colors: [.accentColor.opacity(0.13), .accentColor.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 280)
                .ignoresSafeArea()
        }
        .background(.background)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            ui.step(press.key == .downArrow ? 1 : -1, model: model)
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            return ui.handleKey(press.characters, model: model)
        }
        .onAppear {
            model.showsToday = true
            keepSelection(among: [])
        }
        .onDisappear { model.showsToday = false }
        .onChange(of: ui.todayStops(model).map(\.id)) { before, _ in keepSelection(among: before) }
        .task { await model.followToday() }
        .task {
            // Rather than have the day change shape a moment after it shows.
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(Motion.fade) { settled = true }
        }
        .task {
            // Put the keys here as soon as the window is up, so J, K and E work at once.
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing { focused = true }
        }
        .task(id: model.todayMail.map(\.id)) { await model.preloadDetails(model.todayMail.prefix(6)) }
        .task(id: ui.selectedThread) {
            // Not for an email that's only passed on the way to another.
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled, let id = ui.selectedThread { ui.readyReply(id, model: model) }
        }
        .onChange(of: ui.selectedThread) { takeKeysBack() }
        .onChange(of: ui.paletteOpen) { if !ui.paletteOpen { focused = true } }
        .onChange(of: ui.listFocus) { focused = true }
        .task {
            await debugAnswerToday(model) { thread in
                ui.selectedThread = thread.id
                ui.reply(thread.id, all: false, model: model)
                return ui.inlineReply
            } send: { writer in
                Task {
                    if await writer.send(), ui.inlineReply === writer { ui.inlineReply = nil }
                }
            }
        }
    }

    private var waiting: some View {
        LoadingIndicator()
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
    }

    private func takeKeysBack() {
        if !ui.writing, MacPaneKeys.reading(in: NSApp.keyWindow) { focused = true }
    }

    /// Something is always open: once an email is answered or put away, that's the next one down.
    private func keepSelection(among before: [String]) {
        let now = ui.todayStops(model).map(\.id)
        if let id = ui.selectedThread, now.contains(id) { return }
        let at = ui.selectedThread.flatMap { before.firstIndex(of: $0) } ?? 0
        ui.selectedThread = before.dropFirst(at).first(where: now.contains) ?? before.prefix(at).last(where: now.contains) ?? now.first
    }

    @ViewBuilder
    private func day(_ page: TodayPage, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(page.stops.enumerated()), id: \.element.id) { i, stop in
                self.stop(stop, page: page, now: now, last: i == page.stops.count - 1 && page.packages.isEmpty, first: i == 0)
                    .id(stop.id)
                    .transition(.opacity)
            }
            ForEach(page.packages) { package in
                RouteStop(mark: .stop, last: package.id == page.packages.last?.id, top: 10, bottom: 12) {
                    TodayPackageRow(package: package) { ui.choose(AppModel.packagesPlace, model: model) }
                }
            }
            TodayFoot(page: page, settled: settled, openCalendar: { ui.showInCalendar($0, model: model) },
                      openSettings: { openWindow(id: "settings") }, openInbox: { ui.choose("inbox", model: model) })
                .padding(.leading, RouteRail.width + RouteRail.gap)
                .padding(.top, 14)
        }
        .padding(.leading, 8)
        .padding(.trailing, 18)
        .animation(Motion.move, value: page.stops.map(\.id))
    }

    @ViewBuilder
    private func stop(_ stop: DayRoute.Stop, page: TodayPage, now: Date, last: Bool, first: Bool) -> some View {
        switch stop {
        case .free(let from, let until):
            RouteStop(mark: first ? .now : .none, last: last, top: 12, bottom: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    FreeTimeLabel(from: from, until: until, now: now, knowsDay: page.knowsDay)
                        .font(.title3)
                    if first { TodayAside(page: page) }
                }
            }
        case .event(let id, let isNow):
            if let event = page.events[id] {
                RouteStop(mark: first ? .now : .stop, last: last, top: 12, bottom: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        TodayEventRow(event: event, isNow: isNow, joinable: page.joinable == id) { ui.showInCalendar(event, model: model) }
                        if first { TodayAside(page: page) }
                    }
                }
            }
        case .mail(let id):
            if let thread = page.mail[id] {
                RouteStop(last: last, top: 1, bottom: 1) { mail(thread) }
            }
        case .more(let count):
            RouteStop(last: last, top: 8, bottom: 8) {
                Button("\(count.formatted()) more need a reply") { ui.showNeedsReply(model: model) }
                    .buttonStyle(PressStyle())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    @ViewBuilder
    private func mail(_ thread: ThreadSummary) -> some View {
        if model.justAnswered(thread.id) {
            TodaySentRow(thread: thread)
                .padding(.vertical, 10)
                .transition(.opacity)
        } else {
            let on = !ui.writing && ui.selectedThread == thread.id
            TodayMailRow(thread: thread)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(on ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 8))
                // The words line up with the rest of the day, and the highlight reaches past them.
                .padding(.horizontal, -10)
                .onTapGesture {
                    focused = true
                    ui.leaveWriting()
                    ui.selectedThread = thread.id
                }
                .contextMenu { menu(thread) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func menu(_ thread: ThreadSummary) -> some View {
        Button("Mark Done") { ui.act(.archive, on: thread, model: model) }
        Button(thread.starred ? "Unstar" : "Star") { ui.act(thread.starred ? .unstar : .star, on: thread, model: model) }
        Button(thread.unread ? "Mark Read" : "Mark Unread") { ui.act(thread.unread ? .read : .unread, on: thread, model: model) }
        Menu("Snooze") {
            ForEach(Snooze.options()) { option in
                Button(option.label) { ui.act(.snooze(option.date), on: thread, model: model) }
            }
        }
        Menu("Category") {
            CategoryChoices(current: model.category(of: thread)) { ui.act($0, on: thread, model: model) }
        }
        Divider()
        Button("Reply") { ui.reply(thread.id, all: false, model: model) }
        Button("Reply All") { ui.reply(thread.id, all: true, model: model) }
        Button("Forward") { ui.forward(thread.id, model: model) }
    }
}

/// Beside the day once nobody waits.
struct MacTodayDone: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if model.needsReplyLabel, !model.sections.isEmpty, ui.todayStops(model).isEmpty {
            ContentUnavailableView("Nobody's waiting on you", systemImage: "checkmark.circle", description: Text("Mail that needs a reply shows up on your day, in the time you have free."))
        } else {
            Color.clear
        }
    }
}

extension MacUI {
    /// The emails J, K and the arrows move through: the ones still to answer, in the day's order.
    func todayStops(_ model: AppModel) -> [ThreadSummary] {
        model.todayMail.filter { !model.justAnswered($0.id) }
    }

    /// The email open beside the day, which shows however long the list is.
    func openToday(_ model: AppModel) -> ThreadSummary? {
        selectedThread.flatMap { id in model.todayMail.first { $0.id == id } }
    }

    /// Has the reply box open under the email you're on, without taking the keyboard from the day.
    /// Not when a draft already waits there, which has a Send of its own.
    func readyReply(_ threadId: String, model: AppModel) {
        guard sidebar == AppModel.todayPlace, inlineReply == nil, !writing, compose?.threadId != threadId, model.waitingReply(in: threadId) == nil else { return }
        reply(threadId, all: false, quietly: true, model: model)
    }

    /// Opens the calendar on an event, or on today.
    func showInCalendar(_ event: CalendarEvent?, model: AppModel) {
        choose("calendar", model: model)
        guard let event else { return }
        model.calendar.pick(event.from)
        model.calendar.selected = event.id
    }

    /// All the mail that needs a reply: the split that holds it, or its label.
    func showNeedsReply(model: AppModel) {
        guard let label = model.categories.first(where: { $0.value == .needsReply })?.key else { return }
        if let split = model.splits.first(where: { $0.labels.contains(label) }) {
            choose("inbox", model: model)
            Task { await model.select(split: split.id) }
        } else {
            choose("label:\(label)", model: model)
        }
    }

    /// The keys that act on the email open beside the day.
    func todayKey(_ characters: String, model: AppModel) -> KeyPress.Result {
        guard let id = selectedThread, let thread = summary(id, model: model) else { return .ignored }
        switch characters {
        case "e": act(.archive, on: thread, model: model)
        case "s": act(thread.starred ? .unstar : .star, on: thread, model: model)
        case "h": snoozing = thread
        case "l": filing = thread
        case "\r", "r":
            // The box is there already, with whoever it's to.
            if inlineReply != nil { focusReply() } else { reply(id, all: false, model: model) }
        case "a": reply(id, all: true, model: model)
        case "d": writeReply(id, model: model)
        case "f": forward(id, model: model)
        case "u": act(thread.unread ? .read : .unread, on: thread, model: model)
        default: return .ignored
        }
        return .handled
    }
}
