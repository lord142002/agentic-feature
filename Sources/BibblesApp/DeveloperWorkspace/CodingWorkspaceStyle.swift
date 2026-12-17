import AppKit
import SwiftUI

enum CodingWorkspaceStyle {
    static let windowColor = NSColor(srgbRed: 0.043, green: 0.047, blue: 0.067, alpha: 1)
    static let window = Color(nsColor: windowColor)
    static let sidebar = Color(red: 0.035, green: 0.039, blue: 0.055)
    static let well = Color(red: 0.030, green: 0.034, blue: 0.053)
    static let card = Color(red: 0.064, green: 0.067, blue: 0.095)
    static let line = Color.white.opacity(0.10)
    static let ink = Color(red: 0.95, green: 0.94, blue: 0.99)
    static let secondary = Color(red: 0.70, green: 0.70, blue: 0.78)
    static let muted = Color(red: 0.57, green: 0.57, blue: 0.65)
    static let lavender = Color(red: 0.765, green: 0.714, blue: 1.0)
    static let warning = Color(red: 1.0, green: 0.79, blue: 0.51)
    static let addition = Color(red: 0.56, green: 0.87, blue: 0.70)
    static let removal = Color(red: 1.0, green: 0.63, blue: 0.68)
    static let selected = BibblesStyle.accent.opacity(0.14)
    static let gradient = LinearGradient(colors: [BibblesStyle.accent, BibblesStyle.accentSecondary],
                                         startPoint: .leading, endPoint: .trailing)

    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func code(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

struct CodingCard: ViewModifier {
    var radius: CGFloat = 14
    var fill = CodingWorkspaceStyle.card
    var border = CodingWorkspaceStyle.line

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(fill, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct CodingButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }

    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        CodingButtonBody(label: configuration.label, kind: kind, enabled: enabled,
                         isPressed: configuration.isPressed, highContrast: contrast == .increased)
    }
}

private struct CodingButtonBody<Label: View>: View {
    let label: Label
    let kind: CodingButtonStyle.Kind
    let enabled: Bool
    let isPressed: Bool
    let highContrast: Bool
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        label
            .font(CodingWorkspaceStyle.font(12, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(kind == .primary ? Color.black.opacity(0.9) : CodingWorkspaceStyle.ink)
            .padding(.horizontal, kind == .quiet ? 9 : 12)
            .frame(minHeight: 32)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(outline, lineWidth: 1).allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.46)
            .onHover { hovered = $0 }
    }

    private var background: AnyShapeStyle {
        switch kind {
        case .primary:
            return AnyShapeStyle(hovered && !isPressed ? CodingWorkspaceStyle.lavender : BibblesStyle.accent)
        case .secondary:
            return AnyShapeStyle(Color.white.opacity(isPressed ? 0.12 : hovered ? 0.09 : 0.055))
        case .quiet:
            return AnyShapeStyle(Color.white.opacity(isPressed ? 0.10 : hovered ? 0.075 : 0))
        }
    }

    private var outline: Color {
        if kind == .quiet && !hovered && !highContrast { return .clear }
        return .white.opacity(highContrast ? 0.32 : kind == .primary ? 0.28 : 0.10)
    }
}

struct CodingSurfaceTitle: View {
    let title: String
    let icon: String
    var tint = CodingWorkspaceStyle.lavender

    var body: some View {
        Label {
            Text(title).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: icon).foregroundStyle(tint)
        }
        .font(CodingWorkspaceStyle.font(13, weight: .semibold))
        .foregroundStyle(CodingWorkspaceStyle.ink)
    }
}
