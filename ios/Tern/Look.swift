import SwiftUI

// Tern's look: paper and ink, fine gray lines and square corners. A few colors say what things are: green for what
// you can do and where you are, blue for travel and yellow for packages. The font is in Type.swift, the icons are in
// LineIcon.swift and the name in TernMark.swift.

extension Color {
    /// The page.
    static let paper = Looks.ColorChoice("paper", 0xFFFFFF, 0x1C1B1A).shown
    /// Words and icons.
    static let ink = Looks.ColorChoice("ink", 0x000000, 0xECE9E4).shown
    /// Words that matter less.
    static let soft = Looks.ColorChoice("soft", 0x5C5C5C, 0xA29E97).shown
    /// The lines, and what's drawn around a button.
    static let line = Looks.ColorChoice("line", 0xCFCBC4, 0x403D3A).shown
    /// The lines between hours and days, which there are many of.
    static let hairline = Looks.ColorChoice("hairline", 0xECEBE9, 0x292725).shown
    /// A quiet fill, behind a field or under the pointer.
    static let wash = Looks.ColorChoice("wash", 0xF1F1F1, 0x302E2C).shown

    /// The main color: buttons, switches, today, what's new, and events in the calendar you write in.
    static let pine = Looks.ColorChoice("pine", 0x1F5A41, 0x2C7052).shown
    /// The same for what's small or thin, such as an icon or a dot, which has to be lighter to show in the dark.
    static let brightPine = Looks.ColorChoice("bright pine", 0x1F5A41, 0x6FB594).shown
    static let onPine = Looks.ColorChoice("on pine", 0xFFFFFF, 0xFFFFFF).shown
    /// The row you're on or press.
    static let palePine = Looks.ColorChoice("pale pine", 0xE0ECE6, 0x23392F).shown
    /// Travel, and events in your other calendars.
    static let sea = Looks.ColorChoice("sea", 0x1F6F9F, 0x1F6F9F).shown
    static let brightSea = Looks.ColorChoice("bright sea", 0x1F6F9F, 0x62ABD6).shown
    static let onSea = Looks.ColorChoice("on sea", 0xFFFFFF, 0xFFFFFF).shown
    static let paleSea = Looks.ColorChoice("pale sea", 0xE4F0F6, 0x1D3442).shown
    /// Packages, stars, and what takes a whole day.
    static let sand = Looks.ColorChoice("sand", 0xEBB04A, 0xDDA648).shown
    static let onSand = Looks.ColorChoice("on sand", 0x000000, 0x1C1505).shown
    static let paleSand = Looks.ColorChoice("pale sand", 0xFBF0D9, 0x3A3020).shown
    /// The same for an icon's thin lines, which would be too faint on white.
    static let deepSand = Looks.ColorChoice("deep sand", 0xB97A12, 0xDDA648).shown

    /// What waits for you: a reply, a draft to check, an invitation. Nothing else is this red.
    static let needsYou = Looks.ColorChoice("needs you", 0xFF2E12, 0xFF5E40).shown
    static let paleRed = Looks.ColorChoice("pale red", 0xFFECE8, 0x40261F).shown
    /// Something went wrong, or is late. Brown, so it's never taken for what waits for you.
    static let problem = Looks.ColorChoice("problem", 0x9A4A00, 0xE0A15C).shown
    /// For Apple's date pickers and spinners, which put white on it in dark mode too.
    static let control = Looks.ColorChoice("control", 0x1F5A41, 0x2C7052).shown

