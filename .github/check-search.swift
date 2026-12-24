// Does the apps' own search, for when there's no connection, find what the server's does? Run from the repo's folder:
// swiftc -parse-as-library ios/Tern/MailQuery.swift .github/check-search.swift -o /tmp/check-search && TZ=UTC /tmp/check-search
import Foundation

struct Shared: Decodable {
    struct Label: Decodable { let id, name: String }
    struct File: Decodable { let name: String; let inline: Bool? }
    struct Email: Decodable { let from, to, subject, body: String; let cc, bcc: String?; let date: Date; let files: [File]? }
    struct Thread: Decodable { let id: String; let labels: [String]; let snoozed: Bool?; let emails: [Email] }
    struct Case: Decodable { let query: String; let finds: [String]; let unsupported: [String]? }
    let now: Date
    let labels: [Label]
    let threads: [Thread]
    let cases: [Case]
}

@main
struct CheckSearch {
    static func main() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let shared = try decoder.decode(Shared.self, from: Data(contentsOf: URL(fileURLWithPath: "test/search-cases.json")))
        let names = Dictionary(uniqueKeysWithValues: shared.labels.map { ($0.id, $0.name) })
        let threads = shared.threads.map { thread in
            (thread.id, MailQuery.Thread(
                text: thread.emails.map { "\($0.subject)\n\($0.from)\n\($0.to)\n\($0.body)" }.joined(separator: "\n").lowercased(),
                emails: thread.emails.map { email in
                    MailQuery.Email(from: email.from.lowercased(), to: email.to.lowercased(), cc: (email.cc ?? "").lowercased(), bcc: (email.bcc ?? "").lowercased(),
                                    subject: email.subject.lowercased(), files: (email.files ?? []).filter { $0.inline != true }.map { $0.name.lowercased() },
                                    date: email.date, isMine: email.from.contains("you@example.com"))
                },
                unread: thread.labels.contains("UNREAD"), starred: thread.labels.contains("STARRED"), inInbox: thread.labels.contains("INBOX"),
                snoozed: thread.snoozed ?? false, labels: Set(thread.labels)
            ))
        }
        var wrong = 0
        for test in shared.cases {
            let query = MailQuery(test.query)
            let found = threads.filter { query.matches($0.1, labelNames: names, now: shared.now) }.map(\.0).sorted()
            guard found != test.finds.sorted() || query.unsupported != test.unsupported ?? [] else { continue }
            wrong += 1
            print("\(test.query): found \(found), not \(test.finds.sorted()). Only for Gmail: \(query.unsupported)")
        }
        let ready = MailQuery.ready("wool from: -to:  subject:\"weekly plan\" re:")
        if ready != "wool subject:\"weekly plan\" re:" {
            wrong += 1
            print("Got ready as \(ready)")
        }
        print("\(shared.cases.count) searches, \(wrong) wrong")
        if wrong > 0 { exit(1) }
    }
}
