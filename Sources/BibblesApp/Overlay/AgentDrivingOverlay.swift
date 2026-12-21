#if BIBBLES_DEVELOPER
import AppKit
import Combine
import SwiftUI

/// Saying each step out loud while the Screen agent works: its "summary" for the look
/// ("I'll open Highlight Cells Rules."), in Bibbles' voice. On unless turned off in
/// Settings → Developer.
enum AgentNarration {
    static let key = "bibbles.dev.agentNarration"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Lines are said while the task looks, decides and acts, not after it stopped.
    static func speaks(during phase: ScreenAgentSession.Phase) -> Bool {
        switch phase {
        case .looking, .planning, .running: return true
        default: return false
        }
    }
}

/// Whether Bibbles' voice is playing right now: the bar's sound wave moves while it speaks.
@MainActor
final class AgentVoiceActivity: ObservableObject {
    static let shared = AgentVoiceActivity()
    @Published var speaking = false
}

/// While the Screen agent works (looks, decides, clicks), a glowing violet pill hangs under the
/// notch in place of the big island: Bibbles' logo, a sound wave that moves while it speaks,
/// "Bibbles is working…", the step in its own words (said out loud too) and "esc to stop".
/// A violet frame with round corners runs round the screen's edges, so it's clear Bibbles has the
/// screen. Neither takes clicks (they reach the app underneath) and neither is in Bibbles' screenshots.
@MainActor
final class AgentDrivingOverlay {
    /// Small and quiet, like the system's own notch activity: 20 Dec feedback, the first pill was too big.
    /// 424, not 400: room for the model line's longest form ("… · medium task · medium thinking", 21 Dec).
    static let pillWidth: CGFloat = 424
    static let pillHeight: CGFloat = 40
    /// With the model line under the step (model · task size · thinking, asked for, 21 Dec).
    static let pillHeightWithModel: CGFloat = 52
    /// Room round the pill for its glow.
    static let margin: CGFloat = 14
    /// Space between the camera notch (or the top of the screen) and the pill.
    static let gap: CGFloat = 6

    private var bar: NSPanel?
    private var glows: [NSPanel] = []
    private weak var session: ScreenAgentSession?
    /// The frame comes in when the task first moves the pointer or types.
    private var controlWatch: AnyCancellable?
    /// Shown, or on its way in: a hide that is still fading out is turned round by `show`.
    private var showing = false

    var isShown: Bool { showing }

    /// Shows the pill and the frame for this task (again after a question was answered).
    func show(for session: ScreenAgentSession) {
        if self.session !== session || bar == nil {
            self.session = session
            bar?.orderOut(nil)
            bar = makeBar(for: session)
            showing = false
            glows.forEach { $0.orderOut(nil) }
            glows = []
            controlWatch = session.$takesControl.removeDuplicates().dropFirst().sink { [weak self, weak session] takes in
                Task { @MainActor in
                    guard takes, let self, let session, self.session === session, self.showing, self.glows.isEmpty else { return }
                    self.showGlow()
                }
            }
        }
        guard let bar, !showing else { return }
        showing = true
        if !bar.isVisible { placeBar(bar) }
        fadeIn(bar)
        // Only while Bibbles has the pointer or keyboard (a drawing, a script, files: no frame).
        guard session.takesControl else { return }
        // Fading out from a moment ago: bring the same frame back; otherwise draw it afresh
        // (on the screen the user is on now).
        if !glows.isEmpty, glows.allSatisfy(\.isVisible) {
            glows.forEach { fadeIn($0) }
        } else {
            showGlow()
        }
    }

    /// The task looks, decides or acts: the pointer shows its rings while Bibbles decides.
    func phaseChanged(_ phase: ScreenAgentSession.Phase) {
        switch phase {
        case .looking, .planning: AgentPointerController.shared.think()
        default: break
        }
    }

    /// `finished`: the task is over, so Bibbles' pointer goes too.
    func hide(finished: Bool) {
        showing = false
        if let bar, bar.isVisible { fadeOut(bar) }
        glows.forEach { fadeOut($0) }
        if finished {
            AgentPointerController.shared.hide()
            controlWatch = nil
            session = nil
        }
    }

    // MARK: Pill

