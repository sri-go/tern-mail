import SwiftUI

// What the sorter files mail under, and putting it right. Changing an email's category here also teaches
// the sorter, which then sorts later mail like it from that sender the same way.

nonisolated enum SortCategory: String, Codable, CaseIterable, Identifiable {
    case needsReply = "needs_reply"
    case travel, receipts, newsletters, notifications, promos
    /// In none of them.
    case other

    var id: Self { self }

    /// The same as its label in Gmail.
    var name: String {
        switch self {
        case .needsReply: "Needs reply"
        case .travel: "Travel"
        case .receipts: "Receipts"
        case .newsletters: "Newsletters"
        case .notifications: "Notifications"
        case .promos: "Promos"
        case .other: "None"
        }
    }
}

extension SortCategory {
    var icon: String { self == .other ? "circle.slash" : MailLabel.icon(for: name) }
}

/// An email you sorted by hand, which the sorter goes by for later mail like it.
nonisolated struct SortLesson: Codable, Identifiable, Equatable {
    var threadId: String
    var category: SortCategory
    var fromName: String
    var fromEmail: String
    var subject: String

    var id: String { threadId }
}

extension AppModel {
    /// What a thread is filed under. One that needs a reply can have a second label, which then waits its turn.
    func category(of thread: ThreadSummary) -> SortCategory {
        let filed = thread.labels.compactMap { categories[$0] }
        return SortCategory.allCases.first(where: filed.contains) ?? .other
    }

    /// The label to show on an email's row. Not Needs reply, which its red mark says, nor the one whose mail this list is.
    func tag(on thread: ThreadSummary) -> SortCategory? {
        let filed = category(of: thread)
        guard filed != .needsReply, filed != .other else { return nil }
        let here = splitsOn ? splits.first { $0.id == activeSplit }?.labels ?? [] : [mailbox.replacing("label:", with: "")]
        return here.count == 1 && categories[here[0]] == filed ? nil : filed
    }

    /// The one they're all filed under, if there is one.
    func category(of threads: [ThreadSummary]) -> SortCategory? {
        let filed = Set(threads.map { category(of: $0) })
        return filed.count == 1 ? filed.first : nil
    }

    func filing(under category: SortCategory) -> ThreadAction {
        .categorize(category, add: categories.first { $0.value == category }?.key, remove: categories.filter { $0.value != category }.map(\.key))
    }

    /// Has the sorter forget one thing you taught it.
    func forget(_ lesson: SortLesson) async {
        guard let updated = await guarded({ try await api.forgetLesson(lesson.threadId) }) else {
            // Signed out says so itself.
            if signedIn { showProblem("Couldn't remove that. Try again.") }
            return
        }
        withAnimation(Motion.move) { sorter = updated }
    }
}

/// The categories, for a menu, with a checkmark on the one the emails are in.
struct CategoryChoices: View {
    @Environment(AppModel.self) private var model
    let current: SortCategory?
    let choose: (ThreadAction) -> Void

    var body: some View {
        Section("Sort Mail Like This As") {
            ForEach(SortCategory.allCases) { category in
                Toggle(isOn: Binding(
                    get: { category == current },
                    set: { _ in if category != current { choose(model.filing(under: category)) } }
                )) {
                    Label(category.name, icon: category.icon)
                }
            }
        }
    }
}

/// Settings' list of what you've taught the sorter, each with a way to take it back.
struct LessonsPage: View {
    /// It's the sheet itself, not a page of the phone's Settings.
    var root = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    static let help = "When you change an email's category, Tern sorts later mail like it from that sender the same way."

    var body: some View {
        let lessons = model.sorter?.lessons ?? []
        Form {
            if !lessons.isEmpty {
                Section {
                    ForEach(lessons) { row($0) }
                } footer: {
                    Text("\(Self.help) Remove one to have Tern forget it. The email keeps its category.")
                }
            }
        }
        .formStyle(.paper)
        .overlay {
            if lessons.isEmpty { EmptyNote("Nothing yet", Self.help).padding(.top, 100) }
        }
        .paperPage("Corrections", root: root) { EmptyView() }
        #if os(macOS)
        .sheetButtons {
            Button("Done") { dismiss() }
                .buttonStyle(.filled)
                .keyboardShortcut(.defaultAction)
        }
        #endif
        .task { await model.loadSorter() }
    }

    private func row(_ lesson: SortLesson) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(lesson.fromName.isEmpty ? lesson.fromEmail : lesson.fromName)
                Text(lesson.subject.isEmpty ? "(no subject)" : lesson.subject)
                    .font(.tern(.caption))
                    .foregroundStyle(.softer)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(lesson.category.name)
                .font(.tern(.callout))
                .foregroundStyle(.softer)
                .fixedSize()
            Button {
                Task { await model.forget(lesson) }
            } label: {
                LineIcon("minus.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Forget this")
            .help("Forget this")
        }
    }
}