    /// The color of a place's icon. The mailboxes stay plain.
    static func place(_ icon: String) -> Color {
        switch icon {
        case "calendar", "archivebox": .brightPine
        case "airplane.departure": .brightSea
        case "shippingbox", "text.bubble", "star": .deepSand
        default: .ink
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Words that matter less. `.secondary` can't do it, since `Text` fades the color it's in instead of using the
    /// one set for it.
    static var softer: Color { .soft }
}

enum Look {
    /// How thick the lines are.
    static let line: CGFloat = 1
    #if os(iOS)
    static let margin: CGFloat = 24
    static let button: CGFloat = 48
    static let smallButton: CGFloat = 40
    #else
    static let margin: CGFloat = 24
    static let button: CGFloat = 36
    static let smallButton: CGFloat = 28
    #endif
}

extension View {
    /// Tern's colors and letters for everything in it. Set on each window and sheet.
    func ternLook() -> some View {
        font(.tern(.body))
            .foregroundStyle(Color.ink, Color.soft, Color.soft.opacity(0.7))
            .backgroundStyle(Color.paper)
            .tint(.ink)
            .toggleStyle(SquareToggleStyle())
    }

    /// The title of a screen.
    func bigTitle(_ size: CGFloat = TypeSize.big) -> some View { modifier(LargeType(size: size)) }
    /// The heading of a part of a screen.
    func heading() -> some View { font(.tern(size: TypeSize.heading)).tracking(-0.004 * TypeSize.heading) }
    func smallHeading() -> some View { font(.tern(size: TypeSize.smallHeading)).tracking(-0.004 * TypeSize.smallHeading) }
}

enum TypeSize {
    #if os(iOS)
    static let big: CGFloat = 34
    static let subject: CGFloat = 28
    static let heading: CGFloat = 22
    static let smallHeading: CGFloat = 19
    /// On a package or a pass.
    static let card: CGFloat = 30
    #else
    static let big: CGFloat = 44
    static let subject: CGFloat = 44
    static let heading: CGFloat = 22
    static let smallHeading: CGFloat = 18
    static let card: CGFloat = 40
    #endif
}

/// Big words, set a little tighter the bigger they are, as large type needs.
private struct LargeType: ViewModifier {
    @ScaledMetric(relativeTo: .largeTitle) private var grown: CGFloat = 100
    let size: CGFloat

    func body(content: Content) -> some View {
        // Big already, so it grows less than the rest when you ask for larger text.
        let points = size * (1 + (grown / 100 - 1) * 0.4)
        content
            .font(.tern(size: points))
            .tracking(-0.006 * points)
    }
}

/// The line, standing between two columns.
struct Upright: View {
    var body: some View {
        Rectangle()
            .fill(Color.line)
            .frame(width: Look.line)
            .accessibilityHidden(true)
    }
}

/// The line across.
struct Rule: View {
    var body: some View {
        Rectangle()
            .fill(Color.line)
            .frame(height: Look.line)
            .accessibilityHidden(true)
    }
}

// ---------- buttons ----------

/// A square button. A filled one flips its colors when you press it, and shrinks for nobody.
struct SquareButton: ButtonStyle {
    enum Kind { case filled, outlined, quiet }

    var kind = Kind.outlined
    var small = false
    /// As wide as there's room for.
    var wide = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let filled = kind == .filled
        configuration.label
            .labelStyle(SquareLabel())
            .font(font)
            .lineLimit(1)
            .foregroundStyle(words(pressed))
            .padding(.horizontal, kind == .quiet ? 4 : small ? 14 : Look.button / 2)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(minHeight: small ? Look.smallButton : Look.button)
            .background { Rectangle().fill(fill(pressed)) }
            .overlay {
                if kind == .outlined || filled && pressed { Rectangle().strokeBorder(filled ? Color.pine : Color.line, lineWidth: Look.line) }
            }
            .contentShape(.rect)
            .opacity(enabled ? 1 : 0.35)
            .onHover { hovering = $0 }
            // At once as it goes down, and a moment to come back.
            .animation(pressed ? nil : Motion.easeOut(0.16), value: pressed)
    }

    private var font: Font {
        #if os(iOS)
        .tern(small ? .subheadline : .body, .medium)
        #else
        .tern(size: small ? 12 : 13, .medium)
        #endif
    }

    private func words(_ pressed: Bool) -> Color {
        switch kind {
        case .filled: pressed ? .ink : .onPine
        case .outlined: .ink
        case .quiet: pressed || hovering ? .ink : .soft
        }
    }

    private func fill(_ pressed: Bool) -> Color {
        switch kind {
        case .filled: pressed ? .paper : .pine
        case .outlined: pressed ? .palePine : hovering ? .wash : .paper
        case .quiet: .clear
        }
    }
}

private struct SquareLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
        }
    }
}

extension ButtonStyle where Self == SquareButton {
    static var filled: SquareButton { SquareButton(kind: .filled) }
    static var outlined: SquareButton { SquareButton() }
    static var quiet: SquareButton { SquareButton(kind: .quiet) }
    static func square(_ kind: SquareButton.Kind = .outlined, small: Bool = false, wide: Bool = false) -> SquareButton {
        SquareButton(kind: kind, small: small, wide: wide)
    }
}

/// An icon on its own that you can press. A square fills behind it while you do.
struct IconButtonStyle: ButtonStyle {
    #if os(iOS)
    var side: CGFloat = 44
    #else
    var side: CGFloat = 28
    #endif
    /// It's on, as Bold is while you type in bold.
    var on = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .labelStyle(.iconOnly)
            .foregroundStyle(Color.ink)
            .frame(minWidth: side, minHeight: side)
            .background(pressed ? Color.palePine : on || hovering ? Color.wash : Color.clear)
            .contentShape(.rect)
            .opacity(enabled ? 1 : 0.35)
            .onHover { hovering = $0 }
            .animation(pressed ? nil : Motion.easeOut(0.16), value: pressed)
    }
}

