import Foundation

enum Fmt {
    /// A list time: the clock today, the weekday this week, else the date.
    static func short(_ ms: Double, now: Date = .now) -> String {
        let d = ms.serverDate
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if let days = cal.dateComponents([.day], from: d, to: now).day, days < 6 { return d.formatted(.dateTime.weekday(.abbreviated)) }
        if cal.isDate(d, equalTo: now, toGranularity: .year) { return d.formatted(.dateTime.month(.abbreviated).day()) }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    static func long(_ ms: Double) -> String {
        ms.serverDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    static func relative(_ ms: Double) -> String {
        RelativeDateTimeFormatter().localizedString(for: ms.serverDate, relativeTo: .now)
    }
}

struct SnoozeOption: Identifiable {
    let id: String
    let label: String
    let date: Date
}

enum Snooze {
    /// The same choices as the web app, in the phone's time zone.
    static func options(now: Date = .now) -> [SnoozeOption] {
        let cal = Calendar.current
        func at(_ daysAhead: Int, _ hour: Int) -> Date {
            let day = cal.date(byAdding: .day, value: daysAhead, to: cal.startOfDay(for: now)) ?? now
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        var out: [SnoozeOption] = []
        let hour = cal.component(.hour, from: now)
        if hour < 17 { out.append(SnoozeOption(id: "later", label: "Later today", date: at(0, max(hour + 3, 13)))) }
        out.append(SnoozeOption(id: "tomorrow", label: "Tomorrow morning", date: at(1, 8)))
        let weekday = cal.component(.weekday, from: now) // 1 is Sunday, 7 is Saturday
        var toSaturday = (7 - weekday + 7) % 7
        if toSaturday == 0 { toSaturday = 7 }
        var toMonday = (2 - weekday + 7) % 7
        if toMonday == 0 { toMonday = 7 }
        out.append(SnoozeOption(id: "weekend", label: "This weekend", date: at(toSaturday, 9)))
        out.append(SnoozeOption(id: "week", label: "Next week", date: at(toMonday, 8)))
        return out
    }
}
