#if BIBBLES_DEVELOPER
import Foundation
import CoreGraphics

/// A scene is authored by the model in its own logical canvas, then fitted to the
/// target window without changing proportions. It contains only generic drawing primitives.
enum LiveDrawingScene {
    struct RejectedItem: Equatable {
        let index: Int
        let reason: String
    }

    /// A dedicated illustration can recover individual primitives without weakening the
    /// all-or-nothing parser used by the screen-control agent's original draw tool.
    struct Repaired {
        var strokes: [LiveDrawing.Stroke] = []
        var acceptedItems: [[String: Any]] = []
        var rejectedItems: [RejectedItem] = []
    }

    private struct Layout {
        let width: Double
        let height: Double
        let fittedSize: CGSize
        let origin: CGPoint
        let animate: Bool

        var aspect: Double { width / height }

        func place(_ strokes: [LiveDrawing.Stroke]) -> [LiveDrawing.Stroke] {
            strokes.map { stroke in
                var placed = stroke
                placed.points = stroke.points.map {
                    CGPoint(x: origin.x + $0.x * fittedSize.width / 1000,
                            y: origin.y + $0.y * fittedSize.height / 1000)
                }
                placed.instant = !animate || stroke.instant
                return placed
            }
        }
    }

    static func make(_ object: [String: Any], aspect targetAspect: Double) -> Result<[LiveDrawing.Stroke], LiveStepProblem> {
        do {
            let layout = try layout(for: object, targetAspect: targetAspect)
            guard let items = object["items"] as? [[String: Any]], !items.isEmpty,
                  items.count <= LiveDrawing.maxStrokes else { throw invalidScene }
            let normalized = try items.map { try normalize($0, width: layout.width, height: layout.height) }
            let strokes = try LiveDrawing.parseItems(normalized, aspect: layout.aspect, allowScene: false).get()
            let visible = strokes.filter { !isCanvasBackdrop($0) }
            guard !visible.isEmpty else { throw LiveStepProblem("The scene contains no visible drawing on a transparent canvas.") }
            return .success(layout.place(visible))
        } catch let problem as LiveStepProblem { return .failure(problem) }
        catch { return .failure(LiveStepProblem("The vector scene could not be read.")) }
    }

    /// Independently parses complete items, preserving the model's scene coordinates and drawing
    /// order. Only fully validated primitives are returned. An invalid header is always fatal.
    static func repair(_ object: [String: Any], aspect targetAspect: Double) -> Result<Repaired, LiveStepProblem> {
        do {
            let layout = try layout(for: object, targetAspect: targetAspect)
            guard let items = object["items"] as? [Any], !items.isEmpty,
                  items.count <= LiveDrawing.maxStrokes else { throw invalidScene }
            var result = Repaired()
            for (index, raw) in items.enumerated() {
                do {
                    guard let item = raw as? [String: Any] else {
                        throw LiveStepProblem("Each item must be a vector primitive object.")
                    }
                    let normalized = try normalize(item, width: layout.width, height: layout.height)
                    let strokes = try LiveDrawing.parseItems([normalized], aspect: layout.aspect, allowScene: false).get()
                    // A blanket fill hides the actual desktop. Ignore it even when a model emits one.
                    guard !strokes.contains(where: isCanvasBackdrop) else { continue }
                    guard result.strokes.count + strokes.count <= LiveDrawing.maxRenderedStrokes else {
                        throw LiveStepProblem("At most \(LiveDrawing.maxRenderedStrokes) rendered pieces per drawing.")
                    }
                    guard strokes.allSatisfy(isRenderable) else {
                        throw LiveStepProblem("The shape needs visible, finite geometry inside the canvas.")
                    }
                    result.strokes += layout.place(strokes)
                    result.acceptedItems.append(item)
                } catch let problem as LiveStepProblem {
                    result.rejectedItems.append(.init(index: index, reason: problem.message))
                } catch {
                    result.rejectedItems.append(.init(index: index, reason: "The vector item could not be read."))
                }
            }
            return .success(result)
        } catch let problem as LiveStepProblem { return .failure(problem) }
        catch { return .failure(LiveStepProblem("The vector scene could not be read.")) }
    }

