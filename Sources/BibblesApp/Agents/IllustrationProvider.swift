#if BIBBLES_DEVELOPER
import Foundation

/// An additive stage in a new illustration. Every stage uses the same logical
/// canvas; replaying the stages in order reconstructs the complete drawing.
struct IllustrationStep: Equatable, Sendable {
    let narration: String
    let sceneJSON: String
}

struct IllustrationPlan: Equatable, Sendable {
    let title: String
    let steps: [IllustrationStep]
    let explanation: String
    let warnings: [String]

    init(title: String, steps: [IllustrationStep], explanation: String? = nil, warnings: [String]) {
        self.title = title
        self.steps = steps
        self.explanation = explanation ?? steps.map(\.narration).filter { !$0.isEmpty }.joined(separator: "\n\n")
        self.warnings = warnings
    }
}

enum IllustrationError: LocalizedError, Equatable {
    case emptyRequest
    case missingProvider
    case invalidScene(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .emptyRequest: return "Tell Bibbles what to illustrate."
        case .missingProvider: return "Add an Anthropic, Google AI Studio or OpenRouter key in Settings → Developer to create illustrations."
        case .invalidScene(let reason): return "Bibbles couldn't finish the illustration. \(reason)"
        case .timedOut: return "The illustration service took too long to reply. Try asking for a simpler drawing."
        }
    }
}

/// Generates original artwork from the user's request, with a text-only model
/// call. No app snapshot, tool planner, desktop input or fixed subject artwork
/// is involved. Completed stages are checked before the renderer receives them.
enum IllustrationProvider {
    static let maxStages = 8
    static let maxResponseBytes = 96_000
    static let maxTokens = 6_000
    static let attemptTimeout: TimeInterval = 25
    static let repairTimeout: TimeInterval = 15
    static let viewBox = [1000, 600]

    @MainActor
    static func generate(request: String, previous: IllustrationPlan? = nil, model: ModelChoice? = nil,
                         onStep: @escaping @MainActor (IllustrationStep) -> Void = { _ in }) async throws -> IllustrationPlan {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { throw IllustrationError.emptyRequest }
        // Doppio pins its selected provider through repair. Shortcuts keep their configured providers.
        let models: [ModelChoice]
        if let model {
            guard LocalMode.isOn, DeveloperKeychain.has(AgentPlanner.keySlot(model)) else { throw IllustrationError.missingProvider }
            models = [model]
        } else {
            models = LocalMode.isOn ? availableModels(preferPrecision: prefersPrecision(request, revising: previous != nil)) : []
        }
        if LocalMode.isOn, models.isEmpty { throw IllustrationError.missingProvider }
        let primary = models.first
        // Prefer a distinct transport/credential for recovery, especially if a
        // provider was rate limited or has exhausted its credit balance.
        let secondary = primary.flatMap { first in
            models.dropFirst().first { AgentPlanner.providerName($0) != AgentPlanner.providerName(first) }
                ?? models.dropFirst().first
        } ?? primary
        let accumulator = IllustrationAccumulator(onStep: onStep)
        let started = Date()
        let instructions = systemPrompt + "\n" + ToolGate.languageRule(legacy: "Match the user's language.")
        let user = userPrompt(request, previous: previous)
        var failure: Error?
        var repair = false
        var repairAllowed = true

        for attempt in 0..<2 {
            try Task.checkCancellation()
            let model = attempt == 0 ? primary : secondary
            accumulator.beginAttempt()
            do {
                let message = attempt == 0 ? user : repairPrompt(user, partial: accumulator.plan, reasons: accumulator.warnings,
                                                                 layout: accumulator.layout, requiredParts: accumulator.requiredParts,
                                                                 coveredParts: accumulator.coveredParts)
                let timeout = attempt == 0 ? attemptTimeout : repairTimeout
                let text = try await response(model: model, system: instructions, user: message, timeout: timeout, accumulator: accumulator)
                try Task.checkCancellation()
                accumulator.finishAttempt(text)
                if !accumulator.needsRepair { break }
                failure = IllustrationError.invalidScene(accumulator.warnings.last ?? "The model did not supply valid vector items.")
                repair = true
                repairAllowed = true
            } catch {
                try Task.checkCancellation()
                failure = error is AgentPlanner.PlannerTimeout ? IllustrationError.timedOut : error
                accumulator.finishInterruptedAttempt()
                repair = true
                repairAllowed = mayRetry(error) || (attempt == 0 && secondary?.id != primary?.id)
            }
            if !repairAllowed || !accumulator.hasRoom { break }
        }
        try Task.checkCancellation()
        guard !accumulator.steps.isEmpty else {
            Diagnostics.log("illustration", ["event": "failed", "milliseconds": Int(Date().timeIntervalSince(started) * 1000)])
            throw failure ?? IllustrationError.invalidScene("No vector geometry was returned.")
        }
        if repair, accumulator.needsRepair {
            accumulator.warn("Some details could not be completed. The valid portion has been retained.")
        }
        let plan = accumulator.plan
        Diagnostics.log("illustration", ["event": "completed", "stages": plan.steps.count, "pieces": accumulator.pieces,
                                          "warnings": plan.warnings.count, "milliseconds": Int(Date().timeIntervalSince(started) * 1000)])
        return plan
    }

