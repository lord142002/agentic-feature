#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import QuartzCore

/// Presentation only. All points are global AppKit points. A preview never
/// moves the system pointer and has no path to an executor or an input event.
@MainActor
final class LiveCompanion {
    static let shared = LiveCompanion()

    enum Phase: Equatable {
        case idle, listening, thinking, working, paused, failed, done, preview

        var followsPointer: Bool { self == .idle || self == .listening }
        var hasTarget: Bool { self == .working || self == .preview }
        var lifetime: Double? {
            switch self {
            case .preview: return 3.5
            case .failed: return 4
            case .done: return 1.8
            default: return nil
            }
        }
    }

    private(set) var phase: Phase?
    var isVisible: Bool { phase != nil && panel.isVisible }
    private let art = CompanionArt()
    private lazy var panel: NSPanel = {
        let window = CompanionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        window.level = .init(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.contentView = art
        return window
    }()
    private var animation: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var position: CGPoint?
    private var landing: CGPoint?
    private var began: Double = 0
    private var voice: Double = 0
    private var lastSample: Double?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private init() {}

    func idle() { present(.idle, text: "") }

    /// Feed from the existing input stream. Keep a just-marked target visible
    /// while the user continues speaking, then return to the live meter.
    func listen(level: Double) {
        voice = LiveCompanionLayout.smoothed(voice, input: level)
        lastSample = CACurrentMediaTime()
        if phase == .listening || phase == .preview { return }
        if phase == .working, CACurrentMediaTime() - began < 0.75 { return }
        present(.listening, text: "")
    }

    func thinking() { present(.thinking, text: "Thinking") }
    func working(at point: CGPoint, label: String) {
        present(.working, text: LiveCompanionLayout.caption(label, fallback: "Working"), target: point)
    }
    func paused(_ message: String) {
        present(.paused, text: LiveCompanionLayout.caption(message, fallback: "Paused"))
    }
    func failed(_ message: String) {
        present(.failed, text: LiveCompanionLayout.caption(message, fallback: "I couldn’t finish that."))
    }
    func done(_ message: String) {
        present(.done, text: LiveCompanionLayout.caption(message, fallback: "Done"))
    }
    func preview(at point: CGPoint, label: String) {
        let detail = LiveCompanionLayout.caption(label, fallback: "")
        present(.preview, text: detail.isEmpty ? "Dry run" : "Dry run · " + detail, target: point)
    }

    func hide() {
        guard phase != nil else { return }
        animation?.cancel()
        dismissal?.cancel()
        animation = nil
        dismissal = nil
        phase = nil
        voice = 0
        lastSample = nil
        position = nil
        landing = nil
        panel.orderOut(nil)
        art.text = ""
    }

    private func present(_ next: Phase, text: String, target: CGPoint? = nil) {
        if phase == next, art.text == text, target == nil { return }
        let pointer = NSEvent.mouseLocation
        let origin = position ?? pointer
        // A fast action can finish before its visual reaches the target. Land
        // beside the intended control and keep its contents unobscured.
        if next.followsPointer || next == .thinking { landing = nil }
        let destination = target ?? landing ?? (next.followsPointer ? pointer : origin)
        guard let screen = display(at: destination) else { hide(); return }
        if let target { landing = target }
        let start = screen.frame.contains(origin) && position != nil ? origin : LiveCompanionLayout.rest(near: pointer, in: screen.frame)
        let end = landing ?? (position == nil ? start : destination)
        let duration = next == .working && !reduced && screen.frame.contains(origin)
            ? LiveCompanionLayout.flightTime(from: start, to: end) : 0
        animation?.cancel()
        dismissal?.cancel()
        phase = next
        began = CACurrentMediaTime()
        art.phase = next
        art.text = text
        art.reduced = reduced
        if next != .listening { voice = 0; lastSample = nil }
        let initial = next.followsPointer ? LiveCompanionLayout.rest(near: pointer, in: screen.frame) : (duration > 0 ? start : end)
        render(at: initial, screen: screen, elapsed: 0)
        if !panel.isVisible { panel.orderFrontRegardless() }
        if next == .failed || next == .paused || next == .done || next == .preview {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "Bibbles. " + text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        if let seconds = next.lifetime {
            dismissal = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if next == .preview, let sample = self.lastSample, CACurrentMediaTime() - sample < 0.3 {
                    self.present(.listening, text: "")
                } else { self.hide() }
            }
        }
        // No persistent render loop for a stationary target, pause or result.
        guard next.followsPointer || duration > 0 || (!reduced && (next == .thinking || next == .failed)) else { return }
        animation = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(duration > 0 || next == .failed ? 16 : 33)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let elapsed = CACurrentMediaTime() - self.began
                self.art.reduced = self.reduced
                if next.followsPointer {
                    let mouse = NSEvent.mouseLocation
                    guard let active = self.display(at: mouse) else { continue }
                    let point = LiveCompanionLayout.rest(near: mouse, in: active.frame)
                    if point != self.position || next == .listening {
                        self.render(at: point, screen: active, elapsed: elapsed)
                    }
                } else {
                    let t = duration > 0 && !self.reduced ? min(1, elapsed / duration) : 1
                    let p = LiveCompanionLayout.flight(from: start, to: end, progress: t)
                    self.render(at: p, screen: screen, elapsed: elapsed)
                    if next == .working && t == 1 || next == .failed && elapsed >= 0.28 || self.reduced { return }
                }
            }
        }
    }

    private func display(at point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return screens.first { $0.frame.contains(point) } ?? screens.first { $0.frame.insetBy(dx: -0.01, dy: -0.01).contains(point) }
    }

    private func render(at point: CGPoint, screen: NSScreen, elapsed: Double) {
        position = point
        let layout = LiveCompanionLayout(point: point, screen: screen.frame, width: art.textWidth, targeted: landing != nil)
        if panel.frame != layout.frame { panel.setFrame(layout.frame, display: false) }
        art.layoutInfo = layout
        art.elapsed = elapsed
        art.voice = voice
        art.needsDisplay = true
    }
}

