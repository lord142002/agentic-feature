#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
@testable import BibblesApp

final class CursorMotionTests: XCTestCase {
    func testLocalMagnetAndDuplicateTargets() {
        let button = CGRect(x: -200, y: 60, width: 100, height: 36)
        let adjacent = button.offsetBy(dx: 110, dy: 0)
        XCTAssertEqual(CursorMotion.snapIndex(CGPoint(x: -99, y: 80), frames: [button]), 0)
        XCTAssertNil(CursorMotion.snapIndex(CGPoint(x: -95, y: 80), frames: [button, adjacent]))
        XCTAssertEqual(CursorMotion.snapIndex(CGPoint(x: -101, y: 80), frames: [button, adjacent]), 0)
        XCTAssertNil(CursorMotion.snapIndex(CGPoint(x: -150, y: 80), frames: [button, button]))
        XCTAssertNil(CursorMotion.snapIndex(.zero, frames: [button, .null, .infinite, .zero]))
        XCTAssertFalse(CursorMotion.compatible("Save", "Save and send"))
        XCTAssertFalse(CursorMotion.compatible("Next", ""))
        XCTAssertTrue(CursorMotion.compatible("Next", "NEXT"))
    }

    func testMotionAndCardLimits() {
        XCTAssertEqual(CursorMotion.progress(1), 1)
        XCTAssertEqual(CursorMotion.progress(0), 0)
        XCTAssertEqual(CursorMotion.tilt(dx: 180, reduced: true), 0)
        XCTAssertEqual(CursorMotion.tilt(dx: -180, reduced: false), -0.105)
        let frame = CGRect(x: 0, y: 0, width: 240, height: 96)
        XCTAssertEqual(CursorMotion.cardLabel(role: "AXLink", frame: frame, title: "  Project\nAlpha "), "Project Alpha")
        XCTAssertNil(CursorMotion.cardLabel(role: "AXTextField", frame: frame, title: "Private"))
        XCTAssertNil(CursorMotion.cardLabel(role: "AXButton", frame: .zero, title: "Next"))
    }

    func testPlanningRetriesTransientFailureOnly() async throws {
        StubURLProtocol.reset()
        defer { StubURLProtocol.reset() }
        let session = StubURLProtocol.session()
        let request = URLRequest(url: URL(string: "https://example.invalid/plan")!)
        StubURLProtocol.reply = { _ in
            StubURLProtocol.requests.count == 1 ? .init(status: 503) : .init(body: Data("ok".utf8))
        }
        let data = try await LocalBackend.send(request, provider: "OpenRouter", slot: .openrouter,
                                               session: session, retryPlanning: true)
        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        StubURLProtocol.reply = { _ in .init(status: 401) }
        do {
            _ = try await LocalBackend.send(request, provider: "OpenRouter", slot: .openrouter,
                                            session: session, retryPlanning: true)
            XCTFail("Expected authentication failure")
        } catch is LocalBackendError {}
        XCTAssertEqual(StubURLProtocol.requests.count, 3)
    }

    func testBoundedPlanningRetry() {
        XCTAssertEqual(LocalBackend.planningDelay(attempt: 0, status: 429, retryAfter: "4"), 4)
        XCTAssertNil(LocalBackend.planningDelay(attempt: 0, status: 429, retryAfter: "90"))
        XCTAssertNil(LocalBackend.planningDelay(attempt: 2, status: 503))
        XCTAssertNil(LocalBackend.planningDelay(attempt: 0, status: 401))
        XCTAssertNil(LocalBackend.planningDelay(attempt: 0, network: .cancelled))
        XCTAssertNotNil(LocalBackend.planningDelay(attempt: 1, network: .networkConnectionLost))
    }
}
#endif
