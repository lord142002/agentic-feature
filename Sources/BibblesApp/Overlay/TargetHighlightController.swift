import AppKit
import QuartzCore

@MainActor
final class TargetHighlightController {
    private var panel: NSPanel?
    private var root: CALayer?
    private var displayFrame = CGRect.zero
    private var safeFrame = CGRect.zero
    private var scale: CGFloat = 2
    private var marks: [DoodleMark] = []
    private var anchorTask: Task<Void, Never>?
    private var tracking: ControlHighlightTracking?
    private var drawingSizes: [Int] = []
    private var isLocalDrawing = false
    /// A step-by-step walkthrough: every mark is the model's own placement,
    /// so marks may touch or overlap (side a meets side b at a corner).
    private var walkthroughMode = false
    private var dismissTask: Task<Void, Never>?
    private var visibilityTask: Task<Void, Never>?
    private var artworkBounds: CGRect?
    private var screenObserver: NSObjectProtocol?
    /// Stop any pending walkthrough steps too, otherwise a later timer can
    /// recreate marks calculated for the previous display arrangement.
    var onDisplayChange: (() -> Void)?

    init() {
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
                self?.onDisplayChange?()
            }
        }
    }

    deinit { if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) } }

    var canUndoDrawing: Bool { isLocalDrawing && !marks.isEmpty }
    var hasDrawing: Bool { !marks.isEmpty }

    var visibleBounds: CGRect? {
        panel?.alphaValue == 0 ? nil : artworkBounds
    }

    @discardableResult
    func draw(_ shape: DoodleShape, at point: CGPoint, tone: DoodleTone = .violet, request: String = "") -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        let point = AnnotationGeometry.relativePoint(in: screen.visibleFrame, request: request, pointer: point)
        let defaultWidth: CGFloat = [.circle, .star].contains(shape) ? 120 : 150
        let size = ScreenSketch.requestedSize(in: request, default: defaultWidth)
        let rect = DoodleArtwork.localRect(around: point, within: screen.visibleFrame, shape: shape, requestedSize: size)
        appendDrawing([DoodleMark(shape: shape, rect: rect, tone: tone)], on: screen)
        return true
    }

    func draw(_ scene: ScreenSketch, near point: CGPoint, on screen: NSScreen, request: String = "") -> Bool {
        let strokes = scene.marks(near: point, in: screen.visibleFrame, request: request)
        guard !strokes.isEmpty else { return false }
        appendDrawing(strokes, on: screen)
        return true
    }

    private func appendDrawing(_ newMarks: [DoodleMark], on screen: NSScreen) {
        if !isLocalDrawing || panel == nil || displayFrame != screen.frame {
            hide()
            makePanel(on: screen)
            isLocalDrawing = true
        }
        marks.append(contentsOf: newMarks)
        drawingSizes.append(newMarks.count)
        if drawingSizes.count > 12 { marks.removeFirst(drawingSizes.removeFirst()) }
        render(animatedIndex: marks.count - 1, sequencedStrokes: newMarks.count)
    }

    @discardableResult
    func undoDrawing() -> Bool {
        guard isLocalDrawing, let count = drawingSizes.popLast() else { return false }
        marks.removeLast(count)
        if marks.isEmpty { hide() } else { render(animatedIndex: nil) }
        return true
    }

    func showScanning(at point: CGPoint) {
        hide()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        makePanel(on: screen)
        let local = convert(point)
        let ring = DoodleArtwork.stroke(
            DoodleArtwork.path(for: .circle, in: CGRect(x: local.x - 19, y: local.y - 19, width: 38, height: 38)),
            tone: .violet, animated: false
        )
        root?.addSublayer(ring)
        root?.addSublayer(BibblesCursor.glyph(at: local, scale: scale))
        if !reduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.4
            pulse.toValue = 1
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            ring.add(pulse, forKey: "search")
        }
        scheduleDismissal(after: 12_000_000_000)
    }

    func show(rect: CGRect, from point: CGPoint?, durationNanoseconds: UInt64 = 12_000_000_000) {
        showGuidance([DoodleMark(shape: .rectangle, rect: rect, from: point)], durationNanoseconds: durationNanoseconds)
    }

    func showGuidance(_ annotations: [DoodleMark], durationNanoseconds: UInt64 = 12_000_000_000,
                      whileVisible: (() -> Bool)? = nil) {
        hide()
        guard let first = annotations.first,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(first.rect) }) else { return }
        makePanel(on: screen)
        marks = Array(annotations.filter { AnnotationGeometry.isValid($0.rect) && screen.frame.contains($0.rect) }.prefix(4))
        render(animatedIndex: -1)
        scheduleDismissal(after: durationNanoseconds)
        if let whileVisible {
            visibilityTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    guard !Task.isCancelled else { return }
                    if !whileVisible() { self?.hide(); return }
                }
            }
        }
    }

    /// Static screenshot marks remain the fallback for canvases and apps without AX.
    func trackSingleControl(_ verifiedAnchor: ScreenControlAnchor? = nil) {
        guard marks.count == 1, let mark = marks.first, !isLocalDrawing, !walkthroughMode,
              AXIsProcessTrusted(), let top = NSScreen.screens.first?.frame.maxY,
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        anchorTask?.cancel()
        tracking = verifiedAnchor == nil ? nil : ControlHighlightTracking()
        anchorTask = Task { [weak self] in
            let anchor: ScreenControlAnchor?
            if let verifiedAnchor { anchor = verifiedAnchor }
            else {
                anchor = await Task.detached(priority: .utility) {
                    ScreenControlAnchor.resolve(proposal: mark.rect, pid: pid, primaryTop: top)
                }.value
            }
            guard let self, !Task.isCancelled, let anchor else { return }
            if self.tracking == nil { self.tracking = ControlHighlightTracking() }
            while !Task.isCancelled {
                guard let tracking = self.tracking else { return }
                let delay = tracking.delay(now: ProcessInfo.processInfo.systemUptime)
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    continue
                }
                let sample = await Task.detached(priority: .utility) { anchor.trackingSample(primaryTop: top) }.value
                guard !Task.isCancelled, let current = self.tracking else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      self.marks.count == 1 else { self.hide(); return }
                switch current.accept(sample, revision: tracking.revision, display: self.displayFrame) {
                case .discard:
                    continue
                case .end:
                    self.hide()
                    return
                case .hide:
                    self.panel?.alphaValue = 0
                case .show(let rect):
                    if self.marks[0].rect != rect {
                        self.marks[0].rect = rect
                        self.render(animatedIndex: nil)
                    }
                    self.panel?.alphaValue = 1
                }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }

    /// Shows the walkthrough so far: earlier steps stay drawn, the newest one
    /// is drawn in with animation. The panel is kept between steps.
    func showWalkthrough(_ shown: [DoodleMark], durationNanoseconds: UInt64 = 25_000_000_000) {
        guard let last = shown.last,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(last.rect) }) else { return }
        if !walkthroughMode || panel == nil || displayFrame != screen.frame {
            hide()
            makePanel(on: screen)
            walkthroughMode = true
        }
        dismissTask?.cancel()
        marks = shown.filter { screen.frame.intersects($0.rect) }
        render(animatedIndex: marks.count - 1)
        scheduleDismissal(after: durationNanoseconds)
    }

    func invalidateScreenMarks(scrolled: Bool = false) {
        if scrolled && tracking != nil {
            tracking?.scrolled(at: ProcessInfo.processInfo.systemUptime)
            panel?.alphaValue = 0
        } else if !isLocalDrawing {
            hide()
        }
    }

    var isShowingWalkthrough: Bool { walkthroughMode && panel != nil }

    /// Ending a remote walkthrough must not erase the user's local canvas;
    /// otherwise "undo drawing" loses its history before it can run.
    func endWalkthrough() {
        if walkthroughMode { hide() }
    }

    func hide() {
        visibilityTask?.cancel()
        visibilityTask = nil
        anchorTask?.cancel()
        anchorTask = nil
        tracking = nil
        walkthroughMode = false
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
        root = nil
        drawingSizes.removeAll()
        marks.removeAll()
        artworkBounds = nil
        isLocalDrawing = false
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func render(animatedIndex: Int?, sequencedStrokes: Int = 0) {
        guard let root else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.sublayers = nil
        let bounds = safeFrame.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY).insetBy(dx: 8, dy: 8)
        var labelFrames: [CGRect] = []
        var drawnBounds = CGRect.null
        let targets = marks.map { $0.rect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY) }
        if marks.contains(where: { $0.shape == .spotlight }) {
            let mask = CAShapeLayer()
            let cutouts = CGMutablePath()
            cutouts.addRect(root.bounds)
            if let index = marks.firstIndex(where: { $0.shape == .spotlight }) {
                cutouts.addRoundedRect(in: targets[index].insetBy(dx: -4, dy: -4), cornerWidth: 8, cornerHeight: 8)
            }
            mask.path = cutouts
            mask.fillRule = .evenOdd
            mask.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
            root.addSublayer(mask)
        }
        let firstStroke = marks.count - sequencedStrokes
        let startTime = CACurrentMediaTime() + 0.04
        let strokeDuration = min(0.36, 3.6 / Double(max(1, sequencedStrokes)))
        let animate = !reduceMotion
        var pathFrames: [CGRect] = []
        var rendered = Set<Int>()
        var cursorStrokes: [(CGPath, CFTimeInterval, CFTimeInterval)] = []
        for (index, mark) in marks.enumerated() {
            let rect = mark.rect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
            let inSequence = sequencedStrokes > 1 && index >= firstStroke
            let animated = animate && (inSequence || animatedIndex == -1 || animatedIndex == index)
            let from = mark.from.map(convert)
            let path: CGPath
            var arrowEndpoints: (CGPoint, CGPoint)?
            if let outline = mark.outline {
                var translation = CGAffineTransform(translationX: -displayFrame.minX, y: -displayFrame.minY)
                guard let local = outline.copy(using: &translation) else { continue }
                path = local
            } else if let points = mark.points, points.count >= 2 {
                // Traced along the real drawing (a side, edge, axis or outline).
                let traced = CGMutablePath()
                traced.addLines(between: points.map(convert))
                path = traced
            } else if mark.shape == .arrow, !isLocalDrawing {
                let obstacles = targets.enumerated().compactMap { $0.offset == index ? nil : $0.element } + pathFrames
                guard let (start, end) = AnnotationGeometry.arrow(to: rect, from: from, within: root.bounds,
                                                                   avoiding: walkthroughMode ? [] : obstacles) else { continue }
                arrowEndpoints = (start, end)
                path = DoodleArtwork.arrow(from: start, to: end)
            } else {
                var padded = isLocalDrawing ? rect : rect.insetBy(dx: -4, dy: -4)
                var shape = mark.shape
                // Walkthrough: draw just inside the piece, so pieces that share
                // an edge don't get doubled, overlapping outlines.
                let insideWalkthrough = walkthroughMode && rect.width > 24 && rect.height > 24
                if insideWalkthrough { padded = rect.insetBy(dx: 3, dy: 3) }
                if !isLocalDrawing, !insideWalkthrough, shape == .circle {
                    let diameter = hypot(rect.width, rect.height) + 8
                    padded = CGRect(x: rect.midX - diameter / 2, y: rect.midY - diameter / 2, width: diameter, height: diameter)
                    if !bounds.contains(padded) { shape = .rectangle; padded = rect.insetBy(dx: -4, dy: -4) }
                }
                path = DoodleArtwork.path(for: shape, in: padded)
            }
            let frame = path.boundingBoxOfPath.insetBy(dx: -4, dy: -4)
            if !isLocalDrawing, !walkthroughMode, targets.enumerated().contains(where: { $0.offset != index && $0.element.intersects(frame) }) { continue }
            if !isLocalDrawing, !walkthroughMode, pathFrames.contains(where: { $0.intersects(frame) }) { continue }
            let strokeLayer: CALayer
            if let (start, end) = arrowEndpoints {
                strokeLayer = DoodleArtwork.arrowStroke(from: start, to: end, tone: mark.tone, animated: animated, dotted: mark.dotted)
            } else {
                let starts = inSequence ? startTime + Double(index - firstStroke) * strokeDuration : nil
                strokeLayer = DoodleArtwork.stroke(path, tone: mark.tone, animated: animated, dotted: mark.dotted,
                                                   ink: mark.ink, width: mark.lineWidth, startTime: starts,
                                                   duration: inSequence ? strokeDuration : 0.38)
            }
            if isLocalDrawing && index >= firstStroke {
                cursorStrokes.append((path, inSequence ? startTime + Double(index - firstStroke) * strokeDuration : CACurrentMediaTime(),
                                      inSequence ? strokeDuration : 0.38))
            }
            root.addSublayer(strokeLayer)
            rendered.insert(index)
            pathFrames.append(frame)
            drawnBounds = drawnBounds.union(path.boundingBoxOfPath)
        }
        for (index, mark) in marks.enumerated() {
            guard rendered.contains(index) else { continue }
            let rect = targets[index]
            if let label = mark.label, !label.isEmpty {
                let blocked = walkthroughMode
                    ? labelFrames
                    : labelFrames + targets.map { $0.insetBy(dx: -7, dy: -7) } + pathFrames
                // Walkthrough: the label goes inside its own piece (top-left
                // corner) when it fits, so it can't look like a neighbour's.
                let fitsInside = walkthroughMode && mark.points == nil && rect.width >= 90 && rect.height >= 52
                let badge = DoodleArtwork.badge("\(mark.step ?? index + 1) · \(label)", at: rect.origin,
                                               within: bounds, tone: mark.tone, scale: scale)
                let inside = CGRect(origin: CGPoint(x: rect.minX + 9, y: rect.maxY - 37), size: badge.frame.size)
                if fitsInside, rect.contains(inside), bounds.contains(inside),
                   !blocked.contains(where: { $0.intersects(inside) }) {
                    badge.frame = inside
                } else if let origin = AnnotationGeometry.badgeOrigin(for: rect, size: badge.frame.size,
                                                                       within: bounds, avoiding: blocked) {
                    badge.frame.origin = origin
                } else { continue }
                root.addSublayer(badge)
                labelFrames.append(badge.frame)
                drawnBounds = drawnBounds.union(badge.frame)
            }
        }
        if let index = walkthroughMode ? rendered.max() : rendered.min(), !isLocalDrawing {
            let rect = targets[index]
            let tip = CGPoint(x: rect.midX, y: rect.midY)
            let cursor = BibblesCursor.glyph(at: tip, scale: scale)
            root.addSublayer(cursor)
            if animate, animatedIndex != nil, displayFrame.contains(NSEvent.mouseLocation) {
                let glide = CABasicAnimation(keyPath: "position")
                glide.fromValue = NSValue(point: convert(NSEvent.mouseLocation))
                glide.toValue = NSValue(point: tip)
                glide.duration = 0.22
                glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cursor.add(glide, forKey: "guide")
            }
        } else if let last = cursorStrokes.last {
            let cursor = BibblesCursor.glyph(at: last.0.currentPoint, scale: scale)
            root.addSublayer(cursor)
            if animate {
                for (index, stroke) in cursorStrokes.enumerated() {
                    let motion = BibblesCursor.follow(stroke.0, start: stroke.1, duration: stroke.2)
                    if index == 0 { motion.fillMode = .backwards }
                    cursor.add(motion, forKey: "stroke-\(index)")
                }
            }
            // The canvas persists for undo. The cursor belongs only to the drawing gesture.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime = last.1 + last.2 + 0.35
            fade.duration = animate ? 0.15 : 0.001
            fade.fillMode = .backwards
            cursor.opacity = 0
            cursor.add(fade, forKey: "finish")
        }
        artworkBounds = drawnBounds.isNull ? nil : drawnBounds.offsetBy(dx: displayFrame.minX, dy: displayFrame.minY)
        CATransaction.commit()
    }

    private func convert(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - displayFrame.minX, y: point.y - displayFrame.minY)
    }

    private func makePanel(on screen: NSScreen) {
        displayFrame = screen.frame
        safeFrame = screen.visibleFrame
        scale = screen.backingScaleFactor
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
        view.layer?.contentsScale = scale
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
        root = view.layer
    }

    private func scheduleDismissal(after duration: UInt64) {
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }
}


/// Scroll events invalidate samples already in flight and postpone the next
/// read until the viewport has had time to settle.
struct ControlHighlightTracking {
    enum Update: Equatable { case discard, end, hide, show(CGRect) }

    private(set) var revision = 0
    private var sampleAfter: TimeInterval = 0

    mutating func scrolled(at now: TimeInterval) {
        revision &+= 1
        sampleAfter = now + 0.08
    }

    func delay(now: TimeInterval) -> TimeInterval { max(0, sampleAfter - now) }

    func accept(_ sample: ScreenControlAnchor.TrackingSample, revision sampledRevision: Int, display: CGRect) -> Update {
        guard sampledRevision == revision else { return .discard }
        switch sample {
        case .invalid: return .end
        case .hidden: return .hide
        case .visible(let rect): return display.contains(rect) ? .show(rect) : .hide
        }
    }
}
