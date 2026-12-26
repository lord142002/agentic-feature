#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// Live's drawings on the screen: a clear, click-through layer above the apps (one per display), with
/// each drawing kept as a group so the last one can be taken away. Nothing here is ever clicked or sent.
@MainActor
final class LiveDrawingOverlay {
    /// One layer for Live and the agent, so "clear the drawing" takes away either's.
    static let shared = LiveDrawingOverlay()

    /// Short visual feedback without delaying complex scenes: the final animated piece starts
    /// within 0.7 s regardless of how many vector primitives the model emitted.
    nonisolated static func stagger(count: Int) -> Double {
        guard count > 1 else { return 0 }
        return min(0.09, 0.7 / Double(count - 1))
    }

    private struct Canvas {
        let panel: NSPanel
        let root: CALayer
        let frame: CGRect
    }

    private struct Group {
        let illustrationID: UUID?
        var layers: [CALayer]
        var pieces: Int
    }

    private var canvases: [String: Canvas] = [:]
    private var groups: [Group] = []
    private var screenObserver: NSObjectProtocol?
    private static let maxRetainedPieces = 4 * LiveDrawing.maxRenderedStrokes
    private var dismissTask: Task<Void, Never>?
    /// What is pointed out now (`point`): it goes by itself once it is out of date.
    private var pointed: [CALayer] = []
    private var pointedEnds: Task<Void, Never>?
    private var pointedMonitor: Any?
    private var pointedObserver: NSObjectProtocol?
    /// Drawings fade away after this long unless more are added.
    private static let lifetime: UInt64 = 10 * 60 * 1_000_000_000

    var isEmpty: Bool { groups.isEmpty && pointed.isEmpty }
    /// Esc takes the drawing away (Bibbles' own key presses don't).
    private var escapeMonitors: [Any] = []