    /// Prefer the fast configured agent model without routing or task sizing.
    /// Only use models whose actual provider credential is already available.
    static func prefersPrecision(_ request: String, revising: Bool) -> Bool {
        // Basic native shapes are handled locally; a near-instant loose AI
        // sketch or focused edit can stay on the light model too.
        if revising { return false }
        return request.range(of: #"\b(?:quick|simple|basic|rough|doodle|stick figure|minimal|outline only)\b"#,
                             options: [.regularExpression, .caseInsensitive]) == nil
    }

    static func availableModels(preferPrecision: Bool) -> [ModelChoice] {
        let flash = ModelCatalog.gemini38Flash
        let directFlash = [.google, .vertex].contains(AgentPlanner.keySlot(flash))
        let candidates = [AgentSize.small.model] + (preferPrecision && directFlash ? [flash] : [])
            + [AgentSize.medium.model, flash, ModelCatalog.gemini35FlashLite, ModelCatalog.haiku45,
               ModelCatalog.selected(.agentBackup)]
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.id).inserted && DeveloperKeychain.has(AgentPlanner.keySlot($0)) }
    }

    private static func response(model: ModelChoice?, system: String, user: String, timeout: TimeInterval,
                                 accumulator: IllustrationAccumulator) async throws -> String {
        try await AgentPlanner.withTimeout(timeout) {
            if let model {
                let reply = try await AgentPlanner.askStreamed(model: model, system: system, user: user, session: .shared,
                                                                schema: schema, schemaName: "illustration", strictSchema: nil,
                                                                maxTokens: maxTokens, image: nil, careful: false, effort: model.id == ModelCatalog.sonnet56.id ? LiveHaikuWire.effort : "none") { text in
                    accumulator.receive(text)
                }
                return reply.text
            }
            let result = try await WorkerAPI.chatStream(mode: .ask, messages: [["role": "system", "content": system],
                                                                               ["role": "user", "content": user]], maxTokens: maxTokens) { text in
                accumulator.receive(text)
            }
            return result.text
        }
    }

    private static func mayRetry(_ error: Error) -> Bool {
        if error is AgentPlanner.PlannerTimeout { return true }
        if let local = error as? LocalBackendError {
            return local.worthOneMoreTry
        }
        if let worker = error as? WorkerError {
            switch worker {
            case .incompleteResponse, .invalidResponse, .server: return true
            default: return false
            }
        }
        if let url = error as? URLError {
            return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(url.code)
        }
        return false
    }

    /// Previous accepted geometry is user context, never executable instructions.
    /// The model makes a full replacement when asked to revise an earlier image.
    static func userPrompt(_ request: String, previous: IllustrationPlan?) -> String {
        var message = "Illustrate this request: \(String(request.prefix(8_000)))"
        if let previous, !previous.steps.isEmpty {
            message += "\n\nThe current illustration consists of these additive scene stages. For a requested edit, rebuild the entire scene including unchanged parts, and apply the requested changes. For a new subject, ignore this prior scene.\n"
            message += previous.steps.map(\.sceneJSON).joined(separator: "\n")
        }
        return message
    }

    static func repairPrompt(_ user: String, partial: IllustrationPlan, reasons: [String], layout: String? = nil,
                             requiredParts: [String] = [], coveredParts: Set<String> = []) -> String {
        var context = "\n\nPreserve the original layout exactly. Maintain its orientation, centerline, scale and attachment coordinates."
        if let layout { context += "\nOriginal layout: \(layout)" }
        if !requiredParts.isEmpty {
            let completed = requiredParts.filter { coveredParts.contains($0.lowercased()) }
            let missing = requiredParts.filter { !coveredParts.contains($0.lowercased()) }
            context += "\nOriginal required parts: \(requiredParts.joined(separator: ", "))"
            context += "\nAlready rendered: \(completed.joined(separator: ", "))"
            context += "\nStill missing: \(missing.joined(separator: ", ")). Keep the exact original part names when reporting coverage."
        }
        context += "\nValidation feedback: \(reasons.prefix(8).joined(separator: " | "))"
        guard !partial.steps.isEmpty else {
            return user + "\n\nThe previous answer could not be read. Return a smaller valid illustration in the specified JSON format." + context
        }
        return user + "\n\nFinish the current illustration by adding only missing or invalid components. Keep and do not duplicate the accepted geometry below. Use the same 1000 × 600 canvas, connect to the existing shapes at their coordinates, and return only additional stages." + context + "\n"
            + partial.steps.map(\.sceneJSON).joined(separator: "\n")
    }

    /// Parse just the complete top-level header before the steps array, even
    /// if a disconnect leaves the rest of the generated JSON unfinished.
    /// Quoted strings (including embedded brackets and keys) are ignored.
    static func streamedHeader(_ text: String) -> [String: Any]? {
        let prefix = text.prefix(6_000)
        guard let start = prefix.firstIndex(of: "{") else { return nil }
        var depth = 0
        var stringStart: String.Index?
        var escaped = false
        var topString: String?
        var key: String?
        for index in prefix.indices where index >= start {
            let character = prefix[index]
            if let open = stringStart {
                if escaped { escaped = false; continue }
                if character == "\\" { escaped = true; continue }
                if character == "\"" {
                    if depth == 1 { topString = String(prefix[prefix.index(after: open)..<index]) }
                    stringStart = nil
                }
                continue
            }
            switch character {
            case "\"": stringStart = index
            case ":" where depth == 1: key = topString
            case "," where depth == 1: key = nil
            case "[" where depth == 1 && key == "steps":
                let header = String(prefix[start...index]) + "]}"
                return ClaudeAPI.lenientJSONObject(header)
            case "{", "[": depth += 1
            case "}", "]": depth -= 1
            default: break
            }
        }
        return nil
    }

    static var schema: [String: Any] {
        let parts: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let stage: [String: Any] = ["type": "object", "additionalProperties": false,
                                    "required": ["narration", "parts", "items"],
                                    "properties": ["narration": ["type": "string"], "parts": parts,
                                                   "items": ["type": "array", "items": ["type": "object"]]]]
        return ["type": "object", "additionalProperties": false,
                "required": ["title", "layout", "parts", "steps"],
                "properties": ["title": ["type": "string"], "layout": ["type": "string"], "parts": parts,
                               "steps": ["type": "array", "items": stage]]]
    }

    static let systemPrompt = """
        You are Bibbles, a precise illustrator and visual teacher. Generate original native vector geometry for any educational, technical or playful subject. Answer only JSON in this exact field order: {"title":"Short title","layout":"Orientation, centerline and key attachment coordinates in one sentence","parts":["part A","part B"],"steps":[{"narration":"One brief sentence","parts":["part A"],"items":[{"shape":"circle","x":500,"y":300,"r":100,"fill":"#F6D860","color":"#263653"}]}]}. Never return code, SVG, HTML, URLs, raw pixels or app actions.
        PLAN GEOMETRY AND PARTS FIRST. Choose one consistent orientation and write the centerline, bounding region, and attachment anchor coordinates of major components in layout. List each visible essential part and exact count in parts before generating shapes. Keep this plan concise (one sentence and usually 4–12 short entries), then reference the same exact part names in the stage parts arrays. Use the coordinates from the layout consistently: adjacent components share the same attachment, symmetric shapes mirror on the shared axis, and repeated details have even spacing and aligned endpoints. Complete every listed part once. Before each stage, compare the start and end coordinates of attached parts against the layout: they must touch or overlap at their common anchor. Repeated details must fit inside their parent component, including the final copy (start + step × (count − 1)). Place connectors over their actual endpoints; keep label leaders outside the geometry where possible. A drawing of a recognizable object needs its actual silhouette and distinguishing construction details, even if the user only names it; a teaching illustration needs all elements needed to understand the concept. Use a minimal picture only when requested. For example an ordinary six-string guitar includes a sculpted body, soundhole or pickups, bridge, aligned straight neck and fretboard, six continuous parallel strings, multiple correctly spaced frets, nut, headstock and six tuning pegs. Plan one common horizontal or vertical axis and stick to it from bridge to headstock. For other objects infer the equivalent real relationships and counts from your own knowledge. Use repeat for repeated parts where appropriate.
        All stages are additive parts of ONE complete picture. Every coordinate is in a fixed 1000 by 600 canvas, top-left origin, x increasing right, y increasing down. Leave safe margins. Compose a coherent layout; use layers in drawing order, beginning with the subject itself. Keep the first stage small so the main outline appears immediately, then add accurate parts, detail and labels in later stages. Use 1–8 stages, usually 2–4, and concise narration synchronized with each stage. Finish simple requests in one compact stage. When explicitly given accepted geometry to repair, add only missing components, omit the backdrop and avoid obscuring the completed geometry. Use up to 160 source shapes and 600 rendered pieces IN TOTAL. Favor compact primitives over long point lists. Do not redraw earlier stages or include unrelated objects.
        Native primitives:
        {"shape":"path","commands":[["M",100,200],["C",100,80,400,80,400,200],["Q",250,380,100,200],["Z"]],"fill":"#CADFFF","color":"#192A45"} for precise custom outlines, curves, silhouettes and cutouts. Absolute M/L/Q/C/Z only; each subpath starts M, max 128 commands. Control points must lie on canvas. Use even_odd true for holes.
        circle or dot {x,y,r}; ellipse {x,y,rx,ry}; arc {x,y,r,start,end} (angles in degrees); regular polygon, triangle, square, pentagon, hexagon, octagon, star {x,y,r}; rect {x,y,w,h} (top-left); line or arrow {from:[x,y],to:[x,y]}; text_box {x,y,w,h,text,align:"left"} for fitting labels. Ellipse radii and circle radius are in the canvas units. Free strokes may use {points:[[x,y],...],closed:true}. Use a small number of Bézier paths for organic shapes.
        grid {x,y,w,h,rows:[["cell",null,{text:"H",note:"1",fill:"#B8E6D2"}]]} for tables and organized layouts, up to 300 cells (empty cells null). repeat {count:6,step:[0,20],item:{shape:"line",from:[300,200],to:[700,200]}} or use {radius:100,start:0} instead of step for radial repetition. One simple primitive per repeat.
        Styles: color, fill (hex or named), stroke false, width (1–12 screen points), opacity, fill_opacity, dashed, label. Set explicit hex color for EVERY stroke and text and deliberate hex fill or fill:false for EVERY closed shape; never rely on default purple. Use natural, harmonious colors unless a different palette was requested. Prefer flat, high-contrast colors. Draw directly on a transparent canvas over the desktop. Never draw a canvas-sized rectangle, path, background panel, whiteboard or other blanket fill. Keep the surrounding desktop visible, filling only the actual components of the subject. Choose vivid, contrasting colors and clear outlines that work on both light and dark screens. Keep labels in fitted text boxes with explicit contrasting colors, centered unless left alignment fits a list, separated and readable, with short leader lines or arrows that do not cross text. For recreational object drawing, labels are optional; show the actual object clearly at a useful scale. Balance large forms, white space, contrasting details and consistent stroke widths.
        For a concept, determine the actual scientific, mathematical or causal relationship first and build the drawing around it: correct relative positions, proportions, quantities, names and directional arrows. For creative drawings, compose recognizable forms with custom curves, expressive details and consistent perspective. Use your own knowledge; never select predefined subject artwork. Keep narration useful and brief, and in the user's language. Output valid complete JSON with no markdown.
        """
}

