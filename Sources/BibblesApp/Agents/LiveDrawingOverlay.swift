#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// Live's drawings on the screen: a clear, click-through layer above the apps (one per display), with
/// each draw call kept as a group so the last one can be taken away. Nothing here is ever clicked or sent.
@MainActor
final class LiveDrawingOverlay {
    private struct Canvas {
        let panel: NSPanel
        let root: CALayer
        let frame: CGRect
    }

    private var canvases: [String: Canvas] = [:]
    private var groups: [[CALayer]] = []
    private var dismissTask: Task<Void, Never>?
    /// Drawings fade away after this long unless more are added.
    private static let lifetime: UInt64 = 10 * 60 * 1_000_000_000

    var isEmpty: Bool { groups.isEmpty }

    /// Draws the strokes (points global, top-left origin). Returns how many were drawn.
    @discardableResult
    func draw(_ strokes: [(points: [CGPoint], stroke: LiveDrawing.Stroke)]) -> Int {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var group: [CALayer] = []
        for (index, item) in strokes.enumerated() {
            // AppKit points (bottom-left origin), on the display holding the stroke's first point.
            let points = item.points.map { CGPoint(x: $0.x, y: primaryHeight - $0.y) }
            guard let first = points.first,
                  let screen = NSScreen.screens.first(where: { $0.frame.contains(first) }) ?? NSScreen.main,
                  let canvas = canvas(on: screen) else { continue }
            let local = points.map { CGPoint(x: $0.x - canvas.frame.minX, y: $0.y - canvas.frame.minY) }
            let path = CGMutablePath()
            path.addLines(between: local)
            if item.stroke.closed { path.closeSubpath() }
            let color = Self.color(item.stroke.color)
            let shape = CAShapeLayer()
            shape.path = path
            shape.strokeColor = color.cgColor
            shape.fillColor = NSColor.clear.cgColor
            shape.lineWidth = CGFloat(item.stroke.width)
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.contentsScale = screen.backingScaleFactor
            // A soft shadow keeps light lines visible on light pages.
            shape.shadowColor = NSColor.black.cgColor
            shape.shadowOpacity = 0.25
            shape.shadowRadius = 1.5
            shape.shadowOffset = .zero
            canvas.root.addSublayer(shape)
            group.append(shape)
            if animate {
                let drawIn = CABasicAnimation(keyPath: "strokeEnd")
                drawIn.fromValue = 0
                drawIn.toValue = 1
                drawIn.duration = 0.35
                drawIn.beginTime = CACurrentMediaTime() + Double(index) * 0.08
                drawIn.fillMode = .backwards
                shape.add(drawIn, forKey: "drawIn")
            }
            if let label = item.stroke.label, let end = local.last {
                let text = CATextLayer()
                text.string = label
                text.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
                text.fontSize = 13
                text.foregroundColor = color.cgColor
                text.backgroundColor = NSColor.white.withAlphaComponent(0.88).cgColor
                text.cornerRadius = 5
                text.alignmentMode = .center
                text.contentsScale = screen.backingScaleFactor
                let width = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width + 12
                var origin = CGPoint(x: end.x + 6, y: end.y + 4)
                origin.x = min(max(origin.x, 4), canvas.frame.width - width - 4)
                origin.y = min(max(origin.y, 4), canvas.frame.height - 24)
                text.frame = CGRect(x: origin.x, y: origin.y, width: width, height: 19)
                canvas.root.addSublayer(text)
                group.append(text)
            }
        }
        guard !group.isEmpty else { return 0 }
        groups.append(group)
        if groups.count > 20 { groups.removeFirst().forEach { $0.removeFromSuperlayer() } }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        return strokes.count
    }

    /// Takes away the last drawing. false when there is none.
    @discardableResult
    func undo() -> Bool {
        guard let last = groups.popLast() else { return false }
        last.forEach { $0.removeFromSuperlayer() }
        if groups.isEmpty { clear() }
        return true
    }

    func clear() {
        dismissTask?.cancel()
        dismissTask = nil
        groups = []
        for canvas in canvases.values { canvas.panel.orderOut(nil) }
        canvases = [:]
    }

    private func canvas(on screen: NSScreen) -> Canvas? {
        let key = NSStringFromRect(screen.frame)
        if let existing = canvases[key] { return existing }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.contentsScale = screen.backingScaleFactor
        panel.contentView = view
        panel.orderFrontRegardless()
        guard let root = view.layer else { return nil }
        let canvas = Canvas(panel: panel, root: root, frame: screen.frame)
        canvases[key] = canvas
        return canvas
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
#endif
