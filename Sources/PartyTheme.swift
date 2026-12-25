import SwiftUI

private struct PartyReducedMotionTestKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var partyReducedMotionForTesting: Bool {
        get { self[PartyReducedMotionTestKey.self] }
        set { self[PartyReducedMotionTestKey.self] = newValue }
    }
}

enum PartyTheme {
    static let cream = Color(red: 1, green: 0.97, blue: 0.89)
    static let coral = Color(red: 0.86, green: 0.24, blue: 0.19)
    // Accessible text/control color; keep coral for decorative accents.
    static let coralText = Color(red: 0.64, green: 0.13, blue: 0.10)
    static let ink = Color(red: 0.22, green: 0.19, blue: 0.18)
    static let lilac = Color(red: 0.81, green: 0.74, blue: 0.95)
    static let yellow = Color(red: 1, green: 0.82, blue: 0.26)
    static let mint = Color(red: 0.67, green: 0.85, blue: 0.72)
}

/// Original house-and-wand mark, drawn as vectors so it stays crisp at header size.
struct PartyBrandMark: View {
    var body: some View {
        Canvas { context, size in
            let transform = CGAffineTransform(scaleX: size.width / 64, y: size.height / 64)
            func draw(_ path: Path, fill: Color? = nil, stroke: Color? = nil, width: CGFloat = 3.5) {
                let scaled = path.applying(transform)
                if let fill { context.fill(scaled, with: .color(fill)) }
                if let stroke {
                    context.stroke(scaled, with: .color(stroke), style: StrokeStyle(lineWidth: width * size.width / 64, lineCap: .round, lineJoin: .round))
                }
            }
            draw(Path { p in
                p.move(to: CGPoint(x: 12, y: 29)); p.addLine(to: CGPoint(x: 29, y: 15))
                p.addLine(to: CGPoint(x: 46, y: 29)); p.addLine(to: CGPoint(x: 46, y: 48))
                p.addQuadCurve(to: CGPoint(x: 41, y: 53), control: CGPoint(x: 46, y: 53))
                p.addLine(to: CGPoint(x: 17, y: 53))
                p.addQuadCurve(to: CGPoint(x: 12, y: 48), control: CGPoint(x: 12, y: 53)); p.closeSubpath()
            }, fill: PartyTheme.mint, stroke: PartyTheme.ink)
            draw(Path { p in
                p.move(to: CGPoint(x: 7, y: 31)); p.addLine(to: CGPoint(x: 29, y: 12)); p.addLine(to: CGPoint(x: 48, y: 28))
            }, stroke: PartyTheme.coral, width: 5)
            draw(Path { p in
                p.move(to: CGPoint(x: 23, y: 52)); p.addLine(to: CGPoint(x: 23, y: 43))
                p.addCurve(to: CGPoint(x: 34, y: 43), control1: CGPoint(x: 23, y: 35), control2: CGPoint(x: 34, y: 35))
                p.addLine(to: CGPoint(x: 34, y: 52)); p.closeSubpath()
            }, fill: PartyTheme.cream)
            draw(Path { p in
                p.move(to: CGPoint(x: 35, y: 39)); p.addLine(to: CGPoint(x: 47, y: 27))
            }, stroke: PartyTheme.ink, width: 5)
            draw(Path { p in
                p.move(to: CGPoint(x: 44, y: 30)); p.addLine(to: CGPoint(x: 47, y: 27))
            }, stroke: PartyTheme.yellow, width: 5)
            draw(Path { p in
                p.move(to: CGPoint(x: 51, y: 4))
                p.addCurve(to: CGPoint(x: 61, y: 15), control1: CGPoint(x: 52, y: 12), control2: CGPoint(x: 54, y: 14))
                p.addCurve(to: CGPoint(x: 51, y: 26), control1: CGPoint(x: 54, y: 16), control2: CGPoint(x: 52, y: 18))
                p.addCurve(to: CGPoint(x: 41, y: 15), control1: CGPoint(x: 50, y: 18), control2: CGPoint(x: 48, y: 16))
                p.addCurve(to: CGPoint(x: 51, y: 4), control1: CGPoint(x: 48, y: 14), control2: CGPoint(x: 50, y: 12)); p.closeSubpath()
            }, fill: PartyTheme.coral)
            draw(Path(ellipseIn: CGRect(x: 7, y: 9, width: 5, height: 5)), fill: PartyTheme.lilac)
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

struct PartyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 17).padding(.horizontal)
            .foregroundStyle(.white).background(PartyTheme.coralText, in: RoundedRectangle(cornerRadius: 19))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

struct PartyHeading: View {
    var eyebrow: String
    var title: String
    var subtitle: String = ""
    var showsBrandMark = false
    @ScaledMetric(relativeTo: .caption) private var brandMarkSize: CGFloat = 25
    init(eyebrow: String, title: String, subtitle: String = "", showsBrandMark: Bool = false) {
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.showsBrandMark = showsBrandMark
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if showsBrandMark { PartyBrandMark().frame(width: brandMarkSize, height: brandMarkSize) }
                Text(eyebrow.uppercased()).font(.caption.weight(.heavy)).tracking(1.7)
                    .fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine).accessibilityLabel(eyebrow)
            Text(title).font(.system(.largeTitle, design: .serif, weight: .black)).foregroundStyle(PartyTheme.coralText).fixedSize(horizontal: false, vertical: true)
            if !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func partyCard() -> some View { padding(20).background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 24)).overlay(RoundedRectangle(cornerRadius: 24).stroke(PartyTheme.ink.opacity(0.1))) }
    func partyPage() -> some View { frame(maxWidth: 720).frame(maxWidth: .infinity).padding().background(PartyTheme.cream) }
}
