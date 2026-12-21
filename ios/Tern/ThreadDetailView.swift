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

    private var starred: Bool { detail?.starred ?? thread.starred }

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
                    Task {
                        await model.perform(starred ? .unstar : .star, on: thread)
                        detail?.starred.toggle()
                    }
                } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                }
                .accessibilityLabel(starred ? "Unstar" : "Star")
                Button {
                    showSnooze = true
                } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("Snooze")
                Button {
                    Task {
                        await model.perform(.archive, on: thread)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Done")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    Task { await startReply(all: false) }
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                Spacer()
                Button {
                    Task { await startReply(all: true) }
                } label: {
                    Label("Reply all", systemImage: "arrowshape.turn.up.left.2")
                }
            }
        }
        .confirmationDialog("Snooze until", isPresented: $showSnooze, titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    Task {
                        await model.perform(.snooze(option.date), on: thread)
                        dismiss()
                    }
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
                withAnimation(.easeOut(duration: 0.18)) { detail = fresh }
            } else {
                detail = fresh
            }
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    private func startReply(all: Bool) async {
        do {
            compose = try await model.replyContext(for: thread.id, all: all)
        } catch {
            model.show(error.localizedDescription, actionId: nil)
        }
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
