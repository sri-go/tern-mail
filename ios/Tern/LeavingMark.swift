import SwiftUI

/// The red mark, which runs along the line for as long as you can take a message back.
struct LeavingMark: View {
    let seconds: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var far = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: Look.line)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .bottomLeading) {
                LineIcon("needs", size: 26)
                    .foregroundStyle(Color.needsYou)
                    .offset(x: far ? width - 44 : 20, y: 5 - Look.line)
                    .animation(.linear(duration: max(seconds - 0.4, 1)), value: far)
            }
            .task(id: width) { if width > 0, !reduceMotion { far = true } }
            .accessibilityHidden(true)
    }
}