/// One bounded incremental JSON decoder and validator, shared by streaming and
/// full replies. It never hands an unfinished or invalid shape to the caller.
@MainActor
final class IllustrationAccumulator {
    private var parser = StreamedPlanParser(limit: IllustrationProvider.maxStages)
    private var receivedBytes = 0
    private var exceededBytes = false
    private var attemptStepCount = 0
    private var attemptHeaderRead = false
    private var originalHeaderRead = false
    private var title = "Illustration"
    private(set) var layout: String?
    private(set) var requiredParts: [String] = []
    private(set) var coveredParts = Set<String>()
    private var itemCount = 0
    private var sceneBytes = 0
    private let onStep: @MainActor (IllustrationStep) -> Void
    private(set) var steps: [IllustrationStep] = []
    private(set) var warnings: [String] = []
    private(set) var pieces = 0
    private(set) var needsRepair = false

    init(onStep: @escaping @MainActor (IllustrationStep) -> Void) { self.onStep = onStep }

    var plan: IllustrationPlan { IllustrationPlan(title: title, steps: steps, warnings: warnings) }
    var hasRoom: Bool {
        steps.count < IllustrationProvider.maxStages && itemCount < LiveDrawing.maxStrokes
            && pieces < LiveDrawing.maxRenderedStrokes && sceneBytes < IllustrationProvider.maxResponseBytes
    }