    /// Space above the pill inside its window: the notch and the gap, at most the glow's margin
    /// (the window never reaches above the screen).
    private static func topPad(notchHeight: CGFloat) -> CGFloat {
        min(margin, notchHeight + gap)
    }

    private func makeBar(for session: ScreenAgentSession) -> NSPanel {
        let screen = NotchGeometry.preferredScreen()
        let notchHeight = screen.flatMap(NotchGeometry.notchRect(on:))?.height ?? 0
        let topPad = Self.topPad(notchHeight: notchHeight)
        let panel = Self.panel(level: NSWindow.Level(rawValue: NotchGeometry.overlayLevel.rawValue + 1))
        let size = NSSize(width: Self.pillWidth + 2 * Self.margin, height: topPad + Self.pillHeightWithModel + Self.margin)
        panel.setContentSize(size)
        let view = AgentDrivingBarView(session: session, voice: AgentVoiceActivity.shared, topPad: topPad)
            .frame(width: size.width, height: size.height, alignment: .top)
        panel.contentView = NSHostingView(rootView: view)
        return panel
    }

    /// Under the camera notch (or at the top of the screen without one), centred on it.
    private func placeBar(_ panel: NSPanel) {
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let notch = NotchGeometry.notchRect(on: screen)
        let notchHeight = notch?.height ?? 0
        let size = panel.frame.size
        let centre = notch?.midX ?? screen.frame.midX
        // The pill's top sits `gap` below the notch; the window starts `topPad` above it.
        let pillTop = screen.frame.maxY - notchHeight - Self.gap
        let windowTop = pillTop + Self.topPad(notchHeight: notchHeight)
        panel.setFrame(NSRect(x: (centre - size.width / 2).rounded(), y: (windowTop - size.height).rounded(),
                              width: size.width, height: size.height), display: true)
    }

    // MARK: Frame round the screen

    /// Four thin windows along the edges of the screen Bibbles works on. Each draws its own part of
    /// one rounded frame the size of the screen, so the corners join up round, with no seams.
    private func showGlow() {
        glows.forEach { $0.orderOut(nil) }
        glows = []
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = screen.frame
        for rect in AgentEdgeFrame.strips(in: frame) {
            let panel = Self.panel(level: NotchGeometry.overlayLevel)
            panel.setFrame(rect, display: false)
            // Where the strip sits on the screen, from the screen's top-left corner.
            let origin = CGPoint(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY)
            panel.contentView = NSHostingView(rootView: AgentGlowStrip(screenSize: frame.size, origin: origin))
            panel.alphaValue = 0
            fadeIn(panel)
            glows.append(panel)
        }
    }

    // MARK: Windows

    private static func panel(level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        // Clicks go to the app underneath.
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    /// From hidden, or from wherever a fade-out had got to.
    private func fadeIn(_ panel: NSPanel) {
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !panel.isVisible {
            panel.alphaValue = animate ? 0 : 1
            panel.orderFrontRegardless()
        }
        guard animate else { panel.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func fadeOut(_ panel: NSPanel) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                // Shown again meanwhile: it stays.
                guard panel.alphaValue < 0.05 else { return }
                panel.orderOut(nil)
            }
        })
    }
}

/// Bibbles' working colours: violet #a18cff, a lighter lilac and a deeper violet.
enum AgentDrivingColors {
    static let violet = Color(red: 0.631, green: 0.549, blue: 1.0)
    static let lilac = Color(red: 0.86, green: 0.82, blue: 1.0)
    static let deep = Color(red: 0.42, green: 0.30, blue: 1.0)
    /// The step's words under the title.
    static let subtext = Color(red: 0.72, green: 0.69, blue: 0.86)
    /// The model line under the step: violet, so it reads as a label, not as the step.
    static let modelText = violet.opacity(0.9)
}

/// The pill: Bibbles' logo in a violet orb, the sound wave, "Bibbles is working…" with the step
/// under it, and "esc to stop".
private struct AgentDrivingBarView: View {
    @ObservedObject var session: ScreenAgentSession
    @ObservedObject var voice: AgentVoiceActivity
    /// Space above the pill (the notch and a small gap).
    let topPad: CGFloat
    @State private var glow = false

    private var title: String {
        if case .stopping = session.phase { return "Stopping…" }
        return "Bibbles is working…"
    }

    private var line: String {
        if case .stopping = session.phase { return "Finishing the step it's on" }
        let text = session.planSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Looking at the screen…" : text
    }

