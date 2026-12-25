import CoreText
import SwiftUI

// Tern's letters: Timeless Sans, whose license is beside it in Fonts. What it has no letters for, such as Greek or
// emoji, comes out in Apple's font.

/// How heavy the words are. Regular for nearly everything.
nonisolated enum TypeWeight: String {
    case regular = "Regular"
    /// On a button.
    case medium = "Medium"
    /// Whose mail is new.
    case semibold = "Semibold"
    /// What someone writes in bold.
    case bold = "Bold"
}

nonisolated enum Timeless {
    /// The font isn't in the system, so the app brings it. Before anything is drawn.
    static func load() {
        guard let file = Bundle.main.url(forResource: "TimelessSansVF", withExtension: "ttf") else { return assertionFailure("No font in the app") }
        CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
    }

    private static let prefix = "TimelessSans-Sans"

    /// Always by its full name. Asked for as bold or italic instead, with `.bold()` or `.fontWeight()`, the system
    /// takes another cut of the same family.
    static func name(_ weight: TypeWeight, italic: Bool = false) -> String { prefix + weight.rawValue + (italic ? "Italic" : "") }

    /// The same at a size, for the text views of AppKit and UIKit.
    static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> PlatformFont {
        PlatformFont(name: name(bold ? .bold : .regular, italic: italic), size: size) ?? .systemFont(ofSize: size)
    }

    static func has(_ font: PlatformFont) -> Bool { font.fontName.hasPrefix(prefix) }

    /// As large as Apple's own.
    static func size(_ style: Font.TextStyle) -> CGFloat {
        #if os(iOS)
        switch style {
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
        #else
        switch style {
        case .callout: 12
        case .subheadline: 11
        case .footnote, .caption, .caption2: 10
        default: 13
        }
        #endif
    }

    /// The size of an email's words.
    static var body: PlatformFont {
        #if os(iOS)
        UIFontMetrics(forTextStyle: .body).scaledFont(for: font(17))
        #else
        font(14)
        #endif
    }
}

extension Font {
    /// Grows with the text size you've picked.
    static func tern(_ style: TextStyle, _ weight: TypeWeight = .regular) -> Font {
        .custom(Timeless.name(weight), size: Timeless.size(style), relativeTo: style)
    }

    /// Stays the size it is.
    static func tern(size: CGFloat, _ weight: TypeWeight = .regular) -> Font { .custom(Timeless.name(weight), fixedSize: size) }
}
