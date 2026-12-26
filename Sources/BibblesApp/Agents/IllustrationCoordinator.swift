#if BIBBLES_DEVELOPER
import AppKit

struct IllustrationResult: Sendable {
    let explanation: String
    let pieces: Int
    let warnings: [String]
}

/// One canvas session for both the shortcuts and Live. Only the current model
/// request may mutate it; a new request cancels the previous one immediately.
@MainActor
final class IllustrationCoordinator {
    static let shared = IllustrationCoordinator()

    typealias Generator = @MainActor (String, IllustrationPlan?, @escaping @MainActor (IllustrationStep) -> Void) async throws -> IllustrationPlan
    private let generate: Generator
    private let overlay: LiveDrawingOverlay
    private var active: Task<IllustrationResult, Error>?
    private var generation: UUID?
    private var drawingID: UUID?
    private var latestPlan: IllustrationPlan?

    init(overlay: LiveDrawingOverlay? = nil, generate: @escaping Generator = { request, previous, onStep in
        try await IllustrationProvider.generate(request: request, previous: previous, onStep: onStep)
    }) {
        self.overlay = overlay ?? .shared
        self.generate = generate
    }

    var hasIllustration: Bool {
        guard let drawingID else { return false }
        return overlay.containsIllustration(id: drawingID)
    }

    func cancel() { active?.cancel() }

    func clear() {
        cancel()
        overlay.clear()
        drawingID = nil
        latestPlan = nil
    }

    @discardableResult func undo() -> Bool {
        cancel()
        let removed = overlay.undo()
        if !hasIllustration {
            drawingID = nil
            latestPlan = nil
        }
        return removed
    }

