#if BIBBLES_DEVELOPER
import AppKit
import XCTest
@testable import BibblesApp

final class LiveDrawingSceneTests: XCTestCase {
    func testOriginalSceneFitsPortraitAndWideWindows() throws {
        let scene: [String: Any] = [
            "shape": "scene", "viewBox": [1000, 600],
            "items": [
                ["shape": "rect", "x": 0, "y": 0, "w": 1000, "h": 600, "fill": "#FFFFFF"],
                ["shape": "circle", "x": 350, "y": 300, "r": 100, "fill": "blue"],
                ["shape": "path", "commands": [["M", 100, 100], ["C", 180, 100, 260, 440, 400, 500], ["Q", 100, 400, 100, 100], ["Z"]], "fill": "#AABBCC", "opacity": 0.8],
                ["shape": "text_box", "x": 400, "y": 100, "w": 520, "h": 90, "text": "Original model-authored diagram"]
            ]
        ]
        for aspect in [0.55, 1.6, 2.4] {
            let strokes = try LiveDrawing.parse(scene, aspect: aspect).get()
            XCTAssertEqual(strokes.count, 4)
            XCTAssertTrue(strokes.allSatisfy { $0.instant && $0.flatFill })
            XCTAssertTrue(strokes.flatMap(\.points).allSatisfy { (0...1000).contains($0.x) && (0...1000).contains($0.y) })
            let circle = strokes[1].points
            let w = (circle.map(\.x).max()! - circle.map(\.x).min()!) * aspect
            let h = circle.map(\.y).max()! - circle.map(\.y).min()!
            XCTAssertEqual(w, h, accuracy: 0.001)
            XCTAssertEqual(strokes[2].pathVerbs, [.move, .cubic, .quad, .close])
            XCTAssertEqual(strokes[2].opacity, 0.8)
            XCTAssertEqual(strokes[3].text, "Original model-authored diagram")
            XCTAssertTrue(strokes[3].boxedText)
        }
    }

    func testNativePathsPreserveCurvesAndIndependentContours() throws {
        let raw: [[Any]] = [
            ["M", 100, 100], ["L", 900, 100], ["Q", 900, 500, 900, 900],
            ["C", 600, 900, 300, 900, 100, 900], ["Z"],
            ["M", 300, 300], ["L", 700, 300], ["L", 700, 700], ["L", 300, 700], ["Z"]
        ]
        let parsed = try LiveVectorPath.parse(raw).get()
        let path = try XCTUnwrap(LiveVectorPath.build(parsed.verbs, points: parsed.points))
        var commands: [CGPathElementType] = []
        path.applyWithBlock { commands.append($0.pointee.type) }
        XCTAssertTrue(commands.contains(.addCurveToPoint))
        XCTAssertTrue(commands.contains(.addQuadCurveToPoint))
        XCTAssertEqual(commands.filter { $0 == .moveToPoint }.count, 2)
        XCTAssertTrue(path.contains(CGPoint(x: 200, y: 200), using: .evenOdd))
        XCTAssertFalse(path.contains(CGPoint(x: 500, y: 500), using: .evenOdd))
        XCTAssertThrowsError(try LiveVectorPath.parse([["L",100,200],["C",350,200,400,300,500,300]]).get())
        XCTAssertThrowsError(try LiveVectorPath.parse([["M",10,20],["C",1,2,3,4]]).get())
        XCTAssertThrowsError(try LiveVectorPath.parse([["M",10,20],["L",1001,200]]).get())
    }

    func testGridUsesProvidedDataAndScalesToLargeTables() throws {
        // 118 cells supplied by the caller, with a deliberate gap in each row.
        var rows: [[Any]] = []
        for start in stride(from: 1, through: 118, by: 17) {
            var row: [Any] = (start...min(start+16, 118)).map {
                ["text": "E\($0)", "note": String($0), "fill": "#DDEEFF"]
            }
            row.insert(NSNull(), at: 1)
            rows.append(row)
        }
        let scene: [String: Any] = ["shape": "scene", "viewBox": [1000, 600], "items": [
            ["shape": "grid", "x": 15, "y": 60, "w": 970, "h": 500, "rows": rows]
        ]]
        let strokes = try LiveDrawing.parse(scene, aspect: 1.6).get()
        XCTAssertEqual(strokes.count, 118 * 3)
        let text = strokes.compactMap(\.text)
        for number in 1...118 {
            XCTAssertEqual(text.filter { $0 == "E\(number)" }.count, 1)
            XCTAssertEqual(text.filter { $0 == String(number) }.count, 1)
        }
        XCTAssertEqual(strokes.filter { $0.closed }.count, 118)
        XCTAssertEqual(strokes.first?.fill, 0xDDEEFF)
        XCTAssertTrue(strokes.allSatisfy { $0.instant })
    }

    func testLinearAndRadialRepetitionAreGeneric() throws {
        let scene: [String: Any] = ["shape": "scene", "viewBox": [1000, 1000], "items": [
            ["shape": "repeat", "count": 6, "step": [0, 20], "item": [
                "shape": "line", "from": [100, 150], "to": [800, 150]
            ]],
            ["shape": "repeat", "count": 8, "radius": 100, "item": [
                "shape": "dot", "x": 500, "y": 500, "r": 6, "fill": "red"
            ]]
        ]]
        let strokes = try LiveDrawing.parse(scene).get()
        XCTAssertEqual(strokes.count, 14)
        XCTAssertEqual(strokes[5].points[0].y - strokes[0].points[0].y, 95, accuracy: 0.001)
        for stroke in strokes.suffix(8) {
            let cx = ((stroke.points.map(\.x).min() ?? 0) + (stroke.points.map(\.x).max() ?? 0)) / 2
            let cy = ((stroke.points.map(\.y).min() ?? 0) + (stroke.points.map(\.y).max() ?? 0)) / 2
            XCTAssertEqual(hypot(cx - 500, cy - 500), 95, accuracy: 0.001)
        }
    }

    @MainActor
    func testFittedMultilineLabelsStayInsideTheirBox() async throws {
        let box = CGRect(x: 10, y: 20, width: 45, height: 30)
        let stroke = try XCTUnwrap(LiveDrawing.parse([["shape":"text_box", "x":100, "y":100, "w":200, "h":150,
                                                       "text":"6.022 × 10²³\nmolecules", "align":"left"]]).get().first)
        let layer = try XCTUnwrap(LiveDrawingOverlay.boxedText(stroke.text!, in: box, stroke: stroke, scale: 2))
        XCTAssertTrue(box.contains(layer.frame))
        XCTAssertGreaterThan(layer.fontSize, 0)
        XCTAssertEqual(layer.alignmentMode, .left)
        XCTAssertEqual(layer.string as? String, "6.022 × 10²³\nmolecules")
    }

    func testSceneRejectsNestedOrOutOfBoundsInstructions() throws {
        let nested: [String: Any] = ["shape":"scene", "viewBox":[100,100], "items":[["shape":"scene","viewBox":[100,100],"items":[]]]]
        XCTAssertThrowsError(try LiveDrawing.parse(nested).get())
        XCTAssertThrowsError(try LiveDrawing.parse([["shape":"repeat","count":3,"step":[900,0],"item":["shape":"circle","x":500,"y":500,"r":10]]]).get())
        XCTAssertThrowsError(try LiveDrawing.parse([["shape":"grid","x":0,"y":0,"w":1000,"h":1000,"rows":[[NSNull()]]]]).get())
        XCTAssertThrowsError(try LiveDrawing.parse([["shape":"diagram","name":"eye"]]).get())
    }
}
#endif
