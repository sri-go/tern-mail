import SwiftUI

/// The middle column on the calendar: a month to jump around in, and under it the event you've
/// picked, or the day's events.
struct MacCalendarSide: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let calendar = model.calendar
        VStack(spacing: 0) {
            DatePicker("Day", selection: Binding(get: { calendar.day }, set: { new in ui.leaveWriting(); withAnimation(Motion.move) { calendar.pick(new) } }), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding(.vertical, 14)
            Divider()
            ScrollView {
                Group {
                    if let event = calendar.selectedEvent {
                        EventDetail(event: event)
                            .overlay(alignment: .topTrailing) {
                                Button("Close", systemImage: "xmark") { calendar.selected = nil }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Close (Esc)")
                            }
                    } else if calendar.ready {
                        dayList
                    }
                }
                .padding(16)
            }
            // Only the week slides; this swaps with it at once.
            .transaction(value: calendar.day) { $0.animation = nil }
        }
    }

    private var dayList: some View {
        let calendar = model.calendar
        let events = calendar.events(on: calendar.day)
        return VStack(alignment: .leading, spacing: 14) {
            Text(calendar.day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.headline)
            if events.isEmpty {
                Text("Nothing planned")
                    .foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                Button { calendar.selected = event.id } label: { EventRow(event: event) }
                    .buttonStyle(PressStyle(shrinks: false))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The week as seven columns of hours, with all-day events above them.
struct MacCalendarPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool
    /// How wide the seven days are, which is how far a week slides.
    @State private var span: CGFloat = 0

    private static let hour: CGFloat = 48
    private static let gutter: CGFloat = 56

    var body: some View {
        let calendar = model.calendar
        VStack(spacing: 0) {
            // The week stays up, empty, for the moment another one takes to load.
            if calendar.status == .connected { header }
            if calendar.ready || (calendar.status == .connected && calendar.problem == nil) {
                dayNames
                banners
                Divider()
                grid
            } else {
                CalendarSetup()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            switch press.key {
            case .leftArrow: calendar.move(weeks: -1)
            case .rightArrow: calendar.move(weeks: 1)
            case .escape: calendar.selected = nil
            case "t": calendar.pick(.now)
            case "c": ui.write(model: model)
            default: return .ignored
            }
            return .handled
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            focused = true
        }
        .task(id: calendar.week) { await model.followCalendar() }
    }

    private var header: some View {
        let calendar = model.calendar
        return HStack(spacing: 8) {
            Text(calendar.weekTitle)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .contentTransition(.opacity)
            Spacer()
            CalendarNotice()
            Button("Last week", systemImage: "chevron.left") { withAnimation(Motion.move) { calendar.move(weeks: -1) } }
                .labelStyle(.iconOnly)
                .help("Last week (←)")
            Button("Today") { withAnimation(Motion.move) { calendar.pick(.now) } }
                .help("Today (T)")
            Button("Next week", systemImage: "chevron.right") { withAnimation(Motion.move) { calendar.move(weeks: 1) } }
                .labelStyle(.iconOnly)
                .help("Next week (→)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Seven columns that slide sideways to the next week or the last one, clear of the hours beside
    /// them. The arrow keys don't animate, so there a week changes at once.
    private func week<Column: View>(@ViewBuilder _ column: @escaping (Date) -> Column) -> some View {
        let calendar = model.calendar
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: Self.gutter, height: 1)
            ZStack(alignment: .top) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(calendar.days, id: \.self) { column($0) }
                }
                .id(calendar.week)
                .transition(WeekSlide(calendar: calendar, distance: span))
            }
            .frame(maxWidth: .infinity)
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { span = $0 }
        }
    }

    private var dayNames: some View {
        let calendar = model.calendar
        return week { day in
            let today = Calendar.current.isDateInToday(day)
            Button { calendar.pick(day) } label: {
                HStack(spacing: 5) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .foregroundStyle(.secondary)
                    Text(day.formatted(.dateTime.day()))
                        .fontWeight(.semibold)
                        .foregroundStyle(today ? Color.white : .primary)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(today ? Color.accentColor : .clear, in: .circle)
                }
                .font(.callout)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(shrinks: false))
        }
    }

    private var banners: some View {
        let calendar = model.calendar
        return week { day in
            VStack(spacing: 2) {
                ForEach(calendar.events(on: day).filter(\.isBanner)) { event in
                    MacEventBlock(event: event, height: 20)
                        .frame(height: 20)
                }
            }
            .padding(.horizontal, 1)
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 4)
    }

    private var grid: some View {
        ScrollViewReader { scroller in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Rectangle()
                                .fill(Color(nsColor: .separatorColor))
                                .frame(height: 0.5)
                                .padding(.leading, Self.gutter)
                                .overlay(alignment: .leading) {
                                    if hour > 0 {
                                        Text(label(hour))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                            .frame(width: Self.gutter - 8, alignment: .trailing)
                                    }
                                }
                                .frame(height: Self.hour, alignment: .top)
                                .id(hour)
                        }
                    }
                    week { column($0) }
                        .frame(height: Self.hour * 24)
                }
            }
            // A scroll bar would make the hours narrower than the day names above them.
            .scrollIndicators(.never)
            // Just above the hour, so its label shows whole.
            .onAppear { scroller.scrollTo(8, anchor: UnitPoint(x: 0, y: 0.02)) }
        }
    }

    private func column(_ day: Date) -> some View {
        let calendar = model.calendar
        let events = PlacedEvent.place(calendar.events(on: day).filter { !$0.isBanner }, on: day)
        return GeometryReader { area in
            ForEach(events) { placed in
                let width = area.size.width / CGFloat(placed.lanes)
                let height = CGFloat(placed.bottom - placed.top) * Self.hour
                MacEventBlock(event: placed.event, height: height)
                    .frame(width: max(width - 2, 0), height: max(height - 1, 0))
                    .offset(x: width * CGFloat(placed.lane) + 1, y: CGFloat(placed.top) * Self.hour + 0.5)
            }
            if Calendar.current.isDateInToday(day) {
                TimelineView(.everyMinute) { context in
                    let clock = Calendar.current.dateComponents([.hour, .minute], from: context.date)
                    Rectangle()
                        .fill(.red)
                        .frame(height: 1.5)
                        .offset(y: (CGFloat(clock.hour ?? 0) + CGFloat(clock.minute ?? 0) / 60) * Self.hour)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 0.5)
        }
    }

    private func label(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour)) ?? .now
        return date.formatted(.dateTime.hour())
    }
}

