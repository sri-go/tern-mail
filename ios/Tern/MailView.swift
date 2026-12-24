import SwiftUI

/// The one screen of the app. The bar along the bottom turns between the inbox and its splits, your
/// other sections, and Review, side by side like pages. The side menu goes everywhere, and holds what you
/// only look at now and then. Search has no bar of its own: pull the list down for it.
struct MailView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    /// The page that isn't a list of mail, when one is open: Today, Review, Packages or Travel.
    @State private var aside: String?
    /// An answer is being typed on Today.
    @State private var typing = false
    /// When you last left the app.
    @State private var left: Date?
    @Environment(\.scenePhase) private var scenePhase
    @State private var searching = false
    @State private var pull = SearchPull()
    @State private var showSettings = false
    @State private var showCalendar = false
    @State private var showCleanup = false
    @State private var path: [ThreadSummary] = []
    @State private var picking = Picking()
    @State private var turn = PageTurn()
    @State private var menu = SideMenuPull()
    @State private var width: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(today: Bool) { _aside = State(initialValue: today ? AppModel.todayPlace : nil) }

    /// The page on screen: a place in the mail, Today, Review, Packages or Travel.
    private var page: String { aside ?? model.place }
    private var title: String {
        switch aside {
        case nil: model.mailboxTitle
        case AppModel.todayPlace: "Today"
        case SectionBar.review: "Review"
        case AppModel.travelPlace: "Travel"
        default: "Packages"
        }
    }

    /// The date on Today, and which account it is when there are several.
    private var subtitle: String {
        guard !picking.on else { return "" }
        let date = aside == AppModel.todayPlace ? debugClock(.now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) : nil
        return [date, model.sendsFrom].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Group {
                    if aside == AppModel.todayPlace {
                        TodayView(typing: $typing, openEmail: { path = [$0] }, openPlace: { open($0) }, openCalendar: { showCalendar = true },
                                  openSettings: { showSettings = true }, openReply: { compose = $0 })
                    } else if aside == SectionBar.review {
                        ReviewView()
                    } else if aside == AppModel.travelPlace {
                        TravelView { path = [$0] }
                    } else if aside != nil {
                        PackagesView { path = [$0] }
                    } else {
                        ThreadList(threads: model.threads, title: model.mailboxTitle, swipeable: true, picking: picking, cleanUp: page == "inbox" ? { showCleanup = true } : nil,
                                   showTrips: model.isTravelMail(page) ? { open(AppModel.travelPlace, fading: true) } : nil)
                    }
                }
                .pullToSearch(pull, enabled: !picking.on && !searching) {
                    searching = true
                    // A pull is also how you'd ask for new mail, so it's there when the search is done.
                    Task { await model.syncAndReload() }
                }
                // A list of its own for each, so the one you leave keeps its mail as it slides away.
                .id(page)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(SlidePage(turn: turn, width: width)))
            }
            .animation(Motion.page, value: page)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(picking.on ? picking.title : title)
            .navigationSubtitle(subtitle)
            .navigationDestination(for: ThreadSummary.self) { thread in
                ThreadDetailView(thread: thread)
            }
            .toolbar {
                if picking.on {
                    PickToolbar(picking: picking, threads: model.threads)
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            menu.open()
                        } label: {
                            Image(systemName: "line.3.horizontal")
                        }
                        .accessibilityLabel("Menu")
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showCalendar = true
                        } label: {
                            Image(systemName: "calendar")
                        }
                        .accessibilityLabel("Calendar")
                    }
                    if aside == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                picking.start()
                            } label: {
                                Image(systemName: "checkmark.circle")
                            }
                            .accessibilityLabel("Select")
                            .disabled(model.threads.isEmpty)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            compose = DraftWriter(ComposeContext(), model: model)
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("New message")
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                Group {
                    if picking.on {
                        PickBar(picking: picking)
                            .padding(.bottom, 8)
                            .padding(.horizontal, 16)
                    } else if !typing {
                        // Room for the section bar, below.
                        Color.clear
                            .frame(height: 62)
                            .allowsHitTesting(false)
                    }
                }
            }
            .sheet(item: $compose) { writer in
                ComposerView(writer: writer)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showCalendar) {
                CalendarScreen()
            }
            .sheet(isPresented: $showCleanup) {
                NavigationStack {
                    CleanupView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showCleanup = false }
                            }
                        }
                }
            }
        }
        .overlay(alignment: .top) { PulledBar(pull: pull) }
        .overlay(alignment: .bottom) {
            // Out here since a bar inside gets no touches by the home indicator, where thumbs land.
            if path.isEmpty, !picking.on, !typing {
                SectionBar(chosen: page) { open($0, skimming: $1) }
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: path.isEmpty)
        .background(SideMenuEdge(pull: menu, enabled: path.isEmpty && !picking.on && !searching))
        .overlay {
            SideMenu(pull: menu, chosen: page, open: { open($0, fading: true) }, show: {
                switch $0 {
                case .calendar: showCalendar = true
                case .cleanup: showCleanup = true
                case .settings: showSettings = true
                }
            })
        }
        .opacity(searching ? 0 : 1)
        .accessibilityHidden(searching)
        .overlay {
            // Over everything, so the list keeps its place for when the search is done.
            if searching {
                SearchScreen { searching = false }
                    // VoiceOver stays in it, and off the list below.
                    .accessibilityAddTraits(.isModal)
                    .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: searching)
        .onChange(of: searching) { if searching { picking.stop() } }
        .onChange(of: model.reopened?.id) {
            guard let taken = model.reopened else { return }
            // Today opens it in its place on the line.
            if aside == AppModel.todayPlace, path.isEmpty, model.answersToday(taken) { return }
            model.reopened = nil
            compose = DraftWriter(taken, model: model)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { left = .now }
            guard scenePhase == .active, let away = left?.timeIntervalSinceNow else { return }
            left = nil
            // Back after a while with nothing open: the day comes first again.
            let busy = searching || picking.on || showSettings || showCalendar || showCleanup || compose != nil || !path.isEmpty
            if away < -2 * 3600, !busy, AppModel.opensToToday(model.accountId) { open(AppModel.todayPlace) }
        }
        .task {
            switch debugStartScreen() {
            case "review": aside = SectionBar.review
            case "packages", "delivered": aside = AppModel.packagesPlace
            case let screen? where debugTravelScreens.contains(screen): aside = AppModel.travelPlace
            case "settings": showSettings = true
            case "search": searching = true
            case "menu":
                while model.packages.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                menu.open()
            case "cleanup", "cleaned", "sender-mail", "sender-email": showCleanup = true
            case "compose": debugCompose(model) { compose = $0 }
            case "new": compose = DraftWriter(ComposeContext(), model: model)
            case "calendar", "calendars", "newevent", "addedevent": showCalendar = true
            case "select":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                picking.start(with: Set(model.threads.prefix(3).map(\.id)))
            case "invite", "pictures", "write", "draft":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                let id = ["invite": "demo-recruiter", "pictures": "demo-promo", "write": "demo-project"][debugStartScreen() ?? ""] ?? "demo-dinner"
                path = model.threads.filter { $0.id == id }
            default: break
            }
            if let place = debugStartPlace() {
                while model.splits.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                open(place)
            }
        }
    }

    /// From the bar the mail turns sideways. From the side menu, which moves itself, it only fades.
    private func open(_ id: String, skimming: Bool = false, fading: Bool = false) {
        guard id != page else { return }
        turn.go(from: page, to: id, in: model.barPlaces.map(\.id) + [SectionBar.review], fading: fading)
        typing = false
        aside = [AppModel.todayPlace, SectionBar.review, AppModel.packagesPlace, AppModel.travelPlace].contains(id) ? id : nil
        // At once, so the page and its mail change together.
        if aside == nil { Task.immediate { await model.open(place: id, skimming: skimming) } }
    }
}

