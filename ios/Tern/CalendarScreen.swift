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
                if calendar.ready { week } else { CalendarSetup().padding(.top, 16) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    TopRow {
                        IconButton("xmark", "Close") { dismiss() }
                    } trailing: {
                        if calendar.hasCalendar { IconButton("gearshape", "Calendars") { choosing = true } }
                        if calendar.canAdd { IconButton("plus", "New event") { calendar.plan() } }
                    }
                    ScreenTitle(title: calendar.ready ? title : "Calendar", line: false)
                    if calendar.ready { WeekStrip() }
                    Rule()
                }
                .background(Color.paper)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if calendar.hasCalendar {
                    VStack(spacing: 0) {
                        Rule()
                        HStack {
                            IconButton("chevron.left", "Last week") { calendar.move(weeks: -1) }
                            Spacer()
                            Button("Today") { calendar.pick(.now) }
                                .buttonStyle(.square(small: true))
                            Spacer()
                            IconButton("chevron.right", "Next week") { calendar.move(weeks: 1) }
                        }
                        .padding(.horizontal, Look.margin - 9)
                        .padding(.vertical, 8)
                    }
                    .background(Color.paper)
                }
            }
            .background(Color.paper)
            .ownTopRow()
            .navigationDestination(for: CalendarEvent.self) { event in
                ScrollView { EventDetail(event: event).padding(Look.margin) }
                    .paperPage("")
            }
            .navigationDestination(isPresented: $choosing) {
                CalendarChoices()
                    .paperPage("Calendars")
            }
            .task(id: calendar.week) { await model.followCalendar() }
        }
        .paperSheet()
        // The one behind this sheet can't be seen from here.
        .overlay(alignment: .bottom) { ToastView(feels: false) }
        .sheet(item: $calendar.draft) { NewEventScreen(planned: $0) }
        .task { await debugNewEvent(model) }
        // It opens on today, wherever it was left.
        .onAppear { calendar.pick(.now) }
    }

    /// "December", and with the year, "Jan 2028", once it's another one.
    private var title: String {
        let calendar = model.calendar
        let thisYear = calendar.days.contains { Calendar.current.isDate($0, equalTo: .now, toGranularity: .year) }
        return thisYear ? calendar.monthTitle.month : calendar.day.formatted(.dateTime.month(.abbreviated).year())
    }

    private var week: some View {
        let calendar = model.calendar
        return ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    CalendarNotice()
                        .padding(.horizontal, Look.margin)
                        .padding(.top, 12)
                    ForEach(calendar.weekAgenda) { agenda in
                        VStack(alignment: .leading, spacing: 0) {
                            DayTitle(day: agenda.day)
                                .padding(.horizontal, Look.margin)
                                .padding(.bottom, 8)
                            ForEach(agenda.events) { event in
                                NavigationLink(value: event) {
                                    EventRow(event: event)
                                        .padding(.horizontal, Look.margin)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(RowButtonStyle())
                            }
                            if agenda.events.isEmpty {
                                Text("Nothing planned")
                                    .foregroundStyle(.softer)
                                    .padding(.horizontal, Look.margin)
                                    .padding(.vertical, 8)
                            }
                        }
                        .padding(.top, 24)
                        .id(agenda.day)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectHidden(true, for: .all)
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
                    TextField("Title", text: draft.title, prompt: Text("Title").foregroundStyle(Color.soft))
                        .heading()
                        .focused($naming)
                }
                Section {
                    Toggle("All day", isOn: draft.allDay)
                    // The label goes beside it by hand: the picker would move it above the date and the time.
                    HStack {
                        Text("Starts")
                        Spacer(minLength: 8)
                        DatePicker("Starts", selection: draft.start, displayedComponents: parts)
                            .labelsHidden()
                            .tint(.control)
                    }
                    HStack {
                        Text("Ends")
                        Spacer(minLength: 8)
                        DatePicker("Ends", selection: draft.end, in: draft.wrappedValue.start..., displayedComponents: parts)
                            .labelsHidden()
                            .tint(.control)
                    }
                }
                Section {
                    if calendar.own.count > 1 {
                        ChoiceRow(title: "Calendar", value: draft.wrappedValue.calendar.name) {
                            Picker("Calendar", selection: draft.calendar) {
                                ForEach(calendar.own) { Text($0.name).tag($0) }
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
            .formStyle(.paper)
            .paperPage("New event", root: true) {
                Button { add(draft.wrappedValue) } label: { BusyLabel(title: "Add", busy: busy) }
                    .buttonStyle(.square(.filled, small: true))
                    .disabled(busy || !calendar.canAnswer || !draft.wrappedValue.isReady)
                    .padding(.trailing, 9)
            }
        }
        .paperSheet()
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

/// The week's dates, each with a small square when it has something. Tapping one goes to it in the list.
private struct WeekStrip: View {
    @Environment(AppModel.self) private var model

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
                            .font(.tern(.footnote))
                            .foregroundStyle(.softer)
                        Text(day.formatted(.dateTime.day()))
                            .foregroundStyle(today ? Color.onPine : .ink)
                            .frame(width: 44, height: 44)
                            .background(today ? Color.pine : .clear)
                            .overlay { if picked, !today { Rectangle().strokeBorder(Color.soft, lineWidth: Look.line) } }
                        Rectangle()
                            .fill(Color.soft)
                            .frame(width: 5, height: 5)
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
        .padding(.horizontal, Look.margin - 12)
        .padding(.bottom, 12)
    }
}
