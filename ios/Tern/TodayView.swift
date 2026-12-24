#if os(iOS)
import SwiftUI

/// Today on the phone. An email that needs a reply opens in its place on the line, and you answer it there.
struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// You're typing an answer, so the bar along the bottom makes room.
    @Binding var typing: Bool
    let openEmail: (ThreadSummary) -> Void
    let openPlace: (String) -> Void
    let openCalendar: () -> Void
    let openSettings: () -> Void
    /// Carries on with a reply on a page of its own.
    let openReply: (DraftWriter) -> Void

    /// The email that's open, and the answer to it.
    @State private var opened: ThreadSummary?
    @State private var writer: DraftWriter?
    @State private var event: CalendarEvent?
    @State private var snoozing: ThreadSummary?
    /// The calendar has had its chance, so the day shows with or without it.
    @State private var settled = false

    /// The one being answered. It stays while it holds your words, whatever happens to the email.
    private var kept: ThreadSummary? {
        guard let opened else { return nil }
        return model.todayMail.first { $0.id == opened.id } ?? (writer?.worthKeeping == true ? opened : nil)
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    OfflineNote()
                    if model.sections.isEmpty {
                        if !model.loading, let problem = model.loadProblem {
                            LoadProblem(problem: problem) { Task { await model.refreshAll() } }
                        } else {
                            waiting
                        }
                    } else if settled || model.calendar.knowsToday {
                        TimelineView(.everyMinute) { time in
                            day(TodayPage(model, now: debugClock(time.date), keeping: kept), now: debugClock(time.date), scroller: scroller)
                        }
                        .transition(.opacity)
                    } else {
                        waiting
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
        .background(alignment: .top) {
            LinearGradient(colors: [.accentColor.opacity(0.13), .accentColor.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 340)
                .ignoresSafeArea()
        }
        .onAppear { model.showsToday = true }
        .onDisappear {
            model.showsToday = false
            close(quietly: false)
        }
        .task(id: scenePhase) { if scenePhase == .active { await model.followToday() } }
        .task {
            // Rather than have the day change shape a moment after it shows.
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(Motion.fade) { settled = true }
        }
        .task(id: model.todayMail.map(\.id)) { await model.preloadDetails(model.todayMail.prefix(6)) }
        .onChange(of: kept == nil) { if kept == nil, opened != nil { close(quietly: true) } }
        .onChange(of: model.reopened?.id) {
            guard let taken = model.reopened, model.answersToday(taken), let thread = model.todayMail.first(where: { $0.id == taken.threadId }) else { return }
            model.reopened = nil
            close(quietly: true)
            show(thread, DraftWriter(taken, model: model))
        }
        .sheet(item: $event) { event in
            ScrollView {
                EventDetail(event: event)
                    .padding(24)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Snooze until", isPresented: Binding(get: { snoozing != nil }, set: { if !$0 { snoozing = nil } }), titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    if let thread = snoozing { act(.snooze(option.date), on: thread) }
                    snoozing = nil
                }
            }
        }
        .task {
            await debugAnswerToday(model) {
                open($0)
                return writer
            } send: { send($0, at: nil) }
        }
    }

    private var waiting: some View {
        LoadingIndicator()
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
    }

    @ViewBuilder
    private func day(_ page: TodayPage, now: Date, scroller: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(page.stops.enumerated()), id: \.element.id) { i, stop in
                let after = i + 1 < page.stops.count ? page.stops[i + 1] : nil
                self.stop(stop, before: after, page: page, now: now, last: i == page.stops.count - 1 && page.packages.isEmpty, first: i == 0, scroller: scroller)
                    .id(stop.id)
                    .transition(.opacity)
            }
            ForEach(page.packages) { package in
                RouteStop(mark: .stop, last: package.id == page.packages.last?.id, top: 12, bottom: 14) {
                    TodayPackageRow(package: package) { openPlace(AppModel.packagesPlace) }
                }
            }
            TodayFoot(page: page, settled: settled, openCalendar: { if let tomorrow = $0 { event = tomorrow } else { openCalendar() } },
                      openSettings: openSettings, openInbox: { openPlace("inbox") })
                .padding(.leading, RouteRail.width + RouteRail.gap)
                .padding(.top, 16)
        }
        .padding(.leading, 8)
        .padding(.trailing, 20)
        .animation(Motion.move, value: page.stops.map(\.id))
    }

    @ViewBuilder
    private func stop(_ stop: DayRoute.Stop, before after: DayRoute.Stop?, page: TodayPage, now: Date, last: Bool, first: Bool, scroller: ScrollViewProxy) -> some View {
        switch stop {
        case .free(let from, let until):
            RouteStop(mark: first ? .now : .none, last: last, top: 14, bottom: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    FreeTimeLabel(from: from, until: until, now: now, knowsDay: page.knowsDay)
                    if first { TodayAside(page: page) }
                }
            }
        case .event(let id, let isNow):
            if let found = page.events[id] {
                RouteStop(mark: first ? .now : .stop, last: last, top: 14, bottom: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        TodayEventRow(event: found, isNow: isNow, joinable: page.joinable == id) { event = found }
                        if first { TodayAside(page: page) }
                    }
                }
            }
        case .mail(let id):
            if let thread = page.mail[id] {
                RouteStop(last: last, top: 0, bottom: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        mail(thread, scroller: scroller)
                        if case .mail = after { Divider() }
                    }
                }
            }
        case .more(let count):
            RouteStop(last: last, top: 8, bottom: 10) {
                Button("\(count.formatted()) more need a reply") { openPlace(needsReplyPlace) }
                    .font(.callout)
                    .buttonStyle(PressStyle())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    @ViewBuilder
    private func mail(_ thread: ThreadSummary, scroller: ScrollViewProxy) -> some View {
        if model.justAnswered(thread.id) {
            TodaySentRow(thread: thread)
                .padding(.vertical, 14)
                .transition(.opacity)
        } else if opened?.id == thread.id, let writer {
            TodayAnswer(thread: thread, writer: writer, typing: $typing, fold: { close(quietly: true) }, openEmail: {
                close(quietly: true)
                openEmail(thread)
            }, openReply: {
                // The same draft goes on there, so nothing is saved twice.
                forget()
                openReply(writer)
            }, send: { send(writer, at: $0) }) {
                menu(thread)
            } reveal: {
                withAnimation(Motion.move) { scroller.scrollTo("mail \(thread.id)", anchor: .bottom) }
            }
            .padding(.vertical, 12)
            .transition(.opacity)
        } else {
            Button {
                open(thread)
                Task {
                    // Once it has opened, if it runs off the screen.
                    try? await Task.sleep(for: .milliseconds(300))
                    withAnimation(Motion.move) { scroller.scrollTo("mail \(thread.id)") }
                }
            } label: {
                TodayMailRow(thread: thread)
                    .padding(.vertical, 12)
            }
            .buttonStyle(PressStyle(shrinks: false))
            .accessibilityHint("Opens it here to answer")
            .contextMenu {
                Button("Open Email", systemImage: "envelope.open") { openEmail(thread) }
                Divider()
                menu(thread)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func menu(_ thread: ThreadSummary) -> some View {
        Button("Done", systemImage: "checkmark") { act(.archive, on: thread) }
        Button("Snooze", systemImage: "clock") { snoozing = thread }
        Button(thread.starred ? "Unstar" : "Star", systemImage: thread.starred ? "star.slash" : "star") { act(thread.starred ? .unstar : .star, on: thread) }
        Menu("Category", systemImage: "tag") {
            CategoryChoices(current: model.category(of: thread)) { act($0, on: thread) }
        }
    }

    /// The list with all of them: the split or the label, whichever this inbox has.
    private var needsReplyPlace: String {
        guard let label = model.categories.first(where: { $0.value == .needsReply })?.key else { return "inbox" }
        if let split = model.splits.first(where: { $0.labels.contains(label) }) { return "split:\(split.id)" }
        return model.splits.isEmpty ? "label:\(label)" : "inbox"
    }

    // ---------- answering ----------

    private func act(_ action: ThreadAction, on thread: ThreadSummary) {
        if opened?.id == thread.id, action != .star, action != .unstar { close(quietly: true) }
        Task.immediate { await model.perform(action, on: thread) }
    }

    /// Opens an email with its answer: the one that waits there, the one you'd started, or a new one.
    private func open(_ thread: ThreadSummary) {
        close(quietly: true)
        if let started = model.savedReply(in: thread.id) ?? model.waitingReply(in: thread.id).map({ ComposeContext($0) }) {
            show(thread, DraftWriter(started, model: model))
        } else {
            let new = DraftWriter(ComposeContext(threadId: thread.id), model: model)
            show(thread, new)
            Task { await address(new, to: thread.id, all: false) }
        }
        if thread.unread { Task { await model.perform(.read, on: thread, quiet: true) } }
    }

    private func address(_ writer: DraftWriter, to threadId: String, all: Bool) async {
        do {
            let reply = try await model.replyContext(for: threadId, all: all)
            writer.address(to: reply.to, cc: reply.cc, subject: reply.subject)
        } catch {
            writer.error = error.localizedDescription
        }
    }

    private func show(_ thread: ThreadSummary, _ writer: DraftWriter) {
        withAnimation(Motion.move) { (opened, self.writer) = (thread, writer) }
    }

    /// Folds the email up. What you've written stays as a draft.
    private func close(quietly: Bool) {
        writer?.close(quietly: quietly)
        forget()
    }

    private func forget() {
        typing = false
        guard opened != nil else { return }
        withAnimation(Motion.move) { (opened, writer) = (nil, nil) }
    }

    private func send(_ writer: DraftWriter, at: Date?) {
        Task {
            if await writer.send(at: at) {
                if self.writer === writer { forget() }
            } else if self.writer !== writer {
                // You'd moved on, so it can't say so itself.
                writer.close(quietly: true)
                model.showProblem("Couldn't send your reply: \(writer.error ?? "try again.")")
            }
        }
    }
}

/// An email open on the line: what they wrote, and your answer below it.
private struct TodayAnswer<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    let writer: DraftWriter
    @Binding var typing: Bool
    let fold: () -> Void
    let openEmail: () -> Void
    let openReply: () -> Void
    let send: (Date?) -> Void
    @ViewBuilder let actions: Actions
    /// Brings the answer above the keyboard.
    let reveal: () -> Void
    @State private var detail: ThreadDetail?
    @State private var problem: String?

    /// The one to answer: the last that isn't yours.
    private var message: Message? {
        let you = model.email?.lowercased()
        return detail?.messages.last { $0.fromEmail.lowercased() != you } ?? detail?.messages.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(action: fold) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(thread.correspondent)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                            .font(.callout.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle(shrinks: false))
                .accessibilityHint("Folds it up again")
                Text(Fmt.short(thread.lastMessageAt))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Menu {
                    Button("Open Email", systemImage: "envelope.open", action: openEmail)
                    Divider()
                    actions
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("More")
            }
            if let message {
                let text = PlainText.withoutHistory(message.displayBody)
                Text(text.isEmpty ? message.snippet : text)
                    .lineLimit(14)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if message.hasInvitation { InvitationCard(message: message) }
                if hasMore(message, text) {
                    Button(more(message), action: openEmail)
                        .font(.callout.weight(.medium))
                        .buttonStyle(PressStyle())
                        .foregroundStyle(Color.accentColor)
                }
            } else {
                Text(problem ?? thread.snippet)
                    .foregroundStyle(problem == nil ? .primary : .secondary)
            }
            TodayReplyBox(writer: writer, typing: $typing, openReply: openReply, send: send, reveal: reveal)
        }
        .task(id: thread.id) {
            detail = await model.keptDetail(thread.id)
            do {
                let fresh = try await model.detail(thread.id)
                if detail != fresh { withAnimation(detail == nil ? Motion.fade : nil) { detail = fresh } }
            } catch {
                if detail == nil { problem = error.localizedDescription }
            }
        }
    }

    /// Whether the text here isn't all there is.
    private func hasMore(_ message: Message, _ text: String) -> Bool {
        message.hasHTML || (detail?.messages.count ?? 0) > 1 || message.attachments?.isEmpty == false || text.count > 500 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 14
    }

    private func more(_ message: Message) -> String {
        let files = message.attachments?.filter { !$0.inline }.count ?? 0
        if files > 0 { return files == 1 ? "Open the email and its file" : "Open the email and its \(files) files" }
        let count = detail?.messages.count ?? 0
        return count > 1 ? "Open all \(count) emails" : "Open the whole email"
    }
}

/// The answer, on the line.
private struct TodayReplyBox: View {
    @Bindable var writer: DraftWriter
    @Binding var typing: Bool
    let openReply: () -> Void
    let send: (Date?) -> Void
    let reveal: () -> Void
    @State private var control = RichTextControl()
    @State private var pickTime = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Everyone it goes to, in full: Send is right below.
            Text(Recipients.line(to: writer.fields.to, cc: writer.fields.cc, bcc: writer.fields.bcc) ?? "Reply")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            RichTextEditor(content: $writer.fields.content, control: control, minHeight: 56)
                .overlay(alignment: .topLeading) {
                    if writer.fields.body.isEmpty {
                        Text(writer.drafting ? "Writing…" : "Write your reply")
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            SignaturePreview(writer: writer)
                .font(.callout)
            KeptHereNote(writer: writer)
            DraftFiles(writer: writer)
            if let error = writer.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 4) {
                icon(writer.isWritten ? "arrow.clockwise" : "sparkles", writer.drafting ? "Writing" : writer.isWritten ? "Try again" : "Write it for me", busy: writer.drafting) {
                    writer.writeForYou()
                }
                .disabled(writer.drafting)
                if writer.isWritten {
                    icon("arrow.uturn.backward", "Put back what was here") { writer.putBack() }
                }
                icon("arrow.up.left.and.arrow.down.right", "Open in full, to change who it's to or add files", action: openReply)
                Spacer(minLength: 8)
                Menu {
                    SendLaterChoices(picking: $pickTime) { send($0) }
                } label: {
                    BusyLabel(title: "Send", busy: writer.sending)
                        .fontWeight(.semibold)
                        .foregroundStyle(writer.canSend ? Color(.systemBackground) : Color(.tertiaryLabel))
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(writer.canSend ? Color.accentColor : Color(.tertiarySystemFill), in: .capsule)
                } primaryAction: {
                    send(nil)
                }
                .disabled(!writer.canSend)
                .accessibilityHint("Hold to send later")
            }
        }
        .padding(.leading, 14)
        .padding([.vertical, .trailing], 12)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(control.focused ? Color.accentColor.opacity(0.6) : Color(.separator)))
        .contentShape(.rect)
        .onTapGesture { control.focus() }
        .disabled(writer.sending)
        .sendLaterPicker($pickTime) { send($0) }
        .task(id: writer.id) {
            if debugStartScreen() == "todaytype" { control.focus() }
            await writer.start()
        }
        .onChange(of: control.focused) {
            withAnimation(Motion.quick) { typing = control.focused }
        }
        .task(id: control.focused) {
            guard control.focused else { return }
            // After the keyboard is up.
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { reveal() }
        }
    }

    private func icon(_ name: String, _ label: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if busy { ProgressView() } else { Image(systemName: name) }
            }
            .font(.system(size: 16, weight: .medium))
            .frame(width: 40, height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(label)
    }
}
#endif
