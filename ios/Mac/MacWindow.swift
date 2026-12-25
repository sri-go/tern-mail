import SwiftUI

// The Mac window's own frame: the day along the top in place of a title bar, and what's over each column.

/// The thick line across the top is your day: the bird stands on it at the time it is, and what's planned hangs
/// under it. It's also what you drag the window by.
struct MacTopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @EnvironmentObject private var updater: MacUpdater
    @State private var width: CGFloat = 1000

    static let height: CGFloat = 50
    private static let bird: CGFloat = 25
    private static let first = 8.0, last = 22.0

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let now = debugClock(clock.date)
            let status = DayStatus(model, at: now, now: now)
            ZStack(alignment: .topLeading) {
                Color.paper
                    .contentShape(.rect)
                    .gesture(WindowDragGesture())
                    .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.performZoom(nil) })
                Rule()
                    .offset(y: Self.height - Look.line)
                ForEach(events(now)) { event in
                    let from = x(event.from, now), to = x(event.to, now)
                    Rectangle()
                        .fill(Color.ink)
                        .frame(width: max(4, to - from), height: 7)
                        .offset(x: from, y: Self.height)
                        .help("\(event.title), \(event.time)")
                }
                Button { ui.choose(AppModel.todayPlace, model: model) } label: {
                    BirdMark(height: Self.bird, bill: needsYou ? .needsYou : .ink)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .help("Today")
                .accessibilityLabel("Today")
                .offset(x: x(now, now) - 4, y: Self.height - Look.line - Self.bird)
                HStack(spacing: 6) {
                    // The sidebar has this at its foot; it starts hidden, so it's here then.
                    if ui.columns != .all, updater.ready != nil {
                        Button(updater.relaunching ? "Updating…" : "Relaunch to update", action: updater.relaunch)
                            .buttonStyle(.quiet)
                            .disabled(ui.hasUnsentText)
                            .help(ui.relaunchHelp)
                            .padding(.trailing, 16)
                    }
                    if model.calendar.knowsToday {
                        Text(status.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 260, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(status.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 24)
                .padding(.trailing, Look.margin)
                .allowsHitTesting(ui.columns != .all && updater.ready != nil)
            }
        }
        .frame(height: Self.height, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { await model.followToday() }
    }

    private var needsYou: Bool { !model.todayMail.isEmpty || model.pendingCount > 0 }

    private func events(_ now: Date) -> [CalendarEvent] {
        model.calendar.events(on: Calendar.current.startOfDay(for: now)).filter { !$0.declined && !$0.isBanner }
    }

    /// Clear of the window's own three buttons.
    private func x(_ date: Date, _ now: Date) -> CGFloat {
        let hour = date.timeIntervalSince(Calendar.current.startOfDay(for: now)) / 3600
        let part = (min(max(hour, Self.first), Self.last) - Self.first) / (Self.last - Self.first)
        return 94 + CGFloat(part) * max(width - 94 - Look.margin, 1)
    }
}

/// The line between the mail and the open email, which you drag to make either wider.
struct MacColumnHandle: View {
    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        Upright()
            .overlay {
                Color.clear
                    .frame(width: 11)
                    .contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                if start == nil { start = width }
                                width = min(max((start ?? width) + drag.translation.width, 320), 560)
                            }
                            .onEnded { _ in start = nil }
                    )
            }
    }
}

/// What's over the middle column: its title, or what you search for.
struct MacColumnHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(MacUI.self) private var ui

    /// The date on Today, and which account it is when there are several.
    private var subtitle: String {
        let date = ui.sidebar == AppModel.todayPlace ? debugClock(.now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) : nil
        return [date, model.sendsFrom].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        if ui.searchOpen {
            MacSearchBar()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(ui.title(model: model))
                        .bigTitle(38)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.leading, -2)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 6)
                    if ui.columns != .all {
                        IconButton("sidebar.left", "Show sidebar", size: 20) { ui.toggleSidebar() }
                            .help("Show sidebar (⌘B)")
                    }
                    if accounts.several { accountsMenu }
                    IconButton("magnifyingglass", "Search", size: 20) { ui.searchFocus += 1 }
                        .help("Search (/)")
                    IconButton("square.and.pencil", "New message", size: 20) { ui.write(model: model) }
                        .help("New message (C)")
                }
                .frame(height: 48)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.leading, Look.margin)
            .padding(.trailing, Look.margin - 5)
            .padding(.top, 20)
            .padding(.bottom, 10)
        }
    }

    private var accountsMenu: some View {
        let unread = accounts.unreadElsewhere
        return Menu {
            AccountChoices()
        } label: {
            LineIcon("person.crop.circle", size: 20)
        }
        .menuStyle(.button)
        .buttonStyle(IconButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .overlay(alignment: .topTrailing) {
            if unread > 0 { Rectangle().fill(Color.ink).frame(width: 6, height: 6).allowsHitTesting(false) }
        }
        .help(unread > 0 ? "Switch account. \(unread.formatted()) unread in the others." : "Switch account")
        .accessibilityLabel("Accounts")
    }
}

