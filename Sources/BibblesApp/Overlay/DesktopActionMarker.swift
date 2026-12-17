import AppKit
import SwiftUI
import QuartzCore

/// A preview of the Accessibility action at its verified screen location.
@MainActor
final class DesktopActionMarker {
    private var panel: NSPanel?
    var windowNumber: Int? { panel?.windowNumber }
    private var expiration: Task<Void, Never>?

    func show(at axFrame: CGRect) {
        hide()
        let placements = NSScreen.screens.compactMap { screen -> (CGRect, Edge)? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let target = CoordinateMapper.appKitRect(forAXFrame: axFrame, displayBounds: CGDisplayBounds(id.uint32Value),
                                                          screenFrame: screen.frame) else { return nil }
            return Self.placement(beside: target, within: screen.visibleFrame)
        }
        guard placements.count == 1, let (frame, edge) = placements.first else { return }
        let center: CGPoint
        switch edge {
        case .leading: center = CGPoint(x: 2, y: frame.height / 2)
        case .trailing: center = CGPoint(x: frame.width - 2, y: frame.height / 2)
        case .top: center = CGPoint(x: frame.width / 2, y: frame.height - 2)
        case .bottom: center = CGPoint(x: frame.width / 2, y: 2)
        }
        let angles: [Edge: CGFloat] = [.leading: .pi / 4, .trailing: -3 * .pi / 4,
                                       .top: -.pi / 4, .bottom: 3 * .pi / 4]
        present(frame: frame, tip: center, angle: angles[edge] ?? 0)
        expire()
    }

    /// Briefly accompany the hardware pointer when Bibbles opens. No input events are posted.
    func activate() {
        hide()
        let point = NSEvent.mouseLocation
        func frame(at point: CGPoint) -> CGRect {
            CGRect(x: point.x + 7, y: point.y - 27, width: 26, height: 26)
        }
        present(frame: frame(at: point), tip: CGPoint(x: 3, y: 22), angle: 0)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { expire(); return }
        expiration = Task { [weak self] in
            for _ in 0..<18 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                self?.panel?.setFrameOrigin(frame(at: NSEvent.mouseLocation).origin)
            }
            self?.hide()
        }
    }

    func indicate(at point: CGPoint) {
        hide()
        present(frame: CGRect(x: point.x - 4, y: point.y - 24, width: 28, height: 28),
                tip: CGPoint(x: 4, y: 24), angle: 0)
        expire()
    }

    private func present(frame: CGRect, tip: CGPoint, angle: CGFloat) {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let glyph = BibblesCursor.glyph(at: tip, scale: panel.backingScaleFactor)
        glyph.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        view.layer?.addSublayer(glyph)
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func expire() {
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.15)) } catch { return }
            self?.hide()
        }
    }

    nonisolated static func placement(beside target: CGRect, within visible: CGRect) -> (CGRect, Edge)? {
        let size: CGFloat = 36
        let gap: CGFloat = 3
        guard visible.width >= size, visible.height >= size, visible.intersects(target) else { return nil }
        let x = min(max(target.midX - size / 2, visible.minX), visible.maxX - size)
        let y = min(max(target.midY - size / 2, visible.minY), visible.maxY - size)
        let places: [(CGRect, Edge)] = [
            (CGRect(x: target.maxX + gap, y: y, width: size, height: size), .leading),
            (CGRect(x: target.minX - gap - size, y: y, width: size, height: size), .trailing),
            (CGRect(x: x, y: target.minY - gap - size, width: size, height: size), .top),
            (CGRect(x: x, y: target.maxY + gap, width: size, height: size), .bottom)
        ]
        return places.first { visible.contains($0.0) }
    }

    func hide() {
        expiration?.cancel()
        expiration = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Local coordinates put the tip exactly at layer.position on unflipped AppKit overlays.
enum BibblesCursor {
    static var accent: NSColor { NSColor(srgbRed: 0.778, green: 0.708, blue: 1.0, alpha: 1) }

    static func glyph(at point: CGPoint, scale: CGFloat) -> CAShapeLayer {
        let layer = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 15, y: -7))
        path.addLine(to: CGPoint(x: 7, y: -15))
        path.closeSubpath()
        layer.bounds = CGRect(x: 0, y: -17, width: 17, height: 17)
        layer.anchorPoint = CGPoint(x: 0, y: 1)
        layer.path = path
        layer.position = point
        layer.fillColor = accent.cgColor
        layer.strokeColor = NSColor.white.cgColor
        layer.lineWidth = 1
        layer.lineJoin = .round
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 1.5
        layer.shadowOffset = CGSize(width: 0, height: -1)
        layer.contentsScale = scale
        layer.zPosition = 1
        return layer
    }

    static func follow(_ path: CGPath, start: CFTimeInterval, duration: CFTimeInterval) -> CAKeyframeAnimation {
        let motion = CAKeyframeAnimation(keyPath: "position")
        motion.path = path
        motion.calculationMode = .paced
        motion.beginTime = start
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return motion
    }
}
