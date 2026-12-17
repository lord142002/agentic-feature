#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import SwiftUI

/// The narrow, floating surfaces use their own contrast pairs. A lavender
/// button has dark text in either appearance. Status is also conveyed by shape.
struct AgentPalette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    static let lavender = Color(red: 0.778, green: 0.708, blue: 1.0)
    static let ink = Color(red: 0.125, green: 0.092, blue: 0.212)
    static let violet = Color(red: 0.372, green: 0.264, blue: 0.69)
    static let lilac = Color(red: 0.866, green: 0.82, blue: 1)
    var accent: Color { dark ? Self.lavender : Self.violet }
    var text: Color { dark ? Color(red: 0.968, green: 0.955, blue: 1) : Self.ink }
    var muted: Color { dark ? Color(red: 0.745, green: 0.72, blue: 0.823) : Color(red: 0.375, green: 0.346, blue: 0.454) }
    var amber: Color { dark ? .orange : Color(red: 0.55, green: 0.29, blue: 0.02) }
    var edge: Color { dark ? Self.lilac.opacity(0.16) : Self.violet.opacity(0.15) }
    var tray: Color { dark ? Self.lavender.opacity(0.085) : Self.violet.opacity(0.065) }
    var field: Color { dark ? Color(red: 0.105, green: 0.093, blue: 0.145) : Color.white.opacity(0.88) }
    var raised: Color { dark ? Self.lavender.opacity(0.19) : .white }
    var background: LinearGradient {
        let colors = dark ? [Color(red: 0.167, green: 0.145, blue: 0.226), Color(red: 0.097, green: 0.085, blue: 0.136)]
                          : [Color(red: 0.977, green: 0.967, blue: 1), Color(red: 0.935, green: 0.92, blue: 0.989)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static var button: LinearGradient {
        LinearGradient(colors: [lilac, lavender], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct AgentPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

/// A single continuous waveform with a soft, tapered envelope. Only this
/// small region redraws at the meter rate. No audio samples are retained.
struct AgentVoiceRibbon: View {
    let levels: [CGFloat]
    let phase: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let palette = AgentPalette(scheme)
        let energy = min(1, max(0, levels.max() ?? 0))
        let active = reduced ? 0.48 : energy
        let clock = reduced ? 0.0 : phase
        Canvas { context, size in
            let center = size.height / 2
            let colors: [Color] = [palette.accent, palette.dark ? Color(red: 0.82, green: 0.67, blue: 1)
                                                     : Color(red: 0.61, green: 0.388, blue: 0.915),
                                    palette.dark ? Color(red: 0.6, green: 0.63, blue: 1)
                                                 : Color(red: 0.442, green: 0.408, blue: 0.866)]
            for band in (0..<3).reversed() {
                var curve = Path()
                let height = size.height * (0.015 + 0.41 * active) * (1 - 0.10 * Double(band))
                for index in 0...160 {
                    let t = Double(index) / 160
                    let x = size.width * t
                    let envelope = pow(sin(.pi * t), 1.8)
                    let theta = 2 * .pi * t * (2.12 + 0.23 * Double(band)) + clock + Double(band) * 1.4
                    let y = center + height * envelope * (0.76 * sin(theta) + 0.24 * sin(2 * theta + t))
                    let p = CGPoint(x: x, y: y)
                    if index == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
                }
                let color = colors[band]
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [color.opacity(0.04), color, color, color.opacity(0.04)]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                context.stroke(curve, with: shading, style: StrokeStyle(lineWidth: band == 0 ? 2.3 : 1.55, lineCap: .round))
                curve.closeSubpath()
                context.fill(curve, with: .color(color.opacity(0.09)))
            }
        }
        .background(EllipticalGradient(colors: [palette.accent.opacity(0.10 + 0.07 * active), .clear],
                                       center: .center, startRadiusFraction: 0, endRadiusFraction: 0.49))
        .opacity(reduced ? 0.52 + 0.48 * energy : 1)
        .accessibilityHidden(true)
    }
}

struct AgentLiveButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(AgentPalette.ink)
            .padding(.horizontal, 17).frame(height: 34)
            .background(Color(red: 1, green: 0.91, blue: 0.94), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.8))
            .shadow(color: AgentPalette.violet.opacity(0.15), radius: 4, y: 2)
            .fixedSize()
        }
        .buttonStyle(AgentPressStyle())
        .accessibilityIdentifier("bibbles.live.control")
    }
}
#endif
