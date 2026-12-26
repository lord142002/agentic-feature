#if BIBBLES_DEVELOPER
import AppKit
import XCTest
@testable import BibblesApp

/// Explicitly opted-in only. Uses developer credits and a synthetic subject.
/// No microphone, screen capture, window content or user documents are needed.
@MainActor
final class DoppioProviderSmokeTests: XCTestCase {
    func testOpenAIAccountAccess() async throws {
        guard ProcessInfo.processInfo.environment["BIBBLES_TEST_PROVIDER_AUTH"] == "1" else {
            throw XCTSkip("Credential checks are disabled by default.")
        }
        guard let key = DeveloperKeychain.read(.openai, refresh: true), !key.isEmpty else {
            return XCTFail("No saved OpenAI key")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = DeveloperKeyTester.request(for: .openai, key: key)
        let (_, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testTaskModelAcceptsDoppioTools() async throws {
        guard ProcessInfo.processInfo.environment["BIBBLES_TEST_PAID_SESSION"] == "1" else {
            throw XCTSkip("Paid provider checks are disabled by default.")
        }
        guard let key = DeveloperKeychain.read(.anthropic) else { return XCTFail("Anthropic unavailable") }
        let unit = LiveHaikuWire.unit
        let tools = LiveMiniWire.tools(unit.worded(LiveActions.declarations()))
        let system = unit.worded(LiveActions.standingInstructions()) + LiveHaikuWire.instructions
        let messages = [LiveMiniWire.user("The user now: «Draw a guitar on screen.»")]
        let body = LiveHaikuWire.body(system: system, tools: tools, messages: messages, model: ModelCatalog.sonnet56)
        let request = try LocalBackend.anthropicRequest(body: body, key: key)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return XCTFail("Task model returned HTTP \(status)") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let answer = try XCTUnwrap(LiveHaikuWire.answer(object))
        XCTAssertEqual(answer.calls.map(\.name), ["illustrate"])
        let input = try XCTUnwrap(answer.calls.first?.input)
        XCTAssertTrue(LiveIllustrationRequest(input)?.request.lowercased().contains("guitar") == true)
        // The synthetic call is never dispatched to the desktop.
    }

    #if BIBBLES_WEBRTC && !BIBBLES_DISTRIBUTION
    func testRealtimeAcceptsSessionOfferWithoutStartingMedia() async throws {
        guard ProcessInfo.processInfo.environment["BIBBLES_TEST_PAID_SESSION"] == "1" else {
            throw XCTSkip("Paid provider checks are disabled by default.")
        }
        guard let key = DeveloperKeychain.read(.openai) else { return XCTFail("OpenAI unavailable") }
        let peer = try LivePeer()
        peer.mute(true)
        defer { peer.close() }
        let sdp = try await peer.offer()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var form = LiveRealtime.Form.full
        for _ in 0..<3 {
            let request = try LiveRealtime.request(sdp: sdp, form: form, key: key)
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                // Never install the remote description, so no media starts.
                XCTAssertTrue(LiveRealtime.answerSDP(data) != nil)
                return
            }
            guard let next = LiveRealtime.form(after: form, status: status, body: data) else {
                return XCTFail("Realtime offer returned HTTP \(status)")
            }
            form = next
        }
        XCTFail("No supported session settings")
    }
    #endif

    func testSonnetIllustrationAndClear() async throws {
        guard ProcessInfo.processInfo.environment["BIBBLES_TEST_PAID_DRAWING"] == "1" else {
            throw XCTSkip("Paid provider checks are disabled by default.")
        }
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty, !LiveSecurity.secureInput() else {
            throw XCTSkip("No display available or secure input is active.")
        }
        let override = LocalMode.testOverride
        LocalMode.testOverride = true
        let actions = LiveActions()
        defer {
            actions.stop()
            LocalMode.testOverride = override
        }
        let request = "Draw a simple eye diagram with iris and pupil labeled. Use two short stages and at most 12 shapes."
        let model = DoppioBrain.sonnet.model
        XCTAssertEqual(model.id, "claude-sonnet-5-6")
        let report = await actions.run("illustrate", args: ["request": request, "mode": "new"], drawingModel: model)
        guard report["error"] == nil else {
            return XCTFail("Sonnet canvas request failed. Check the local illustration error type.")
        }
        XCTAssertGreaterThan(report["pieces"] as? Int ?? 0, 1)
        XCTAssertTrue(IllustrationCoordinator.shared.hasIllustration)
        XCTAssertNil(report["warnings"])
        let clear = await actions.run("clear_drawing", args: ["which": "all"])
        XCTAssertNil(clear["error"])
        XCTAssertFalse(IllustrationCoordinator.shared.hasIllustration)
    }
}
#endif
