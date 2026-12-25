import SwiftUI

// Tern's icons: thin lines with round ends, on a square of 24. They answer to the names of Apple's symbols they
// stand for, and one that isn't drawn here is Apple's own.

/// An icon beside words, as large as the words want it, or `size` points.
struct LineIcon: View {
    let name: String
    var size: CGFloat?
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var context

    init(_ name: String, size: CGFloat? = nil) {
        self.name = name
        self.size = size
    }

    var body: some View {
        if let drawing = LineDrawing.named(name) {
            let side = size ?? ((font ?? .body).resolve(in: context).pointSize * 1.3).rounded()
            LineShape(drawing: drawing, box: side)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else if let size {
            // Apple's are as wide as they like, so what comes after them would start at another place.
            Image(systemName: name).font(.system(size: size * 0.8)).frame(width: size, height: size)
        } else {
            Image(systemName: name)
        }
    }

    /// The same as a picture, for menus and the like, which take nothing else.
    static func image(_ name: String, size: CGFloat = 20) -> Image {
        guard let drawing = LineDrawing.named(name) else { return Image(systemName: name) }
        let path = drawing.outline(in: size)
        #if os(macOS)
        let picture = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(path)
            context.fillPath()
            return true
        }
        picture.isTemplate = true
        return Image(nsImage: picture)
        #else
        let picture = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { drawing in
            UIColor.black.setFill()
            drawing.cgContext.addPath(path)
            drawing.cgContext.fillPath()
        }
        return Image(uiImage: picture.withRenderingMode(.alwaysTemplate))
        #endif
    }
}

extension Label where Title == Text, Icon == Image {
    /// A label with one of Tern's icons.
    init(_ title: some StringProtocol, icon: String) {
        self.init { Text(title) } icon: { LineIcon.image(icon) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ title: some StringProtocol, icon: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, icon: icon) }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    init(_ title: some StringProtocol, icon: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(title, icon: icon) }
    }
}

/// An icon as one shape, so it takes any color.
struct LineShape: Shape {
    let drawing: LineDrawing
    let box: CGFloat

    nonisolated func path(in rect: CGRect) -> Path {
        Path(drawing.outline(in: min(rect.width, rect.height)))
    }
}

