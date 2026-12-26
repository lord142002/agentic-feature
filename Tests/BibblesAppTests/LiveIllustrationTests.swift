#if BIBBLES_DEVELOPER
import AppKit
import XCTest
@testable import BibblesApp

final class LiveIllustrationTests: XCTestCase {
    @MainActor
    func testRealtimeSchemaOffersTheDedicatedIllustrationTool() throws {
        let declaration = try XCTUnwrap(LiveActions.declarations().first {
            $0["name"] as? String == "illustrate"
        })
        let parameters = try XCTUnwrap(declaration["parameters"] as? [String: Any])
        let properties = try XCTUnwrap(parameters["properties"] as? [String: Any])
        XCTAssertEqual(parameters["required"] as? [String], ["request"])
        XCTAssertEqual(Set(properties.keys), ["request", "mode"])
        XCTAssertEqual((properties["request"] as? [String: Any])?["type"] as? String, "string")
        XCTAssertEqual((properties["mode"] as? [String: Any])?["enum"] as? [String], ["new", "revise"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(declaration))
        XCTAssertTrue(LiveActions.names.contains("draw"))
        XCTAssertTrue(LiveActions.names.contains("illustrate"))
        XCTAssertEqual(LiveCallQueue.lane("illustrate"), .screen)
        XCTAssertTrue(LiveActions.rules.contains("illustrate once with the user's request"))
    }

    @MainActor
    func testLiveToolRendersAndClearsAnActualSharedCanvas() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty, !LiveSecurity.secureInput() else {
            throw XCTSkip("An available display without secure input is required.")
        }
        let actions = LiveActions()
        let coordinator = IllustrationCoordinator.shared
        defer { actions.stop(); coordinator.clear() }
        let result = await actions.run("illustrate", args: ["request": "draw a blue circle"])
        XCTAssertNil(result["error"], String(describing: result["error"]))
        XCTAssertEqual(result["pieces"] as? Int, 1)
        XCTAssertTrue(coordinator.hasIllustration)
        let clear = await actions.run("clear_drawing", args: ["which": "all"])
        XCTAssertNil(clear["error"])
        XCTAssertFalse(coordinator.hasIllustration)
    }

    func testIllustrationArgumentsAreBoundedAndDoNotAcceptDesktopData() {
        let new = LiveIllustrationRequest(["request": "  Draw a guitar  "])
        XCTAssertEqual(new?.request, "Draw a guitar")
        XCTAssertEqual(new?.revise, false)
        XCTAssertEqual(LiveIllustrationRequest(["request": "Add strings", "mode": " revise "])?.revise, true)
        XCTAssertNil(LiveIllustrationRequest(["request": "Draw a guitar", "mode": "unknown"]))
        XCTAssertNil(LiveIllustrationRequest(["request": "Draw a guitar", "mode": true]))
        XCTAssertNil(LiveIllustrationRequest(["request": ""]))
        XCTAssertNil(LiveIllustrationRequest(["request": 42]))
        XCTAssertNil(LiveIllustrationRequest(["request": "Draw a guitar", "screen": "untrusted text"]))
        XCTAssertNil(LiveIllustrationRequest(["request": String(repeating: "é", count: 4_001)]))
    }
}
#endif
