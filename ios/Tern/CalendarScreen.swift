import SwiftUI

/// The iPhone's calendar: one week as a list of days, with the week's arrows along the bottom.
struct CalendarScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let calendar = model.calendar
        NavigationStack {
            Group {
                if calendar.ready { week } else { CalendarSetup() }
            }
            .navigationTitle(calendar.ready ? calendar.weekTitle : "Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: CalendarEvent.self) { event in
                ScrollView { EventDetail(event: event).padding(20) }
                    .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if calendar.status == .connected {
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
                ForEach(calendar.days, id: \.self) { day in
                    let events = calendar.events(on: day)
                    Section {
                        ForEach(events) { event in
                            NavigationLink(value: event) { EventRow(event: event) }
                        }
                        if events.isEmpty {
                            Text("Nothing planned")
                                .foregroundStyle(.tertiary)
                        }
                    } header: {
                        Text(title(day))
                            .foregroundStyle(Calendar.current.isDateInToday(day) ? Color.accentColor : .secondary)
                    }
                    .id(day)
                }
            }
            .listStyle(.plain)
            .refreshable { await model.refreshCalendar() }
            .onAppear { scroller.scrollTo(calendar.day, anchor: .top) }
            .onChange(of: calendar.day) { scroller.scrollTo(calendar.day, anchor: .top) }
        }
    }

    private func title(_ day: Date) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        return Calendar.current.isDateInToday(day) ? "Today, \(date)" : date
    }
}