    private static let invalidScene = LiveStepProblem("Give a scene with viewBox [width,height] (1–10000) and a nonempty items array.")

    private static func layout(for object: [String: Any], targetAspect: Double) throws -> Layout {
        guard let viewBox = object["viewBox"] as? [Any], viewBox.count == 2,
              let width = LiveDrawing.number(viewBox[0]), let height = LiveDrawing.number(viewBox[1]),
              (1...10_000).contains(width), (1...10_000).contains(height) else { throw invalidScene }
        let sceneAspect = width / height
        guard (0.05...20).contains(sceneAspect) else { throw LiveStepProblem("Scene aspect ratio is too extreme.") }
        let frame: CGRect
        if let raw = object["frame"] {
            guard let values = raw as? [Any], values.count == 4 else { throw LiveStepProblem("Scene frame is [x,y,w,h] on the screen (0–1000).") }
            let numbers = values.compactMap(LiveDrawing.number)
            guard numbers.count == 4, numbers[0] >= 0, numbers[1] >= 0,
                  numbers[2] > 0, numbers[3] > 0, numbers[0] + numbers[2] <= 1000,
                  numbers[1] + numbers[3] <= 1000 else { throw LiveStepProblem("Scene frame must fit the target window.") }
            frame = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        } else {
            frame = CGRect(x: 25, y: 25, width: 950, height: 950)
        }
        let aspect = targetAspect.isFinite && targetAspect > 0 ? targetAspect : 1
        let fittedWidth = min(frame.width, frame.height * sceneAspect / aspect)
        let fittedHeight = min(frame.height, fittedWidth * aspect / sceneAspect)
        guard fittedWidth.isFinite, fittedHeight.isFinite, fittedWidth > 0, fittedHeight > 0 else {
            throw LiveStepProblem("The drawing frame is too small for this display.")
        }
        return Layout(width: width, height: height, fittedSize: CGSize(width: fittedWidth, height: fittedHeight),
                      origin: CGPoint(x: frame.midX - fittedWidth / 2, y: frame.midY - fittedHeight / 2),
                      animate: object["animate"] as? Bool ?? false)
    }

    /// Detect a filled sheet, including a vector path or polygon masquerading as one.
    /// Sample the interior only after a cheap bounds check; ordinary small marks
    /// and object fills take the fast path. Coordinates are normalized before fitting.
    static func isCanvasBackdrop(_ stroke: LiveDrawing.Stroke) -> Bool {
        guard stroke.fill != nil, stroke.text == nil, !stroke.highlight,
              stroke.opacity * stroke.fillOpacity > 0,
              let first = stroke.points.first else { return false }
        let bounds = stroke.points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { rect, point in
            rect.union(CGRect(origin: point, size: .zero))
        }
        guard bounds.width >= 850, bounds.height >= 850 else { return false }
        let path: CGPath
        if let verbs = stroke.pathVerbs, let native = LiveVectorPath.build(verbs, points: stroke.points) {
            path = native
        } else {
            let polygon = CGMutablePath()
            polygon.addLines(between: stroke.points)
            polygon.closeSubpath()
            path = polygon
        }
        let rule: CGPathFillRule = stroke.evenOdd ? .evenOdd : .winding
        let samples = [100.0, 300, 500, 700, 900]
        var covered = 0
        for x in samples {
            for y in samples where path.contains(CGPoint(x: x, y: y), using: rule) { covered += 1 }
        }
        return covered >= 23
    }

