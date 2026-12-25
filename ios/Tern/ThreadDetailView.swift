import SwiftUI
import UIKit

struct ThreadDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?
    @State private var error: String?
    @State private var compose: DraftWriter?
    @State private var confirmSend: Draft?
    @State private var showSnooze = false
    @Environment(\.rowPlaces) private var places
    /// Where the row it was opened from has its subject, and how far the title has grown out of it.
    @State private var row: CGRect?
    @State private var grown: CGFloat = 1
    @State private var started = false
    @State private var titleY: CGFloat = 0
    /// The star as you last set it here, ahead of the server.
    @State private var starredNow: Bool?

    /// The category as you last set it here. The list has it too, while the email is still in it.
    @State private var categoryNow: SortCategory?

    private var category: SortCategory {
        if let row = model.threads.first(where: { $0.id == thread.id }) { return model.category(of: row) }
        return categoryNow ?? model.category(of: thread)
    }

    private var starred: Bool { starredNow ?? detail?.starred ?? thread.starred }
    private var drafts: [Draft] { model.agentDrafts.filter { $0.threadId == thread.id } }
    private var subject: String { thread.subject.isEmpty ? "(no subject)" : thread.subject }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SubjectTitle(subject: subject, grown: grown, row: row) { frame in
                        titleY = frame.minY
                        start()
                    }
                    .padding(.leading, Look.margin - 2)
                    .padding(.trailing, Look.margin)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                    .zIndex(1)
                    content
                        .modifier(ComesAfterTitle(grown: grown, rise: 24))
                }
                .padding(.bottom, 32)
            }
            .scrollEdgeEffectHidden(true, for: .all)
            .safeAreaInset(edge: .top, spacing: 0) { top(scroller).modifier(ComesAfterTitle(grown: grown, rise: 0)) }
        }
        .background(Color.paper)
        .ownTopRow()
        .toolbar(.hidden, for: .tabBar)
        .asksToSend($confirmSend)
        .snoozeSheet($showSnooze) { date in
            dismiss()
            Task { await model.perform(.snooze(date), on: thread) }
        }
        .sheet(item: $compose) { writer in
            ComposerView(writer: writer)
        }
        .onAppear {
            guard row == nil, let from = places?.take(thread.id) else { return }
            row = from
            grown = 0
        }
        .task {
            await load()
            if debugStartScreen() == "write" { writeReply() }
        }
    }

    @ViewBuilder
    private var content: some View {
        let labels = (detail?.labels ?? thread.labels).compactMap(model.labelName)
        if !labels.isEmpty {
            LabelChips(names: labels)
                .padding(.horizontal, Look.margin)
                .padding(.bottom, 24)
        }
        if let detail {
            ForEach(Array(detail.messages.enumerated()), id: \.element.id) { i, message in
                VStack(spacing: 0) {
                    if i > 0 { Rule() }
                    MessageCard(message: message) {
                        startReply(all: false, to: message.id)
                    } forward: {
                        Task { await forward(message.id) }
                    }
                    .padding(.top, i > 0 ? 24 : 0)
                    .padding(.bottom, 32)
                }
            }
            Rule()
            ForEach(drafts) { draft in
                DraftRow(draft: draft, whole: true) {
                    confirmSend = draft
                } edit: {
                    compose = DraftWriter(ComposeContext(draft), model: model)
                } discard: {
                    Task { await model.discardDraft(draft.id) }
                }
                .id("draft \(draft.id)")
                .padding(Look.margin)
                Rule()
            }
            if drafts.isEmpty {
                HStack(spacing: 12) {
                    Button("Reply") { startReply(all: false) }
                        .buttonStyle(.filled)
                    Button("Forward") { Task { await forward(nil) } }
                        .buttonStyle(.outlined)
                    Spacer(minLength: 0)
                    IconButton("sparkles", "Write a reply for me") { writeReply() }
                }
                .padding(Look.margin)
            }
        } else if let error {
            EmptyNote("Couldn't open this email", error)
        } else {
            LoadingIndicator()
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        }
    }

    private func top(_ scroller: ScrollViewProxy) -> some View {
        TopRow {
            IconButton("tray", "Back") { back() }
        } trailing: {
            IconButton("checkmark", "Done") {
                dismiss()
                Task { await model.perform(.archive, on: thread) }
            }
            IconButton("clock", "Snooze") { showSnooze = true }
            if let draft = drafts.first {
                // The answer is there already, further down.
                IconButton("arrowshape.turn.up.left", "Show the draft reply") {
                    withAnimation(Motion.move) { scroller.scrollTo("draft \(draft.id)", anchor: .center) }
                }
                .overlay(alignment: .topTrailing) { MailMark(needsYou: true, unread: false, size: 13).padding(5) }
            } else {
                IconButton("arrowshape.turn.up.left", "Reply") { startReply(all: false) }
            }
            Menu {
                Button("Reply All", icon: "arrowshape.turn.up.left.2") { startReply(all: true) }
                Button("Forward", icon: "arrowshape.turn.up.right") { Task { await forward(nil) } }
                Button("Write a Reply for Me", icon: "sparkles") { writeReply() }
                Divider()
                Button(starred ? "Unstar" : "Star", icon: starred ? "star.slash" : "star") { star() }
                Menu("Category", icon: "tag") {
                    CategoryChoices(current: category) { action in
                        if case .categorize(let chosen, _, _) = action { categoryNow = chosen }
                        Task { await model.perform(action, on: thread) }
                    }
                }
            } label: {
                LineIcon("ellipsis", size: 26)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel("More")
        }
    }

    private func star() {
        let star = !starred
        starredNow = star
        Task {
            await model.perform(star ? .star : .unstar, on: thread)
            // Back to how it was if the server refused.
            if let row = model.threads.first(where: { $0.id == thread.id }) { starredNow = row.starred }
        }
    }

    /// Once the title knows its place, its words set off from the row.
    private func start() {
        guard row != nil, !started else { return }
        started = true
        // A moment later, so they've been drawn on the row first. Else they'd set off from here.
        DispatchQueue.main.async {
            withAnimation(Motion.grow) { grown = 1 }
        }
    }

    /// Back to the list. The subject returns to its row, if both are on the screen.
    private func back() {
        guard row != nil, titleY > 0, Motion.grow != nil else { return dismiss() }
        withAnimation(Motion.grow) { grown = 0 } completion: {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                if let close = places?.close { close() } else { dismiss() }
            }
        }
    }

    private func load() async {
        if detail == nil { detail = await model.keptDetail(thread.id) }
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

    /// Opens the reply at once, and fills in the recipients when the server answers. It goes to the newest email
    /// unless you picked one.
    @discardableResult
    private func startReply(all: Bool, to messageId: String? = nil) -> DraftWriter {
        // Carry on with a reply you'd started here.
        if let saved = model.savedReply(in: thread.id) {
            let writer = DraftWriter(saved, model: model)
            compose = writer
            return writer
        }
        let writer = DraftWriter(ComposeContext(threadId: thread.id, answering: messageId), model: model)
        compose = writer
        Task {
            do {
                let reply = try await model.replyContext(for: thread.id, all: all, answering: messageId)
                // Anything typed meanwhile stays.
                let now = writer.fields
                writer.address(to: now.to.isEmpty ? reply.to : now.to, cc: now.cc.isEmpty ? reply.cc : now.cc,
                               subject: now.subject.isEmpty ? reply.subject : now.subject)
            } catch {
                writer.error = error.localizedDescription
            }
        }
        return writer
    }

    /// Opens the reply and has Tern write it, unless one already waits here or you'd started your own.
    private func writeReply() {
        if model.savedReply(in: thread.id) == nil, let waiting = model.waitingReply(in: thread.id) {
            compose = DraftWriter(ComposeContext(waiting), model: model)
            return
        }
        let writer = startReply(all: false)
        if writer.fields.body.isEmpty { writer.writeForYou() }
    }

    private func forward(_ messageId: String?) async {
        do {
            compose = DraftWriter(try await model.forwardContext(for: thread.id, messageId: messageId), model: model)
        } catch {
            model.showProblem(error.localizedDescription)
        }
    }
}

