import AppKit
import QuartzCore
import ApplicationServices
import XCTest
@testable import BibblesApp

final class ScreenContextTests: XCTestCase {
    func testScreenGuideAcceptsTasksAcrossAppsWhilePracticeKeepsItsRoute() {
        XCTAssertEqual(ScreenTaskGuideRequest("/guide export this file")?.goal, "export this file")
        XCTAssertEqual(ScreenTaskGuideRequest("Walk me through adding a filter.")?.goal, "adding a filter.")
        XCTAssertEqual(ScreenTaskGuideRequest("Do it with Bibbles, organize this spreadsheet")?.goal, "organize this spreadsheet")
        XCTAssertEqual(ScreenTaskGuideRequest("/do build a chart")?.goal, "build a chart")
        XCTAssertEqual(ScreenTaskGuideRequest("/guide")?.goal, "")
        for text in ["/do", "/do chrome", "/do textedit here", "Do it with Bibbles, run the demo.", "/guided tour", "Where is Export?", "Guide me from here."] {
            XCTAssertNil(ScreenTaskGuideRequest(text), text)
        }
    }

    @MainActor
    func testWindowScopedGuideFlagSurvivesChatRelaunch() throws {
        let name = "ScreenTaskGuideTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ChatConversationStore(userID: "guide-test", defaults: defaults)
        let id = try XCTUnwrap(store.beginScreenQuestion("Export the example document"))
        store.completeScreenQuestion("Open File", in: id, goal: "Export the example document", windowScopedGuide: true)
        let reopened = ChatConversationStore(userID: "guide-test", defaults: defaults)
        XCTAssertEqual(reopened.selectedConversation?.messages.last?.windowScopedGuide, true)
        XCTAssertEqual(reopened.selectedConversation?.messages.last?.screenGoal, "Export the example document")
    }

    @MainActor
    func testFailedScreenRefreshKeepsTheSameGuideAvailableForRetry() throws {
        let name = "GuideRefreshTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ChatConversationStore(userID: "guide-test", defaults: defaults)
        let id = try XCTUnwrap(store.beginScreenQuestion("Export the example document"))
        store.completeScreenQuestion("Open File", in: id, goal: "Export the example document", windowScopedGuide: true)
        let saved = try XCTUnwrap(store.continuableScreenReply)

        _ = store.beginScreenQuestion("Show me the next step on screen")
        store.failScreenQuestion(ScreenTaskGuideError.changedWindow, in: id)
        XCTAssertEqual(store.continuableScreenReply?.id, saved.id)
        XCTAssertEqual(ChatConversationStore(userID: "guide-test", defaults: defaults).continuableScreenReply?.id, saved.id)

        _ = store.beginScreenQuestion("Find the zoom settings")
        XCTAssertNil(store.continuableScreenReply)
    }

    func testScreenGuideChecksControlOcclusionInWindowOrder() {
        let target = ScreenTaskWindow(pid: 10, id: 100, appName: "Example")
        let bounds = CGRect(x: -700, y: 40, width: 500, height: 400)
        let control = CGRect(x: -350, y: 100, width: 80, height: 30)
        let partialCover = CGRect(x: -290, y: 110, width: 40, height: 40)
        let window = ScreenTaskWindow.Surface(id: 100, pid: 10, layer: 0, bounds: bounds)
        let foreignWindow = ScreenTaskWindow.Surface(id: 200, pid: 20, layer: 0, bounds: partialCover)
        let dialog = ScreenTaskWindow.Surface(id: 300, pid: 10, layer: 8, bounds: partialCover)
        let overlay = ScreenTaskWindow.Surface(id: 400, pid: 90, layer: 8, bounds: partialCover)
        let otherDocument = ScreenTaskWindow.Surface(id: 101, pid: 10, layer: 0, bounds: bounds)
        XCTAssertTrue(target.isVisible(control, in: [overlay, window, foreignWindow], overlayPID: 90))
        XCTAssertFalse(target.isVisible(control, in: [foreignWindow, window], overlayPID: 90))
        XCTAssertFalse(target.isVisible(control, in: [dialog, window], overlayPID: 90))
        XCTAssertFalse(target.isVisible(control, in: [otherDocument, window], overlayPID: 90))
        XCTAssertFalse(target.isVisible(control.offsetBy(dx: 120, dy: 0), in: [window], overlayPID: 90))
        XCTAssertEqual(ScreenTaskWindow.flipped(control, primaryTop: 800),
                       CGRect(x: -350, y: 670, width: 80, height: 30))
    }

