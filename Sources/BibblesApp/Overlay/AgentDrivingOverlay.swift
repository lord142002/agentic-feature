#if BIBBLES_DEVELOPER
import AppKit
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

/// While the Screen agent works (looks, decides, clicks), the notch shows a slim bar in place of
/// the big island: "Bibbles is working", the step it is on in its own words (said out loud too) and
/// "esc to stop". A soft glow runs round the screen's edges, so it's clear Bibbles has the screen.
/// Neither takes clicks (they reach the app underneath) and neither is in Bibbles' screenshots.
@MainActor
final class AgentDrivingOverlay {
    static let width: CGFloat = 430
    /// The bar's own height, under the camera notch (or at the very top without one).
    static let barHeight: CGFloat = 42
    /// Room around the bar for its glow.
    static let margin: CGFloat = 14
    /// How far the edge glow reaches in, and less at the top, where the menu bar is: thin, so
    /// Accessibility's "what is at this point" near an edge still finds the app's own items.
    static let glowDepth: CGFloat = 14
    static let topGlowDepth: CGFloat = 7

    private var bar: NSPanel?
    private var glows: [NSPanel] = []
    private weak var session: ScreenAgentSession?

    var isShown: Bool { bar?.isVisible == true }

    /// Shows the bar and the glow for this task (again after a question was answered).
    func show(for session: ScreenAgentSession) {
        if self.session !== session || bar == nil {
            self.session = session
            bar?.orderOut(nil)
            bar = makeBar(for: session)
        }
        guard let bar else { return }
        if !bar.isVisible {
            placeBar(bar)
            fadeIn(bar)
            showGlow()
        }
    }

    /// The task looks, decides or acts: the pointer shows its thinking dots while Bibbles decides.
    func phaseChanged(_ phase: ScreenAgentSession.Phase) {
        switch phase {
        case .looking, .planning: AgentPointerController.shared.think()
        default: break
        }
    }

    /// `finished`: the task is over, so Bibbles' pointer goes too.
    func hide(finished: Bool) {
        if let bar, bar.isVisible { fadeOut(bar) }
        glows.forEach { fadeOut($0) }
        if finished {
            AgentPointerController.shared.hide()
            session = nil
        }
    }

    // MARK: Bar

    private func makeBar(for session: ScreenAgentSession) -> NSPanel {
        let screen = NotchGeometry.preferredScreen()
        let notch = screen.flatMap(NotchGeometry.notchRect(on:))
        let topInset = notch?.height ?? 0
        let panel = Self.panel(level: NSWindow.Level(rawValue: NotchGeometry.overlayLevel.rawValue + 1))
        let size = NSSize(width: Self.width + 2 * Self.margin, height: topInset + Self.barHeight + Self.margin)
        panel.setContentSize(size)
        let view = AgentDrivingBarView(session: session, topInset: topInset, rounded: notch == nil)
            .frame(width: size.width, height: size.height, alignment: .top)
        panel.contentView = NSHostingView(rootView: view)
        return panel
    }