    private static func isRenderable(_ stroke: LiveDrawing.Stroke) -> Bool {
        guard stroke.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite &&
            (-0.001...1000.001).contains($0.x) && (-0.001...1000.001).contains($0.y) }),
              let first = stroke.points.first, stroke.opacity > 0 else { return false }
        if stroke.text != nil { return true }
        guard !stroke.noStroke || stroke.fill != nil || stroke.highlight else { return false }
        return stroke.points.dropFirst().contains { $0 != first }
    }

    private static func normalize(_ object: [String: Any], width: Double, height: Double) throws -> [String: Any] {
        let invalid = LiveStepProblem("Scene coordinates must be finite numbers in its viewBox.")
        let shape = (object["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        guard shape != "scene", object["id"] == nil else {
            throw LiveStepProblem("Use one scene at a time. UI control annotations use top-level strokes with control ids.")
        }
        let sx = 1000 / width
        let sy = 1000 / height
        var item = object
        let horizontal = ["x", "cx", "r", "radius", "rx", "ry", "w", "width_units"]
        let vertical = ["y", "cy"]
        func scale(_ key: String, by factor: Double) throws {
            guard let raw = object[key] else { return }
            guard let number = LiveDrawing.number(raw) else { throw invalid }
            item[key] = number * factor
        }
        for key in horizontal { try scale(key, by: sx) }
        for key in vertical { try scale(key, by: sy) }
        // Ellipse radii and diameters are measured in the same units as the canvas width.
        let heightFactor = ["ellipse", "oval"].contains(shape) ? sx : sy
        for key in ["h", "height"] { try scale(key, by: heightFactor) }
        if !["text", "label", "text_box"].contains(shape) { try scale("size", by: sx) }
        func pair(_ raw: Any) throws -> [Double] {
            guard let point = LiveDrawing.pair(raw) else { throw invalid }
            return [point.x * sx, point.y * sy]
        }
        for key in ["from", "to", "step"] {
            if let raw = object[key] { item[key] = try pair(raw) }
        }
        if let raw = object["points"] {
            guard let points = raw as? [Any], points.count <= LiveDrawing.maxPoints else { throw invalid }
            item["points"] = try points.map(pair)
        }
        if let raw = object["commands"] {
            guard let commands = raw as? [[Any]], commands.count <= 128 else { throw invalid }
            item["commands"] = try commands.map { command -> [Any] in
                guard let op = command.first as? String else { throw invalid }
                let numbers = command.dropFirst().compactMap(LiveDrawing.number)
                guard numbers.count == command.count - 1 else { throw invalid }
                let coordinates: [Any] = numbers.enumerated().map { index, number in number * (index.isMultiple(of: 2) ? sx : sy) }
                return [op as Any] + coordinates
            }
        }
        if shape == "repeat" {
            guard let child = object["item"] as? [String: Any],
                  !["scene", "grid", "repeat"].contains((child["shape"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)) else {
                throw LiveStepProblem("Repeat needs one basic shape or path as its item.")
            }
            item["item"] = try normalize(child, width: width, height: height)
        }
        // Fast, flat illustrations by default. Models can explicitly request shading.
        item["flat"] = object["flat"] as? Bool ?? true
        return item
    }
}

/// Generic data grid. The agent supplies all cell content and optional colors; null cells
/// leave gaps, enabling layouts such as a periodic table, matrix, timetable or fretboard chart.
enum LiveDrawingGrid {
    static func make(_ object: [String: Any]) -> Result<[LiveDrawing.Stroke], LiveStepProblem> {
        guard let x = LiveDrawing.number(object["x"]), let y = LiveDrawing.number(object["y"]),
              let w = LiveDrawing.number(object["w"]), let h = LiveDrawing.number(object["h"]),
              x >= 0, y >= 0, w > 0, h > 0, x + w <= 1000.00001, y + h <= 1000.00001,
              let rows = object["rows"] as? [[Any]], (1...30).contains(rows.count),
              let columns = rows.map(\.count).max(), (1...30).contains(columns),
              rows.reduce(0, { $0 + $1.count }) <= 300 else {
            return .failure(LiveStepProblem("Grid needs x,y,w,h and up to 300 cells in rows (at most 30×30). Use null for empty cells."))
        }
        let gap = min(max(LiveDrawing.number(object["gap"]) ?? 0.05, 0), 0.4)
        let cellWidth = w / Double(columns), cellHeight = h / Double(rows.count)
        let defaultFill = LiveDrawing.color(object["fill"] ?? "#E7EEF9")
        let defaultInk = LiveDrawing.color(object["color"] ?? "#263653")
        let border = LiveDrawing.color(object["border"] ?? "#AAB8CC")
        var strokes: [LiveDrawing.Stroke] = []
        for (rowIndex, row) in rows.enumerated() {
            for (column, raw) in row.enumerated() where !(raw is NSNull) {
                let cell = raw as? [String: Any]
                let string = (raw as? String) ?? (raw as? NSNumber)?.stringValue
                guard let words = string ?? cell?["text"] as? String,
                      words.count <= 160 else {
                    return .failure(LiveStepProblem("Each grid cell must be text, a number, null, or {text,note,fill,color}."))
                }
                let note = cell?["note"] as? String
                guard (note?.count ?? 0) <= 100 else { return .failure(LiveStepProblem("Grid cell note is too long.")) }
                let fill = (cell?["fill"]).map(LiveDrawing.color) ?? defaultFill
                let ink = (cell?["color"]).map(LiveDrawing.color) ?? defaultInk
                let box = CGRect(x: x + (Double(column) + gap / 2) * cellWidth,
                                 y: y + (Double(rowIndex) + gap / 2) * cellHeight,
                                 width: cellWidth * (1 - gap), height: cellHeight * (1 - gap))
                let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                               CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
                strokes.append(.init(points: corners, color: border, width: 0.75, closed: true, label: nil,
                                     fill: fill, instant: true, flatFill: true))
                let inner = box.insetBy(dx: box.width * 0.07, dy: box.height * 0.08)
                if let note, !note.isEmpty {
                    let noteBox = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * 0.30)
                    strokes.append(text(note, in: noteBox, color: ink))
                    let main = CGRect(x: inner.minX, y: noteBox.maxY, width: inner.width, height: inner.height * 0.70)
                    if !words.isEmpty { strokes.append(text(words, in: main, color: ink)) }
                } else if !words.isEmpty {
                    strokes.append(text(words, in: inner, color: ink))
                }
                guard strokes.count <= LiveDrawing.maxRenderedStrokes else { return .failure(LiveStepProblem("The grid contains too many rendered pieces.")) }
            }
        }
        return strokes.isEmpty ? .failure(LiveStepProblem("The grid has no cells.")) : .success(strokes)
    }

    private static func text(_ text: String, in box: CGRect, color: UInt32) -> LiveDrawing.Stroke {
        .init(points: [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)],
              color: color, width: 1, closed: false, label: nil, text: text, textSize: 100,
              instant: true, boxedText: true, flatFill: true)
    }
}