    func illustrate(_ request: String, near pointer: CGPoint, revise: Bool = false, model: ModelChoice? = nil,
                    onStage: @escaping @MainActor (String) -> Void = { _ in }) async throws -> IllustrationResult {
        try Task.checkCancellation()
        let previous = hasIllustration && revise ? latestPlan : nil
        let replaced = hasIllustration ? drawingID : nil
        let id = UUID()
        guard let displayFrame = LiveDrawingOverlay.illustrationFrame(near: pointer) else { throw CanvasError.noDisplay }
        let quick = revise ? nil : Self.primitive(request)
        let frame = quick == nil ? displayFrame : Self.primitiveFrame(near: pointer, display: displayFrame, request: request)
        cancel()
        generation = id
        let started = Date()
        let task = Task { @MainActor in
            var pieces = 0
            var acceptedSteps: [IllustrationStep] = []
            var warnings: [String] = []
            var renderError: Error?
            @MainActor func render(_ step: IllustrationStep) {
                guard self.generation == id, !Task.isCancelled, renderError == nil else { return }
                guard LiveDrawingOverlay.illustrationFrame(near: pointer) == displayFrame else {
                    renderError = CanvasError.displayChanged
                    self.overlay.removeIllustration(id: id)
                    return
                }
                if pieces > 0, !self.overlay.containsIllustration(id: id) {
                    renderError = CancellationError()
                    return
                }
                switch LiveDrawing.parse(step.sceneJSON, aspect: frame.width / frame.height) {
                case .failure(let problem):
                    warnings.append(problem.message)
                case .success(let strokes):
                    guard strokes.count <= LiveDrawing.maxRenderedStrokes - pieces else {
                        warnings.append("The illustration reached its drawing limit.")
                        return
                    }
                    let placed = strokes.map { (points: LiveDrawing.onScreen($0, window: frame), stroke: $0) }
                    let drawn = self.overlay.draw(placed, illustrationID: id)
                    guard drawn > 0 else { warnings.append("A stage could not be placed on the display."); return }
                    if pieces == 0 {
                        if let replaced { self.overlay.removeIllustration(id: replaced) }
                        self.drawingID = id
                        self.latestPlan = nil
                        Diagnostics.log("illustration", ["firstStageMs": Int(Date().timeIntervalSince(started) * 1000)])
                    }
                    pieces += drawn
                    acceptedSteps.append(step)
                    self.latestPlan = IllustrationPlan(title: "Illustration", steps: acceptedSteps,
                                                       explanation: acceptedSteps.map(\.narration).joined(separator: "\n\n"), warnings: warnings)
                    onStage(step.narration)
                }
            }
            do {
                let plan: IllustrationPlan
                if let quick {
                    plan = quick
                    quick.steps.forEach(render)
                } else {
                    if let model {
                        plan = try await IllustrationProvider.generate(request: request, previous: previous, model: model, onStep: render)
                    } else {
                        plan = try await self.generate(request, previous, render)
                    }
                }
                try Task.checkCancellation()
                if let renderError { throw renderError }
                guard self.generation == id else { throw CancellationError() }
                // A provider may return the complete plan without a streaming
                // callback (e.g. a non-streaming backend).
                if acceptedSteps.isEmpty { plan.steps.forEach(render) }
                if let renderError { throw renderError }
                guard pieces > 0, self.overlay.containsIllustration(id: id) else { throw CanvasError.empty }
                self.latestPlan = IllustrationPlan(title: plan.title, steps: acceptedSteps,
                                                   explanation: plan.explanation, warnings: plan.warnings + warnings)
                Diagnostics.log("illustration", ["pieces": pieces, "stages": acceptedSteps.count,
                                                  "ms": Int(Date().timeIntervalSince(started) * 1000), "warnings": warnings.count + plan.warnings.count])
                return IllustrationResult(explanation: plan.explanation, pieces: pieces, warnings: plan.warnings + warnings)
            } catch {
                if self.generation == id, pieces > 0, !Task.isCancelled, !(error is CancellationError),
                   renderError == nil, self.overlay.containsIllustration(id: id) {
                    // A dropped connection after a completed stage leaves the
                    // visible drawing available and explains exactly what remains.
                    let explanation = acceptedSteps.map(\.narration).filter { !$0.isEmpty }.joined(separator: "\n\n")
                    let note = "The illustration stopped before all stages arrived. The completed parts are still visible."
                    self.latestPlan = IllustrationPlan(title: "Partial illustration", steps: acceptedSteps,
                                                       explanation: explanation, warnings: [note])
                    Diagnostics.log("illustration", ["pieces": pieces, "event": "partial", "error": String(describing: type(of: error))])
                    return IllustrationResult(explanation: explanation, pieces: pieces, warnings: warnings + [note])
                }
                if self.generation == id, Task.isCancelled || error is CancellationError {
                    // Escape / cancel must never allow a late stage to bring
                    // back a cleared drawing. Finished older requests survive.
                    self.overlay.removeIllustration(id: id)
                    if self.drawingID == id { self.drawingID = nil; self.latestPlan = nil }
                }
                throw error
            }
        }
        active = task
        defer {
            if generation == id { active = nil; generation = nil }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Exact geometric primitives are cheap and use the same renderer/undo
    /// session as generated scenes. Subject-specific artwork always uses AI.
    static func primitive(_ request: String) -> IllustrationPlan? {
        guard IllustrationIntent.classify(request) == .basic, let command = SimpleDrawingCommand.parse(request) else { return nil }
        let words = request.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let aliases = ["coral": "red", "amber": "orange"]
        let color = words.map { aliases[$0] ?? $0 }.first(where: { LiveDrawing.colorNames[$0] != nil }) ?? "violet"
        var item: [String: Any] = ["shape": command.rawValue, "color": color, "width": 3]
        switch command {
        case .circle, .triangle, .star:
            item.merge(["x": 500, "y": 300, "r": 220]) { _, new in new }
        case .rectangle, .underline, .spotlight:
            item.merge(["x": 175, "y": 100, "w": 650, "h": 400]) { _, new in new }
            if command == .spotlight { item["shape"] = "highlight" }
        case .arrow, .line:
            item["from"] = [190, 300]
            item["to"] = [810, 300]
        default: return nil
        }
        let scene: [String: Any] = ["shape": "scene", "viewBox": [1000, 600], "items": [item]]
        guard let data = try? JSONSerialization.data(withJSONObject: [scene]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let narration = "Drew a \(command.rawValue)."
        return IllustrationPlan(title: command.rawValue, steps: [IllustrationStep(narration: narration, sceneJSON: json)],
                                explanation: narration, warnings: [])
    }

    private static func primitiveFrame(near pointer: CGPoint, display: CGRect, request: String) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? display.maxY
        let appKitBounds = CGRect(x: display.minX, y: primaryHeight - display.maxY, width: display.width, height: display.height)
        let position = AnnotationGeometry.relativePoint(in: appKitBounds, request: request, pointer: pointer)
        let safe = display.insetBy(dx: 8, dy: 8)
        let width = min(safe.width, 250), height = min(safe.height, 150)
        return CGRect(x: min(max(position.x - width / 2, safe.minX), safe.maxX - width),
                      y: min(max(primaryHeight - position.y - height / 2, safe.minY), safe.maxY - height),
                      width: width, height: height)
    }

    enum CanvasError: LocalizedError {
        case noDisplay, displayChanged, empty
        var errorDescription: String? {
            switch self {
            case .noDisplay: return "Move your pointer onto an available display and try the drawing again."
            case .displayChanged: return "Your display changed while Bibbles was drawing. Please try again."
            case .empty: return "The illustration contained no drawable geometry. Try a simpler request or retry."
            }
        }
    }
}
#endif