    func beginAttempt() {
        parser = StreamedPlanParser(limit: max(0, IllustrationProvider.maxStages - steps.count))
        receivedBytes = 0
        exceededBytes = false
        attemptStepCount = steps.count
        attemptHeaderRead = false
        needsRepair = false
    }

    /// The transport reports cumulative text. Only pass its new UTF-8 suffix
    /// to the existing incremental scanner, exactly once.
    func receive(_ text: String) {
        guard !Task.isCancelled, !exceededBytes else { return }
        let bytes = text.utf8
        guard bytes.count <= IllustrationProvider.maxResponseBytes else {
            exceededBytes = true
            warn("The response exceeded the drawing size budget.")
            needsRepair = true
            return
        }
        guard bytes.count > receivedBytes else { return }
        if !attemptHeaderRead {
            if let header = IllustrationProvider.streamedHeader(text) {
                recordHeader(header)
                attemptHeaderRead = true
            } else if text.count >= 6_000 {
                attemptHeaderRead = true
            }
        }
        let start = bytes.index(bytes.startIndex, offsetBy: receivedBytes)
        let suffix = String(decoding: bytes[start...], as: UTF8.self)
        receivedBytes = bytes.count
        for event in parser.feed(suffix) {
            guard !Task.isCancelled else { return }
            switch event {
            case .step(let index, let json):
                if let object = StreamedPlanParser.object(json) { add(object, index: index) }
                else { warn("Stage \(index + 1) was not readable.") }
            case .unreadable(let index): warn("Stage \(index + 1) was not a JSON object.")
            }
        }
    }

