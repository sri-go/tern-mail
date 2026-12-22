import SwiftUI

/// The iPhone's calendar: a week of dates along the top, and under it what's on each day.
struct CalendarScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = debugStartScreen() == "calendars"

    var body: some View {
        let calendar = model.calendar
        NavigationStack {
            Group {
                if calendar.ready { week } else { CalendarSetup() }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                if calendar.ready { WeekStrip() }
            }
            .navigationTitle(calendar.ready ? "\(calendar.monthTitle.month) \(calendar.monthTitle.year)" : "Calendar")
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
                if calendar.hasCalendar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Calendars") { choosing = true }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Last week", systemImage: "chevron.left") { calendar.move(weeks: -1) }
                        Spacer()
                        Button("Today") { calendar.pick(.now) }
                        Spacer()
                        Button("Next week", systemImage: "chevron.right") { calendar.move(weeks: 1) }
                    }
                }
            }
            .task(id: calendar.week) { await model.followCalendar() }
        }
        // It opens on today, wherever it was left.
        .onAppear { calendar.pick(.now) }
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
                            .background(today ? Color.accentColor : Color.primary.opacity(picked ? 0.12 : 0), in: .circle)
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