/// The search field, in place of the column's title: what could come next in the search under it, and your last
/// searches before you type. The arrows choose one, and Return or Tab takes it.
private struct MacSearchBar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool
    @State private var choice: Int?

    private var recent: [SearchSuggestion] {
        SearchSuggestion.recent(model.recentSearches, for: ui.query, limit: ui.query.isEmpty ? 5 : 3)
    }

    private var filters: [SearchSuggestion] {
        ui.query.isEmpty || ui.query.last == " "
            ? SearchSuggestion.filters(for: ui.query)
            : SearchSuggestion.matches(ui.query, people: model.contacts, labels: model.labels, limit: 6)
    }

    var body: some View {
        @Bindable var ui = ui
        let filters = filters
        let all = filters + recent
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search", text: $ui.query, prompt: Text("Search").foregroundStyle(Color.soft))
                    .textFieldStyle(.plain)
                    .bigTitle(34)
                    .focused($focused)
                    .onSubmit {
                        if let choice, all.indices.contains(choice) { take(all[choice]) } else { ui.runSearch(model: model) }
                    }
                    .onKeyPress(.downArrow) { move(1, all.count) }
                    .onKeyPress(.upArrow) { move(-1, all.count) }
                    .onKeyPress(.tab, phases: .down) { press in
                        guard press.modifiers.isEmpty, let one = all[safe: choice ?? 0], !ui.query.isEmpty || choice != nil else { return .ignored }
                        take(one)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        ui.closeSearch()
                        return .handled
                    }
                    .accessibilityLabel("Search mail")
                if ui.searching { ProgressView().controlSize(.small) }
                IconButton("xmark", "Close search", size: 20) { ui.closeSearch() }
            }
            .frame(height: 48)
            .padding(.leading, Look.margin - 2)
            .padding(.trailing, Look.margin - 5)
            if focused, !filters.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(filters.enumerated()), id: \.element.id) { i, one in
                            Button(one.title) { take(one) }
                                .buttonStyle(.square(i == choice ? .filled : .outlined, small: true))
                                .help(one.detail)
                        }
                    }
                }
                .contentMargins(.horizontal, Look.margin)
                .scrollIndicators(.never)
                .padding(.top, 10)
            }
            if focused, !recent.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Recent").foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") { model.forget() }
                            .buttonStyle(.quiet)
                            .accessibilityLabel("Clear recent searches")
                    }
                    .padding(.horizontal, Look.margin)
                    ForEach(Array(recent.enumerated()), id: \.element.id) { i, one in
                        Button { take(one) } label: {
                            Text(one.title)
                                .lineLimit(1)
                                .padding(.horizontal, Look.margin)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .chosenRow(filters.count + i == choice)
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .font(.system(size: 14))
                .padding(.top, 10)
            }
        }
        .padding(.top, 20)
        .padding(.bottom, 12)
        .task(id: ui.searchFocus) {
            // Dropped if it comes while the field is still appearing.
            try? await Task.sleep(for: .milliseconds(60))
            focused = true
            await model.loadSearchHelp()
        }
        .onChange(of: ui.query) {
            choice = nil
            if ui.query.isEmpty { ui.endSearch() }
        }
    }

    private func move(_ by: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .ignored }
        let next = (choice ?? -1) + by
        choice = next < 0 ? nil : min(next, count - 1)
        return .handled
    }

    private func take(_ one: SearchSuggestion) {
        ui.query = one.text
        choice = nil
        if one.ready {
            ui.runSearch(model: model)
        } else {
            focused = true
            // Taking it selects the text, and the next letter would replace it.
            DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
