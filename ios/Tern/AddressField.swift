import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Someone to complete an address with, from your mail.
nonisolated struct Contact: Codable, Hashable, Identifiable {
    var name: String
    var email: String
    var id: String { email }

    /// The way it goes in an address field, quoted when the name has a comma or the like.
    var address: String {
        guard !name.isEmpty else { return email }
        guard name.contains(where: { "\",;<>@()".contains($0) }) else { return "\(name) <\(email)>" }
        return "\"\(name.replacingOccurrences(of: "\"", with: "\\\""))\" <\(email)>"
    }
}

/// Working with a line of addresses separated by commas.
nonisolated enum Addresses {
    /// Splits on commas and semicolons outside quotes and angle brackets.
    static func split(_ text: String) -> [String] {
        var parts = [""]
        var quoted = false, angled = false
        for c in text {
            if c == "\"" { quoted.toggle() }
            if !quoted, c == "<" { angled = true }
            if !quoted, c == ">" { angled = false }
            if !quoted, !angled, c == "," || c == ";" { parts.append("") } else { parts[parts.count - 1].append(c) }
        }
        return parts
    }

    /// The address being typed: whatever is after the last comma.
    static func typing(_ text: String) -> String {
        (split(text).last ?? "").trimmingCharacters(in: .whitespaces)
    }

    static func emails(_ text: String) -> [String] {
        split(text).map { part in
            let inside = part.range(of: "<").map { part[$0.upperBound...].prefix { $0 != ">" } } ?? part[...]
            return inside.trimmingCharacters(in: .whitespaces).lowercased()
        }.filter { $0.contains("@") }
    }

    /// Puts someone in place of the address being typed, ready for the next one.
    static func completing(_ text: String, with contact: Contact) -> String {
        let done = split(text).dropLast().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (done + [contact.address]).joined(separator: ", ") + ", "
    }

    /// Without the comma left over after the last address.
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ",; "))
    }

    /// Who the typed letters could mean: the start of a name, a word in it or the address. `contacts`
    /// come with the people you write to most first, and that order is kept.
    static func matches(_ typed: String, in contacts: [Contact], without used: Set<String>, limit: Int) -> [Contact] {
        let query = typed.lowercased()
        guard !query.isEmpty else { return [] }
        var found: [Contact] = []
        for contact in contacts where !used.contains(contact.email) {
            let name = contact.name.lowercased()
            let hit = contact.email.hasPrefix(query) || name.hasPrefix(query)
                || name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(query) }
                || (query.count > 2 && contact.email.contains(query))
            if hit { found.append(contact) }
            if found.count == limit { break }
        }
        return found
    }
}