private final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

struct LiveCompanionLayout {
    let frame: CGRect
    let badge: CGRect
    let hotspot: CGPoint

    init(point: CGPoint, screen: CGRect, width: CGFloat, targeted: Bool) {
        // Clamp only the caption. The center of a crosshair is never displaced,
        // even on a display to the left of, or above, the primary display.
        let w = min(max(22, width), max(22, screen.width - 12))
        let h: CGFloat = width > 22 ? 24 : 18
        let y = point.y + (targeted ? (screen.maxY - point.y > 58 ? 38 : -38) : 0)
        let box = CGRect(x: min(max(screen.minX + 6, point.x - w / 2), screen.maxX - w - 6),
                         y: min(max(screen.minY + 6, y - h / 2), screen.maxY - h - 6), width: w, height: h)
        let marker = CGRect(x: point.x - 29, y: point.y - 29, width: 58, height: 58)
        frame = box.insetBy(dx: -10, dy: -10).union(marker).integral
        badge = box.offsetBy(dx: -frame.minX, dy: -frame.minY)
        hotspot = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
    }

    static func rest(near point: CGPoint, in screen: CGRect) -> CGPoint {
        CGPoint(x: point.x + (point.x + 53 <= screen.maxX ? 25 : -25),
                y: point.y + (point.y - 52 >= screen.minY ? -24 : 24))
    }

    static func flightTime(from a: CGPoint, to b: CGPoint) -> Double {
        let distance = hypot(a.x - b.x, a.y - b.y)
        return distance < 3 ? 0 : min(0.13, 0.045 + distance / 11_000)
    }

    static func flight(from a: CGPoint, to b: CGPoint, progress: Double) -> CGPoint {
        if progress <= 0 { return a }
        if progress >= 1 { return b }
        let t = CursorMotion.progress(progress)
        let lift = min(22, abs(b.x - a.x) * 0.05) * sin(.pi * t)
        return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + lift)
    }

    static func smoothed(_ previous: Double, input: Double) -> Double {
        let level = input.isFinite ? min(1, max(0, input)) : 0
        return previous + (level - previous) * (level > previous ? 0.65 : 0.2)
    }

    static func caption(_ message: String, fallback: String) -> String {
        let clean = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.isEmpty ? fallback : String(clean.prefix(72))
    }

    static func shake(at elapsed: Double, reduced: Bool) -> CGFloat {
        guard !reduced, elapsed > 0, elapsed < 0.28 else { return 0 }
        let t = elapsed / 0.28
        return 5 * sin(4 * .pi * t) * (1 - t)
    }
}
#endif
