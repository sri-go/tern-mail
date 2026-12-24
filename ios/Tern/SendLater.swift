import SwiftUI

// Undo Send and Send Later. The Worker holds the message and sends it itself, so both work with
// the app closed. Everything here acts on a saved draft by its id.

enum SendLater {
    /// Common times to send, in this device's time zone.
    static func options(now: Date = .now) -> [SnoozeOption] {
        let cal = Calendar.current
        func at(_ daysAhead: Int, _ hour: Int) -> Date {
            let day = cal.date(byAdding: .day, value: daysAhead, to: cal.startOfDay(for: now)) ?? now
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        var out = [SnoozeOption(id: "hour", label: "In 1 hour", date: now.addingTimeInterval(3600))]
        if cal.component(.hour, from: now) < 16 { out.append(SnoozeOption(id: "evening", label: "This evening", date: at(0, 18))) }
        out.append(SnoozeOption(id: "tomorrow", label: "Tomorrow morning", date: at(1, 8)))
        // On a Sunday, Monday is already "Tomorrow morning".
        let toMonday = (2 - cal.component(.weekday, from: now) + 7) % 7
        if toMonday != 1 { out.append(SnoozeOption(id: "monday", label: "Monday morning", date: at(toMonday == 0 ? 7 : toMonday, 8))) }
        return out
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

extension AppModel {
    /// Sends a saved draft, now or at `at`. Now means after the Undo Send seconds: the bar offers
    /// Undo for that long. Every Send button, in a composer or on a draft's card, ends up here.
    /// Without a connection the draft waits on this device and goes out when there is one.
    func sendDraft(_ id: Int, at: Date? = nil) async throws {
        do {
            if Connection.shared.offline { throw APIError.unreachable }
            try await deliverDraft(id, at: at)
        } catch let error as APIError where error.unreachable {
            guard let draft = drafts.first(where: { $0.id == id }) else { throw error }
            queue(WaitingEmail(sending: draft, at: at))
        }
    }

    func deliverDraft(_ id: Int, at: Date?) async throws {
        let thread = drafts.first { $0.id == id }.flatMap { $0.forwardOfMessageId == nil ? $0.threadId : nil }
        let result = try await api.sendDraft(id, at: at)
        // Today says so in the email's own place, with its own Undo.
        let inPlace = showsToday && result.undoSeconds != nil && todayMail.contains { $0.id == thread }
        withAnimation(Motion.move) {
            drafts.removeAll { $0.id == id }
            if let thread { noteAnswer(to: thread, draft: id, held: result.undoSeconds != nil) }
        }
        if let seconds = result.undoSeconds {
            if !inPlace { show("Sending…", heldDraft: id, seconds: Double(seconds)) }
            Task { await followHeldSend(id, seconds: seconds) }
        } else if let sendAt = result.sendAt {
            show("Sends \(SendLater.time(sendAt.serverDate))", heldDraft: id, seconds: 8)
        } else {
            show("Sent", actionId: nil)
        }
        Task {
            await refreshAll(quietly: true)
        }
    }

    /// Once the hold is over, says how it went. The Worker sends it whether or not this runs.
    private func followHeldSend(_ id: Int, seconds: Int) async {
        try? await Task.sleep(for: .seconds(Double(seconds) + 1.5))
        settleAnswer(id)
        guard var draft = try? await api.draft(id) else { return }
        if draft.status == "pending", let due = draft.sendAt, due <= Double(Date.now.serverMillis) {
            // Big files are left for a sync to send, so ask for one.
            try? await api.sync()
            guard let after = try? await api.draft(id) else { return }
            draft = after
        }
        // Not if the bar has moved on to something else, unless it's bad news.
        if draft.status == "sent", toast == nil || toast?.heldDraft == id { show("Sent", actionId: nil) }
        if draft.status == "pending", let problem = draft.sendError {
            forgetAnswer(id)
            showProblem(problem)
        }
        await refreshAll(quietly: true)
    }

    /// Undo on the bar, or Edit on a scheduled message: stops the send and opens it to write.
    func takeBack(_ id: Int) async {
        withAnimation(Motion.bar) { toast = nil }
        do {
            let draft = try await api.cancelSend(id)
            forgetAnswer(id)
            reopened = ComposeContext(draft)
        } catch {
            showProblem(error.localizedDescription)
        }
        await refreshAll(quietly: true)
    }

    /// Stops a scheduled send and leaves it as a draft.
    func cancelSend(_ draft: Draft) async {
        do {
            _ = try await api.cancelSend(draft.id)
            forgetAnswer(draft.id)
            show("Not sending. It's back in your drafts.", actionId: nil)
        } catch {
            showProblem(error.localizedDescription)
        }
        await refreshAll(quietly: true)
    }

    /// Sends a scheduled message without waiting for its time.
    func sendNow(_ draft: Draft) async {
        do {
            try await api.sendDraftNow(draft.id)
            show("Sent", actionId: nil)
        } catch {
            showProblem(error.localizedDescription)
        }
        await refreshAll(quietly: true)
    }

    func setUndoSend(_ seconds: Int) async {
        do {
            undoSend = try await api.setUndoSend(seconds)
        } catch {
            showProblem(error.localizedDescription)
        }
    }
}

/// Beside a Send button, as a clock or in words: common times, or any other.
struct SendLaterMenu: View {
    var inWords = false
    let send: (Date) -> Void
    @State private var picking = false

    var body: some View {
        Menu {
            SendLaterChoices(picking: $picking, send: send)
        } label: {
            if inWords {
                Text("Send later")
            } else {
                Label("Send later", systemImage: "clock")
                    .labelStyle(.iconOnly)
            }
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Send later")
        .accessibilityLabel("Send later")
        .sendLaterPicker($picking, send: send)
    }
}

/// What goes in a menu to send later. Whatever holds the menu needs `sendLaterPicker` too.
struct SendLaterChoices: View {
    @Binding var picking: Bool
    let send: (Date) -> Void

    var body: some View {
        Section("Send later") {
            ForEach(SendLater.options()) { option in
                Button("\(option.label), \(SendLater.time(option.date))") { send(option.date) }
            }
        }
        Button("Pick a time…") { picking = true }
    }
}

extension View {
    /// The sheet behind "Pick a time…".
    func sendLaterPicker(_ picking: Binding<Bool>, send: @escaping (Date) -> Void) -> some View {
        sheet(isPresented: picking) { SendLaterPicker(send: send) }
    }
}

private struct SendLaterPicker: View {
    @Environment(\.dismiss) private var dismiss
    let send: (Date) -> Void
    @State private var date = Date.now.addingTimeInterval(3600)

    var body: some View {
        VStack(spacing: 20) {
            Text("Send later")
                .font(.headline)
            DatePicker("Send at", selection: $date, in: Date.now.addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Schedule") {
                    dismiss()
                    send(date)
                }
                .buttonStyle(.borderedProminent)
                .disabled(date <= .now)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 340)
        #else
        // Half the screen cuts the buttons off.
        .presentationDetents([.height(580), .large])
        #endif
    }
}

/// A message waiting for its time, with what you can still do about it.
struct ScheduledRow: View {
    @Environment(AppModel.self) private var model
    let draft: Draft

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(draft.recipients)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let at = draft.sendAt {
                    Label("Sends \(SendLater.time(at.serverDate))", systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer()
            Menu {
                Button("Edit") { Task { await model.takeBack(draft.id) } }
                Button("Send now") { Task { await model.sendNow(draft) } }
                Button("Cancel send", role: .destructive) { Task { await model.cancelSend(draft) } }
            } label: {
                Label("Scheduled message options", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }
}

/// Why a message came back instead of going out.
struct SendProblem: View {
    let draft: Draft

    var body: some View {
        if let problem = draft.sendError {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

/// The Undo Send choice in Settings.
struct UndoSendPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let setting = model.undoSend {
            Picker("Undo send", selection: Binding(
                get: { setting.seconds },
                set: { value in Task { await model.setUndoSend(value) } }
            )) {
                ForEach(setting.choices, id: \.self) { seconds in
                    Text(seconds == 0 ? "Off" : "\(seconds) seconds").tag(seconds)
                }
            }
        }
    }
}
