import SwiftUI

// The Mac window's own frame: what stands in for its title bar, and what's over each column.

/// The strip along the top that you drag the window by. The columns leave it empty.
struct MacDragStrip: View {
    static let height: CGFloat = 22

    var body: some View {
        Color.clear
            .frame(height: Self.height)
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.performZoom(nil) })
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
        content
            // Without the sidebar, the window's own three buttons are over this.
            .padding(.top, ui.columns == .all ? 20 : 40)
    }

    @ViewBuilder
    private var content: some View {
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
                        .foregroundStyle(.softer)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.leading, Look.margin)
            .padding(.trailing, Look.margin - 5)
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
            if unread > 0 { Rectangle().fill(Color.brightPine).frame(width: 6, height: 6).allowsHitTesting(false) }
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
                        Text("Recent").foregroundStyle(.softer)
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
                .font(.tern(size: 14))
                .padding(.top, 10)
            }
        }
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
