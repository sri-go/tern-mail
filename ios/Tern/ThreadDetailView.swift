import SwiftUI
import UIKit

struct ThreadDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?
    @State private var error: String?
    @State private var compose: ComposeContext?
    @State private var showSnooze = false
    /// The star as you last set it here, ahead of the server.
    @State private var starredNow: Bool?

    private var starred: Bool { starredNow ?? detail?.starred ?? thread.starred }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.title2.bold())
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                if let detail {
                    ForEach(detail.messages) { message in
                        MessageCard(message: message)
                    }
                } else if let error {
                    ContentUnavailableView("Couldn't open this thread", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    LoadingIndicator()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
            }
            .padding(.vertical, 12)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    let star = !starred
                    withAnimation(Motion.quick) { starredNow = star }
                    Task {
                        await model.perform(star ? .star : .unstar, on: thread)
                        // Back to how it was if the server refused.
                        if let row = model.threads.first(where: { $0.id == thread.id }) { starredNow = row.starred }
                    }
                } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(starred ? "Unstar" : "Star")
                Button {
                    showSnooze = true
                } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("Snooze")
                Button {
                    dismiss()
                    Task { await model.perform(.archive, on: thread) }
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Done")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    startReply(all: false)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                Spacer()
                Button {
                    startReply(all: true)
                } label: {
                    Label("Reply all", systemImage: "arrowshape.turn.up.left.2")
                }
            }
        }
        .confirmationDialog("Snooze until", isPresented: $showSnooze, titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    dismiss()
                    Task { await model.perform(.snooze(option.date), on: thread) }
                }
            }
        }
        .sheet(item: $compose) { context in
            ComposerView(context: context)
        }
        .task {
            await load()
        }
    }

    private func load() async {
        if detail == nil { detail = model.cachedDetail(thread.id) }
        if thread.unread { Task { await model.perform(.read, on: thread, quiet: true) } }
        do {
            let fresh = try await model.detail(thread.id)
            if detail == nil {
                withAnimation(Motion.fade) { detail = fresh }
            } else if detail != fresh {
                detail = fresh
            }
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    /// Opens the reply at once; the composer fills in the recipients when the server answers.
    private func startReply(all: Bool) {
        compose = ComposeContext(threadId: thread.id, replyAll: all)
    }
}

struct MessageCard: View {
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.sender)
                        .font(.subheadline.weight(.semibold))
                    Text(message.fromEmail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Fmt.long(message.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !message.to.isEmpty {
                Text("To \(message.to)\(message.cc.isEmpty ? "" : ", cc \(message.cc)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            MessageBodyView(message: message)
            if let status = message.readStatus {
                Label(status.label, systemImage: status.opens > 0 ? "eye" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
    }
}
