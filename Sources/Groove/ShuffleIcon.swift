import SwiftUI

/// The shuffle mark as the owner wants it: two curved paths crossing (one passing behind the
/// other), each ending in a solid arrowhead. A shape, so it takes the foreground color of
/// whatever button it sits in (a Canvas drew nothing inside glass buttons). Give it a height and
/// it keeps its proportions.
struct ShuffleIcon: View {
    var body: some View {
        ShuffleShape().aspectRatio(1440 / 880, contentMode: .fit).accessibilityLabel("Shuffle")
    }
}

struct ShuffleShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Design units: a 1440 × 880 box.
        var lines = Path()
        // Top left to bottom right, unbroken.
        lines.move(to: CGPoint(x: 32, y: 117))
        lines.addCurve(to: CGPoint(x: 690, y: 420), control1: CGPoint(x: 400, y: 120), control2: CGPoint(x: 520, y: 200))
        lines.addCurve(to: CGPoint(x: 1290, y: 705), control1: CGPoint(x: 840, y: 610), control2: CGPoint(x: 980, y: 680))
        // Bottom left to top right, with a gap where it passes behind.
        lines.move(to: CGPoint(x: 32, y: 760))
        lines.addCurve(to: CGPoint(x: 545, y: 605), control1: CGPoint(x: 280, y: 760), control2: CGPoint(x: 440, y: 710))
        lines.move(to: CGPoint(x: 712, y: 410))
        lines.addCurve(to: CGPoint(x: 1290, y: 173), control1: CGPoint(x: 860, y: 240), control2: CGPoint(x: 1010, y: 195))
        // Solid arrowheads with softened corners.
        var heads = Path()
        for y in [168.0, 710.0] {
            heads.move(to: CGPoint(x: 1282, y: y - 140))
            heads.addLine(to: CGPoint(x: 1420, y: y))
            heads.addLine(to: CGPoint(x: 1282, y: y + 140))
            heads.closeSubpath()
        }
        // One merged outline: overlapping pieces added as separate paths cancel where they cross.
        let shape = lines.strokedPath(StrokeStyle(lineWidth: 118, lineCap: .round))  // as heavy as the symbols beside it
            .union(heads.strokedPath(StrokeStyle(lineWidth: 60, lineJoin: .round)).union(heads))
        let s = min(rect.width / 1440, rect.height / 880)
        return shape.applying(CGAffineTransform(translationX: rect.midX - 720 * s, y: rect.midY - 440 * s).scaledBy(x: s, y: s))
    }
}

/// The mark as a template image, for places that dim a shape but color an image like its text
/// (glass buttons' and menus' icon slots).
struct ShuffleImage: View {
    var body: some View {
        Image(size: CGSize(width: 43, height: 26)) { context in
            context.fill(ShuffleShape().path(in: CGRect(x: 0, y: 0, width: 43, height: 26)), with: .color(.white))
        }
        .renderingMode(.template)
        .accessibilityHidden(true)
    }
}

/// The Shuffle button label used on album, playlist, mix and library pages.
struct ShuffleLabel: View {
    var body: some View {
        Label { Text("Shuffle") } icon: { ShuffleImage() }
    }
}
