#if BIBBLES_DEVELOPER
import Foundation
import CoreGraphics

/// Native vector path commands. The points are in the same coordinate space as the rest
/// of the drawing, so the renderer can place the original Bézier curves on any display.
enum LiveVectorPath {
    enum Verb: String, Equatable {
        case move = "M", line = "L", quad = "Q", cubic = "C", close = "Z"

        var pointCount: Int {
            switch self {
            case .move, .line: return 1
            case .quad: return 2
            case .cubic: return 3
            case .close: return 0
            }
        }
    }

    struct Parsed {
        let verbs: [Verb]
        let points: [CGPoint]
        let closed: Bool
    }

    static func parse(_ raw: Any?) -> Result<Parsed, LiveStepProblem> {
        let invalid = LiveStepProblem("Use absolute M x y, L x y, Q cx cy x y, C cx1 cy1 cx2 cy2 x y, and Z commands. Begin each subpath with M. Coordinates must be in the drawing; at most 128 commands.")
        guard let commands = raw as? [[Any]], (2...128).contains(commands.count) else { return .failure(invalid) }
        var verbs: [Verb] = []
        var points: [CGPoint] = []
        var open = false
        var hasLine = false
        var subpathHasLine = false
        var hasClosedPath = false
        for command in commands {
            guard let op = command.first as? String, let verb = Verb(rawValue: op.uppercased()),
                  command.count == 1 + 2 * verb.pointCount else { return .failure(invalid) }
            let values = command.dropFirst().compactMap(LiveDrawing.number)
            guard values.count == command.count - 1,
                  values.allSatisfy({ (-0.00001...1000.00001).contains($0) }) else { return .failure(invalid) }
            switch verb {
            case .move:
                open = true
                subpathHasLine = false
            case .close:
                guard open, subpathHasLine else { return .failure(invalid) }
                open = false
                hasClosedPath = true
            case .line, .quad, .cubic:
                guard open else { return .failure(invalid) }
                hasLine = true
                subpathHasLine = true
            }
            for index in stride(from: 0, to: values.count, by: 2) {
                points.append(CGPoint(x: min(max(values[index], 0), 1000), y: min(max(values[index + 1], 0), 1000)))
            }
            verbs.append(verb)
        }
        guard hasLine else { return .failure(invalid) }
        return .success(Parsed(verbs: verbs, points: points, closed: hasClosedPath))
    }

    static func build(_ verbs: [Verb], points: [CGPoint]) -> CGPath? {
        guard verbs.reduce(0, { $0 + $1.pointCount }) == points.count else { return nil }
        let path = CGMutablePath()
        var index = 0
        for verb in verbs {
            switch verb {
            case .move: path.move(to: points[index])
            case .line: path.addLine(to: points[index])
            case .quad: path.addQuadCurve(to: points[index + 1], control: points[index])
            case .cubic: path.addCurve(to: points[index + 2], control1: points[index], control2: points[index + 1])
            case .close: path.closeSubpath()
            }
            index += verb.pointCount
        }
        return path
    }
}
#endif