/// One of Tern's icons as a button.
struct IconButton: View {
    let icon: String
    let label: String
    #if os(iOS)
    var size: CGFloat = 26
    #else
    var size: CGFloat = 18
    #endif
    let action: () -> Void

    init(_ icon: String, _ label: String, size: CGFloat? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.action = action
        if let size { self.size = size }
    }

    var body: some View {
        Button(action: action) { LineIcon(icon, size: size).foregroundStyle(Color.place(icon)) }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel(label)
            .help(label)
    }
}

// ---------- switches and choices ----------

/// A square switch: filled when it's on, an outline when it's off.
struct SquareToggleStyle: ToggleStyle {
    #if os(iOS)
    private static let size = CGSize(width: 56, height: 32)
    #else
    private static let size = CGSize(width: 38, height: 22)
    #endif
    @Environment(\.isEnabled) private var enabled
    @Environment(\.labelsVisibility) private var labels

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        let gap = Self.size.height * 0.28
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 16) {
                if labels != .hidden {
                    // Its name, and what it does under it.
                    VStack(alignment: .leading, spacing: 4) {
                        Group(subviews: configuration.label) { parts in
                            ForEach(parts) { part in
                                part.foregroundStyle(part.id == parts.first?.id ? Color.ink : Color.soft)
                            }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Rectangle()
                    .fill(on ? Color.pine : Color.paper)
                    .strokeBorder(on ? Color.pine : Color.line, lineWidth: Look.line)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Rectangle()
                            .fill(on ? Color.onPine : Color.soft)
                            .frame(width: Self.size.height - gap * 2, height: Self.size.height - gap * 2)
                            .padding(.horizontal, gap)
                    }
                    .frame(width: Self.size.width, height: Self.size.height)
                    .animation(Motion.quick, value: on)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.automatic) }
    }
}

/// A few choices side by side, the one you're on filled.
struct SquareChoices<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [(value: Value, name: String)]

    var body: some View {
        HStack(spacing: -Look.line) {
            ForEach(choices, id: \.value) { choice in
                let on = choice.value == selection
                Button { selection = choice.value } label: {
                    Text(choice.name)
                        .font(.tern(.subheadline, .medium))
                        .lineLimit(1)
                        .foregroundStyle(on ? Color.onPine : Color.ink)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: Look.smallButton)
                        .background { Rectangle().fill(on ? Color.pine : Color.paper).strokeBorder(on ? Color.pine : Color.line, lineWidth: Look.line) }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .zIndex(on ? 1 : 0)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

// ---------- small pieces ----------

/// In front of an email: the red mark when it waits for your answer, a dot when it's new.
struct MailMark: View {
    let needsYou: Bool
    let unread: Bool
    var size: CGFloat = 18

    var body: some View {
        // Keeps its room when there's nothing in it, so every row starts at the same place.
        ZStack {
            Color.clear
            if needsYou {
                LineIcon("needs", size: size).foregroundStyle(Color.needsYou)
            } else if unread {
                LineIcon("unread", size: size * 0.8).foregroundStyle(Color.brightPine)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Whether an email is among those you've selected: a square, filled with a check when it is.
struct PickMark: View {
    let on: Bool

    var body: some View {
        Rectangle()
            .fill(on ? Color.pine : Color.paper)
            .strokeBorder(on ? Color.pine : Color.soft, lineWidth: Look.line)
            .overlay { if on { LineIcon("checkmark", size: 18).foregroundStyle(Color.onPine) } }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

/// What an empty page says: a few words where the first row would be.
struct EmptyNote<Actions: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let actions: Actions

    init(_ title: String, _ detail: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.detail = detail
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .heading()
            if let detail {
                Text(detail)
                    .foregroundStyle(Color.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) { actions }
                .buttonStyle(.outlined)
                .padding(.top, 12)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(Look.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension EmptyNote where Actions == EmptyView {
    init(_ title: String, _ detail: String? = nil) { self.init(title, detail) { EmptyView() } }
}

extension View {
    /// The row of a list that you're on, filled from side to side.
    func chosenRow(_ on: Bool) -> some View {
        background(on ? Color.palePine : Color.clear)
            .contentShape(.rect)
    }
}

/// A row as wide as the page, which fills while you press it.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(pressed ? Color.palePine : Color.clear)
            .contentShape(.rect)
            .animation(pressed ? nil : Motion.easeOut(0.16), value: pressed)
    }
}