    /// Hangs from the top of the notch screen, centred on the notch.
    private func placeBar(_ panel: NSPanel) {
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let size = panel.frame.size
        let centre = NotchGeometry.notchRect(on: screen)?.midX ?? screen.frame.midX
        panel.setFrame(NSRect(x: (centre - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
    }

    // MARK: Glow

    /// Four thin strips along the edges of the screen Bibbles works on.
    private func showGlow() {
        glows.forEach { $0.orderOut(nil) }
        glows = []
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = screen.frame
        let depth = Self.glowDepth
        let top = Self.topGlowDepth
        let strips: [(NSRect, AgentGlowEdge)] = [
            (NSRect(x: frame.minX, y: frame.minY, width: depth, height: frame.height), .left),
            (NSRect(x: frame.maxX - depth, y: frame.minY, width: depth, height: frame.height), .right),
            (NSRect(x: frame.minX + depth, y: frame.minY, width: frame.width - 2 * depth, height: depth), .bottom),
            (NSRect(x: frame.minX + depth, y: frame.maxY - top, width: frame.width - 2 * depth, height: top), .top)
        ]
        for (rect, edge) in strips {
            let panel = Self.panel(level: NotchGeometry.overlayLevel)
            panel.setFrame(rect, display: false)
            panel.contentView = NSHostingView(rootView: AgentGlowStrip(edge: edge))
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

    private func fadeIn(_ panel: NSPanel) {
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        guard animate else { return }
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
                guard panel.alphaValue < 0.05 else { return }
                panel.orderOut(nil)
            }
        })
    }
}

/// Bibbles' rainbow (blue → violet → pink → amber → mint), as in the chat window.
enum AgentDrivingColors {
    static let rainbow: [Color] = [
        Color(red: 0.42, green: 0.62, blue: 1.0),
        Color(red: 0.66, green: 0.55, blue: 1.0),
        Color(red: 0.98, green: 0.58, blue: 0.86),
        Color(red: 1.0, green: 0.82, blue: 0.50),
        Color(red: 0.58, green: 0.95, blue: 0.74)
    ]
}

/// The bar: Bibbles' mark, "Bibbles is working", the step in its own words, and "esc to stop".
private struct AgentDrivingBarView: View {
    @ObservedObject var session: ScreenAgentSession
    /// The notch's height (0 without one): the words sit under it.
    let topInset: CGFloat
    /// Without a notch the bar is a pill at the top of the screen.
    let rounded: Bool
    @State private var breathe = false

    private var line: String {
        if case .stopping = session.phase { return "Stopping…" }
        let text = session.planSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Looking at the screen…" : text
    }

    private var rainbow: LinearGradient {
        LinearGradient(colors: AgentDrivingColors.rainbow, startPoint: .leading, endPoint: .trailing)
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: topInset)
            HStack(spacing: 11) {
                Image(nsImage: BibblesBrandIcon.menuBarImage())
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .foregroundStyle(rainbow)
                    .shadow(color: AgentDrivingColors.rainbow[1].opacity(breathe ? 0.9 : 0.35), radius: breathe ? 7 : 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bibbles is working")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(line)
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Text("esc")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.16)))
                    Text("to stop")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: AgentDrivingOverlay.barHeight)
        }
        .frame(width: AgentDrivingOverlay.width)
        .background(
            AgentDrivingBarShape(radius: 18, roundedTop: rounded)
                .fill(Color.black)
                .overlay(AgentDrivingBarShape(radius: 18, roundedTop: rounded).stroke(rainbow, lineWidth: 1).opacity(0.75))
                .shadow(color: AgentDrivingColors.rainbow[1].opacity(0.35), radius: 10, y: 3)
        )
        .padding(.horizontal, AgentDrivingOverlay.margin)
        .padding(.bottom, AgentDrivingOverlay.margin)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: line)
        .onAppear {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathe = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Bibbles is working: \(line). Press Escape to stop.")
    }
}

/// Flat at the top (it hangs from the notch), rounded at the bottom; rounded all round without a notch.
private struct AgentDrivingBarShape: Shape {
    let radius: CGFloat
    let roundedTop: Bool

    func path(in rect: CGRect) -> Path {
        if roundedTop { return Path(roundedRect: rect, cornerRadius: radius) }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

enum AgentGlowEdge { case left, right, top, bottom }

/// One edge of the glow: Bibbles' rainbow along the edge, fading towards the middle of the screen,
/// breathing slowly while the task runs.
private struct AgentGlowStrip: View {
    let edge: AgentGlowEdge
    @State private var breathe = false

    private var colors: LinearGradient {
        let rainbow = AgentDrivingColors.rainbow
        switch edge {
        case .left: return LinearGradient(colors: [rainbow[0], rainbow[1], rainbow[2]], startPoint: .top, endPoint: .bottom)
        case .right: return LinearGradient(colors: [rainbow[2], rainbow[3], rainbow[4]], startPoint: .top, endPoint: .bottom)
        case .top: return LinearGradient(colors: rainbow, startPoint: .leading, endPoint: .trailing)
        case .bottom: return LinearGradient(colors: [rainbow[2], rainbow[1], rainbow[3], rainbow[4]], startPoint: .leading, endPoint: .trailing)
        }
    }

    /// Strong at the screen's edge, gone towards the middle.
    private var fade: LinearGradient {
        let stops = [Color.white, Color.white.opacity(0)]
        switch edge {
        case .left: return LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
        case .right: return LinearGradient(colors: stops, startPoint: .trailing, endPoint: .leading)
        case .top: return LinearGradient(colors: stops, startPoint: .top, endPoint: .bottom)
        case .bottom: return LinearGradient(colors: stops, startPoint: .bottom, endPoint: .top)
        }
    }

    var body: some View {
        Rectangle()
            .fill(colors)
            .mask(Rectangle().fill(fade))
            .opacity(breathe ? 0.95 : 0.55)
            .onAppear {
                guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { breathe = true; return }
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { breathe = true }
            }
            .accessibilityHidden(true)
    }
}
#endif
