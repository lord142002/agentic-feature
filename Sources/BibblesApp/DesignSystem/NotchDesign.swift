import AppKit
import SwiftUI

/// Shared palette and motion for the hardware notch and its expanded surfaces.
enum NotchDesign {
    static let obsidian = Color(red: 9 / 255, green: 9 / 255, blue: 12 / 255)
    static let mist = Color(red: 230 / 255, green: 230 / 255, blue: 250 / 255)
    static let lavender = Color(red: 200 / 255, green: 182 / 255, blue: 1)
    static let ambient = Color(red: 157 / 255, green: 141 / 255, blue: 241 / 255)
    static let primary = Color.white.opacity(0.94)
    static let secondary = Color(red: 161 / 255, green: 161 / 255, blue: 170 / 255)
    static let tertiary = Color(red: 99 / 255, green: 99 / 255, blue: 110 / 255)
    static let hairline = Color.white.opacity(0.09)
    static let surface = Color.white.opacity(0.055)
    static let expansion = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let switching = Animation.spring(response: 0.28, dampingFraction: 0.88)

    static let rim = LinearGradient(colors: [mist.opacity(0.22), lavender.opacity(0.08), .clear],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
}

enum CompanionMode: String, CaseIterable, Identifiable {
    case assistant = "Assistant"
    case espresso = "Espresso"
    case doppio = "Doppio"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .assistant: return "ellipsis.message.fill"
        case .espresso: return "cup.and.saucer.fill"
        case .doppio: return "waveform.circle.fill"
        }
    }
    var accent: Color {
        switch self {
        case .assistant: return NotchDesign.lavender
        case .espresso: return Color(red: 1, green: 0.77, blue: 0.54)
        case .doppio: return Color(red: 0.56, green: 0.89, blue: 0.91)
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .assistant: return "Assistant, questions and context"
        case .espresso: return "Espresso, autonomous agent"
        case .doppio: return "Doppio, live voice and screen awareness"
        }
    }
}