/// The lines of one icon, written as in an SVG file, and what's filled.
nonisolated struct LineDrawing: Sendable {
    var lines = ""
    var fill = ""
    var width: CGFloat = 1.9

    /// The outline of all of it at `size` points.
    func outline(in size: CGFloat) -> CGPath {
        let scale = size / 24
        // One shape. Added together rather than laid over each other, so where they cross nothing is cut out.
        var all = Self.path(fill).normalized(using: .winding)
        if !lines.isEmpty {
            let drawn = Self.path(lines).copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
            all = drawn.normalized(using: .winding).union(all, using: .winding)
        }
        var place = CGAffineTransform(scaleX: scale, y: scale)
        return all.copy(using: &place) ?? all
    }

    static func named(_ name: String) -> LineDrawing? { all[name] ?? also[name].flatMap { all[$0] } }

    /// Reads M, L, H, V, C, A and Z with whole coordinates. Arcs are parts of circles.
    private static func path(_ text: String) -> CGPath {
        let path = CGMutablePath()
        var numbers: [CGFloat] = [], command: Character = "M", word = "", here = CGPoint.zero
        func run() {
            if !word.isEmpty, let number = Double(word) { numbers.append(number) }
            word = ""
            let takes = ["M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "A": 7, "O": 3][command] ?? 0
            guard takes > 0, numbers.count >= takes else { return }
            let n = numbers
            numbers = []
            switch command {
            case "M":
                here = CGPoint(x: n[0], y: n[1])
                path.move(to: here)
                command = "L"
                return
            case "H": here.x = n[0]
            case "V": here.y = n[0]
            case "C":
                here = CGPoint(x: n[4], y: n[5])
                path.addCurve(to: here, control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3]))
                return
            case "A":
                let end = CGPoint(x: n[5], y: n[6])
                arc(path, from: here, to: end, radius: n[0], large: n[3] == 1, clockwise: n[4] == 1)
                here = end
                return
            case "O":
                path.addEllipse(in: CGRect(x: n[0] - n[2], y: n[1] - n[2], width: n[2] * 2, height: n[2] * 2))
                return
            default: here = CGPoint(x: n[0], y: n[1])
            }
            path.addLine(to: here)
        }
        for letter in text {
            if letter.isLetter {
                run()
                numbers = []
                command = letter
                if letter == "Z" { path.closeSubpath() }
            } else if letter == " " {
                run()
            } else {
                word.append(letter)
            }
        }
        run()
        return path
    }

    private static func arc(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint, radius: CGFloat, large: Bool, clockwise: Bool) {
        let half = CGPoint(x: (b.x - a.x) / 2, y: (b.y - a.y) / 2)
        let apart = hypot(half.x, half.y)
        let r = max(radius, apart), off = (r * r - apart * apart).squareRoot() / max(apart, 0.0001)
        let side: CGFloat = large == clockwise ? 1 : -1
        let middle = CGPoint(x: a.x + half.x + side * off * half.y, y: a.y + half.y - side * off * half.x)
        // Core Graphics counts "clockwise" with y going up.
        path.addArc(center: middle, radius: r, startAngle: atan2(a.y - middle.y, a.x - middle.x), endAngle: atan2(b.y - middle.y, b.x - middle.x), clockwise: !clockwise)
    }

    // ---------- the drawings ----------

    /// Other symbols that say the same.
    private static let also = [
        "arrowshape.turn.up.left.fill": "arrowshape.turn.up.left", "arrowshape.turn.up.right.fill": "arrowshape.turn.up.right",
        "text.bubble.fill": "text.bubble", "paperplane.fill": "paperplane", "tray.and.arrow.down": "tray", "airplane": "airplane.departure",
        "xmark.circle.fill": "xmark", "xmark.circle": "xmark", "ellipsis.circle": "ellipsis", "checkmark.circle.fill": "checkmark.circle", "checkmark.seal": "checkmark.circle",
        "eye": "text.bubble", "person.fill": "person", "person.crop.circle": "person", "arrow.down.circle": "arrow.down", "arrow.up.circle": "arrow.up",
        "calendar.badge.plus": "calendar", "sunrise": "arrow.right", "sun.max": "today",
    ]

    private static let star = "M12 4.2L14.3 9L19.5 9.7L15.7 13.4L16.6 18.6L12 16.1L7.4 18.6L8.3 13.4L4.5 9.7L9.7 9Z"
    private static let envelope = "M6 6H18A2.5 2.5 0 0 1 20.5 8.5V16A2.5 2.5 0 0 1 18 18.5H6A2.5 2.5 0 0 1 3.5 16V8.5A2.5 2.5 0 0 1 6 6Z"

    private static let all: [String: LineDrawing] = [
        "checkmark": .init(lines: "M5 12.7L9.7 17.3L19 7.3", width: 2.1),
        "checkmark.circle": .init(lines: "O12 12 8M8.4 12.3L11 14.8L15.6 9.6"),
        "clock": .init(lines: "O12 12 8M12 7.6V12L15 14"),
        "arrowshape.turn.up.left": .init(lines: "M9.3 6L4.5 10.8L9.3 15.6M4.5 10.8H14A5.5 5.5 0 0 1 19.5 16.3V18"),
        "arrowshape.turn.up.right": .init(lines: "M14.7 6L19.5 10.8L14.7 15.6M19.5 10.8H10A5.5 5.5 0 0 0 4.5 16.3V18"),
        "arrowshape.turn.up.left.2": .init(lines: "M12.3 6L7.5 10.8L12.3 15.6M7.5 10.8H15.5A5 5 0 0 1 20.5 15.8V18M7.8 6L3 10.8L7.8 15.6"),
        "tray": .init(lines: "M4 13.2L6.1 7A2.5 2.5 0 0 1 8.5 5.2H15.5A2.5 2.5 0 0 1 17.9 7L20 13.2V16.5A2.5 2.5 0 0 1 17.5 19H6.5A2.5 2.5 0 0 1 4 16.5ZM4 13.2H8.3A3.7 3.7 0 0 0 15.7 13.2H20"),
        "star": .init(lines: star),
        "star.fill": .init(lines: star, fill: star),
        "star.slash": .init(lines: star + "M4.5 20L19.5 4"),
        "paperplane": .init(lines: "M20 4L14.3 19.5L10.7 13.3L4.5 9.7ZM20 4L10.7 13.3"),
        "calendar": .init(lines: "M7 5.5H17A3 3 0 0 1 20 8.5V16.5A3 3 0 0 1 17 19.5H7A3 3 0 0 1 4 16.5V8.5A3 3 0 0 1 7 5.5ZM4 10.2H20M8.5 3.5V6.5M15.5 3.5V6.5"),
        "shippingbox": .init(lines: "M12 3.8L19 7.6V16.4L12 20.2L5 16.4V7.6ZM5 7.6L12 11.5L19 7.6M12 11.5V20"),
        "airplane.departure": .init(lines: "M6.6 7.8H17.4A2.6 2.6 0 0 1 20 10.4V16.9A2.6 2.6 0 0 1 17.4 19.5H6.6A2.6 2.6 0 0 1 4 16.9V10.4A2.6 2.6 0 0 1 6.6 7.8ZM9 7.8V6A1.8 1.8 0 0 1 10.8 4.2H13.2A1.8 1.8 0 0 1 15 6V7.8M8.5 8V19.3M15.5 8V19.3"),
        "text.bubble": .init(lines: "M3 12C5.4 8 8.4 6.2 12 6.2C15.6 6.2 18.6 8 21 12C18.6 16 15.6 17.8 12 17.8C8.4 17.8 5.4 16 3 12ZO12 12 2.6"),
        "gearshape": .init(lines: "M4 8H11.2M16.8 8H20M4 16H7.2M12.8 16H20O14 8 2.8O10 16 2.8"),
        "magnifyingglass": .init(lines: "O10.5 10.5 6M15 15L19.8 19.8"),
        "square.and.pencil": .init(lines: "M12 5H7.2A2.7 2.7 0 0 0 4.5 7.7V16.8A2.7 2.7 0 0 0 7.2 19.5H16.3A2.7 2.7 0 0 0 19 16.8V12M10 14.2L10.8 11.2L17.7 4.3A1.57 1.57 0 0 1 19.9 6.5L13 13.4Z", width: 1.8),
        "pencil": .init(lines: "M5 19L6 15L16.4 4.6A1.9 1.9 0 0 1 19.4 7.6L9 18Z"),
        "archivebox": .init(lines: "M12 3.5V10.5M9.3 10.5H14.7L18 20H6ZM12 16V20"),
        "xmark": .init(lines: "M6 6L18 18M18 6L6 18"),
        "tag": .init(lines: "M4.5 6V11.2L12.4 19.1A1.6 1.6 0 0 0 14.7 19.1L19.1 14.7A1.6 1.6 0 0 0 19.1 12.4L11.2 4.5H6A1.5 1.5 0 0 0 4.5 6Z", fill: "O8.7 8.7 1.3"),
        "envelope": .init(lines: envelope + "M4.4 7.6L12 13.2L19.6 7.6"),
        "envelope.badge": .init(lines: envelope + "M4.4 7.6L12 13.2L19.6 7.6", fill: "O19.5 5.5 3"),
        "envelope.open": .init(lines: "M4 10.3L12 4.4L20 10.3V17A2.5 2.5 0 0 1 17.5 19.5H6.5A2.5 2.5 0 0 1 4 17ZM4.2 10.8L12 15.6L19.8 10.8"),
        "sparkles": .init(lines: "M11 6C11.6 10.2 13.8 12.4 18 13C13.8 13.6 11.6 15.8 11 20C10.4 15.8 8.2 13.6 4 13C8.2 12.4 10.4 10.2 11 6ZM18 3.8V8.2M15.8 6H20.2"),
        "arrow.clockwise": .init(lines: "M19 12A7 7 0 1 1 16.6 6.7M17 3.4V7H13.4"),
        "arrow.uturn.backward": .init(lines: "M8.5 5L4.5 9L8.5 13M4.5 9H14.5A4.75 4.75 0 0 1 14.5 18.5H8"),
        "person": .init(lines: "O12 8 3.6M5 19.5A7.2 7.2 0 0 1 19 19.5"),
        "link": .init(lines: "M9.8 14.2L14.2 9.8M11.3 7.4L13.3 5.4A3.8 3.8 0 0 1 18.6 10.7L16.6 12.7M12.7 16.6L10.7 18.6A3.8 3.8 0 0 1 5.4 13.3L7.4 11.3"),
        "video": .init(lines: "M5.7 7H13A2.2 2.2 0 0 1 15.2 9.2V14.8A2.2 2.2 0 0 1 13 17H5.7A2.2 2.2 0 0 1 3.5 14.8V9.2A2.2 2.2 0 0 1 5.7 7ZM15.2 10.8L20.5 7.8V16.2L15.2 13.2"),
        "trash": .init(lines: "M4.5 7H19.5M9.3 7V5.3A1.3 1.3 0 0 1 10.6 4H13.4A1.3 1.3 0 0 1 14.7 5.3V7M6.4 7L7.2 18.3A1.8 1.8 0 0 0 9 20H15A1.8 1.8 0 0 0 16.8 18.3L17.6 7"),
        "paperclip": .init(lines: "M18.8 11.4L12.2 18A4.1 4.1 0 0 1 6.4 12.2L13.6 5A2.75 2.75 0 0 1 17.5 8.9L10.5 15.9A1.4 1.4 0 0 1 8.5 13.9L14.8 7.6"),
        "exclamationmark.triangle": .init(lines: "M12 4.5L20.5 19H3.5ZM12 10V13.8", fill: "O12 16.4 1.1"),
        "line.3.horizontal": .init(lines: "M4 7H20M4 12H20M4 17H14"),
        "ellipsis": .init(fill: "O5.5 12 1.6O12 12 1.6O18.5 12 1.6"),
        "plus": .init(lines: "M12 5V19M5 12H19"),
        "minus.circle": .init(lines: "O12 12 8M8.5 12H15.5"),
        "circle.slash": .init(lines: "O12 12 8M6.4 17.6L17.6 6.4"),
        "chevron.left": .init(lines: "M14.8 5.5L8.3 12L14.8 18.5"),
        "chevron.right": .init(lines: "M9.2 5.5L15.7 12L9.2 18.5"),
        "chevron.down": .init(lines: "M5.5 9L12 15.5L18.5 9"),
        "chevron.up": .init(lines: "M5.5 15L12 8.5L18.5 15"),
        "chevron.up.chevron.down": .init(lines: "M7.5 9.5L12 5L16.5 9.5M7.5 14.5L12 19L16.5 14.5"),
        "arrow.right": .init(lines: "M4.5 12H19.5M13.5 6L19.5 12L13.5 18"),
        "arrow.up.right": .init(lines: "M7 17L17 7M8.5 7H17V15.5"),
        "arrow.down": .init(lines: "M12 4.5V15.5M7 10.7L12 15.7L17 10.7M5 19.5H19"),
        "arrow.up": .init(lines: "M12 15.5V4.5M7 9.3L12 4.3L17 9.3M5 19.5H19"),
        "arrow.up.left.and.arrow.down.right": .init(lines: "M13.5 10.5L19.5 4.5M14.3 4.5H19.5V9.7M10.5 13.5L4.5 19.5M9.7 19.5H4.5V14.3"),
        "sidebar.left": .init(lines: "M6.5 5H17.5A2.5 2.5 0 0 1 20 7.5V16.5A2.5 2.5 0 0 1 17.5 19H6.5A2.5 2.5 0 0 1 4 16.5V7.5A2.5 2.5 0 0 1 6.5 5ZM9.5 5V19"),
        "doc.on.doc": .init(lines: "M10 8.5H17.5A2 2 0 0 1 19.5 10.5V18A2 2 0 0 1 17.5 20H10A2 2 0 0 1 8 18V10.5A2 2 0 0 1 10 8.5ZM16 5.5V5A1.5 1.5 0 0 0 14.5 3.5H6A1.5 1.5 0 0 0 4.5 5V13.5A1.5 1.5 0 0 0 6 15"),
        // The bird stands for Today.
        "today": .init(fill: "M6 20V11.8A5.2 5.2 0 0 1 16.4 11.8H10V20ZM10 11.8H18.8L10 15.2Z"),
        // What waits for you, and what's new.
        "needs": .init(lines: "M4.5 8.6L18 15.8H4.5Z", fill: "M4.5 8.6L18 15.8H4.5Z", width: 2),
        "unread": .init(fill: "O12 12 5"),
    ]
}
