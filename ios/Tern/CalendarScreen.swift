import SwiftUI

/// The iPhone's calendar: a week of dates along the top, and under it what's on each day.
struct CalendarScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = debugStartScreen() == "calendars"

    var body: some View {
        @Bindable var calendar = model.calendar
        NavigationStack {
            Group {
                if calendar.ready { week } else { CalendarSetup() }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                if calendar.ready { WeekStrip() }
            }
            .navigationTitle(calendar.ready ? title : "Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: CalendarEvent.self) { event in
                ScrollView { EventDetail(event: event).padding(20) }
                    .navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(isPresented: $choosing) {
                CalendarChoices()
                    .navigationTitle("Calendars")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if calendar.canAdd {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New event", icon: "plus") { calendar.plan() }
                    }
                }
                if calendar.hasCalendar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Calendars") { choosing = true }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Last week", icon: "chevron.left") { calendar.move(weeks: -1) }
                        Spacer()
                        Button("Today") { calendar.pick(.now) }
                        Spacer()
                        Button("Next week", icon: "chevron.right") { calendar.move(weeks: 1) }
                    }
                }
            }
            .task(id: calendar.week) { await model.followCalendar() }
        }
        // The one behind this sheet can't be seen from here.
        .overlay(alignment: .bottom) { ToastView(feels: false) }
        .sheet(item: $calendar.draft) { NewEventScreen(planned: $0) }
        .task { await debugNewEvent(model) }
        // It opens on today, wherever it was left.
        .onAppear { calendar.pick(.now) }
    }

    /// "December", and with the year, "Jan 2028", once it's another one. The buttons either side leave
    /// no room for more.
    private var title: String {
        let calendar = model.calendar
        let thisYear = calendar.days.contains { Calendar.current.isDate($0, equalTo: .now, toGranularity: .year) }
        return thisYear ? calendar.monthTitle.month : calendar.day.formatted(.dateTime.month(.abbreviated).year())
    }

    private var week: some View {
        let calendar = model.calendar
        return ScrollViewReader { scroller in
            List {
                CalendarNotice()
                ForEach(calendar.weekAgenda) { agenda in
                    Section {
                        ForEach(agenda.events) { event in
                            NavigationLink(value: event) { EventRow(event: event) }
                                .navigationLinkIndicatorVisibility(.hidden)
                                .listRowSeparator(.hidden)
                        }
                        if agenda.events.isEmpty {
                            Text("Nothing planned")
                                .foregroundStyle(.tertiary)
                                .listRowSeparator(.hidden)
                        }
                    } header: {
                        DayTitle(day: agenda.day)
                    }
                    .id(agenda.day)
                }
            }
            .listStyle(.plain)
            .refreshable { await model.refreshCalendar() }
            .onAppear { scroller.scrollTo(calendar.day, anchor: .top) }
            .onChange(of: calendar.day) { scroller.scrollTo(calendar.day, anchor: .top) }
        }
    }
}

/// The form for a new event.
private struct NewEventScreen: View {
    @Environment(AppModel.self) private var model
    /// As it was when this opened. What you change is in the store.
    let planned: EventDraft
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var naming: Bool

    var body: some View {
        let calendar = model.calendar
        let draft = calendar.editing(planned)
        let parts: DatePickerComponents = draft.wrappedValue.allDay ? .date : [.date, .hourAndMinute]
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: draft.title)
                        .font(.title3)
                        .focused($naming)
                }
                Section {
                    Toggle("All day", isOn: draft.allDay)
                    DatePicker("Starts", selection: draft.start, displayedComponents: parts)
                        .tint(.control)
                    DatePicker("Ends", selection: draft.end, in: draft.wrappedValue.start..., displayedComponents: parts)
                        .tint(.control)
                }
                Section {
                    if calendar.own.count > 1 {
                        Picker(selection: draft.calendar) {
                            ForEach(calendar.own) { Text($0.name).tag($0) }
                        } label: {
                            HStack(spacing: 8) {
                                Text("Calendar")
                                Circle().fill(draft.wrappedValue.event.tint).frame(width: 9, height: 9)
                            }
                        }
                    }
                    TextField("Location", text: draft.location)
                    TextField("Notes", text: draft.notes, axis: .vertical)
                        .lineLimit(3...10)
                }
                if !calendar.canAnswer {
                    AllowAdding()
                } else if let problem {
                    Text(problem).foregroundStyle(Color.problem)
                }
            }
            .disabled(busy)
            .navigationTitle("New Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { calendar.draft = nil }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { add(draft.wrappedValue) } label: { BusyLabel(title: "Add", busy: busy) }
                        .disabled(busy || !calendar.canAnswer || !draft.wrappedValue.isReady)
                }
            }
        }
        // Swiping it away would lose what you've typed.
        .interactiveDismissDisabled(busy || !draft.wrappedValue.isBlank)
        .onAppear { naming = true }
    }

    private func add(_ draft: EventDraft) {
        naming = false
        busy = true
        problem = nil
        Task {
            problem = await model.addEvent(draft)
            busy = false
        }
    }
}

/// The week's dates, each with a dot when it has something. Tapping one goes to it in the list.
private struct WeekStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let calendar = model.calendar
        HStack(spacing: 0) {
            ForEach(calendar.days, id: \.self) { day in
                let today = Calendar.current.isDateInToday(day)
                let picked = day == calendar.day
                let busy = calendar.isBusy(day)
                Button { calendar.pick(day) } label: {
                    VStack(spacing: 4) {
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(day.formatted(.dateTime.day()))
                            .font(.body.weight(today || picked ? .semibold : .regular))
                            .foregroundStyle(today ? (scheme == .dark ? Color.black : .white) : .primary)
                            .frame(width: 34, height: 34)
                            .background(today ? Color.ink : Color.primary.opacity(picked ? 0.12 : 0), in: .circle)
                        Circle()
                            .fill(.secondary)
                            .frame(width: 4, height: 4)
                            .opacity(busy ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .accessibilityValue(busy ? "Has events" : "")
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }
}
