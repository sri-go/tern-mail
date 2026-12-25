import SwiftUI

// Settings and the pages like it: sections with a big heading and a line after each, instead of Apple's
// rounded groups. Both apps use it.

struct PaperFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View { PaperForm(content: configuration.content) }
}

extension FormStyle where Self == PaperFormStyle {
    static var paper: PaperFormStyle { PaperFormStyle() }
}

private struct PaperForm<Content: View>: View {
    @Environment(\.paperTitle) private var title
    let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                if !title.isEmpty { ScreenTitle(title: title) }
                #else
                if !title.isEmpty {
                    Text(title)
                        .bigTitle(38)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, Look.margin)
                        .padding(.top, 20)
                }
                #endif
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        if !section.header.isEmpty {
                            section.header
                                .smallHeading()
                                .textCase(nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 8)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.content) { row in
                            row
                                .frame(maxWidth: .infinity, minHeight: Self.row, alignment: .leading)
                                .padding(.vertical, 4)
                        }
                        if !section.footer.isEmpty {
                            section.footer
                                .font(.tern(.footnote))
                                .foregroundStyle(Color.soft)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, Look.margin)
                    .padding(.vertical, 20)
                    Rule()
                }
            }
            .padding(.bottom, 24)
        }
        .scrollEdgeEffectHidden(true, for: .all)
        .background(Color.paper)
        .buttonStyle(.square(small: true))
        .labeledContentStyle(PaperRowStyle())
        .textFieldStyle(.plain)
    }

    #if os(iOS)
    private static var row: CGFloat { 44 }
    #else
    private static var row: CGFloat { 28 }
    #endif
}

/// What it is on the left, and how it's set on the right.
struct PaperRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
                .foregroundStyle(Color.soft)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// A row that opens a page.
struct OpensPageStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
            LineIcon("chevron.right", size: 16)
                .foregroundStyle(Color.soft)
        }
        .contentShape(.rect)
        .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A row that shows what's chosen and opens the other choices.
struct ChoiceRow<Choices: View>: View {
    let title: String
    let value: String
    @ViewBuilder let choices: Choices

    var body: some View {
        LabeledContent(title) {
            Menu { choices } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .lineLimit(1)
                    LineIcon("chevron.up.chevron.down", size: 18)
                }
                .foregroundStyle(Color.ink)
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }
}

extension EnvironmentValues {
    /// The title a page's form starts with.
    @Entry var paperTitle = ""
}

extension View {
    /// A page you've gone into: its title, a way back and what else goes at the top.
    func paperPage(_ title: String) -> some View { paperPage(title) { EmptyView() } }

    func paperPage<Trailing: View>(_ title: String, root: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        modifier(PaperPage(title: title, root: root, trailing: trailing()))
    }
}

#if os(macOS)
extension View {
    /// The buttons at the bottom of a sheet, under a line.
    func sheetButtons<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rule()
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    buttons()
                }
                .buttonStyle(.outlined)
                .padding(.horizontal, Look.margin)
                .padding(.vertical, 14)
            }
            .background(Color.paper)
        }
    }
}
#endif

private struct PaperPage<Trailing: View>: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let title: String
    /// It's a sheet's first page, so on the phone it closes instead of going back. The Mac's sheets have a button for that at the bottom.
    let root: Bool
    let trailing: Trailing

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .environment(\.paperTitle, title)
            .safeAreaInset(edge: .top, spacing: 0) {
                TopRow {
                    IconButton(root ? "xmark" : "chevron.left", root ? "Close" : "Back") { dismiss() }
                } trailing: { trailing }
            }
            .background(Color.paper)
            .ownTopRow()
        #else
        content
            .environment(\.paperTitle, title)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !root {
                    HStack {
                        IconButton("chevron.left", "Back") { dismiss() }
                            .keyboardShortcut("[", modifiers: .command)
                        Spacer(minLength: 0)
                        trailing
                    }
                    .padding(.horizontal, Look.margin - 8)
                    .padding(.top, 10)
                    .background(Color.paper)
                }
            }
            // macOS would put an empty bar above the title.
            .navigationTitle("")
            .navigationBarBackButtonHidden()
            .toolbarVisibility(.hidden, for: .windowToolbar)
            .background(Color.paper)
        #endif
    }
}