    /// "Gemini 3.8 Flash · medium task · low thinking": the model planning this look, and how hard it thinks.
    private var modelLine: String? {
        let note = (session.modelNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? nil : note
    }

    var body: some View {
        HStack(spacing: 0) {
            AgentOrb(size: 26, glowing: glow)
                .padding(.leading, 7)
            AgentVoiceWave(speaking: voice.speaking)
                .frame(width: 36, height: 16)
                .padding(.leading, 9)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(AgentDrivingColors.subtext)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .id(line)
                    .transition(.opacity)
                if let modelLine {
                    Text(modelLine)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AgentDrivingColors.modelText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(modelLine)
                        .transition(.opacity)
                }
            }
            .padding(.leading, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            (Text("esc").fontWeight(.bold).foregroundColor(.white)
                + Text(" to stop").foregroundColor(AgentDrivingColors.subtext))
                .font(.system(size: 11))
                .fixedSize()
                .padding(.leading, 10)
                .padding(.trailing, 15)
        }
        .frame(width: AgentDrivingOverlay.pillWidth,
               height: modelLine == nil ? AgentDrivingOverlay.pillHeight : AgentDrivingOverlay.pillHeightWithModel)
        .background(AgentPillBackground(glow: glow))
        .padding(.top, topPad)
        .padding(.horizontal, AgentDrivingOverlay.margin)
        .padding(.bottom, AgentDrivingOverlay.margin)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: line)
        .animation(.easeInOut(duration: 0.25), value: modelLine)
        .onAppear {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(line). \(modelLine.map { $0 + ". " } ?? "")Press Escape to stop.")
    }
}

/// Dark glass with a glowing violet rim, brightest at the lower left and the upper right.
private struct AgentPillBackground: View {
    let glow: Bool

    private static let rim = AngularGradient(gradient: Gradient(stops: [
        .init(color: AgentDrivingColors.violet.opacity(0.45), location: 0),
        .init(color: AgentDrivingColors.violet.opacity(0.2), location: 0.16),
        .init(color: AgentDrivingColors.lilac.opacity(0.7), location: 0.40),
        .init(color: AgentDrivingColors.violet.opacity(0.45), location: 0.55),
        .init(color: AgentDrivingColors.violet.opacity(0.18), location: 0.70),
        .init(color: AgentDrivingColors.lilac.opacity(0.7), location: 0.88),
        .init(color: AgentDrivingColors.violet.opacity(0.45), location: 1)
    ]), center: .center)

    var body: some View {
        let shape = Capsule(style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(red: 0.045, green: 0.035, blue: 0.09), Color.black],
                                      startPoint: .top, endPoint: .bottom))
            // A faint violet light behind the orb.
            shape.fill(RadialGradient(colors: [AgentDrivingColors.violet.opacity(0.16), .clear],
                                      center: UnitPoint(x: 0.04, y: 0.5), startRadius: 0, endRadius: 70))
            // A hairline of glass along the top.
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0)], startPoint: .top, endPoint: .center),
                               lineWidth: 0.8)
            shape.strokeBorder(Self.rim, lineWidth: 1)
        }
        .shadow(color: AgentDrivingColors.violet.opacity(glow ? 0.35 : 0.22), radius: glow ? 9 : 6)
    }
}

/// Bibbles' own logo in a glowing violet orb.
private struct AgentOrb: View {
    let size: CGFloat
    let glowing: Bool

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red: 0.58, green: 0.47, blue: 1.0),
                                                  Color(red: 0.36, green: 0.22, blue: 0.86),
                                                  Color(red: 0.16, green: 0.08, blue: 0.42)],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 1, endRadius: size * 0.72))
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            if let logo = BibblesBrandIcon.logo {
                Image(nsImage: logo)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: size * 0.52)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: AgentDrivingColors.violet.opacity(glowing ? 0.55 : 0.3), radius: glowing ? 5 : 3)
        .accessibilityHidden(true)
    }
}