/// A horizontal top edge joins the MacBook camera housing. Concave shoulders
/// turn into vertical sides with continuous tangents; the lower corners use a
/// continuous cubic curve. On a display with no notch, use a full capsule.
struct HardwareNotchShape: Shape {
    var attached: Bool
    var radius: CGFloat = 25
    var shoulder: CGFloat = 13
    var bridgeWidth: CGFloat = 0
    var bridgeHeight: CGFloat = 0
    var lensFraction: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        if bridgeWidth > 0, bridgeWidth < rect.width, (bridgeHeight > 0 || lensFraction > 0) {
            return bridgedPath(in: rect)
        }
        guard attached else { return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect) }
        let ear = min(shoulder, rect.width / 8, rect.height / 4)
        let r = min(radius, (rect.width - 2 * ear) / 2, (rect.height - ear) / 2)
        let left = rect.minX + ear, right = rect.maxX - ear
        let top = rect.minY, bottom = rect.maxY
        let k = r * 0.45
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: top))
        p.addLine(to: CGPoint(x: rect.maxX, y: top))
        p.addCurve(to: CGPoint(x: right, y: top + ear),
                   control1: CGPoint(x: right + ear * 0.35, y: top),
                   control2: CGPoint(x: right, y: top + ear * 0.35))
        p.addLine(to: CGPoint(x: right, y: bottom - r))
        p.addCurve(to: CGPoint(x: right - r, y: bottom),
                   control1: CGPoint(x: right, y: bottom - r + k),
                   control2: CGPoint(x: right - r + k, y: bottom))
        p.addLine(to: CGPoint(x: left + r, y: bottom))
        p.addCurve(to: CGPoint(x: left, y: bottom - r),
                   control1: CGPoint(x: left + r - k, y: bottom),
                   control2: CGPoint(x: left, y: bottom - r + k))
        p.addLine(to: CGPoint(x: left, y: top + ear))
        p.addCurve(to: CGPoint(x: rect.minX, y: top),
                   control1: CGPoint(x: left, y: top + ear * 0.35),
                   control2: CGPoint(x: left - ear * 0.35, y: top))
        p.closeSubpath()
        return p
    }

    private func bridgedPath(in rect: CGRect) -> Path {
        let inset = min(bridgeHeight, rect.height * 0.75)
        let stemLeft = rect.midX - bridgeWidth / 2
        let stemRight = rect.midX + bridgeWidth / 2
        let join = rect.minY + inset
        let curve = min(shoulder, (rect.height - inset) / (3 - lensFraction))
        let r = min(radius, (rect.height - inset - curve) / (2 - lensFraction), rect.width / 2)
        // At rest the shoulder is a quarter-circle. Its tangents rotate into
        // the horizontal bridge as the sides of the panel spread outward.
        let run = (rect.width - bridgeWidth) / 2
        let dx = run * 0.552285 * lensFraction
        let dy = curve * lensFraction
        let bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: stemLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: stemRight, y: rect.minY))
        path.addLine(to: CGPoint(x: stemRight, y: join))
        path.addCurve(to: CGPoint(x: rect.maxX, y: join + curve),
                      control1: CGPoint(x: stemRight + dx, y: join + curve - dy),
                      control2: CGPoint(x: rect.maxX, y: join + 0.447715 * dy))
        path.addLine(to: CGPoint(x: rect.maxX, y: bottom - r))
        let k = r * (2 / 3.0 - 0.114382 * lensFraction)
        path.addCurve(to: CGPoint(x: rect.maxX - r, y: bottom),
                      control1: CGPoint(x: rect.maxX, y: bottom - r + k),
                      control2: CGPoint(x: rect.maxX - r + k, y: bottom))
        path.addLine(to: CGPoint(x: rect.minX + r, y: bottom))
        path.addCurve(to: CGPoint(x: rect.minX, y: bottom - r),
                      control1: CGPoint(x: rect.minX + r - k, y: bottom),
                      control2: CGPoint(x: rect.minX, y: bottom - r + k))
        path.addLine(to: CGPoint(x: rect.minX, y: join + curve))
        path.addCurve(to: CGPoint(x: stemLeft, y: join),
                      control1: CGPoint(x: rect.minX, y: join + 0.447715 * dy),
                      control2: CGPoint(x: stemLeft - dx, y: join + curve - dy))
        path.addLine(to: CGPoint(x: stemLeft, y: rect.minY))
        path.closeSubpath()
        return path
    }

}

struct NotchGlass: View {
    let attached: Bool
    var radius: CGFloat = 25
    var shoulder: CGFloat = 13
    var bridgeWidth: CGFloat = 0
    var bridgeHeight: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = HardwareNotchShape(attached: attached, radius: radius, shoulder: shoulder, bridgeWidth: bridgeWidth, bridgeHeight: bridgeHeight)
        ZStack {
            if reduceTransparency {
                shape.fill(NotchDesign.obsidian)
            } else if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular.tint(NotchDesign.obsidian.opacity(0.62)), in: shape)
            } else {
                NotchVisualEffect().clipShape(shape)
                shape.fill(NotchDesign.obsidian.opacity(0.78))
            }
            if attached {
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipShape(shape)
            }
            shape.stroke(NotchDesign.rim, lineWidth: 1)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

private struct NotchVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct IslandControlGlass<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *), !reduceTransparency {
            content.glassEffect(.regular.tint(tint.opacity(0.20)).interactive(), in: shape)
        } else {
            content.background(tint.opacity(0.16), in: shape)
                .overlay(shape.stroke(tint.opacity(0.22), lineWidth: 0.75))
        }
    }
}

extension View {
    func islandGlass<S: Shape>(_ tint: Color, in shape: S) -> some View {
        modifier(IslandControlGlass(shape: shape, tint: tint))
    }
}

