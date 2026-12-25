import SwiftUI

/// The fonts, sizes, colors and highlights an email can have, by the names the server knows them by
/// (`src/worker/richtext.ts`). It decides what goes out: colors dark enough to read on white. Here
/// they're a little brighter in dark mode, so what you're writing stays readable too.
nonisolated enum Looks {
    struct FontChoice: Identifiable, Sendable {
        let id: String
        let name: String
    }

    struct SizeChoice: Identifiable, Sendable {
        let id: String
        let name: String
        let scale: CGFloat
    }

    struct ColorChoice: Identifiable, Sendable {
        let id: String
        let light: UInt32
        let dark: UInt32
        var name: String { id.capitalized }
        /// Follows the window between light and dark.
        let color: PlatformColor

        init(_ id: String, _ light: UInt32, _ dark: UInt32) {
            (self.id, self.light, self.dark) = (id, light, dark)
            #if os(macOS)
            color = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Looks.rgb(dark) : Looks.rgb(light) }
            #else
            color = UIColor { $0.userInterfaceStyle == .dark ? Looks.rgb(dark) : Looks.rgb(light) }
            #endif
        }

        var shown: Color {
            #if os(macOS)
            Color(nsColor: color)
            #else
            Color(uiColor: color)
            #endif
        }
    }

    static let fonts = [
        FontChoice(id: "georgia", name: "Georgia"),
        FontChoice(id: "times", name: "Times New Roman"),
        FontChoice(id: "arial", name: "Arial"),
        FontChoice(id: "verdana", name: "Verdana"),
        FontChoice(id: "trebuchet", name: "Trebuchet MS"),
        FontChoice(id: "courier", name: "Courier New"),
    ]

    static let sizes = [
        SizeChoice(id: "small", name: "Small", scale: 0.85),
        SizeChoice(id: "large", name: "Large", scale: 1.4),
        SizeChoice(id: "huge", name: "Huge", scale: 1.9),
    ]

    static let colors = [
        ColorChoice("gray", 0x6B6B6B, 0xA5A09E),
        ColorChoice("red", 0xC5352B, 0xFF8F7D),
        ColorChoice("orange", 0xB85A00, 0xF5A855),
        ColorChoice("yellow", 0x8A6D00, 0xE2C04A),
        ColorChoice("green", 0x1F7A3D, 0x6FCF8A),
        ColorChoice("teal", 0x0F766E, 0x4FC2B5),
        ColorChoice("blue", 0x1D5FD1, 0x6FB1FF),
        ColorChoice("purple", 0x6D44C9, 0xA99BFF),
        ColorChoice("pink", 0xB8327A, 0xF08FC8),
    ]

    static let highlights = [
        ColorChoice("yellow", 0xFFF1A8, 0x6B5A1C),
        ColorChoice("green", 0xCDF3D4, 0x27573A),
        ColorChoice("blue", 0xD3E6FF, 0x274A78),
        ColorChoice("pink", 0xFFD9EA, 0x6E3050),
        ColorChoice("purple", 0xE7DCFF, 0x4C3A7D),
        ColorChoice("orange", 0xFFE0C2, 0x6F4519),
    ]

    static func color(_ id: String?) -> ColorChoice? { colors.first { $0.id == id } }
    static func highlight(_ id: String?) -> ColorChoice? { highlights.first { $0.id == id } }

    /// `base`, in another font or size, bold or italic. `base` itself when it's none of those.
    static func font(_ base: PlatformFont, family: String? = nil, size: String? = nil, bold: Bool = false, italic: Bool = false) -> PlatformFont {
        let family = fonts.first { $0.id == family }?.name
        let scale = sizes.first { $0.id == size }?.scale ?? 1
        guard family != nil || scale != 1 || bold || italic else { return base }
        let points = (base.pointSize * scale).rounded()
        if family == nil, Timeless.has(base) { return Timeless.font(points, bold: bold, italic: italic) }
        #if os(macOS)
        let plain = family.map { NSFontDescriptor(fontAttributes: [.family: $0]) } ?? base.fontDescriptor
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let wanted = traits.isEmpty ? plain : plain.withSymbolicTraits(traits)
        return NSFont(descriptor: wanted, size: points) ?? base
        #else
        let plain = family.map { UIFontDescriptor(fontAttributes: [.family: $0]) } ?? base.fontDescriptor
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let wanted = traits.isEmpty ? plain : plain.withSymbolicTraits(traits) ?? plain
        return UIFont(descriptor: wanted, size: points)
        #endif
    }

    private static func rgb(_ hex: UInt32) -> PlatformColor {
        PlatformColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