/// A violet sound wave: it moves while Bibbles speaks and breathes softly while it's quiet.
private struct AgentVoiceWave: View {
    let speaking: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(AgentWaveShape.heights.indices, id: \.self) { index in
                    Capsule()
                        .fill(LinearGradient(colors: [AgentDrivingColors.lilac, AgentDrivingColors.violet],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 2, height: max(2, 16 * AgentWaveShape.level(index, time: time, speaking: speaking)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// How tall each bar of the sound wave is (0…1 of its full height), at a moment.
enum AgentWaveShape {
    /// Tallest in the middle, like a voice.
    static let heights: [CGFloat] = [0.25, 0.45, 0.7, 0.9, 1.0, 0.9, 0.7, 0.45, 0.25]

    static func level(_ index: Int, time: TimeInterval, speaking: Bool) -> CGFloat {
        let base = heights[index]
        let phase = Double(index)
        if speaking {
            let wobble = 0.5 + 0.5 * abs(sin(time * 7.3 + phase * 0.9) * cos(time * 3.1 + phase * 0.4))
            return base * CGFloat(wobble)
        }
        // Quiet: small, breathing slowly.
        return base * CGFloat(0.4 + 0.08 * sin(time * 2.2 + phase * 0.5))
    }
}

/// The violet frame round the screen: a bright line along the very edge with a soft glow inside it,
/// round at all four corners (outside the curve is black, so the screen's corners look round too).
enum AgentEdgeFrame {
    static let cornerRadius: CGFloat = 18
    /// How far the glow reaches in on the sides and at the bottom.
    static let depth: CGFloat = 16
    /// Less at the top, where the menu bar is: Accessibility's "what is at this point" near the top
    /// still finds the menu bar's own items. The glow is faint by then, so the strips meet without a step.
    static let topDepth: CGFloat = 10

    /// The four strips' windows (bottom-left origin, like the screen's frame): left and right the
    /// full height (they hold the corners), bottom and top between them.
    static func strips(in frame: CGRect) -> [CGRect] {
        [
            CGRect(x: frame.minX, y: frame.minY, width: depth, height: frame.height),
            CGRect(x: frame.maxX - depth, y: frame.minY, width: depth, height: frame.height),
            CGRect(x: frame.minX + depth, y: frame.minY, width: frame.width - 2 * depth, height: depth),
            CGRect(x: frame.minX + depth, y: frame.maxY - topDepth, width: frame.width - 2 * depth, height: topDepth)
        ]
    }

    /// How strong the glow is `inset` points in from the edge: brightest at the edge, gone at `depth`.
    static func glow(at inset: CGFloat) -> Double {
        guard inset >= 0, inset < depth else { return 0 }
        return 0.62 * pow(Double(1 - inset / depth), 2.6)
    }
}

/// One strip of the frame. It draws the whole screen-sized frame shifted by where the strip sits,
/// so the four strips line up into one shape.
private struct AgentGlowStrip: View {
    let screenSize: CGSize
    /// The strip's top-left corner on the screen (top-left origin).
    let origin: CGPoint
    @State private var breathe = false

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: -origin.x, y: -origin.y)
            let screen = CGRect(origin: .zero, size: screenSize)
            let radius = AgentEdgeFrame.cornerRadius
            // Outside the round corners: black.
            var corners = Path(screen)
            corners.addPath(Path(roundedRect: screen, cornerRadius: radius, style: .circular))
            context.fill(corners, with: .color(.black), style: FillStyle(eoFill: true))
            // The soft light inside, in 1-point rings that follow the corners.
            for band in 0..<Int(AgentEdgeFrame.depth) {
                let inset = CGFloat(band) + 0.5
                let ring = Path(roundedRect: screen.insetBy(dx: inset, dy: inset), cornerRadius: max(radius - inset, 0), style: .circular)
                context.stroke(ring, with: .color(AgentDrivingColors.violet.opacity(AgentEdgeFrame.glow(at: CGFloat(band)))), lineWidth: 1)
            }
            // The bright line along the edge, with a lighter core.
            let edge = Path(roundedRect: screen.insetBy(dx: 1.5, dy: 1.5), cornerRadius: radius - 1.5, style: .circular)
            context.stroke(edge, with: .color(AgentDrivingColors.violet), lineWidth: 3)
            context.stroke(edge, with: .color(AgentDrivingColors.lilac.opacity(0.9)), lineWidth: 1)
        }
        .opacity(breathe ? 1 : 0.72)
        .onAppear {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { breathe = true; return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { breathe = true }
        }
        .accessibilityHidden(true)
    }
}
#endif
