import AppKit
import SwiftUI
let url = URL(fileURLWithPath: CommandLine.arguments[1])
var e: Unmanaged<CFError>?
print("registered", CTFontManagerRegisterFontsForURL(url as CFURL, .process, &e), e.map { "\($0.takeUnretainedValue())" } ?? "")
let all = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]) ?? []
print("instances", all.count, all.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String })
print("members", NSFontManager.shared.availableMembers(ofFontFamily: "Timeless Sans")?.map { "\($0)" } ?? [])
func say(_ what: String, _ f: NSFont?) {
    guard let f else { print(what, "NIL"); return }
    let v = CTFontCopyVariation(f as CTFont) as? [NSNumber: NSNumber] ?? [:]
    print(what, f.fontName, v.map { "\(String(UInt32(truncating: $0.key), radix: 16))=\($0.value)" }.sorted(), String(format: "asc %.2f desc %.2f lead %.2f w %.2f", f.ascender, f.descender, f.leading, ("Hamburg 7:30" as NSString).size(withAttributes: [.font: f]).width))
}
for n in ["SansRegular", "SansMedium", "SansSemibold", "SansBold", "SansRegularItalic", "SansBoldItalic"] { say(n, NSFont(name: "TimelessSans-\(n)", size: 17)) }
say("system", .systemFont(ofSize: 17))
let r = NSFont(name: "TimelessSans-SansRegular", size: 17)!
say("trait bold", NSFont(descriptor: r.fontDescriptor.withSymbolicTraits(.bold), size: 17))
say("trait italic", NSFont(descriptor: r.fontDescriptor.withSymbolicTraits(.italic), size: 17))
say("trait both", NSFont(descriptor: r.fontDescriptor.withSymbolicTraits([.bold, .italic]), size: 17))
let c = EnvironmentValues().fontResolutionContext
let f = Font.custom("TimelessSans-SansRegular", fixedSize: 17)
for (n, x) in [("sw plain", f), ("sw bold", f.bold()), ("sw semibold", f.weight(.semibold)), ("sw medium", f.weight(.medium)), ("sw italic", f.italic()), ("sw tnum", f.monospacedDigit())] { say(n, x.resolve(in: c).ctFont as NSFont) }
