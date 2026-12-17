#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation
import XCTest
@testable import BibblesApp

/// Planning, checks and geometry only: no real app is opened, quit or moved.
final class AppsAgentTests: XCTestCase {
    override func tearDown() {
        AgentSettings.appsTestOverride = nil
        AgentSettings.screenTestOverride = nil
        AgentSettings.testOverride = nil
        super.tearDown()
    }

    private func app(_ name: String, _ bundleID: String? = nil, running: Bool = true) -> AppsTarget {
        AppsTarget(name: name, bundleID: bundleID ?? "com.example.\(name.lowercased())",
                   url: URL(fileURLWithPath: "/Applications/\(name).app"), isRunning: running, isHidden: false)
    }

    private var snapshot: AppsSnapshot {
        AppsSnapshot(running: [app("Slack"), app("Xcode"), app("Finder", "com.apple.finder"), app("Music")],
                     installed: [app("Google Chrome", running: false), app("Notes", running: false)],
                     frontmost: "Xcode")
    }

    private func local(_ phrase: String) -> LiveAppPlan? {
        LiveAppPlan.parse(phrase).flatMap { LiveAppPlan($0, snapshot: snapshot) }
    }

    func testLivePlansResolveWholeCommandsOnly() {
        let pair = local("Please open Slack and Chrome side by side.")
        XCTAssertEqual(pair?.preview.operations.map { $0.target.name }, ["Slack", "Google Chrome"])
        XCTAssertEqual(pair?.preview.operations.map { $0.position }, [.left, .right])
        XCTAssertEqual(local("Arrange Xcode on the left and Notes on the right")?.preview.operations.map { $0.position }, [.left, .right])
        XCTAssertEqual(local("Open Notes, then maximize Slack and center Music")?.preview.operations.map { $0.action }, [.open, .arrange, .arrange])
        for phrase in ["Open Sl", "Open Slack and delete Notes", "Don't open Slack", "Open Notes and then",
                       "Quit Music", "Open Notes and Notes", "The screen says open Notes", "Move Slack",
                       "Open Notes and Missing side by side", "Open Notes if I say yes", "Open Slack|Music"] {
            XCTAssertNil(local(phrase), phrase)
        }
    }

    func testLiveRejectsAmbiguousInstances() throws {
        var apps = snapshot
        apps.running.append(app("Slack"))
        XCTAssertNil(LiveAppPlan(try XCTUnwrap(LiveAppPlan.parse("open Slack")), snapshot: apps))
    }

    @MainActor
    func testLivePlanWithMacInventory() throws {
        let start = ContinuousClock.now
        let apps = AppsSnapshot.current(liveNames: ["safari", "notes"])
        let plan = LiveAppPlan(try XCTUnwrap(LiveAppPlan.parse("Open Safari and Notes side by side")), snapshot: apps)
        print("Local layout planning including Mac inventory:", start.duration(to: .now))
        let matches = (apps.running + apps.installed).filter { ["Safari", "Notes"].contains($0.name) }
        print("Layout candidates:", matches.map { $0.url?.lastPathComponent ?? $0.name })
        XCTAssertEqual(Set(matches.map(\.name)), ["Safari", "Notes"])
        XCTAssertEqual(plan?.preview.operations.count, 2)
    }

    // MARK: Parsing

    func testParsesAPlan() {
        let parsed = AppsPlanParser.parse("""
        {"summary":"Slack left, Chrome right","steps":[{"action":"arrange","app":"Slack","position":"left"},
        {"action":"arrange","app":"Google Chrome","position":"right"}]}
        """)
        XCTAssertTrue(parsed.isValid)
        XCTAssertEqual(parsed.plan?.steps, [AppsStep(action: .arrange, app: "Slack", position: .left),
                                            AppsStep(action: .arrange, app: "Google Chrome", position: .right)])
        XCTAssertEqual(parsed.plan?.summary, "Slack left, Chrome right")
    }

    func testParsesAPrefilledFencedReply() {
        let parsed = AppsPlanParser.parse("\"summary\":\"Quit Music\",\"steps\":[{\"action\":\"quit\",\"app\":\"Music\"}]}")
        XCTAssertEqual(parsed.plan?.steps, [AppsStep(action: .quit, app: "Music", position: nil)])
        let fenced = AppsPlanParser.parse("```json\n{\"summary\":\"x\",\"steps\":[{\"action\":\"hide\",\"app\":\"Slack\"}]}\n```")
        XCTAssertEqual(fenced.plan?.steps.first?.action, .hide)
    }

    func testDropsBadStepsAndDefaultsArrangeToFull() {
        let parsed = AppsPlanParser.parse("""
        {"summary":"","steps":[{"action":"delete","app":"Slack"},{"action":"open","app":""},
        {"action":"arrange","app":"Slack","position":"diagonal"},{"action":"arrange","app":"Xcode"},
        {"action":"quit","app":"Music","position":"left"}]}
        """)
        XCTAssertEqual(parsed.dropped.map(\.index), [0, 1, 2])
        XCTAssertEqual(parsed.plan?.steps, [AppsStep(action: .arrange, app: "Xcode", position: .full),
                                            AppsStep(action: .quit, app: "Music", position: nil)])
    }

