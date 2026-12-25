#if canImport(SwiftUI)
import SwiftUI

/// The same scalable task picture is used by the app and its widget.
struct PartyIcon: View {
    var symbol: String
    var index: Int = 0
    var size: CGFloat = 72
    var body: some View {
        let scale = size / 72
        ZStack {
            RoundedRectangle(cornerRadius: 20 * scale).fill([Color(red: 0.81, green: 0.74, blue: 0.95), Color(red: 1, green: 0.82, blue: 0.26), Color(red: 0.67, green: 0.85, blue: 0.72)][abs(index) % 3]).rotationEffect(.degrees(-7))
            Image(systemName: symbol).font(.system(size: 30 * scale, weight: .bold)).rotationEffect(.degrees(-8))
            Image(systemName: "sparkle").font(.system(size: 15 * scale, weight: .heavy)).foregroundStyle(Color(red: 0.86, green: 0.24, blue: 0.19)).offset(x: 23 * scale, y: -22 * scale)
            Circle().fill(Color(red: 0.86, green: 0.24, blue: 0.19)).frame(width: 7 * scale, height: 7 * scale).offset(x: -23 * scale, y: 23 * scale)
        }.frame(width: size, height: size).foregroundStyle(Color(red: 0.22, green: 0.19, blue: 0.18)).accessibilityHidden(true)
    }
}
#endif