struct ThreadList: View {
    @Environment(AppModel.self) private var model
    let threads: [ThreadSummary]
    /// Passed in, since a list sliding away has to keep its own.
    let title: String
    var swipeable: Bool
    let picking: Picking
    /// Opens Clean Up, on the list that offers it.
    var cleanUp: (() -> Void)?
    /// Opens Travel, on the list of mail about it.
    var showTrips: (() -> Void)?
    @State private var snoozing: ThreadSummary?

    var body: some View {
        List(selection: picking.selection) {
            OfflineRow()
                .selectionDisabled()
            if let cleanUp, !picking.on, model.offersCleanup {
                CleanupHint(open: cleanUp)
                    .listRowInsets(EdgeInsets())
                    .selectionDisabled()
            }
            if let showTrips, !picking.on, !model.comingBookings.isEmpty {
                TravelHint(open: showTrips)
                    .listRowInsets(EdgeInsets())
                    .selectionDisabled()
            }
            ForEach(threads) { thread in
                NavigationLink(value: thread) {
                    ThreadRow(thread: thread)
                }
                .contextMenu { if !picking.on { menu(thread) } }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if swipeable {
                        // As a destructive button the row carries on off the edge with the swipe,
                        // instead of sliding back first. Only where Done takes it off the list.
                        Button(role: leaves(thread) ? .destructive : nil) {
                            Task.immediate { await model.perform(.archive, on: thread) }
                        } label: {
                            Label("Done", systemImage: "checkmark")
                        }
                        .tint(.green)
                        Button {
                            Task.immediate { await model.perform(thread.starred ? .unstar : .star, on: thread) }
                        } label: {
                            Label(thread.starred ? "Unstar" : "Star", systemImage: thread.starred ? "star.slash" : "star")
                        }
                        .tint(.yellow)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if swipeable {
                        Button {
                            snoozing = thread
                        } label: {
                            Label("Snooze", systemImage: "clock")
                        }
                        .tint(.orange)
                        Button {
                            Task.immediate { await model.perform(thread.unread ? .read : .unread, on: thread) }
                        } label: {
                            Label(thread.unread ? "Read" : "Unread", systemImage: thread.unread ? "envelope.open" : "envelope.badge")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .environment(\.editMode, picking.mode)
        .onChange(of: threads.map(\.id)) { picking.keep(in: threads) }
        // Another list now, so nothing selected in the last one carries over.
        .onChange(of: model.listMailbox) { picking.stop() }
        .onDisappear { picking.stop() }
        .listStyle(.plain)
        // Rows fade out behind the glass, so its words stay readable.
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        // Fetch the top of the list ahead of time, so opening a thread shows it at once.
        .task(id: threads.map(\.id)) {
            // Not for a list that's only slid past on the way to another.
            let list = model.listMailbox
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, model.listMailbox == list else { return }
            await model.preloadDetails(threads.prefix(10))
        }
        .overlay {
            if threads.isEmpty, !model.loading, let problem = model.loadProblem {
                LoadProblem(problem: problem) { Task { await model.refreshAll() } }
            } else if threads.isEmpty && !model.loading {
                ContentUnavailableView("All clear", systemImage: "checkmark.circle", description: Text("Nothing in \(title) right now."))
                    // The empty list under it can still be pulled down.
                    .allowsHitTesting(false)
            } else if threads.isEmpty {
                LoadingIndicator()
            }
        }
        .confirmationDialog("Snooze until", isPresented: Binding(get: { snoozing != nil }, set: { if !$0 { snoozing = nil } }), titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    if let thread = snoozing {
                        Task { await model.perform(.snooze(option.date), on: thread) }
                    }
                    snoozing = nil
                }
            }
        }
    }

    /// Holding a row: Select, which starts with it, and what the swipes do.
    @ViewBuilder
    private func menu(_ thread: ThreadSummary) -> some View {
        Button("Select", systemImage: "checkmark.circle") { picking.start(with: [thread.id]) }
        Divider()
        Button(thread.inInbox ? "Done" : "Move to Inbox", systemImage: thread.inInbox ? "checkmark" : "tray.and.arrow.down") {
            act(thread.inInbox ? .archive : .unarchive, on: thread)
        }
        Button(thread.starred ? "Unstar" : "Star", systemImage: thread.starred ? "star.slash" : "star") {
            act(thread.starred ? .unstar : .star, on: thread)
        }
        Button("Snooze", systemImage: "clock") { snoozing = thread }
        Menu("Category", systemImage: "tag") {
            CategoryChoices(current: model.category(of: thread)) { act($0, on: thread) }
        }
        Button(thread.unread ? "Mark Read" : "Mark Unread", systemImage: thread.unread ? "envelope.open" : "envelope.badge") {
            act(thread.unread ? .read : .unread, on: thread)
        }
    }

    private func act(_ action: ThreadAction, on thread: ThreadSummary) {
        Task.immediate { await model.perform(action, on: thread) }
    }

    private func leaves(_ thread: ThreadSummary) -> Bool {
        !AppModel.belongs(AppModel.predicted(thread, .archive), in: model.mailbox)
    }
}

struct ThreadRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(thread.unread ? Color.accentColor : .clear)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.correspondent)
                        .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                        .lineLimit(1)
                    if thread.messageCount > 1 {
                        Text("\(thread.messageCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if thread.starred {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }
                    Text(Fmt.short(thread.lastMessageAt))
                        .font(.caption)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                }
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                    .lineLimit(1)
                Text(thread.snippet)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                let names = thread.labels.compactMap { model.labelName($0) }
                if !names.isEmpty {
                    LabelChips(names: names)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
