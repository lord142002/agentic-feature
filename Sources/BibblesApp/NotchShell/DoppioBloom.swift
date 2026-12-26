#if BIBBLES_DEVELOPER
import SwiftUI

@MainActor
final class DoppioMeter: ObservableObject {
    static let preview = DoppioMeter()
    static let live = DoppioMeter()
    @Published private(set) var level = 0.0

    func update(_ rms: Double?, speech: Bool) {
        // Compress quiet speech into the visible range. Fall back to VAD on
        // WebRTC versions that omit the local audio source statistic.
        let target: Double
        if let rms, rms.isFinite {
            target = min(1, sqrt(max(0, rms - 0.006) * 5))
        } else {
            target = speech ? 0.55 : 0
        }
        let next = level + (target - level) * (target > level ? 0.85 : 0.46)
        let value = next < 0.01 ? 0 : next
        if level != value { level = value }
    }

    func reset() { level = 0 }
}

struct DoppioBloom: View {
    let phase: DoppioPresentation
    let level: CGFloat
    let muted: Bool
    let simulated: Bool
    @ObservedObject var meter: DoppioMeter
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let still = muted || phase == .paused
        let focus = phase == .thinking ? 0.38 : phase == .writing ? 0.19 : 0.0
        TimelineView(.animation(minimumInterval: phase == .idle ? 1/24 : 1/60, paused: reduced || still)) { tick in
            let time = reduced ? 0 : tick.date.timeIntervalSinceReferenceDate
            let input = simulated ? max(level, 0.32 + 0.24 * sin(time * 4)) : meter.level
            let energy = still ? 0 : max(focus, input)
            SilkBloom(time: time * 0.55, energy: energy, reduced: reduced)
                .animation(reduced ? nil : .easeOut(duration: 0.115), value: energy)
        }
        .saturation(still ? 0.22 : 1)
        .opacity(still ? 0.65 : 1)
        .accessibilityHidden(true)
    }
}

/// A pleated ribbon. Each strand is a closed curve. Its inner
/// and outer edges twist in opposite directions around a shared aperture.
struct SilkBloom: View, Animatable {
    let time: Double
    var energy: Double
    let reduced: Bool
    var animatableData: Double {
        get { energy }
        set { energy = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            let e = reduced ? 0 : energy
            let turn = 0.45 * sin(time * 0.67) + e * 0.3
            let mint = Color(red: 0.48, green: 1, blue: 0.91)
            let lilac = Color(red: 0.77, green: 0.67, blue: 1)
            let rose = Color(red: 1, green: 0.76, blue: 0.88)
            let bounds = CGRect(x: -r, y: -r, width: 2*r, height: 2*r)
            ctx.fill(Path(ellipseIn: bounds), with: .radialGradient(
                Gradient(colors: [lilac.opacity(0.1 + 0.24 * energy), .clear]),
                center: .zero, startRadius: 0, endRadius: r))
            let silk = GraphicsContext.Shading.conicGradient(
                Gradient(colors: [mint, .white, mint, .blue, lilac, rose, .white, lilac, mint]),
                center: .zero, angle: .radians(turn))
            ctx.blendMode = .plusLighter
            for strand in 0...36 {
                let u = Double(strand) / 36
                let twist = turn + 1.24 * u
                let shift = time + u * 2.8
                let radius = r * (0.52 + 0.13 * u + 0.09 * e)
                var path = Path()
                for i in 0..<80 {
                    let a = Double(i) * .pi / 40
                    let fold = (0.19 + 0.05 * e) * sin(3*a + shift)
                    let depth = 1 + fold + 0.07 * cos(2*a - shift)
                    let x = radius * depth * cos(a)
                    let y = radius * depth * sin(a) * (0.46 + 0.43 * u)
                    let point = CGPoint(x: x*cos(twist) - y*sin(twist), y: x*sin(twist) + y*cos(twist))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
                ctx.opacity = 0.006 + 0.003 * energy
                ctx.fill(path, with: silk)
                ctx.opacity = strand == 36 || strand == 0 ? 0.86 : 0.2 + 0.12 * cos(11*u + time)
                ctx.stroke(path, with: silk, style: StrokeStyle(lineWidth: max(0.5, r/80), lineJoin: .round))
            }
        }
    }
}
#endif
