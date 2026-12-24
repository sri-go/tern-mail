import SwiftUI

/// The middle column on the calendar: a month to jump around in, and under it the event you've
/// picked, the one you're planning, or what's coming up.
struct MacCalendarSide: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = model.calendar
        VStack(spacing: 0) {
            MacMonth()
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)
            Divider()
                .padding(.horizontal, 16)
            ScrollView {
                if let event = calendar.selectedEvent {
                    EventDetail(event: event)
                        .overlay(alignment: .topTrailing) {
                            Button("Close", systemImage: "xmark") { calendar.selected = nil }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Close (Esc)")
                        }
                        .padding(20)
                } else if let draft = calendar.draft {
                    MacNewEvent(planned: draft)
                        .id(draft.id)
                        .padding(20)
                } else if calendar.ready {
                    comingUp
                }
            }
            // Only the week slides; this swaps with it at once.
            .transaction(value: calendar.day) { $0.animation = nil }
        }
        .task(id: calendar.month) { await model.fillCalendarMonth() }
    }

    private var comingUp: some View {
        let calendar = model.calendar
        return TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 18) {
                ForEach(calendar.comingUp) { agenda in
                    VStack(alignment: .leading, spacing: 2) {
                        DayTitle(day: agenda.day)
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                        if agenda.events.isEmpty {
                            Text("Nothing planned")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                        }
                        ForEach(agenda.events) { event in
                            Button { calendar.selected = event.id } label: {
                                EventRow(event: event, now: context.date)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(HoverRowStyle())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        }
    }
}

/// The form for a new event, beside the week that shows where it would go.
private struct MacNewEvent: View {
    @Environment(AppModel.self) private var model
    /// As it was when this opened. What you change is in the store.
    let planned: EventDraft
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var focus: Field?

    private enum Field { case title, location, notes }

    var body: some View {
        let calendar = model.calendar
        let draft = calendar.editing(planned)
        VStack(alignment: .leading, spacing: 16) {
            TextField("Title", text: draft.title, axis: .vertical)
                .font(.title2.weight(.semibold))
                .focused($focus, equals: .title)
                .onSubmit { add(draft.wrappedValue) }
                .padding(.trailing, 24)
            details(draft)
            Label {
                TextField("Location", text: draft.location)
                    .focused($focus, equals: .location)
                    .onSubmit { add(draft.wrappedValue) }
            } icon: {
                Image(systemName: "mappin.and.ellipse").foregroundStyle(.secondary)
            }
            Label {
                TextField("Notes", text: draft.notes, axis: .vertical)
                    .lineLimit(1...12)
                    .focused($focus, equals: .notes)
            } icon: {
                Image(systemName: "text.alignleft").foregroundStyle(.secondary)
            }
            if calendar.canAnswer {
                Button { add(draft.wrappedValue) } label: { BusyLabel(title: "Add Event", busy: busy) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.wrappedValue.isReady)
                    .help("Add it to your calendar (Return)")
            } else {
                AllowAdding()
            }
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .textFieldStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button("Discard", systemImage: "xmark") { calendar.draft = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Discard this event")
        }
        .disabled(busy)
        // Esc drops one with nothing typed in it, and otherwise only leaves the field.
        .onExitCommand { if draft.wrappedValue.isBlank { calendar.draft = nil } else { focus = nil } }
        .onAppear { focus = .title }
        .onChange(of: calendar.plans) { focus = .title }
    }

    private func details(_ draft: Binding<EventDraft>) -> some View {
        let parts: DatePickerComponents = draft.wrappedValue.allDay ? .date : [.date, .hourAndMinute]
        let own = model.calendar.own
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            row("All day") {
                Toggle("All day", isOn: draft.allDay)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            row("Starts") { DatePicker("Starts", selection: draft.start, displayedComponents: parts) }
            row("Ends") { DatePicker("Ends", selection: draft.end, in: draft.wrappedValue.start..., displayedComponents: parts) }
            if own.count > 1 {
                row("Calendar") {
                    HStack(spacing: 6) {
                        Circle().fill(draft.wrappedValue.event.tint).frame(width: 8, height: 8)
                        Picker("Calendar", selection: draft.calendar) {
                            ForEach(own) { Text($0.name).tag($0) }
                        }
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            control().labelsHidden()
        }
    }

    private func add(_ draft: EventDraft) {
        guard !busy, draft.isReady, model.calendar.canAnswer else { return }
        busy = true
        problem = nil
        Task {
            problem = await model.addEvent(draft)
            busy = false
        }
    }
}

/// A row that lights up under the pointer.
private struct HoverRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.1 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }
    }
}

/// A month as wide as the column, with the week on screen marked and a dot on each day that has
/// something. Its arrows leaf through months without moving the week.
private struct MacMonth: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let calendar = model.calendar
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(calendar.month.formatted(.dateTime.month(.wide)))
                    .fontWeight(.semibold)
                Text(calendar.month.formatted(.dateTime.year()))
                    .foregroundStyle(.secondary)
                Spacer()
                arrow("Last month", "chevron.left", -1)
                arrow("Next month", "chevron.right", 1)
            }
            .padding(.leading, 10)
            .padding(.bottom, 6)
            HStack(spacing: 0) {
                ForEach(CalendarStore.days(of: calendar.week), id: \.self) { day in
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .frame(maxWidth: .infinity)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            ForEach(calendar.monthWeeks, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(CalendarStore.days(of: week), id: \.self) { cell($0) }
                }
                .background(Color.primary.opacity(week == calendar.week ? 0.06 : 0), in: .rect(cornerRadius: 8))
            }
        }
    }

    private func arrow(_ title: String, _ icon: String, _ step: Int) -> some View {
        Button { model.calendar.leaf(months: step) } label: {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .help(title)
        .accessibilityLabel(title)
    }

    private func cell(_ day: Date) -> some View {
        let calendar = model.calendar
        let today = Calendar.current.isDateInToday(day)
        let picked = day == calendar.day
        let inMonth = Calendar.current.isDate(day, equalTo: calendar.month, toGranularity: .month)
        let busy = calendar.isBusy(day)
        return Button {
            ui.leaveWriting()
            withAnimation(Motion.move) { calendar.pick(day) }
        } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.callout)
                .fontWeight(today || picked ? .semibold : .regular)
                .monospacedDigit()
                .foregroundStyle(today ? AnyShapeStyle(scheme == .dark ? Color.black : .white) : inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(width: 24, height: 24)
                .background(today ? Color.accentColor : Color.primary.opacity(picked ? 0.14 : 0), in: .circle)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .overlay(alignment: .bottom) {
                    if busy, !today {
                        Circle()
                            .fill(.secondary)
                            .frame(width: 3, height: 3)
                            .padding(.bottom, 2)
                            .opacity(inMonth ? 1 : 0.5)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(busy ? "Has events" : "")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// The week as seven columns of hours, with all-day events above them.
struct MacCalendarPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool
    /// How wide the seven days are, which is how far a week slides.
    @State private var span: CGFloat = 0
    @State private var choosing = debugStartScreen() == "calendars"

    private static let hour: CGFloat = 52
    private static let gutter: CGFloat = 56
    private static let banner: CGFloat = 22

    var body: some View {
        let calendar = model.calendar
        VStack(spacing: 0) {
            // The week stays up, empty, for the moment another one takes to load.
            if calendar.hasCalendar { header }
            if calendar.ready || (calendar.hasCalendar && calendar.problem == nil) {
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
            case "n" where calendar.canAdd: calendar.plan()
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
        // Its form had the keyboard.
        .onChange(of: calendar.draft == nil) { if calendar.draft == nil { focused = true } }
        // Given a date in another week, it takes you there.
        .onChange(of: calendar.draft?.start) {
            guard let start = calendar.draft?.start, CalendarStore.week(of: start) != calendar.week else { return }
            withAnimation(Motion.move) { calendar.pick(start) }
        }
    }

    private var header: some View {
        let calendar = model.calendar
        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Text(calendar.monthTitle.month)
                    .fontWeight(.semibold)
                Text(calendar.monthTitle.year)
                    .foregroundStyle(.secondary)
            }
            .font(.title2)
            .lineLimit(1)
            .contentTransition(.opacity)
            Spacer()
            CalendarNotice()
            if calendar.canAdd {
                Button("New event", systemImage: "plus") { calendar.plan() }
                    .labelStyle(.iconOnly)
                    .help("New event (N), or double-click a time")
            }
            Button("Calendars") { choosing.toggle() }
                .help("Choose which calendars show")
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    CalendarChoices()
                        .frame(width: 340, height: 420)
                }
            ControlGroup {
                Button("Last week", systemImage: "chevron.left") { withAnimation(Motion.move) { calendar.move(weeks: -1) } }
                    .labelStyle(.iconOnly)
                    .help("Last week (←)")
                Button("Today") { withAnimation(Motion.move) { calendar.pick(.now) } }
                    .help("Today (T)")
                Button("Next week", systemImage: "chevron.right") { withAnimation(Motion.move) { calendar.move(weeks: 1) } }
                    .labelStyle(.iconOnly)
                    .help("Next week (→)")
            }
            .fixedSize()
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    /// Seven columns that slide sideways to the next week or the last one, clear of the hours beside
    /// them. The arrow keys don't animate, so there a week changes at once.
    private func week<Column: View>(@ViewBuilder _ column: @escaping (Date) -> Column) -> some View {
        let calendar = model.calendar
        return sliding {
            HStack(alignment: .top, spacing: 0) {
                ForEach(calendar.days, id: \.self) { column($0) }
            }
        }
    }

    private func sliding<Week: View>(@ViewBuilder _ content: () -> Week) -> some View {
        let calendar = model.calendar
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: Self.gutter, height: 1)
            ZStack(alignment: .top) {
                content()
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
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(day.formatted(.dateTime.day()))
                        .font(.title3.weight(today ? .bold : .medium))
                        .foregroundStyle(today ? AnyShapeStyle(Color.accentColor) : Calendar.current.isDateInWeekend(day) ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.callout)
                        .foregroundStyle(today ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(shrinks: false))
        }
    }

    private var banners: some View {
        let calendar = model.calendar
        let days = calendar.days
        var seen: Set<String> = []
        let events = days.flatMap { calendar.eventsAndDraft(on: $0) }.filter { $0.isBanner && seen.insert($0.id).inserted }
        let placed = PlacedBanner.place(events, on: days)
        let rows = (placed.map(\.row).max() ?? -1) + 1
        return sliding {
            GeometryReader { area in
                let day = area.size.width / 7
                ForEach(placed) { banner in
                    MacEventBlock(event: banner.event, height: Self.banner, fromBefore: banner.fromBefore, goesOn: banner.goesOn)
                        .frame(width: max(day * CGFloat(banner.last - banner.first + 1) - 5, 0), height: Self.banner)
                        .offset(x: day * CGFloat(banner.first) + 2, y: CGFloat(banner.row) * (Self.banner + 3))
                }
            }
            .frame(height: CGFloat(rows) * (Self.banner + 3))
        }
        .padding(.top, 2)
        .padding(.bottom, 5)
    }

    private var grid: some View {
        ScrollViewReader { scroller in
            ScrollView {
                TimelineView(.everyMinute) { context in
                    ZStack(alignment: .topLeading) {
                        hours(context.date)
                        week { column($0, now: context.date) }
                            .frame(height: Self.hour * 24)
                    }
                }
            }
            // A scroll bar would make the hours narrower than the day names above them.
            .scrollIndicators(.never)
            // Just above the hour, so its label shows whole.
            .onAppear { scroller.scrollTo(8, anchor: UnitPoint(x: 0, y: 0.02)) }
        }
    }

    /// The hour lines and their labels, with the time now among them while today is on screen.
    private func hours(_ now: Date) -> some View {
        let clock = model.calendar.days.contains { Calendar.current.isDate($0, inSameDayAs: now) } ? Self.clock(now) : nil
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 1)
                        .padding(.leading, Self.gutter)
                        .overlay(alignment: .leading) {
                            // Left out where the time now would cover it.
                            if hour > 0, abs((clock ?? -1) - CGFloat(hour)) > 0.25 {
                                gutterLabel(label(hour))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(height: Self.hour, alignment: .top)
                        .id(hour)
                }
            }
            if let clock {
                Rectangle()
                    .fill(Color.red.opacity(0.25))
                    .frame(height: 1)
                    .padding(.leading, Self.gutter)
                    .overlay(alignment: .leading) {
                        gutterLabel(now.clock)
                            .fontWeight(.semibold)
                            .foregroundStyle(.red)
                    }
                    .offset(y: clock * Self.hour)
            }
        }
    }

    private func gutterLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .fixedSize()
            .frame(width: Self.gutter - 8, alignment: .trailing)
    }

    private func column(_ day: Date, now: Date) -> some View {
        let calendar = model.calendar
        let events = PlacedEvent.place(calendar.eventsAndDraft(on: day).filter { !$0.isBanner }, on: day)
        let today = Calendar.current.isDate(day, inSameDayAs: now)
        return GeometryReader { area in
            ForEach(events) { placed in
                let width = (area.size.width - 4) / CGFloat(placed.lanes)
                let height = CGFloat(placed.bottom - placed.top) * Self.hour
                MacEventBlock(event: placed.event, height: height, over: placed.event.to <= now)
                    .frame(width: max(width - 2, 0), height: max(height - 2, 0))
                    .offset(x: width * CGFloat(placed.lane) + 2, y: CGFloat(placed.top) * Self.hour + 1.5)
            }
            if today {
                Rectangle()
                    .fill(.red)
                    .frame(height: 2)
                    .overlay(alignment: .leading) {
                        Circle().fill(.red).frame(width: 8, height: 8).offset(x: -4)
                    }
                    .offset(y: Self.clock(now) * Self.hour - 0.5)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .onTapGesture(count: 2) { calendar.plan(at: Self.time(on: day, at: $0.y)) }
        .background(today ? Color.accentColor.opacity(0.05) : .clear)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.06)).frame(width: 1)
        }
    }

    /// Hours into the day, by the clock.
    private static func clock(_ date: Date) -> CGFloat {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: date)
        return CGFloat(clock.hour ?? 0) + CGFloat(clock.minute ?? 0) / 60
    }

    /// The half hour that's this far down a day.
    private static func time(on day: Date, at y: CGFloat) -> Date? {
        let halves = min(max(Int(y / hour * 2), 0), 47)
        return Calendar.current.date(bySettingHour: halves / 2, minute: halves % 2 * 30, second: 0, of: day)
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

/// An event in the week: tinted with its calendar's color, with a dashed outline until you've
/// answered it, and faded once it's over or you've declined.
private struct MacEventBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let event: CalendarEvent
    let height: CGFloat
    var over = false
    /// For a bar that began before this week, or goes on after it: that end is cut off square.
    var fromBefore = false
    var goesOn = false

    /// How many lines fit. The last one is the time, when there's more than one.
    private var lines: Int { max(1, Int((height - 7) / 14)) }

    var body: some View {
        let picked = model.calendar.selected == event.id
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: fromBefore ? 0 : 5, bottomLeadingRadius: fromBefore ? 0 : 5,
            bottomTrailingRadius: goesOn ? 0 : 5, topTrailingRadius: goesOn ? 0 : 5
        )
        Button { model.calendar.selected = event.id } label: {
            words
                .font(.subheadline)
                .foregroundStyle(event.tint.mix(with: scheme == .dark ? .white : .black, by: scheme == .dark ? 0.7 : 0.45))
                .padding(.leading, 11)
                .padding(.trailing, 4)
                .padding(.vertical, lines > 1 ? 3 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: lines > 1 ? .topLeading : .leading)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(event.tint)
                        .frame(width: 3)
                        .padding(.vertical, 4)
                        .padding(.leading, 4)
                }
                .background(event.tint.opacity(event.unanswered ? 0 : picked ? 0.5 : scheme == .dark ? 0.32 : 0.22))
                .opacity(event.declined || over ? 0.5 : 1)
                // Behind the tint, so the hour lines and any event under it don't show through.
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(shape)
                .overlay {
                    if picked {
                        shape.strokeBorder(event.tint, lineWidth: 1.5)
                    } else if event.unanswered {
                        shape.strokeBorder(event.tint.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .help("\(event.title)\n\(event.time)")
        .accessibilityLabel("\(event.title), \(event.when)")
    }

    @ViewBuilder
    private var words: some View {
        let title = Text(event.title)
            .fontWeight(.medium)
            .strikethrough(event.declined)
        if lines > 1 {
            VStack(alignment: .leading, spacing: 1) {
                title.lineLimit(lines - 1)
                ViewThatFits(in: .horizontal) {
                    Text("\(event.from.clock) – \(event.to.clock)")
                    Text(event.from.clock)
                    // Too narrow for even that, beside another event.
                    Color.clear.frame(width: 0, height: 0)
                }
                .lineLimit(1)
                .opacity(0.75)
            }
        } else if event.isBanner {
            title.lineLimit(1)
        } else {
            // The time goes beside the title, if there's room for all of both.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    title
                    Text(event.from.clock).opacity(0.75)
                }
                title
            }
            .lineLimit(1)
        }
    }

}

private extension Date {
    /// "2:30", without AM or PM, which the hours beside the week already say. Leaving those out of
    /// the system's own format gives "02:30".
    var clock: String {
        guard [.oneToTwelve, .zeroToEleven].contains(Locale.current.hourCycle) else { return formatted(.dateTime.hour().minute()) }
        let time = Calendar.current.dateComponents([.hour, .minute], from: self)
        let hour = (time.hour ?? 0) % 12
        return "\(hour == 0 ? 12 : hour):\(String(format: "%02d", time.minute ?? 0))"
    }
}