/// Brings a week in from the side you're heading to, as the last one leaves on the other.
private struct WeekSlide: Transition {
    let calendar: CalendarStore
    let distance: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        // Read here, not passed in: the week that's leaving was drawn before anyone knew which way.
        content.offset(x: distance * phase.value * (calendar.movedBack ? 1 : -1))
    }
}

/// An event in the week: tinted with its calendar's color, outlined until you've answered it, and
/// faded once you've declined.
private struct MacEventBlock: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent
    let height: CGFloat

    /// How many lines fit. The last one is the time, when there's more than one.
    private var lines: Int { max(1, Int((height - 5) / 14)) }

    var body: some View {
        let picked = model.calendar.selected == event.id
        Button { model.calendar.selected = event.id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .fontWeight(.medium)
                    .strikethrough(event.declined)
                    .lineLimit(max(1, lines - 1))
                if lines > 1 {
                    Text(event.from.formatted(date: .omitted, time: .shortened))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .padding(.leading, 8)
            .padding(.trailing, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: lines > 1 ? .topLeading : .leading)
            .background(event.tint.opacity(event.unanswered ? 0 : picked ? 0.45 : 0.22))
            .overlay(alignment: .leading) { Rectangle().fill(event.tint).frame(width: 3) }
            // Behind the tint, so the hour lines and any event under it don't show through.
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                if picked || event.unanswered {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(event.tint, lineWidth: picked ? 1.5 : 0.75)
                }
            }
            .opacity(event.declined ? 0.5 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .help("\(event.title)\n\(event.time)")
    }
}
