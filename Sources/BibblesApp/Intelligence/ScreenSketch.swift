import AppKit

/// A creative drawing lives in display space. It needs only the user's description.
struct ScreenSketch: Decodable {
    let strokes: [Stroke]
    let aspectRatio: Double?

    struct Stroke: Decodable {
        let points: [ExplanationPoint]
        let tone: DoodleTone?
        let color: String?
        let width: CGFloat?
        let cubic: Bool?
        let closed: Bool?

        private enum CodingKeys: String, CodingKey { case points, tone, color, width, cubic, closed }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if let pairs = try? fields.decode([[Double]].self, forKey: .points) {
                guard pairs.allSatisfy({ $0.count == 2 }) else { throw SketchError.invalidDrawing }
                points = pairs.map { ExplanationPoint(x: $0[0], y: $0[1]) }
            } else {
                points = try fields.decode([ExplanationPoint].self, forKey: .points)
            }
            tone = try fields.decodeIfPresent(DoodleTone.self, forKey: .tone)
            color = try fields.decodeIfPresent(String.self, forKey: .color)
            width = try fields.decodeIfPresent(CGFloat.self, forKey: .width)
            cubic = try fields.decodeIfPresent(Bool.self, forKey: .cubic)
            closed = try fields.decodeIfPresent(Bool.self, forKey: .closed)
        }

        var isValid: Bool {
            (2...160).contains(points.count) && points.allSatisfy(\.isValid)
                && points.dropFirst().contains(where: { $0 != points.first })
                && (cubic != true || (points.count - 1).isMultiple(of: 3))
                && (color.map { Self.rgb($0) != nil } ?? (tone != nil))
                && (width.map { (0.75...9).contains($0) } ?? true)
        }

        var ink: NSColor {
            if let color, let rgb = Self.rgb(color) {
                return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                               green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
            return (tone ?? .violet).color
        }

        private static func rgb(_ text: String) -> UInt32? {
            guard text.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil else { return nil }
            return UInt32(text.dropFirst(), radix: 16)
        }

        func path(through points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.move(to: points[0])
            if cubic == true {
                for index in stride(from: 1, to: points.count, by: 3) {
                    path.addCurve(to: points[index + 2], control1: points[index], control2: points[index + 1])
                }
            } else {
                points.dropFirst().forEach { path.addLine(to: $0) }
            }
            if closed == true { path.closeSubpath() }
            return path
        }
    }

