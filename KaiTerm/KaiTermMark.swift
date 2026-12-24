import SwiftUI

struct KaiTermMark: View {
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.318, green: 0.384, blue: 0.498), Color(red: 0.141, green: 0.188, blue: 0.278)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.067, green: 0.094, blue: 0.153), Color(red: 0.008, green: 0.024, blue: 0.09)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .padding(size * 0.045)
            VStack {
                Spacer()
                WaveShape()
                    .fill(
                        LinearGradient(
                            colors: [KaiTermPalette.terminal, KaiTermPalette.accent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: size * 0.22)
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
            HStack(spacing: size * 0.06) {
                Image(systemName: "chevron.right")
                    .font(.system(size: size * 0.24, weight: .bold))
                    .foregroundStyle(.white)
                Capsule()
                    .fill(KaiTermPalette.terminal)
                    .frame(width: size * 0.18, height: size * 0.04)
                    .offset(y: size * 0.09)
            }
            .offset(x: -size * 0.06, y: -size * 0.08)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct WaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY * 0.72))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY * 0.35),
            control1: CGPoint(x: rect.width * 0.28, y: rect.maxY),
            control2: CGPoint(x: rect.width * 0.72, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