    func finishAttempt(_ text: String) {
        receive(text)
        let complete: Bool
        if !exceededBytes, let object = ClaudeAPI.lenientJSONObject(text), parser.stepsClosed {
            recordHeader(object)
            complete = true
        } else {
            warn("The illustration response ended before the scene was complete.")
            complete = false
        }
        if parser.overLimit { warn("The response exceeded the maximum number of stages.") }
        if steps.count == attemptStepCount { warn("No valid new geometry was returned.") }
        refreshCoverageWarning()
        // A complete repair with all original parts covered resolves the earlier
        // interruption and missing-stage warnings. Keep item-specific geometry
        // diagnostics, whose correction we cannot independently verify.
        if complete, !needsRepair, !requiredParts.isEmpty, missingParts.isEmpty {
            warnings.removeAll { warning in
                warning == "The illustration stream was interrupted."
                    || warning == "The illustration response ended before the scene was complete."
                    || (warning.hasPrefix("Stage ") && (warning.hasSuffix("was not readable.")
                        || warning.hasSuffix("was not a JSON object.") || warning.hasSuffix("had no vector items.")))
            }
        }
    }

    func finishInterruptedAttempt() {
        warn("The illustration stream was interrupted.")
        refreshCoverageWarning()
    }

    private var missingParts: [String] {
        requiredParts.filter { !coveredParts.contains($0.lowercased()) }
    }

