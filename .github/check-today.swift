// Does Today put events, free time and mail in the right order? Run from the repo's folder:
// swiftc -parse-as-library ios/Tern/DayRoute.swift ios/Tern/PlainText.swift .github/check-today.swift -o /tmp/check-today && /tmp/check-today
import Foundation

@main
struct CheckToday {
    static func main() {
        var wrong = 0
        func check<T: Equatable>(_ what: String, _ got: T, _ wanted: T) {
            guard got != wanted else { return }
            wrong += 1
            print("\(what)\n  got    \(got)\n  wanted \(wanted)")
        }
        /// A time that day, in minutes past midnight.
        func at(_ hour: Int, _ minute: Int = 0) -> Date { Date(timeIntervalSince1970: Double(hour * 60 + minute) * 60) }
        func event(_ id: String, _ start: Date, _ end: Date) -> DayRoute.Event { .init(id: id, start: start, end: end) }

        let call = event("call", at(11), at(11, 30)), review = event("review", at(14), at(15)), dentist = event("dentist", at(14, 30), at(15, 30))
        let mail = ["a", "b", "c"]

        check("Two fit in 25 minutes, and the third waits for the next free time",
              DayRoute(events: [review, call], mail: mail, now: at(10, 35)).stops,
              [.free(from: at(10, 35), until: at(11)), .mail("a"), .mail("b"), .event("call", now: false),
               .free(from: at(11, 30), until: at(14)), .mail("c"), .event("review", now: false)])
        check("Free time without mail shows only for now, and events that overlap leave none",
              DayRoute(events: [call, review, dentist], mail: [], now: at(10, 35)).stops,
              [.free(from: at(10, 35), until: at(11)), .event("call", now: false), .event("review", now: false), .event("dentist", now: false)])
        check("During an event it comes first, and what's over is gone",
              DayRoute(events: [event("standup", at(9), at(10)), call, review], mail: ["a"], now: at(11, 5)).stops,
              [.event("call", now: true), .free(from: at(11, 30), until: at(14)), .mail("a"), .event("review", now: false)])
        check("Too little time for an email leaves it for later",
              DayRoute(events: [call], mail: ["a"], now: at(10, 55)).stops,
              [.free(from: at(10, 55), until: at(11)), .event("call", now: false), .free(from: at(11, 30), until: nil), .mail("a")])
        let many = (1...9).map(String.init)
        check("A free day lists six and counts the rest",
              DayRoute(events: [], mail: many, now: at(9)).stops,
              [.free(from: at(9), until: nil), .mail("1"), .mail("2"), .mail("3"), .mail("4"), .mail("5"), .mail("6"), .more(3)])
        check("The one being answered is always listed",
              DayRoute(events: [], mail: many, keeping: "9", now: at(9)).stops.suffix(2).map(\.id), ["mail 9", "more"])
        check("Nothing at all", DayRoute(events: [], mail: [], now: at(9)).stops, [.free(from: at(9), until: nil)])

        check("A package comes before what starts after it, and a late one or one without a time comes last",
              DayRoute(events: [review, call], mail: ["a"],
                       packages: [.init(id: "any", by: nil), .init(id: "late", by: at(9)), .init(id: "evening", by: at(18)), .init(id: "noon", by: at(12))], now: at(10, 35)).stops,
              [.free(from: at(10, 35), until: at(11)), .mail("a"), .event("call", now: false), .package("noon"), .event("review", now: false),
               .package("evening"), .package("any"), .package("late")])
        check("The end of its hours", DayRoute.end(of: "2:15 PM – 6:15 PM", now: at(9)), at(18, 15))
        check("Only an end", DayRoute.end(of: "9 PM", now: at(9)), at(21))
        check("Noon", DayRoute.end(of: "12 PM", now: at(9)), at(12))
        check("Not a time", DayRoute.end(of: "evening", now: at(9)), nil)

        check("Minutes", DayRoute.length(from: at(10, 35), to: at(11)), "25 min")
        check("Hours", DayRoute.length(from: at(9), to: at(11)), "2 hr")
        check("Both", DayRoute.length(from: at(11, 30), to: at(14)), "2 hr 30 min")

        check("The email it answers is left out",
              PlainText.withoutHistory("Monday works.\r\n\r\nOn Tue, Dec 22, 2026 at 9:14 AM Dan <dan@example.org>\r\nwrote:\r\n> Can you do Monday?\r\n"), "Monday works.")
        check("Answers between the lines keep them",
              PlainText.withoutHistory("On Tue, Dec 22, 2026 Dan wrote:\n> Monday?\nYes\n> Or Tuesday?\nNo"), "On Tue, Dec 22, 2026 Dan wrote:\n> Monday?\nYes\n> Or Tuesday?\nNo")
        check("One with nothing quoted stays as it is", PlainText.withoutHistory("  From here on it's easy.\nBye "), "From here on it's easy.\nBye")

        print(wrong == 0 ? "Today is in the right order." : "\(wrong) wrong")
        exit(wrong == 0 ? 0 : 1)
    }
}