struct NotchModeSwitcher: View {
    let selection: CompanionMode
    let onSelect: (CompanionMode) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            Picker("Mode", selection: Binding(get: { selection }, set: { mode in
                withAnimation(reduceMotion ? nil : NotchDesign.switching) { onSelect(mode) }
            })) {
                ForEach(CompanionMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selection.symbol)
                    .foregroundStyle(selection.accent)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30).lensInset(Circle(), tint: selection.accent, selected: true)
                Text(selection.rawValue).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(NotchDesign.primary)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Switch modes")
        .accessibilityLabel("Switch modes, " + selection.rawValue)
    }
}

struct HistoryModeLinks: View {
    let select: (CompanionMode) -> Void
    @State private var hovered: CompanionMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CompanionMode.allCases) { mode in
                Button { select(mode) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: mode.symbol).foregroundStyle(mode.accent)
                            .scaleEffect(hovered == mode && !reduceMotion ? 1.12 : 1)
                        Text(mode.rawValue).foregroundStyle(NotchDesign.primary)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(hovered == mode ? mode.accent.opacity(0.14) : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = mode } else if hovered == mode { hovered = nil }
                }
                .help(mode.accessibilityDescription)
            }
        }
        .padding(4)
        .background(NotchDesign.surface, in: Capsule())
        .animation(reduceMotion ? nil : NotchDesign.switching, value: hovered)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

struct NotchIconButton: View {
    let symbol: String
    let title: String
    var selected = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? NotchDesign.lavender : NotchDesign.secondary)
                .frame(width: 30, height: 30)
                .lensInset(Circle(), selected: hovered || selected)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A fixed material backing keeps the window blur independent of the animated mask.
private struct LensPanel<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.background {
            ZStack {
                if !opaque { NotchVisualEffect() }
                NotchDesign.obsidian.opacity(opaque ? 1 : 0.85)
                LinearGradient(colors: [.black, .clear, NotchDesign.lavender.opacity(0.055)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [NotchDesign.mist.opacity(0.105), .clear],
                               center: UnitPoint(x: 0.18, y: 0.22), startRadius: 0, endRadius: 185)
                RadialGradient(colors: [tint.opacity(0.10), .clear],
                               center: UnitPoint(x: 0.91, y: 1.12), startRadius: 0, endRadius: 215)
            }.allowsHitTesting(false)
        }
        .overlay {
            shape.stroke(NotchDesign.reflection, lineWidth: contrast == .increased ? 3 : 2 / scale)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
    }
}

extension NotchDesign {
    static let reflection = LinearGradient(
        stops: [.init(color: mist.opacity(0.16), location: 0),
                .init(color: .white.opacity(0.76), location: 0.16),
                .init(color: lavender.opacity(0.28), location: 0.32),
                .init(color: mist.opacity(0.08), location: 0.52),
                .init(color: lavender.opacity(0.26), location: 0.75),
                .init(color: mist.opacity(0.68), location: 0.88),
                .init(color: lavender.opacity(0.15), location: 1)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    func lensPanel<S: Shape>(_ shape: S, tint: Color) -> some View {
        modifier(LensPanel(shape: shape, tint: tint))
    }

    func lensInset<S: InsettableShape>(_ shape: S, tint: Color = NotchDesign.lavender,
                                      selected: Bool = false) -> some View {
        background {
            shape.fill(LinearGradient(colors: [.white.opacity(0.075), .black.opacity(0.21), tint.opacity(0.055)],
                                      startPoint: .top, endPoint: .bottom))
                .background(tint.opacity(selected ? 0.16 : 0.02), in: shape)
                .overlay(shape.strokeBorder(NotchDesign.reflection, lineWidth: 0.8).opacity(selected ? 0.95 : 0.46))
                .allowsHitTesting(false)
        }
    }

    func lensButton(_ tint: Color) -> some View {
        background {
            Capsule().fill(LinearGradient(colors: [.white.opacity(0.42), .clear, .black.opacity(0.12)],
                                           startPoint: .top, endPoint: .bottom))
                .background(tint, in: Capsule())
                .overlay(Capsule().strokeBorder(NotchDesign.reflection, lineWidth: 1))
                .allowsHitTesting(false)
        }
    }
}
