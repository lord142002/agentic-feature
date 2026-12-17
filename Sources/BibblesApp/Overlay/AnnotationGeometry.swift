import Foundation

enum AnnotationGeometry {
    static func isValid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.size.width > 0 && rect.size.height > 0
    }

    static func arrow(to target: CGRect, from requested: CGPoint?, within bounds: CGRect, avoiding obstacles: [CGRect] = []) -> (CGPoint, CGPoint)? {
        guard isValid(target), bounds.contains(target) else { return nil }
        let padded = target.insetBy(dx: -8, dy: -8)
        let candidates = [requested,
                          CGPoint(x: padded.minX - 60, y: padded.midY),
                          CGPoint(x: padded.maxX + 60, y: padded.midY),
                          CGPoint(x: padded.midX, y: padded.maxY + 60),
                          CGPoint(x: padded.midX, y: padded.minY - 60)].compactMap { $0 }
        for start in candidates where bounds.contains(start) && !padded.contains(start) {
            let dx = start.x - target.midX, dy = start.y - target.midY
            let t = min(dx == 0 ? .infinity : padded.width / (2 * abs(dx)),
                        dy == 0 ? .infinity : padded.height / (2 * abs(dy)))
            let end = CGPoint(x: target.midX + dx * t, y: target.midY + dy * t)
            let corridor = CGRect(origin: start, size: CGSize(width: end.x - start.x, height: end.y - start.y))
                .standardized.insetBy(dx: -10, dy: -10)
            if !obstacles.contains(where: { $0.intersects(corridor) }) { return (start, end) }
        }
        return nil
    }

    /// Search outward from the control, including left and right placements near display edges.
    static func badgeOrigin(for target: CGRect, size: CGSize, within bounds: CGRect,
                            avoiding obstacles: [CGRect]) -> CGPoint? {
        guard isValid(target), size.width <= bounds.width, size.height <= bounds.height else { return nil }
        for gap: CGFloat in [12, 44, 76] {
            let left = target.minX - size.width - gap
            let right = target.maxX + gap
            let above = target.maxY + gap
            let below = target.minY - size.height - gap
            let middle = target.midY - size.height / 2
            let center = target.midX - size.width / 2
            let candidates = [CGPoint(x: center, y: above), CGPoint(x: center, y: below),
                              CGPoint(x: right, y: middle), CGPoint(x: left, y: middle),
                              CGPoint(x: left, y: above), CGPoint(x: right, y: above),
                              CGPoint(x: left, y: below), CGPoint(x: right, y: below)]
            for point in candidates {
                let origin = CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX - size.width),
                                     y: min(max(point.y, bounds.minY), bounds.maxY - size.height))
                let frame = CGRect(origin: origin, size: size).insetBy(dx: -2, dy: -2)
                if !target.intersects(frame), !obstacles.contains(where: { $0.intersects(frame) }) {
                    return origin
                }
            }
        }
        return nil
    }

    static func relativePoint(in bounds: CGRect, request: String, pointer: CGPoint) -> CGPoint {
        let text = request.lowercased()
        if text.contains("center-screen") || text.contains("center of the screen") { return CGPoint(x: bounds.midX, y: bounds.midY) }
        if text.contains("top-right-quadrant") { return CGPoint(x: bounds.minX + bounds.width * 0.75, y: bounds.minY + bounds.height * 0.75) }
        return pointer
    }
}