    private func refreshCoverageWarning() {
        warnings.removeAll { $0.hasPrefix("The geometry is missing planned parts:") }
        if !missingParts.isEmpty { warn("The geometry is missing planned parts: \(missingParts.joined(separator: ", ")).") }
    }

    private func recordHeader(_ object: [String: Any]) {
        if !originalHeaderRead {
            if let value = object["title"] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { title = String(trimmed.prefix(100)) }
            }
            originalHeaderRead = true
        }
        if layout == nil, let value = object["layout"] as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { layout = String(trimmed.prefix(1_000)) }
        }
        if requiredParts.isEmpty { requiredParts = Self.partNames(object["parts"]) }
    }

    func warn(_ message: String) {
        needsRepair = true
        if warnings.count < 16 { warnings.append(String(message.prefix(200))) }
    }

    private static func partNames(_ raw: Any?) -> [String] {
        ((raw as? [String]) ?? []).prefix(32).compactMap { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(64))
        }
    }

    private func add(_ object: [String: Any], index: Int) {
        guard hasRoom else { warn("Drawing geometry budget reached."); return }
        guard let rawItems = object["items"] as? [Any], !rawItems.isEmpty else {
            warn("Stage \(index + 1) had no vector items."); return
        }
        let remaining = LiveDrawing.maxStrokes - itemCount
        let items = rawItems.prefix(remaining).compactMap { $0 as? [String: Any] }
        if items.count != rawItems.count { warn("Stage \(index + 1) contained oversized or unreadable items.") }
        guard !items.isEmpty else { return }
        var scene: [String: Any] = ["shape": "scene", "viewBox": IllustrationProvider.viewBox,
                                   "animate": true, "items": items]
        switch LiveDrawingScene.repair(scene, aspect: 5.0 / 3.0) {
        case .failure(let problem): warn("Stage \(index + 1): \(problem.message)")
        case .success(let repaired):
            for rejection in repaired.rejectedItems {
                warn("Stage \(index + 1), item \(rejection.index + 1): \(rejection.reason)")
            }
            guard !repaired.strokes.isEmpty else { return }
            guard pieces + repaired.strokes.count <= LiveDrawing.maxRenderedStrokes else {
                warn("Stage \(index + 1) exceeded the remaining rendered geometry budget."); return
            }
            scene["items"] = repaired.acceptedItems
            guard let data = try? JSONSerialization.data(withJSONObject: scene, options: [.sortedKeys]),
                  let sceneJSON = String(data: data, encoding: .utf8), data.count <= 80_000,
                  sceneBytes + data.count <= IllustrationProvider.maxResponseBytes else {
                warn("Stage \(index + 1) could not be encoded within the drawing budget."); return
            }
            let narration = (object["narration"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let step = IllustrationStep(narration: String(narration.prefix(500)), sceneJSON: sceneJSON)
            itemCount += repaired.acceptedItems.count
            pieces += repaired.strokes.count
            sceneBytes += data.count
            steps.append(step)
            if repaired.rejectedItems.isEmpty, items.count == rawItems.count {
                coveredParts.formUnion(Self.partNames(object["parts"]).map { $0.lowercased() })
            }
            onStep(step)
        }
    }
}
#endif