/// Shows once the subject is most of the way to its place, so its words don't fly over others.
private struct ComesAfterTitle: ViewModifier, Animatable {
    var grown: CGFloat
    let rise: CGFloat

    var animatableData: CGFloat {
        get { grown }
        set { grown = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(Double(max(0, grown * 2 - 1)))
            .offset(y: (1 - grown) * rise)
    }
}

/// One email of the thread: who and when, who it went to, and what it says.
struct MessageCard: View {
    let message: Message
    let reply: () -> Void
    let forward: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.sender)
                        .lineLimit(1)
                    Spacer()
                    Text(Fmt.long(message.date))
                        .font(.tern(.subheadline))
                        .foregroundStyle(.softer)
                        .fixedSize()
                }
                Text(message.fromEmail)
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let recipients = message.recipients {
                    Text(recipients)
                        .font(.tern(.footnote))
                        .foregroundStyle(.softer)
                        .lineLimit(2)
                }
            }
            .contentShape(.rect)
            .contextMenu {
                Button("Reply to This Email", icon: "arrowshape.turn.up.left", action: reply)
                Button("Forward This Email", icon: "arrowshape.turn.up.right", action: forward)
            }
            if message.hasInvitation { InvitationCard(message: message) }
            MessageBodyView(message: message)
            AttachmentList(message: message)
            if let status = message.readStatus {
                Text(status.label)
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
            }
        }
        .padding(.horizontal, Look.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.paper)
        .swipeToAnswer(reply: reply, forward: forward)
    }
}
