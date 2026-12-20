#if BIBBLES_DEVELOPER
import Foundation

enum LiveTargeting {
    static func point(in frame: CGRect, hits: (CGPoint) -> Bool) -> CGPoint? {
        guard !frame.isEmpty, !frame.isInfinite, frame.midX.isFinite, frame.midY.isFinite else { return nil }
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (-1, 0), (1, 0), (0, -1), (0, 1),
                                            (-1, -1), (1, -1), (-1, 1), (1, 1)]
        for (x, y) in offsets {
            let point = CGPoint(x: frame.midX + frame.width * x * 0.32,
                                y: frame.midY + frame.height * y * 0.32)
            if hits(point) { return point }
        }
        return nil
    }
}

extension LiveDrawing {
    static func anchored(_ object: [String: Any], frame: CGRect, window: CGRect) -> [String: Any]? {
        let visible = frame.intersection(window)
        guard !visible.isEmpty else { return nil }
        let box = visible.insetBy(dx: -4, dy: -4).intersection(window)
        var result = object
        let shape = (object["shape"] as? String)?.lowercased() ?? "callout"
        result["shape"] = shape
        let x = (box.minX - window.minX) * 1000 / window.width
        let y = (box.minY - window.minY) * 1000 / window.height
        let w = box.width * 1000 / window.width
        let h = box.height * 1000 / window.height
        switch shape {
        case "highlight", "underline", "callout", "rect", "rectangle":
            result["x"] = x
            result["y"] = y
            result["w"] = w
            result["h"] = h
        case "circle", "ellipse", "oval":
            result["shape"] = "ellipse"
            result["x"] = x + w / 2
            result["y"] = y + h / 2
            result["rx"] = w / 2
            result["ry"] = box.height * 500 / window.width
        case "arrow":
            let left = x > 1000 - x - w
            let edge = left ? x : x + w
            if object["from"] == nil {
                result["from"] = [left ? max(0, edge - 110) : min(1000, edge + 110), y + h / 2]
            }
            result["to"] = [edge, y + h / 2]
        default: return nil
        }
        return result
    }

    static func labelFrame(around box: CGRect, size: CGSize, in bounds: CGRect, avoiding occupied: [CGRect]) -> CGRect {
        let gap: CGFloat = 10
        let x = box.midX - size.width / 2
        let y = box.midY - size.height / 2
        let positions = [CGPoint(x: x, y: box.maxY + gap), CGPoint(x: x, y: box.minY - gap - size.height),
                         CGPoint(x: box.maxX + gap, y: y), CGPoint(x: box.minX - gap - size.width, y: y)]
        var best = CGRect.zero
        var lowest = CGFloat.infinity
        for origin in positions {
            let frame = CGRect(x: max(4, min(origin.x, bounds.width - size.width - 4)),
                               y: max(4, min(origin.y, bounds.height - size.height - 4)),
                               width: size.width, height: size.height)
            var score: CGFloat = 0
            for obstacle in occupied + [box] {
                let overlap = frame.intersection(obstacle.insetBy(dx: -3, dy: -3))
                if !overlap.isNull { score += overlap.width * overlap.height }
            }
            if score < lowest { lowest = score; best = frame }
            if score == 0 { break }
        }
        return best
    }
}
#endif