    func testRejectsNonJSONAndTooManySteps() {
        XCTAssertFalse(AppsPlanParser.parse("Sure! I'll open Slack.").isValid)
        let steps = Array(repeating: #"{"action":"open","app":"Slack"}"#, count: AppsPlanParser.maxSteps + 1).joined(separator: ",")
        XCTAssertFalse(AppsPlanParser.parse(#"{"summary":"x","steps":["# + steps + "]}").isValid)
    }

    // MARK: Checks

    func testPreviewKeepsSafeStepsAndExplainsTheRest() {
        let plan = AppsPlan(summary: "", steps: [
            AppsStep(action: .arrange, app: "slack", position: .left),
            AppsStep(action: .arrange, app: "Google Chrome", position: .right),
            AppsStep(action: .quit, app: "Finder"),
            AppsStep(action: .quit, app: "Bibbles"),
            AppsStep(action: .quit, app: "Notes"),
            AppsStep(action: .hide, app: "Photoshop"),
            AppsStep(action: .arrange, app: "Slack", position: .full),
            AppsStep(action: .quit, app: "Music")
        ])
        let preview = AppsPlanApplier.apply(plan, to: snapshot)
        XCTAssertEqual(preview.operations.map(\.description), [
            "Put Slack on the left half",
            "Open Google Chrome and put it on the right half",
            "Quit Music"
        ])
        XCTAssertEqual(preview.dropped.map(\.index), [2, 3, 4, 5, 6])
        XCTAssertEqual(preview.dropped.first?.reason, "Finder always stays open")
    }

    func testRunningAppsWinOverInstalledOnes() {
        let snapshot = AppsSnapshot(running: [app("Notes")], installed: [app("Notes Pro", running: false)], frontmost: nil)
        XCTAssertEqual(snapshot.target(named: "notes")?.isRunning, true)
        XCTAssertEqual(snapshot.target(named: "Notes Pro")?.isRunning, false)
        XCTAssertNil(snapshot.target(named: "Photoshop"))
    }

    // MARK: Geometry

    func testLayoutsFillTheVisibleFrame() {
        let visible = CGRect(x: 0, y: 0, width: 1500, height: 900)
        XCTAssertEqual(WindowLayout.frame(for: .left, in: visible), CGRect(x: 0, y: 0, width: 750, height: 900))
        XCTAssertEqual(WindowLayout.frame(for: .right, in: visible), CGRect(x: 750, y: 0, width: 750, height: 900))
        XCTAssertEqual(WindowLayout.frame(for: .middleThird, in: visible), CGRect(x: 500, y: 0, width: 500, height: 900))
        XCTAssertEqual(WindowLayout.frame(for: .topLeft, in: visible), CGRect(x: 0, y: 450, width: 750, height: 450))
        XCTAssertEqual(WindowLayout.frame(for: .full, in: visible), visible)
    }

    func testLayoutOnASecondDisplay() {
        let visible = CGRect(x: 1440, y: 100, width: 1000, height: 600)
        XCTAssertEqual(WindowLayout.frame(for: .right, in: visible), CGRect(x: 1940, y: 100, width: 500, height: 600))
    }

    func testAccessibilityCoordinatesFlipY() {
        // A 900-point-tall main display: AppKit y=0 at the bottom is Accessibility y=900-height at the top.
        let frame = CGRect(x: 0, y: 0, width: 750, height: 875)
        XCTAssertEqual(WindowLayout.accessibilityFrame(frame, primaryHeight: 900), CGRect(x: 0, y: 25, width: 750, height: 875))
    }

    // MARK: Recognising and routing

    func testDetector() {
        for request in ["put Slack and Chrome side by side", "Quit everything except Xcode", "set up my coding workspace",
                        "Safari on the left half please", "Öffne Mail und Kalender nebeneinander"] {
            XCTAssertTrue(AppsAgentDetector.isRequest(request), request)
        }
        for other in ["Clean up my Downloads folder", "click Export and save it as a PDF", "what's the weather"] {
            XCTAssertFalse(AppsAgentDetector.isRequest(other), other)
        }
    }

    func testRoutingOnlyWhileTheToggleIsOn() {
        let prior = LocalMode.testOverride
        defer { LocalMode.testOverride = prior }
        LocalMode.testOverride = true
        AgentSettings.testOverride = false
        AgentSettings.screenTestOverride = false
        AgentSettings.appsTestOverride = false
        XCTAssertNil(HybridRouter.accept(RouterResult(route: .agentApps, confidence: 0.95)))
        XCTAssertFalse(RouterPrompt.system.contains("agent_apps"))
        AgentSettings.appsTestOverride = true
        XCTAssertEqual(HybridRouter.accept(RouterResult(route: .agentApps, confidence: 0.95)), .agentApps)
        XCTAssertTrue(RouterPrompt.system.contains("agent_apps"))
        XCTAssertTrue(RouterPrompt.system.contains(#""open Spotify" -> {"route":"command""#))
        LocalMode.testOverride = false
        XCTAssertNil(HybridRouter.accept(RouterResult(route: .agentApps, confidence: 0.95)))
    }
}
#endif
