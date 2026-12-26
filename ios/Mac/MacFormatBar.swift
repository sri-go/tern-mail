import SwiftUI

/// The format controls as one row: font, size, the styles, colors, lists and links.
struct MacFormatBar: View {
    let control: RichTextControl
    @State private var coloring = false
    @State private var highlighting = false

    var body: some View {
        HStack(spacing: 1) {
            menu("Font", .font, usual: "Default", Looks.fonts.map { ($0.id, $0.name) }, width: 92)
            menu("Size", .size, usual: "Normal", Looks.sizes.map { ($0.id, $0.name) }, width: 78)
            gap
            toggle("Bold", "bold", keys: "⌘B", .bold)
            toggle("Italic", "italic", keys: "⌘I", .italic)
            toggle("Underline", "underline", keys: "⌘U", .underline)
            toggle("Strikethrough", "strikethrough", keys: "⇧⌘X", .strike)
            gap
            swatch("Text color", "character", .color, Looks.color(control.chosen[.color])?.shown ?? .primary, showing: $coloring)
                .popover(isPresented: $coloring, arrowEdge: .top) {
                    palette("Text color", .color, usual: "Default", Looks.colors, showing: $coloring)
                }
            swatch("Highlight", "highlighter", .highlight, Looks.highlight(control.chosen[.highlight])?.shown ?? .clear, showing: $highlighting)
                .popover(isPresented: $highlighting, arrowEdge: .top) {
                    palette("Highlight", .highlight, usual: "None", Looks.highlights, showing: $highlighting)
                }
            gap
            button("Bulleted list", keys: "⇧⌘8", on: control.list == .bullet) { control.toggle(.bullet) } label: { LineIcon("list.bullet", size: 17) }
            button("Numbered list", keys: "⇧⌘7", on: control.list == .number) { control.toggle(.number) } label: { LineIcon("list.number", size: 17) }
            button("Link", keys: "⌘K with text selected", on: control.active.contains(.link)) { control.askForLink() } label: { LineIcon("link", size: 17) }
        }
        .buttonStyle(.plain)
        .font(.tern(size: 13))
    }

    private var gap: some View {
        Rectangle()
            .fill(Color.line)
            .frame(width: Look.line, height: 16)
            .padding(.horizontal, 5)
    }

    private func menu(_ title: String, _ style: Mark.Style, usual: String, _ all: [(id: String, name: String)], width: CGFloat) -> some View {
        let chosen = control.chosen[style]
        return Menu {
            Picker(title, selection: Binding(get: { chosen }, set: { control.choose(style, $0) })) {
                Text(usual).tag(String?.none)
                ForEach(all, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(all.first { $0.id == chosen }?.name ?? usual)
                    .lineLimit(1)
                Spacer(minLength: 0)
                LineIcon("chevron.down", size: 12)
                    .foregroundStyle(.softer)
            }
            .padding(.horizontal, 6)
            .frame(width: width, height: 26)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(all.first { $0.id == chosen }?.name ?? usual)
    }

    private func toggle(_ name: String, _ icon: String, keys: String, _ style: Mark.Style) -> some View {
        button(name, keys: keys, on: control.active.contains(style)) { control.toggle(style) } label: { LineIcon(icon, size: 17) }
    }

    /// A button with the color it's on under its icon.
    private func swatch(_ name: String, _ icon: String, _ style: Mark.Style, _ color: Color, showing: Binding<Bool>) -> some View {
        button(name, keys: nil, on: showing.wrappedValue) { showing.wrappedValue.toggle() } label: {
            VStack(spacing: 2) {
                LineIcon(icon, size: 14)
                Rectangle()
                    .fill(color)
                    .strokeBorder(Color.soft, lineWidth: control.chosen[style] == nil ? 0.5 : 0)
                    .frame(width: 14, height: 3)
            }
        }
        .accessibilityValue(control.chosen[style] ?? "default")
    }

    private func button(_ name: String, keys: String?, on: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
        }
        .buttonStyle(IconButtonStyle(on: on))
        .help(keys.map { "\(name) (\($0))" } ?? name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func palette(_ title: String, _ style: Mark.Style, usual: String, _ all: [Looks.ColorChoice], showing: Binding<Bool>) -> some View {
        let chosen = control.chosen[style]
        func pick(_ value: String?) {
            control.choose(style, value)
            showing.wrappedValue = false
            control.focus()
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .foregroundStyle(.softer)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 10), count: 5), alignment: .leading, spacing: 10) {
                dot(usual, on: chosen == nil) { pick(nil) } fill: {
                    if style == .color {
                        Rectangle().fill(Color.ink)
                    } else {
                        LineIcon("circle.slash", size: 22)
                            .foregroundStyle(.softer)
                    }
                }
                ForEach(all) { choice in
                    dot(choice.name, on: chosen == choice.id) { pick(choice.id) } fill: {
                        Rectangle()
                            .fill(choice.shown)
                            .strokeBorder(Color.soft.opacity(0.4), lineWidth: 0.5)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.paper)
    }

    private func dot(_ name: String, on: Bool, action: @escaping () -> Void, @ViewBuilder fill: () -> some View) -> some View {
        Button(action: action) {
            fill()
                .frame(width: 20, height: 20)
                .overlay { if on { Rectangle().strokeBorder(Color.ink, lineWidth: Look.line).padding(-4) } }
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