/// One line of recipients that finishes addresses from the people in your mail. On the Mac the
/// choices drop down below it, for the arrows, Return and Tab; on the phone they're rows to tap.
struct AddressField<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let label: String
    @Binding var text: String
    let writer: DraftWriter
    /// Takes the cursor when it comes on screen.
    var startsFocused = false
    /// On the phone: Return with nobody left to pick moves on.
    var onNext: () -> Void = {}
    /// Goes at the end of the line, such as the button that adds Bcc.
    @ViewBuilder let trailing: Trailing
    @State private var choice = 0
    /// What was typed when Esc put the choices away.
    @State private var dismissed: String?
    @FocusState private var focused: Bool

    var body: some View {
        let matches = matches
        #if os(macOS)
        HStack(spacing: 12) {
            Text(label)
                .onTapGesture { focused = true }
                .accessibilityHidden(true)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(label)
                .focused($focused)
                .task {
                    guard startsFocused else { return }
                    // Dropped if it comes while the field is still appearing.
                    try? await Task.sleep(for: .milliseconds(60))
                    focused = true
                }
                .onSubmit { accept(matches) }
                .onKeyPress(.downArrow) { move(1, matches) }
                .onKeyPress(.upArrow) { move(-1, matches) }
                .onKeyPress(.tab, phases: .down) { press in
                    press.modifiers.isEmpty && accept(matches) ? .handled : .ignored
                }
                .onKeyPress(.escape) {
                    guard !matches.isEmpty else { return .ignored }
                    dismissed = text
                    return .handled
                }
            trailing
        }
        .frame(minHeight: 22)
        .overlay(alignment: .topLeading) {
            if !matches.isEmpty { dropdown(matches).font(.body).offset(x: -13, y: 28) }
        }
        .onChange(of: text) { choice = 0 }
        .onChange(of: matches.isEmpty) { writer.completing = !self.matches.isEmpty }
        // Esc puts the choices away before it closes the composer.
        .onChange(of: writer.completing) { if !writer.completing, !self.matches.isEmpty { dismissed = text } }
        #else
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: PhoneCompose.labels, alignment: .leading)
                    .accessibilityHidden(true)
                TextField("", text: $text)
                    .accessibilityLabel(label)
                    .focused($focused)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { if !accept(matches) { onNext() } }
                    .onAppear { if startsFocused { focused = true } }
                trailing
            }
            .frame(minHeight: PhoneCompose.line)
            .contentShape(.rect)
            .onTapGesture { focused = true }
            ForEach(matches) { contact in
                Button {
                    choice = matches.firstIndex(of: contact) ?? 0
                    accept(matches)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(contact.name.isEmpty ? contact.email : contact.name)
                        if !contact.name.isEmpty {
                            Text(contact.email)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                    .padding(.leading, PhoneCompose.labels)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(PressStyle(shrinks: false))
            }
        }
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.bottom, matches.isEmpty ? 0 : 6)
        #endif
    }

    private var matches: [Contact] {
        guard focused, dismissed != text else { return [] }
        #if os(macOS)
        return writer.suggestions(for: text, from: model.contacts, limit: 6)
        #else
        return writer.suggestions(for: text, from: model.contacts, limit: 4)
        #endif
    }

    @discardableResult
    private func accept(_ matches: [Contact]) -> Bool {
        guard matches.indices.contains(choice) else { return false }
        text = Addresses.completing(text, with: matches[choice])
        choice = 0
        focused = true
        #if os(macOS)
        // Return selects the whole line, so the next letter would replace it. Back to the end.
        DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
        #endif
        return true
    }

    #if os(macOS)
    private func move(_ delta: Int, _ matches: [Contact]) -> KeyPress.Result {
        guard !matches.isEmpty else { return .ignored }
        choice = min(max(choice + delta, 0), matches.count - 1)
        return .handled
    }

    private func dropdown(_ matches: [Contact]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { i, contact in
                Button {
                    choice = i
                    accept(matches)
                } label: {
                    ContactLabel(contact: contact)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(i == choice ? Color.accentColor.opacity(0.18) : Color.clear, in: .rect(cornerRadius: 5))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .frame(width: 400)
        .background(Color(nsColor: .windowBackgroundColor).shadow(.drop(color: .black.opacity(0.25), radius: 10, y: 4)), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
    }
    #endif
}

extension AddressField where Trailing == EmptyView {
    init(label: String, text: Binding<String>, writer: DraftWriter, startsFocused: Bool = false, onNext: @escaping () -> Void = {}) {
        self.init(label: label, text: text, writer: writer, startsFocused: startsFocused, onNext: onNext) { EmptyView() }
    }
}

struct ContactLabel: View {
    let contact: Contact

    var body: some View {
        HStack(spacing: 8) {
            if !contact.name.isEmpty {
                Text(contact.name)
                    .layoutPriority(1)
            }
            Text(contact.email)
                .foregroundStyle(contact.name.isEmpty ? Color.primary : Color.secondary)
                .truncationMode(.middle)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// To, Cc, Bcc and Subject. Cc and Bcc stay out of the way until you ask for them or they have
/// someone in them.
struct RecipientFields<Buttons: View>: View {
    @Bindable var writer: DraftWriter
    /// Whether the cursor starts in To.
    var startsInTo = false
    /// On the phone: Return in Subject moves on to the text.
    var onDone: () -> Void = {}
    /// More for the end of the first line, on the Mac.
    @ViewBuilder let buttons: Buttons
    @State private var addingCc = false
    @State private var addingBcc = false
    #if os(iOS)
    @FocusState private var inSubject: Bool
    #endif

    var body: some View {
        let bcc = addingBcc || !writer.fields.bcc.isEmpty
        let cc = addingCc || !writer.fields.cc.isEmpty
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            // Each line's choices drop down over the lines after it.
            AddressField(label: "To", text: $writer.fields.to, writer: writer, startsFocused: startsInTo) {
                if !cc {
                    Button("Add Cc and Bcc", systemImage: "chevron.down") { (addingCc, addingBcc) = (true, true) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Add Cc and Bcc")
                }
                buttons
            }
            .zIndex(3)
            if cc {
                AddressField(label: "Cc", text: $writer.fields.cc, writer: writer) {
                    if !bcc { bccButton.font(.body) }
                }
                .zIndex(2)
            }
            if bcc {
                AddressField(label: "Bcc", text: $writer.fields.bcc, writer: writer).zIndex(1)
            }
            TextField("", text: $writer.fields.subject, prompt: Text("Subject"))
                .textFieldStyle(.plain)
                .fontWeight(writer.fields.subject.isEmpty ? .regular : .medium)
                .frame(minHeight: 22)
                .accessibilityLabel("Subject")
        }
        .font(.system(size: 15))
        .modifier(linesStay)
        #else
        VStack(spacing: 0) {
            AddressField(label: "To", text: $writer.fields.to, writer: writer, startsFocused: startsInTo, onNext: { inSubject = true }) {
                // Lines with someone in them can't be put away: you always see who gets the email.
                let empty = writer.fields.cc.isEmpty && writer.fields.bcc.isEmpty
                if !(cc && bcc) || empty {
                    Button {
                        let show = !(cc && bcc)
                        withAnimation(Motion.quick) { (addingCc, addingBcc) = (show, show) }
                    } label: {
                        Image(systemName: "chevron.down")
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(cc && bcc ? 180 : 0))
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(cc && bcc ? "Hide Cc and Bcc" : "Add Cc and Bcc")
                }
            }
            Divider()
            if cc {
                AddressField(label: "Cc", text: $writer.fields.cc, writer: writer, onNext: { inSubject = true })
                Divider()
            }
            if bcc {
                AddressField(label: "Bcc", text: $writer.fields.bcc, writer: writer, onNext: { inSubject = true })
                Divider()
            }
            TextField("", text: $writer.fields.subject, prompt: Text("Subject").foregroundStyle(Color(.secondaryLabel)))
                .fontWeight(writer.fields.subject.isEmpty ? .regular : .medium)
                .focused($inSubject)
                .submitLabel(.next)
                .onSubmit(onDone)
                .frame(minHeight: PhoneCompose.line)
                .contentShape(.rect)
                .onTapGesture { inSubject = true }
                .padding(.horizontal, PhoneCompose.margin)
                .accessibilityLabel("Subject")
        }
        .modifier(linesStay)
        #endif
    }

    /// A line that has shown itself stays while you empty it to type someone else.
    private var linesStay: LinesStay { LinesStay(fields: writer.fields, cc: $addingCc, bcc: $addingBcc) }

    #if os(macOS)
    private var bccButton: some View {
        Button("Bcc") { addingBcc = true }
            .buttonStyle(.borderless)
            .help("Add people the others won't see")
    }
    #endif
}

private struct LinesStay: ViewModifier {
    let fields: DraftWriter.Fields
    @Binding var cc: Bool
    @Binding var bcc: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: fields.cc.isEmpty, initial: true) { if !fields.cc.isEmpty { cc = true } }
            .onChange(of: fields.bcc.isEmpty, initial: true) { if !fields.bcc.isEmpty { bcc = true } }
    }
}

extension RecipientFields where Buttons == EmptyView {
    init(writer: DraftWriter, startsInTo: Bool = false, onDone: @escaping () -> Void = {}) {
        self.init(writer: writer, startsInTo: startsInTo, onDone: onDone) { EmptyView() }
    }
}