/// General-purpose translations for repeated vector marks (including rows and radial arrangements).
enum LiveDrawingRepeat {
    static func make(_ object: [String: Any], aspect: Double) -> Result<[LiveDrawing.Stroke], LiveStepProblem> {
        guard let countValue = LiveDrawing.number(object["count"]), (1...120).contains(countValue),
              countValue.rounded() == countValue, let item = object["item"] as? [String: Any],
              item["id"] == nil,
              !["scene", "grid", "repeat"].contains((item["shape"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)) else {
            return .failure(LiveStepProblem("Repeat needs 1–120 copies of a single shape, path or stroke."))
        }
        do {
            let source = try LiveDrawing.parseItems([item], aspect: aspect, allowScene: false).get()
            guard let stroke = source.first, source.count == 1 else { return .failure(LiveStepProblem("Repeat needs a single primitive.")) }
            let count = Int(countValue)
            let offsets: [CGPoint]
            if let step = LiveDrawing.pair(object["step"]) {
                offsets = (0..<count).map { CGPoint(x: step.x * Double($0), y: step.y * Double($0)) }
            } else if let radius = LiveDrawing.number(object["radius"]), radius > 0, radius <= 1000 {
                let start = (LiveDrawing.number(object["start"]) ?? 0) * .pi / 180
                offsets = (0..<count).map { index in
                    let angle = start + 2 * .pi * Double(index) / Double(count)
                    return CGPoint(x: radius * cos(angle), y: radius * aspect * sin(angle))
                }
            } else { return .failure(LiveStepProblem("Repeat needs step [dx,dy] or a radial radius around the item's original position.")) }
            var strokes: [LiveDrawing.Stroke] = []
            for offset in offsets {
                var placed = stroke
                placed.points = placed.points.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
                guard placed.points.allSatisfy({ (-0.00001...1000.00001).contains($0.x) && (-0.00001...1000.00001).contains($0.y) }) else {
                    return .failure(LiveStepProblem("A repeated shape would leave the canvas; reduce its spacing or radius."))
                }
                placed.instant = true
                strokes.append(placed)
            }
            return .success(strokes)
        } catch { return .failure(error) }
    }
}
#endif