    func testFocusedWindowFrameDisambiguatesLayerZeroBrowserSurfaces() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let browser = ScreenTaskWindow.Surface(id: 1, pid: 10, layer: 0, bounds: frame)
        let toolbar = ScreenTaskWindow.Surface(id: 2, pid: 10, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1440, height: 115))
        let other = ScreenTaskWindow.Surface(id: 3, pid: 20, layer: 0, bounds: frame)
        XCTAssertEqual(ScreenTaskWindow.selectedSurface(pid: 10, in: [toolbar, other, browser], focusedFrame: frame)?.id, browser.id)
        XCTAssertNil(ScreenTaskWindow.selectedSurface(pid: 10, in: [toolbar, other], focusedFrame: frame))
        let duplicate = ScreenTaskWindow.Surface(id: 4, pid: 10, layer: 0, bounds: frame)
        XCTAssertNil(ScreenTaskWindow.selectedSurface(pid: 10, in: [toolbar, browser, duplicate], focusedFrame: frame))
    }

    @MainActor
    func testWindowGuideMarkerHidesAfterLiveVisibilityChanges() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Requires a display") }
        let controller = TargetHighlightController()
        defer { controller.hide() }
        var targetIsVisible = true
        let target = CGRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY, width: 48, height: 24)
        controller.showGuidance([DoodleMark(shape: .rectangle, rect: target)], whileVisible: { targetIsVisible })
        XCTAssertNotNil(controller.visibleBounds)
        targetIsVisible = false
        let deadline = ContinuousClock.now + .seconds(2)
        while controller.visibleBounds != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(controller.visibleBounds)
    }

    func testWindowGuideRoutesTypedAndSpokenRequestsWithoutClaimingGeneralGuidance() {
        XCTAssertEqual(WindowGuideRequest("/window"), .inspect)
        XCTAssertEqual(WindowGuideRequest("What controls are in this window?"), .inspect)
        XCTAssertEqual(WindowGuideRequest("/find Zoom In"), .find("Zoom In"))
        XCTAssertEqual(WindowGuideRequest("/find "), .find(""))
        XCTAssertEqual(WindowGuideRequest("/find #2"), .findNumber(2))
        XCTAssertEqual(WindowGuideRequest("Find control number 2."), .findNumber(2))
        XCTAssertEqual(WindowGuideRequest("Find the control named “Zoom In”."), .find("Zoom In"))
        XCTAssertNil(WindowGuideRequest("Where is Zoom In on screen?"))
        XCTAssertNil(WindowGuideRequest("/find/notes"))
        XCTAssertNil(WindowGuideRequest("Click the Zoom In button"))
    }

    func testNumberedWindowControlsAddressTheShownOrderAndExpire() throws {
        let element = AXUIElementCreateApplication(1)
        let first = ScreenControlAnchor(element: element, pid: 1, label: "First control", role: "AXButton")
        let second = ScreenControlAnchor(element: element, pid: 1, label: "Second control", role: "AXButton")
        let list = NumberedWindowControls(controls: [first, second][...], expiresAt: 60)
        XCTAssertEqual(try list.control(number: 2, now: 59).label, second.label)
        XCTAssertThrowsError(try list.control(number: 3, now: 59)) {
            XCTAssertEqual($0 as? WindowGuideError, .invalidNumber)
        }
        XCTAssertThrowsError(try list.control(number: 1, now: 60)) {
            XCTAssertEqual($0 as? WindowGuideError, .expiredList)
        }
    }

    func testSelectedTextEditRequiresPositiveEvidenceTheDocumentIsUnsaved() {
        XCTAssertTrue(WindowGuideTarget.documentIsUnsaved(status: .noValue, document: nil))
        XCTAssertTrue(WindowGuideTarget.documentIsUnsaved(status: .success, document: ""))
        XCTAssertFalse(WindowGuideTarget.documentIsUnsaved(status: .success, document: "file:///tmp/example.txt"))
        XCTAssertFalse(WindowGuideTarget.documentIsUnsaved(status: .attributeUnsupported, document: nil))
        XCTAssertFalse(WindowGuideTarget.documentIsUnsaved(status: .apiDisabled, document: nil))
    }

    func testWindowGuideSeparatesExactMatchesFromDuplicatesAndIncompleteSearches() throws {
        let element = AXUIElementCreateApplication(1)
        let control = ScreenControlAnchor(element: element, pid: 1, label: "Zoom In", role: "AXButton")
        let complete = WindowGuideObservation(controls: [control], complete: true)
        XCTAssertEqual(try complete.matchingControl(named: "zoom in").label, "Zoom In")
        XCTAssertThrowsError(try complete.matchingControl(named: "Zoom")) {
            XCTAssertEqual($0 as? WindowGuideError, .noMatch)
        }
        XCTAssertThrowsError(try WindowGuideObservation(controls: [control, control], complete: false).matchingControl(named: "Zoom In")) {
            XCTAssertEqual($0 as? WindowGuideError, .ambiguous)
        }
        let partial = WindowGuideObservation(controls: [control], complete: false)
        XCTAssertEqual(try partial.matchingControl(named: "Zoom In").label, "Zoom In")
        XCTAssertThrowsError(try partial.matchingControl(named: "Zoom")) {
            XCTAssertEqual($0 as? WindowGuideError, .incomplete)
        }
        XCTAssertTrue(partial.summary(appName: "Preview").contains("partial list"))
        XCTAssertEqual(UserFacingIssue.present(WindowGuideError.permission).action, .accessibility)
    }

    func testPressNeedsSameObservationAndCanRunOnlyOnce() {
        var press = PendingButtonPress(target: "first window / Back", deadline: 15)
        XCTAssertFalse(press.authorize(current: "second window / Back", uptime: 10))
        XCTAssertFalse(press.authorize(current: "first window / Back", uptime: 11))
        var valid = PendingButtonPress(target: 1, deadline: 3)
        XCTAssertTrue(valid.authorize(current: 1, uptime: 2))
        XCTAssertFalse(valid.authorize(current: 1, uptime: 2))
        var expired = PendingButtonPress(target: 1, deadline: 3)
        XCTAssertFalse(expired.authorize(current: 1, uptime: 3))
    }

    func testPressRequiresDirectCommandAndNamedButton() {
        XCTAssertEqual(PointedButtonRequest.name(in: "Please click the “Back” button."), "Back")
        XCTAssertNil(PointedButtonRequest.name(in: "Where should I click the Back button?"))
        XCTAssertNil(PointedButtonRequest.name(in: "Click the Back button and type my name"))
        XCTAssertNil(PointedButtonRequest.name(in: "Click here"))
        XCTAssertTrue(PointedButtonRequest.supportsPress("Go Back"))
        XCTAssertFalse(PointedButtonRequest.supportsPress("Send"))
        XCTAssertFalse(PointedButtonRequest.supportsPress("Delete previous page"))
    }

    func testSceneRejectsScaleRotationFocusAgeAndDisconnectedDisplay() {
        let time = Date()
        let frame = CGRect(x: -1000, y: 40, width: 1000, height: 800)
        let scene = CaptureDescriptor(displayID: 3, displayFrameInQuartzPoints: frame,
                                      capturePixelSize: CGSize(width: 2000, height: 1600),
                                      cropRectInCapturePixels: .zero, cropRectInQuartzPoints: frame,
                                      backingScaleFactor: 2, rotationDegrees: 90, capturedAt: time)
        func matches(_ id: UInt32 = 3, scale: CGFloat = 2, rotation: Int = 90,
                     change: TimeInterval = -1, age: TimeInterval = 1) -> Bool {
            scene.matches(displayID: id, frame: frame, scale: scale, rotation: rotation,
                          lastChange: time.addingTimeInterval(change), now: time.addingTimeInterval(age), maximumAge: 30)
        }
        XCTAssertTrue(matches())
        XCTAssertFalse(matches(2))
        XCTAssertFalse(matches(scale: 1))
        XCTAssertFalse(matches(rotation: 0))
        XCTAssertFalse(matches(change: 0))
        XCTAssertFalse(matches(age: -0.1))
        XCTAssertFalse(matches(age: 31))
    }

    func testFullscreenOnOneDisplayDoesNotHideAnotherDisplaysNotch() {
        let external = CGRect(x: -1920, y: -220, width: 1920, height: 1080)
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertTrue(FullScreenDetector.coversDisplay(window: external, display: external))
        XCTAssertFalse(FullScreenDetector.coversDisplay(window: external, display: builtIn))
    }

    func testCursorTipRendersAtTargetAndTracksTheDrawingPath() throws {
        let tip = CGPoint(x: 20, y: 38)
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        let glyph = BibblesCursor.glyph(at: tip, scale: 2)
        root.addSublayer(glyph)
        XCTAssertEqual(glyph.convert(.zero, to: root), tip)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        root.render(in: context.cgContext)
        var lavenderPixels = 0
        for x in 0..<64 {
            for y in 0..<64 {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.8,
                   abs(color.redComponent - 0.778) < 0.08, abs(color.greenComponent - 0.708) < 0.08,
                   color.blueComponent > 0.93 { lavenderPixels += 1 }
            }
        }
        XCTAssertGreaterThan(lavenderPixels, 35)
        XCTAssertLessThan(lavenderPixels, 125)
        let path = CGMutablePath()
        path.move(to: tip)
        path.addQuadCurve(to: CGPoint(x: 60, y: 40), control: CGPoint(x: 55, y: 10))
        let motion = BibblesCursor.follow(path, start: 1.2, duration: 0.36)
        XCTAssertEqual(motion.path, path)
        XCTAssertEqual(motion.beginTime, 1.2)
        XCTAssertEqual(motion.duration, 0.36)
    }

    func testActionMarkerStaysBesideControlInDisplayCorner() throws {
        let visible = CGRect(x: -1440, y: 982, width: 1440, height: 860)
        let target = CGRect(x: -21, y: 1828, width: 21, height: 14)
        let (marker, edge) = try XCTUnwrap(DesktopActionMarker.placement(beside: target, within: visible))
        XCTAssertTrue(visible.contains(marker))
        XCTAssertFalse(marker.intersects(target))
        XCTAssertEqual(edge, .trailing)
        XCTAssertNil(DesktopActionMarker.placement(beside: target.offsetBy(dx: 40, dy: 0), within: visible))
    }

    func testFieldActionsRejectDuplicateOrAmbiguousWritesBeforeFilling() throws {
        let action: [String: Any] = ["field": 1, "text": "hello", "mode": "replace"]
        for actions in [[action, action], [["field": true, "text": "bad", "mode": "replace"]],
                        [["field": 1, "text": "bad", "mode": "send"]]] {
            let json = try JSONSerialization.data(withJSONObject: ["actions": actions])
            let envelope = ["content": [["type": "text", "text": String(decoding: json, as: UTF8.self)]]]
            XCTAssertThrowsError(try ClaudeFormPlanner.parse(JSONSerialization.data(withJSONObject: envelope), validIDs: [1]))
        }
    }

    func testScrollAnchorRequiresCloseAgreementWithVisibleTarget() {
        let control = CGRect(x: -220, y: 100, width: 80, height: 32)
        XCTAssertTrue(ScreenControlAnchor.matches(control, control.insetBy(dx: -2, dy: -2)))
        XCTAssertFalse(ScreenControlAnchor.matches(control, control.offsetBy(dx: 50, dy: 0)))
        XCTAssertFalse(ScreenControlAnchor.matches(control, CGRect(x: -220, y: 100, width: 400, height: 300)))
    }

    @MainActor
    func testPinnedInstructionsSurviveHistoryCompactionAndRelaunch() throws {
        let suite = "ScreenContextTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ChatConversationStore(userID: "alice", defaults: defaults)
        store.recordExchange(userText: "Use British spelling", assistantText: "Understood")
        let instruction = try XCTUnwrap(store.selectedConversation?.messages.first)
        store.toggleContextPin(instruction.id)
        store.recordExchange(userText: "Old question", assistantText: "Old answer")
        let id = try XCTUnwrap(store.selectedID)
        store.createConversation()
        store.recordExchange(userText: "Separate question", assistantText: "Separate answer")
        store.recordExchange(userText: "Show export", assistantText: "Use the File menu", in: id, screenGoal: "Export report")
        let restored = ChatConversationStore(userID: "alice", defaults: defaults)
        let chat = try XCTUnwrap(restored.conversations.first { $0.id == id })
        XCTAssertEqual(chat.messages.last?.screenGoal, "Export report")
        var input = chat
        input.messages.append(ChatMessage(role: .user, text: "Continue"))
        XCTAssertEqual(ChatConversationStore.contextMessages(in: input, limit: 1).map(\.text), ["Use British spelling", "Continue"])
        restored.selectedID = id
        restored.toggleContextPin(instruction.id)
        XCTAssertNil(restored.selectedConversation?.messages.first?.pinnedForContext)
        restored.switchAccount(to: "bob")
        XCTAssertFalse(restored.conversations.contains { $0.id == id })
    }
}
