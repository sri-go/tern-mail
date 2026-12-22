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
            button("Bulleted list", keys: "⇧⌘8", on: control.list == .bullet) { control.toggle(.bullet) } label: { Image(systemName: "list.bullet") }
            button("Numbered list", keys: "⇧⌘7", on: control.list == .number) { control.toggle(.number) } label: { Image(systemName: "list.number") }
            button("Link", keys: "⌘K with text selected", on: control.active.contains(.link)) { control.askForLink() } label: { Image(systemName: "link") }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
    }

    private var gap: some View {
        Divider()
            .frame(height: 16)
            .padding(.horizontal, 4)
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
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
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
        button(name, keys: keys, on: control.active.contains(style)) { control.toggle(style) } label: { Image(systemName: icon) }
    }

    /// A button with the color it's on under its icon.
    private func swatch(_ name: String, _ icon: String, _ style: Mark.Style, _ color: Color, showing: Binding<Bool>) -> some View {
        button(name, keys: nil, on: showing.wrappedValue) { showing.wrappedValue.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .frame(height: 13)
                Capsule()
                    .fill(color)
                    .strokeBorder(.separator, lineWidth: control.chosen[style] == nil ? 0.5 : 0)
                    .frame(width: 14, height: 3)
            }
        }
        .accessibilityValue(control.chosen[style] ?? "default")
    }

    private func button(_ name: String, keys: String?, on: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .foregroundStyle(on ? Color.accentColor : Color.primary.opacity(0.75))
                .frame(width: 27, height: 26)
                .background(on ? Color.accentColor.opacity(0.15) : Color.clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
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
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 10), count: 5), alignment: .leading, spacing: 10) {
                dot(usual, on: chosen == nil) { pick(nil) } fill: {
                    if style == .color {
                        Circle().fill(Color.primary)
                    } else {
                        Image(systemName: "circle.slash")
                            .resizable()
                            .fontWeight(.light)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(all) { choice in
                    dot(choice.name, on: chosen == choice.id) { pick(choice.id) } fill: {
                        Circle()
                            .fill(choice.shown)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                    }
                }
            }
        }
        .padding(14)
    }

    private func dot(_ name: String, on: Bool, action: @escaping () -> Void, @ViewBuilder fill: () -> some View) -> some View {
        Button(action: action) {
            fill()
                .frame(width: 20, height: 20)
                .overlay { if on { Circle().strokeBorder(Color.primary, lineWidth: 1.5).padding(-3.5) } }
                .frame(width: 22, height: 22)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
