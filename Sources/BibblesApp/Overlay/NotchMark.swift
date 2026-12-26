import SwiftUI

private enum NotchMark: String, CaseIterable {
    case bowTie, bibbles, orbit, mochi
    static let key = "bibbles.notchMark"

    var title: String {
        switch self {
        case .bowTie: return "Bow tie"
        case .bibbles: return "Bibbles"
        case .orbit: return "Orbit"
        case .mochi: return "Mochi"
        }
    }
}

struct SelectedNotchMark: View {
    @AppStorage(NotchMark.key) private var selection = NotchMark.bibbles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hovering: Bool

    var body: some View {
        ZStack {
            MarkArtwork(mark: selection, hovering: hovering)
                .id(selection)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
        .accessibilityHidden(true)
    }
}

private struct MarkArtwork: View {
    let mark: NotchMark
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var active: Bool { hovering && !reduceMotion }

    var body: some View {
        Group {
            switch mark {
            case .bowTie:
                BibblesBowTie(hovering: active)
            case .bibbles:
                Image(nsImage: BibblesBrandIcon.menuBarImage())
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(BibblesBowTie.ivory)
                    .scaleEffect(active ? 1.18 : 1.08)
            case .orbit:
                orbit.rotationEffect(.degrees(active ? -32 : -18))
            case .mochi:
                mochi
            }
        }
        .animation(reduceMotion ? nil : NotchDesign.switching, value: hovering)
    }

    private var orbit: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let ring = Ellipse().trim(from: 0, to: 0.5)
            ZStack {
                Ellipse().stroke(Color(red: 0.69, green: 0.63, blue: 0.95), lineWidth: h * 0.085)
                Circle().fill(LinearGradient(colors: [BibblesBowTie.ivory, Color(red: 0.69, green: 0.61, blue: 1)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: h * 0.92, height: h * 0.92)
                ring.stroke(.black.opacity(0.74), lineWidth: h * 0.18)
                ring.stroke(BibblesBowTie.ivory, lineWidth: h * 0.085)
            }
            .frame(width: h * 1.78, height: h * 0.43)
            .position(x: proxy.size.width / 2, y: h / 2)
        }
    }

    private var mochi: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            ZStack {
                RoundedRectangle(cornerRadius: h * 0.44, style: .continuous)
                    .fill(LinearGradient(colors: [BibblesBowTie.ivory, Color(red: 1, green: 0.79, blue: 0.8)],
                                         startPoint: .top, endPoint: .bottom))
                HStack(spacing: h * 0.32) {
                    Capsule().frame(width: h * 0.14, height: h * 0.32)
                    Capsule().frame(width: h * (active ? 0.26 : 0.14), height: h * (active ? 0.12 : 0.32))
                }
                .foregroundStyle(.black)
                .offset(y: h * 0.04)
            }
            .frame(width: h * 1.36, height: h * 0.92)
            .rotationEffect(.degrees(active ? -8 : 0))
            .position(x: proxy.size.width / 2, y: h / 2)
        }
    }
}

struct NotchMarkPicker: View {
    @AppStorage(NotchMark.key) private var selection = NotchMark.bibbles
    @State private var hovered: NotchMark?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notch style").font(.system(size: 15.5, weight: .medium))
            HStack(spacing: 8) {
                ForEach(NotchMark.allCases, id: \.self) { mark in
                    let selected = selection == mark
                    Button { selection = mark } label: {
                        VStack(spacing: 9) {
                            MarkArtwork(mark: mark, hovering: hovered == mark)
                                .frame(width: 36, height: 18)
                                .frame(height: 24)
                                .accessibilityHidden(true)
                            Text(mark.title).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(selected ? 1 : 0.74))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(.black.opacity(hovered == mark ? 0.38 : 0.62),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? BibblesStyle.accent : .white.opacity(0.1),
                                              lineWidth: selected ? 1.5 : 1)
                        }
                        .overlay(alignment: .topTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(BibblesStyle.accent)
                                    .font(.system(size: 12)).padding(6)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .onHover { inside in
                        if inside { hovered = mark }
                        else if hovered == mark { hovered = nil }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}

/// Concentric glass surfaces with opposing reflections. The specular layer
/// moves on hover while the mark stays optically centered.
struct NotchLens: View {
    let hovering: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(NotchMark.key) private var selection = NotchMark.bibbles

    private var rim: AngularGradient {
        AngularGradient(colors: [
            .white.opacity(0.14), NotchDesign.lavender, .white.opacity(0.28),
            .white.opacity(0.09), .white.opacity(0.18), NotchDesign.mist,
            .white.opacity(0.38), .white.opacity(0.08), .white.opacity(0.14)
        ], center: .center, angle: .degrees(hovering && !reduceMotion ? -15 : 0))
    }

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let hairline = max(1 / scale, h / 58)
            ZStack {
                Capsule().fill(LinearGradient(
                    colors: [Color(red: 0.10, green: 0.10, blue: 0.15), Color(white: 0.025),
                             Color(red: 0.14, green: 0.13, blue: 0.20)],
                    startPoint: .top, endPoint: .bottom))
                Capsule().strokeBorder(rim, lineWidth: hairline)
                ZStack {
                    Capsule().fill(RadialGradient(
                        colors: [Color(red: 0.43, green: 0.42, blue: 0.58),
                                 Color(red: 0.16, green: 0.15, blue: 0.23), Color(white: 0.045)],
                        center: UnitPoint(x: hovering && !reduceMotion ? 0.68 : 0.32, y: -0.12),
                        startRadius: 0, endRadius: h * 0.85))
                    Capsule().strokeBorder(rim, lineWidth: hairline * 1.15)
                    Capsule().inset(by: hairline * 1.5)
                        .strokeBorder(.white.opacity(0.12), lineWidth: hairline)
                        .blur(radius: hairline)
                    ForEach([-1, 1], id: \.self) { side in
                        Ellipse().fill(.white.opacity(hovering ? 0.82 : 0.56))
                            .frame(width: h * 0.24, height: hairline * 1.6)
                            .blur(radius: hairline)
                            .rotationEffect(.degrees(-24))
                            .offset(x: CGFloat(side) * h * 0.36, y: CGFloat(side) * h * 0.4)
                    }
                    if selection == .bibbles {
                        Circle().fill(Color(red: 0.045, green: 0.04, blue: 0.085))
                            .overlay(Circle().strokeBorder(rim, lineWidth: hairline))
                            .frame(width: h * 0.74, height: h * 0.74)
                            .shadow(color: NotchDesign.lavender.opacity(hovering ? 0.56 : 0.28), radius: h * 0.13)
                    }
                    MarkArtwork(mark: selection, hovering: hovering)
                        .frame(width: h, height: h * 0.48)
                        .id(selection)
                        .transition(.opacity)
                }
                .frame(width: h * 1.26, height: h * 0.91)
                .shadow(color: .black.opacity(0.65), radius: hairline, y: hairline)
            }
            .overlay(Capsule().strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0), lineWidth: 1))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: hovering)
        }
        .accessibilityHidden(true)
    }
}
