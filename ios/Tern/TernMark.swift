import SwiftUI

// The name, drawn from half circles, stems and a bill.

/// The letters of "tern", from the baseline up, in units where a small letter is 460 high. The r is the bird.
nonisolated enum TernLetters {
    static let nameSize = CGSize(width: 1727, height: 690)
    static let birdSize = CGSize(width: 440, height: 460)
    /// The bird stands on a stem this wide, at its left.
    static let stem: CGFloat = 140

    /// The bird without its bill.
    static let bird = Path { r in
        r.move(to: .zero)
        r.addLine(to: CGPoint(x: 0, y: -280))
        r.addArc(center: CGPoint(x: 180, y: -280), radius: 180, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        r.addLine(to: CGPoint(x: stem, y: -280))
        r.addLine(to: CGPoint(x: stem, y: 0))
        r.closeSubpath()
    }

    static let bill = Path { bill in
        bill.addLines([CGPoint(x: stem, y: -280), CGPoint(x: 440, y: -280), CGPoint(x: stem, y: -164)])
        bill.closeSubpath()
    }

    /// Where the r stands in the name.
    static let birdInName: CGFloat = 873

    /// The t, the e and the n.
    static let others: Path = {
        var letters = Path()
        letters.addLines([(80, -690), (220, -690), (220, -460), (320, -460), (320, -340), (220, -340), (220, 0), (80, 0), (80, -340), (0, -340), (0, -460), (80, -460)]
            .map { CGPoint(x: $0.0, y: $0.1) })
        letters.closeSubpath()
        let e = Path(ellipseIn: CGRect(x: 0, y: -460, width: 460, height: 460)).subtracting(Path(CGRect(x: 134, y: -230, width: 340, height: 46)))
        letters.addPath(e, transform: CGAffineTransform(translationX: 355, y: 0))
        let n = Path { n in
            n.move(to: .zero)
            n.addLine(to: CGPoint(x: 0, y: -275))
            n.addArc(center: CGPoint(x: 185, y: -275), radius: 185, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            n.addLine(to: CGPoint(x: 370, y: 0))
            n.addLine(to: CGPoint(x: 230, y: 0))
            n.addLine(to: CGPoint(x: 230, y: -275))
            n.addLine(to: CGPoint(x: stem, y: -275))
            n.addLine(to: CGPoint(x: stem, y: 0))
            n.closeSubpath()
        }
        letters.addPath(n, transform: CGAffineTransform(translationX: 1357, y: 0))
        return letters
    }()

    /// Draws the bird standing at `foot`, the bottom left of its stem.
    static func drawBird(in context: GraphicsContext, foot: CGPoint, scale: CGFloat, ink: Color, bill color: Color) {
        let place = CGAffineTransform(translationX: foot.x, y: foot.y).scaledBy(x: scale, y: scale)
        // In one color it's one shape, so no line shows where the two meet.
        if color == ink {
            context.fill(bird.union(bill).applying(place), with: .color(ink))
        } else {
            context.fill(bird.applying(place), with: .color(ink))
            context.fill(bill.applying(place), with: .color(color))
        }
    }
}

/// The name, drawn. `height` is from the foot of the letters to the top of the t.
struct TernName: View {
    var height: CGFloat = 72

    var body: some View {
        let scale = height / TernLetters.nameSize.height
        Canvas { context, size in
            context.fill(TernLetters.others.applying(CGAffineTransform(translationX: 0, y: size.height).scaledBy(x: scale, y: scale)), with: .color(.ink))
            TernLetters.drawBird(in: context, foot: CGPoint(x: TernLetters.birdInName * scale, y: size.height), scale: scale, ink: .ink, bill: .needsYou)
        }
        .frame(width: TernLetters.nameSize.width * scale, height: height)
        .accessibilityElement()
        .accessibilityLabel("Tern")
        .accessibilityAddTraits(.isHeader)
    }
}

/// The bird on its own, `height` from its foot to the top of its head.
struct BirdMark: View {
    var height: CGFloat = 32
    var bill = Color.needsYou

    var body: some View {
        let scale = height / TernLetters.birdSize.height
        Canvas { context, size in
            TernLetters.drawBird(in: context, foot: CGPoint(x: 0, y: size.height), scale: scale, ink: .ink, bill: bill)
        }
        .frame(width: TernLetters.birdSize.width * scale, height: height)
    }
}