    private func watchEscape(_ on: Bool) {
        escapeMonitors.forEach(NSEvent.removeMonitor)
        escapeMonitors = []
        guard on else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenAX.postedMarker else { return }
            Task { @MainActor in self?.clear() }
        }) { escapeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 { Task { @MainActor in self?.clear() } }
            return event
        }) { escapeMonitors.append(local) }
    }

    /// The usable display area under the user's pointer (AppKit global points), converted to
    /// the drawing engine's Quartz-style top-left points. No screen capture permission is needed.
    static func illustrationFrame(near pointer: CGPoint) -> CGRect? {
        let screens = NSScreen.screens
        guard let primary = screens.first,
              let screen = screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? screens.first else { return nil }
        let visible = screen.visibleFrame
        guard visible.width > 0, visible.height > 0 else { return nil }
        return CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY,
                      width: visible.width, height: visible.height)
    }

    func containsIllustration(id: UUID) -> Bool {
        groups.contains { $0.illustrationID == id }
    }

    func removeIllustration(id: UUID) {
        guard let index = groups.firstIndex(where: { $0.illustrationID == id }) else { return }
        groups.remove(at: index).layers.forEach { $0.removeFromSuperlayer() }
        if groups.isEmpty { clear() }
    }

    /// Draws the strokes (points global, top-left origin). An illustration's incremental batches
    /// share one undo operation. Replacing removes the old scene only after new layers are ready.
    @discardableResult
    func draw(_ strokes: [(points: [CGPoint], stroke: LiveDrawing.Stroke)],
              illustrationID: UUID? = nil, replacing: Bool = false) -> Int {
        let existing = illustrationID.flatMap { id in groups.firstIndex(where: { $0.illustrationID == id }) }
        let previousPieces = replacing ? 0 : existing.map { groups[$0].pieces } ?? 0
        let strokes = strokes.prefix(max(0, LiveDrawing.maxRenderedStrokes - previousPieces))
        guard !strokes.isEmpty else { return 0 }
        let displays = NSScreen.screens
        guard let primaryHeight = displays.first?.frame.maxY else { return 0 }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let stagger = Self.stagger(count: strokes.filter { !$0.stroke.instant }.count)
        let started = CACurrentMediaTime()
        var animationIndex = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var group: [CALayer] = []
        var drawn = 0
        for item in strokes {
            guard let first = item.points.first, item.points.count <= LiveDrawing.maxPoints,
                  item.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }
            let start = started + Double(animationIndex) * stagger
            if !item.stroke.instant { animationIndex += 1 }
            let extent = item.points.reduce(CGRect(origin: first, size: .zero)) {
                CGRect(x: min($0.minX, $1.x), y: min($0.minY, $1.y),
                       width: max($0.maxX, $1.x) - min($0.minX, $1.x),
                       height: max($0.maxY, $1.y) - min($0.minY, $1.y))
            }
            // Clip the same global path on every intersected display, including negative origins.
            let region = CGRect(x: extent.minX, y: primaryHeight - extent.maxY,
                                width: extent.width, height: extent.height).insetBy(dx: -1, dy: -1)
            guard !region.isNull, !region.isInfinite else { continue }
            let screens = displays.filter { $0.frame.intersects(region) }
            guard let owner = screens.max(by: {
                let a = $0.frame.intersection(region)
                let b = $1.frame.intersection(region)
                return a.width * a.height < b.width * b.height
            }) else { continue }
            let countBefore = group.count
            for screen in screens {
                guard let canvas = canvas(on: screen) else { continue }
                let local = item.points.map { CGPoint(x: $0.x - canvas.frame.minX, y: primaryHeight - $0.y - canvas.frame.minY) }
                let color = Self.color(item.stroke.color)
                let animate = animate && !item.stroke.instant
                if let words = item.stroke.text, let spot = local.first {
                    guard screen == owner else { continue }
                    if item.stroke.boxedText, local.count == 2 {
                        let box = CGRect(x: min(spot.x, local[1].x), y: min(spot.y, local[1].y),
                                         width: abs(spot.x-local[1].x), height: abs(spot.y-local[1].y))
                        guard let text = Self.boxedText(words, in: box, stroke: item.stroke, scale: screen.backingScaleFactor) else { continue }
                        if animate { Self.fadeIn(text, at: start) }
                        canvas.root.addSublayer(text)
                        group.append(text)
                        continue
                    }
                    // A text item: words at the spot (centred on it), readable on light and dark pages.
                    let font = NSFont.systemFont(ofSize: CGFloat(item.stroke.textSize), weight: .semibold)
                    let lines = words.components(separatedBy: "\n")
                    let width = min(canvas.frame.width - 8, (lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 16)
                    let height = min(canvas.frame.height - 8, CGFloat(lines.count) * font.boundingRectForFont.height + 8)
                    let text = CATextLayer()
                    text.string = words
                    text.opacity = Float(item.stroke.opacity)
                    text.font = font
                    text.fontSize = font.pointSize
                    text.foregroundColor = Self.readable(color).cgColor
                    text.backgroundColor = NSColor.white.withAlphaComponent(0.93).cgColor
                    text.cornerRadius = 10
                    text.borderColor = color.withAlphaComponent(0.5).cgColor
                    text.borderWidth = 1
                    text.shadowColor = NSColor(srgbRed: 0.35, green: 0.25, blue: 0.85, alpha: 1).cgColor
                    text.shadowOpacity = 0.3
                    text.shadowRadius = 6
                    text.shadowOffset = .zero
                    text.alignmentMode = .center
                    text.truncationMode = .end
                    text.contentsScale = screen.backingScaleFactor
                    var origin = CGPoint(x: spot.x - width / 2, y: spot.y - height / 2)
                    origin.x = min(max(origin.x, 4), canvas.frame.width - width - 4)
                    origin.y = min(max(origin.y, 4), canvas.frame.height - height - 4)
                    text.frame = CGRect(x: origin.x, y: origin.y, width: width, height: height)
                    if animate { Self.fadeIn(text, at: start) }
                    canvas.root.addSublayer(text)
                    group.append(text)
                    continue
                }
                let path: CGPath
                if let verbs = item.stroke.pathVerbs {
                    guard let exact = LiveVectorPath.build(verbs, points: local) else { continue }
                    path = exact
                } else if item.stroke.nativeEllipse {
                    let localBounds = CGRect(x: extent.minX - canvas.frame.minX,
                                             y: primaryHeight - extent.maxY - canvas.frame.minY,
                                             width: extent.width, height: extent.height)
                    guard localBounds.width > 0, localBounds.height > 0 else { continue }
                    path = CGPath(ellipseIn: localBounds, transform: nil)
                } else if item.stroke.smooth {
                    path = Self.smoothPath(local, closed: item.stroke.closed)
                } else {
                    let outline = CGMutablePath()
                    outline.addLines(between: local)
                    if item.stroke.closed { outline.closeSubpath() }
                    path = outline
                }
                let flatFill = item.stroke.flatFill || item.stroke.evenOdd || item.stroke.fillOpacity < 1
                    || (illustrationID != nil && !item.stroke.glow)
                if let fill = item.stroke.fill, !item.stroke.highlight, !flatFill {
                    for layer in Self.filled(path, color: Self.color(fill), glow: item.stroke.glow, scale: screen.backingScaleFactor) {
                        layer.opacity = Float(item.stroke.opacity)
                        if animate { Self.fadeIn(layer, at: start) }
                        canvas.root.addSublayer(layer)
                        group.append(layer)
                    }
                }
                let shape = CAShapeLayer()
                shape.path = path
                shape.strokeColor = item.stroke.noStroke ? nil : color.cgColor
                shape.opacity = Float(item.stroke.opacity)
                shape.fillRule = item.stroke.evenOdd ? .evenOdd : .nonZero
                if item.stroke.highlight {
                    shape.fillColor = color.withAlphaComponent(0.23 * item.stroke.fillOpacity).cgColor
                } else if flatFill, let fill = item.stroke.fill {
                    shape.fillColor = Self.color(fill).withAlphaComponent(item.stroke.fillOpacity).cgColor
                } else { shape.fillColor = NSColor.clear.cgColor }
                if item.stroke.dashed { shape.lineDashPattern = [7, 6] }
                shape.lineWidth = CGFloat(item.stroke.width)
                shape.lineCap = .round
                shape.lineJoin = .round
                shape.contentsScale = screen.backingScaleFactor
                if item.stroke.glow && item.stroke.fill == nil {
                    // A glowing line: its own colour as the halo.
                    shape.shadowColor = color.cgColor
                    shape.shadowOpacity = 0.9
                    shape.shadowRadius = 8
                } else if !item.stroke.instant {
                    // A soft shadow keeps light lines visible on light and dark pages.
                    shape.shadowColor = NSColor.black.cgColor
                    shape.shadowOpacity = 0.35
                    shape.shadowRadius = 2
                }
                shape.shadowOffset = .zero
                canvas.root.addSublayer(shape)
                group.append(shape)
                if animate {
                    let drawIn = CABasicAnimation(keyPath: "strokeEnd")
                    drawIn.fromValue = 0
                    drawIn.toValue = 1
                    drawIn.duration = 0.22
                    drawIn.beginTime = start
                    drawIn.fillMode = .backwards
                    shape.add(drawIn, forKey: "drawIn")
                    if flatFill, item.stroke.fill != nil { Self.fadeIn(shape, at: start) }
                }
                if let label = item.stroke.label, screen == owner {
                    let text = CATextLayer()
                    text.string = label
                    text.opacity = Float(item.stroke.opacity)
                    text.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
                    text.fontSize = 13
                    text.foregroundColor = Self.readable(color).cgColor
                    text.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
                    text.cornerRadius = 9.5
                    text.borderColor = color.withAlphaComponent(0.55).cgColor
                    text.borderWidth = 1
                    text.shadowColor = NSColor(srgbRed: 0.35, green: 0.25, blue: 0.85, alpha: 1).cgColor
                    text.shadowOpacity = 0.25
                    text.shadowRadius = 4
                    text.shadowOffset = .zero
                    text.alignmentMode = .center
                    text.contentsScale = screen.backingScaleFactor
                    let width = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width + 12
                    let occupied = (canvas.root.sublayers ?? []).compactMap { ($0 as? CATextLayer)?.frame }
                    let box = path.boundingBoxOfPath
                    text.frame = LiveDrawing.labelFrame(around: box, size: CGSize(width: min(width, canvas.frame.width - 8), height: 20),
                                                        in: canvas.root.bounds, avoiding: occupied)
                    text.truncationMode = .end
                    let leader = CAShapeLayer()
                    let connector = CGMutablePath()
                    let center = CGPoint(x: text.frame.midX, y: text.frame.midY)
                    connector.move(to: CGPoint(x: min(max(center.x, box.minX), box.maxX),
                                               y: min(max(center.y, box.minY), box.maxY)))
                    connector.addLine(to: center)
                    leader.path = connector
                    leader.strokeColor = color.cgColor
                    leader.lineWidth = 1.5
                    leader.opacity = Float(item.stroke.opacity)
                    if animate { Self.fadeIn(leader, at: start + 0.15) }
                    canvas.root.addSublayer(leader)
                    group.append(leader)
                    if animate { Self.fadeIn(text, at: start + 0.15) }
                    canvas.root.addSublayer(text)
                    group.append(text)
                }
            }
            if group.count > countBefore { drawn += 1 }
        }
        guard !group.isEmpty else { return 0 }
        if let existing {
            if replacing {
                groups[existing].layers.forEach { $0.removeFromSuperlayer() }
                groups.remove(at: existing)
                groups.append(Group(illustrationID: illustrationID, layers: group, pieces: drawn))
            } else {
                let previous = groups.remove(at: existing)
                groups.append(Group(illustrationID: illustrationID, layers: previous.layers + group, pieces: previous.pieces + drawn))
            }
        } else {
            groups.append(Group(illustrationID: illustrationID, layers: group, pieces: drawn))
        }
        if escapeMonitors.isEmpty { watchEscape(true) }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.clear() }
            }
        }
        while groups.count > 20 || groups.reduce(0, { $0 + $1.pieces }) > Self.maxRetainedPieces {
            groups.removeFirst().layers.forEach { $0.removeFromSuperlayer() }
        }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        return drawn
    }

    // MARK: Pointing something out

    /// How long it stays at most, and after the user's click: a move on a board takes two.
    private static let pointedFor = 180.0, pointedAfterClick = 5.0

    /// Points things out on the window: an arrow that flies from one place to the other, and marks that light up. It takes the place of
    /// what was pointed out before, and goes when it is out of date: the user scrolls or changes the app, has clicked, or Bibbles
    /// itself does something. Returns how many were drawn.
    func point(_ pointers: [LivePointer]) -> Int {
        endPointing(fades: false)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let started = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var labels: [CGRect] = [], drawn = 0
        for (index, pointer) in pointers.enumerated() {
            let middle = CGPoint(x: pointer.to.middle.x, y: primaryHeight - pointer.to.middle.y)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(middle) }), let canvas = canvas(on: screen) else { continue }
            // Layers count from the display's bottom left.
            func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - canvas.frame.minX, y: primaryHeight - point.y - canvas.frame.minY) }
            let layers = LivePointerInk.layers(pointer, local: local, in: canvas.root.bounds, avoiding: &labels, scale: screen.backingScaleFactor,
                                               at: started + Double(index) * LivePointer.Time.next, moves: moves)
            layers.forEach(canvas.root.addSublayer)
            pointed += layers
            drawn += 1
        }
        guard drawn > 0 else { return 0 }
        if escapeMonitors.isEmpty { watchEscape(true) }
        endPointing(after: Self.pointedFor)
        pointedMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel], handler: { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenAX.postedMarker else { return }
            let scrolls = event.type == .scrollWheel
            // Two fingers that only rest on the trackpad come as a scroll of nothing.
            if scrolls, event.scrollingDeltaX == 0, event.scrollingDeltaY == 0 { return }
            Task { @MainActor in self?.endPointing(after: scrolls ? 0 : Self.pointedAfterClick) }
        })
        pointedObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in self?.endPointing() }
        }
        return drawn
    }

    /// The last drawing belongs to what is pointed out (words beside an arrow): it goes with it.
    func tieLast() {
        if !pointed.isEmpty, let last = groups.popLast() { pointed += last.layers }
    }

    private func endPointing(after seconds: Double) {
        pointedEnds?.cancel()
        pointedEnds = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            self?.endPointing()
        }
    }

    /// What was pointed out goes; drawings stay.
    func endPointing(fades: Bool = true) {
        pointedEnds?.cancel()
        pointedEnds = nil
        if let pointedMonitor { NSEvent.removeMonitor(pointedMonitor) }
        if let pointedObserver { NSWorkspace.shared.notificationCenter.removeObserver(pointedObserver) }
        pointedMonitor = nil
        pointedObserver = nil
        let layers = pointed
        pointed = []
        guard !layers.isEmpty else { return }
        guard fades else { return layers.forEach { $0.removeFromSuperlayer() } }
        for layer in layers {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.opacity
            fade.toValue = 0
            fade.duration = LivePointer.Time.gone
            layer.opacity = 0
            layer.add(fade, forKey: "gone")
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((LivePointer.Time.gone + 0.05) * 1_000_000_000))
            layers.forEach { $0.removeFromSuperlayer() }
            if self?.isEmpty == true { self?.clear() }
        }
    }

    /// Takes away the last drawing. false when there is none.
    @discardableResult
    func undo() -> Bool {
        if !pointed.isEmpty { endPointing(); return true }
        guard let last = groups.popLast() else { return false }
        last.layers.forEach { $0.removeFromSuperlayer() }
        if groups.isEmpty { clear() }
        return true
    }

    func clear() {
        endPointing(fades: false)
        watchEscape(false)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        dismissTask?.cancel()
        dismissTask = nil
        groups.forEach { $0.layers.forEach { $0.removeFromSuperlayer() } }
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

    /// Fits explicit lines of model-written text inside a requested rectangle.
    /// Grid labels use the same renderer, so even dense tables have consistent alignment.
    static func boxedText(_ words: String, in box: CGRect, stroke: LiveDrawing.Stroke, scale: CGFloat) -> CATextLayer? {
        guard box.width > 0, box.height > 0, !words.isEmpty else { return nil }
        let weight: NSFont.Weight = stroke.bold ? .semibold : .regular
        let nominal = NSFont.systemFont(ofSize: 100, weight: weight)
        let lines = words.components(separatedBy: "\n")
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: nominal]).width }.max() ?? 0
        let totalHeight = (nominal.ascender - nominal.descender + nominal.leading) * CGFloat(lines.count)
        let size = min(CGFloat(stroke.textSize), box.width * 100 / max(1, widest), box.height * 100 / max(1, totalHeight))
        guard size.isFinite, size > 0 else { return nil }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let height = min(box.height, (font.ascender - font.descender + font.leading) * CGFloat(lines.count))
        let text = CATextLayer()
        text.string = words
        text.font = font
        text.fontSize = size
        let ink = color(stroke.color)
        text.foregroundColor = ink.cgColor
        text.shadowColor = ((0.2126 * ink.redComponent + 0.7152 * ink.greenComponent + 0.0722 * ink.blueComponent) > 0.55 ? NSColor.black : NSColor.white).cgColor
        text.shadowRadius = 1.5
        text.shadowOpacity = 0.8
        text.shadowOffset = .zero
        text.opacity = Float(stroke.opacity)
        text.alignmentMode = stroke.textAlignment == "left" ? .left : stroke.textAlignment == "right" ? .right : .center
        text.contentsScale = scale
        text.frame = CGRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height)
        return text
    }

    /// A smooth curve through the points (midpoint quadratic curves), for hand-drawn outlines.
    static func smoothPath(_ points: [CGPoint], closed: Bool) -> CGMutablePath {
        let path = CGMutablePath()
        guard points.count > 2 else { path.addLines(between: points); return path }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        if closed {
            path.move(to: mid(points[points.count - 1], points[0]))
            for index in 0..<points.count {
                path.addQuadCurve(to: mid(points[index], points[(index + 1) % points.count]), control: points[index])
            }
            path.closeSubpath()
        } else {
            path.move(to: points[0])
            for index in 1..<(points.count - 1) {
                path.addQuadCurve(to: mid(points[index], points[index + 1]), control: points[index])
            }
            path.addLine(to: points[points.count - 1])
        }
        return path
    }

    /// A filled shape that looks round and lit: a radial gradient (light top-left, the colour, a darker
    /// edge) clipped to the shape, with a halo of its colour underneath when it glows (a sun).
    private static func filled(_ path: CGPath, color: NSColor, glow: Bool, scale: CGFloat) -> [CALayer] {
        let bounds = path.boundingBoxOfPath
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        var layers: [CALayer] = []
        if glow {
            let halo = CAShapeLayer()
            halo.path = path
            halo.fillColor = color.withAlphaComponent(0.85).cgColor
            halo.shadowColor = color.cgColor
            halo.shadowOpacity = 1
            halo.shadowRadius = min(40, max(10, bounds.width * 0.35))
            halo.shadowOffset = .zero
            halo.shadowPath = path
            halo.contentsScale = scale
            layers.append(halo)
        }
        let shade = CAGradientLayer()
        shade.type = .radial
        shade.frame = bounds
        shade.colors = [lighter(color, by: 0.55).cgColor, color.cgColor, darker(color, by: 0.35).cgColor]
        shade.locations = [0, 0.55, 1]
        shade.startPoint = CGPoint(x: 0.35, y: 0.65)   // layer y goes up: the light is top-left
        shade.endPoint = CGPoint(x: 1.05, y: -0.05)
        shade.contentsScale = scale
        let mask = CAShapeLayer()
        var toLocal = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
        mask.path = path.copy(using: &toLocal)
        shade.mask = mask
        if !glow {
            // A soft drop shadow so it sits on any page.
            let shadow = CAShapeLayer()
            shadow.path = path
            shadow.fillColor = color.cgColor
            shadow.shadowColor = NSColor.black.cgColor
            shadow.shadowOpacity = 0.35
            shadow.shadowRadius = 4
            shadow.shadowOffset = CGSize(width: 0, height: -2)
            shadow.shadowPath = path
            shadow.contentsScale = scale
            layers.append(shadow)
        }
        layers.append(shade)
        return layers
    }

    private static func lighter(_ color: NSColor, by amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: .white) ?? color
    }

    private static func darker(_ color: NSColor, by amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: .black) ?? color
    }

    /// Label text: the colour itself unless it is too light to read on white (yellow, white), then darker.
    private static func readable(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let light = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return light > 0.7 ? darker(color, by: 0.55) : color
    }

    /// Hidden until `time`, then fades in (opacity, or a fill colour from `from`).
    private static func fadeIn(_ layer: CALayer, at time: CFTimeInterval, keyPath: String = "opacity", from: Any? = nil) {
        let fade = CABasicAnimation(keyPath: keyPath)
        fade.fromValue = from ?? 0
        fade.duration = 0.18
        fade.beginTime = time
        fade.fillMode = .backwards
        layer.add(fade, forKey: "fadeIn-" + keyPath)
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
#endif