    static func requestedSize(in request: String, default fallback: CGFloat) -> CGFloat {
        let text = request.lowercased()
        if let range = text.range(of: #"\b[0-9]{1,5}(?:\s*|-)(?:px|pixels?|pt|points?)\b"#, options: .regularExpression),
           let size = Int(text[range].prefix(while: \.isNumber)), size > 0 {
            return CGFloat(size)
        }
        if text.range(of: #"\b(?:tiny|small)\b"#, options: .regularExpression) != nil { return fallback * 0.55 }
        if text.range(of: #"\b(?:large|big|huge)\b"#, options: .regularExpression) != nil { return fallback * 1.65 }
        return fallback
    }

    static func isRequested(_ request: String) -> Bool {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ScreenQuestionKind.requestsLevels(text) { return false }
        if text.hasPrefix("/draw ") { return !text.dropFirst(6).trimmingCharacters(in: .whitespaces).isEmpty }
        guard text.range(of: #"^(?:(?:hey bibbles|bibbles)[, ]+)?(?:(?:can|could|would) you )?(?:please )?(?:draw|sketch|doodle)\s+\S"#, options: .regularExpression) != nil else { return false }
        return SimpleDrawingCommand.parse(text) == nil && !SimpleDrawingCommand.requiresGrounding(text)
            && text.range(of: #"\b(?:button|menu|toolbar|field|selected|visible|above this|below this)\b"#, options: .regularExpression) == nil
    }

    static func decode(_ text: String) throws -> ScreenSketch {
        guard text.utf8.count <= 120_000,
              let scene = try? JSONDecoder().decode(Self.self, from: Data(ClaudeAPI.jsonObjectText(text).utf8)),
              (1...32).contains(scene.strokes.count), scene.strokes.allSatisfy(\.isValid),
              (0.2...5).contains(scene.aspectRatio ?? 1) else { throw SketchError.invalidDrawing }
        return scene
    }

    @MainActor static func generate(_ request: String) async throws -> ScreenSketch {
        let instruction = """
        Draw recognizable vector art. Return only JSON with aspectRatio (width divided by height, 0.2 to 5)
        and strokes in drawing order: silhouette first, internal lines second, fine details last.
        Each stroke has a color in #RRGGBB, width from 0.75 to 9, and points as compact numeric [x,y] pairs.
        Use normalized coordinates (0 to 1, origin top left), filling the canvas with balanced margins.
        Use cubic:true for smooth contours: first point is the start, then groups of control1, control2, endpoint.
        Omit cubic for straight segments and set closed:true for closed contours. Use separate strokes for
        disconnected features. Keep proportional spacing and symmetry where appropriate. Use the requested
        colors, otherwise use a cohesive palette with thinner strokes for details. Use at most 24 strokes
        with at most 100 points across the entire drawing, and round coordinates to three decimals. You have no screen image. Output geometry only.
        """
        let mode = WorkerAPI.mode(for: ChatConversationStore.model)
        let local = Backends.isLocal
        let backend = Backends.current
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard local == Backends.isLocal else { throw CancellationError() }
            let compact = attempt == 0 ? "" : " Use only straight segments, 8 strokes maximum, 40 points total. Output a single complete JSON object."
            do {
                #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
                if local, DeveloperKeychain.has(.openrouter) {
                    let data = try await LocalBackend.drawing(body: [
                        "system": instruction + compact,
                        "messages": [["role": "user", "content": String(request.prefix(4000))]],
                        "max_tokens": 3072
                    ], session: .shared)
                    try Task.checkCancellation()
                    return try decode(WorkerAPI.parseChat(data, mode: .deep))
                }
                #endif
                let text = try await backend.chat(mode: mode, messages: [
                    ["role": "system", "content": instruction + compact],
                    ["role": "user", "content": String(request.prefix(4000))]
                ], maxTokens: 4096, session: .shared)
                try Task.checkCancellation()
                return try decode(text)
            } catch {
                let recoverable = (error as? WorkerError).map { [.server, .invalidResponse, .incompleteResponse, .temporarilyUnavailable].contains($0) } ?? (error is SketchError)
                guard attempt == 0, recoverable else { throw error }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw SketchError.invalidDrawing
    }

    func marks(near point: CGPoint, in frame: CGRect, request: String = "") -> [DoodleMark] {
        let area = frame.insetBy(dx: 14, dy: 14)
        guard area.width > 0, area.height > 0 else { return [] }
        let aspect = aspectRatio ?? 1
        let paths = strokes.map { stroke in
            stroke.path(through: stroke.points.map { CGPoint(x: $0.x * aspect, y: 1 - $0.y) })
        }
        let artwork = paths.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
        let size = Self.requestedSize(in: request, default: min(360, min(area.width, area.height) * 0.65))
        let scale = min(size / max(artwork.width, artwork.height), area.width / artwork.width, area.height / artwork.height)
        let width = artwork.width * scale
        let height = artwork.height * scale
        let x = min(max(point.x - width / 2, area.minX), area.maxX - width)
        let y = min(max(point.y - height / 2, area.minY), area.maxY - height)
        let rect = CGRect(x: x, y: y, width: width, height: height)
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: x - artwork.minX * scale, ty: y - artwork.minY * scale)
        return zip(strokes, paths).compactMap { stroke, path in
            guard let outline = path.copy(using: &transform) else { return nil }
            return DoodleMark(shape: .line, rect: rect, tone: stroke.tone ?? .violet,
                              points: stroke.points.map { CGPoint(x: $0.x * aspect, y: 1 - $0.y).applying(transform) },
                              outline: outline, ink: stroke.ink, lineWidth: stroke.width ?? 2.6)
        }
    }

    enum SketchError: LocalizedError {
        case invalidDrawing, displayChanged
        var errorDescription: String? {
            switch self {
            case .invalidDrawing: return "I couldn’t turn that description into a drawing. Try describing its main shapes."
            case .displayChanged: return "The display changed while I was drawing. Ask again on the display you want."
            }
        }
    }
}
