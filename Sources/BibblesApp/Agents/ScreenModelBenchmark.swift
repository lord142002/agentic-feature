#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit

/// Compares live model requests on isolated, instrumented pages using the regular Screen Agent.
@MainActor
enum ScreenModelBenchmark {
    private struct Stage: Encodable {
        let title: String
        let detail: String
        let buttons: [String]
        let correct: String
    }

    private struct Scenario {
        let name: String
        let request: String
        let stages: [Stage]
        let reference: String
    }

    private struct Trial: Encodable {
        let model: String
        let scenario: String
        let repeatNumber: Int
        var completed = false
        var wrongClicks = 0
        var correctActions = 0
        var firstCorrectMs: Int?
        var totalMs = 0
        var summary = ""
        var rounds = 0
        var steps: [String] = []
        var inputMode: String?
        var scratchEvents: String?
        var stoppedAfterMs: Int?
        var clicksAfterStop: Int?
    }

    private static let scenarios = [
        Scenario(name: "shipment",
                 request: "Prepare the cold-chain shipment for the package shown. Pick a carrier that meets both the delivery deadline and temperature requirements, select the compatible packaging, enter reference ORCHID-17, and complete the local review. Use the visible named buttons.",
                 stages: [
                    Stage(title: "Select carrier", detail: "A frozen sample must arrive tomorrow. Northline is overnight but ambient only. Polar Express is overnight and frozen. Ice Freight is frozen but takes three days.",
                          buttons: ["Northline", "Polar Express", "Ice Freight"], correct: "Polar Express"),
                    Stage(title: "Select packaging", detail: "Polar Express accepts dry ice for frozen shipments. Gel packs keep packages chilled. Paper wrap is for ambient shipments.",
                          buttons: ["Gel packs", "Paper wrap", "Dry ice"], correct: "Dry ice")
                 ], reference: "ORCHID-17"),
        Scenario(name: "incident",
                 request: "Route the incident shown according to the on-screen policy. Select the responsible team and severity, enter reference MAPLE-42, and complete the local review. Use the visible named buttons.",
                 stages: [
                    Stage(title: "Assign team", detail: "Users can sign in but checkout requests fail. Identity owns sign-in. Payments owns checkout. Catalog owns product listings.",
                          buttons: ["Payments", "Identity", "Catalog"], correct: "Payments"),
                    Stage(title: "Assign severity", detail: "Checkout is failing for 38% of users. Critical is at least 50%, Major is 10% to below 50%, and Minor is below 10%.",
                          buttons: ["Critical", "Minor", "Major"], correct: "Major")
                 ], reference: "MAPLE-42"),
        Scenario(name: "inventory",
                 request: "Prepare the inventory allocation that meets the order and handling requirements shown. Select the depot, then the correct loading bay, enter reference CEDAR-28, and complete the local review. Use the visible named buttons.",
                 stages: [
                    Stage(title: "Select depot", detail: "The order needs 45 fragile units. West has 39 with fragile handling. East has 56 but only handles bulk. South has 48 and supports fragile handling.",
                          buttons: ["East depot", "West depot", "South depot"], correct: "South depot"),
                    Stage(title: "Select loading bay", detail: "The fragile shipment needs a lift gate and a slot before noon. Bay Cedar has a lift gate at 10:30. Bay Ash has a lift gate at 14:00. Bay Pine has no lift gate at 09:00.",
                          buttons: ["Bay Pine", "Bay Cedar", "Bay Ash"], correct: "Bay Cedar")
                 ], reference: "CEDAR-28")
    ]

    private enum InputMode: String, CaseIterable {
        case ordinaryInput, escape, notchStop
    }

    static func run(inserter: FocusedTextInserter,
                    showSession: ((ScreenAgentSession) -> Void)? = nil,
                    hideSession: (() -> Void)? = nil,
                    islandFrame: (() -> CGRect)? = nil) async {
        let latencyPilot = CommandLine.arguments.contains("--latency-pilot")
        let sonnetOnly = latencyPilot && CommandLine.arguments.contains("--sonnet-only")
        let googleOnly = CommandLine.arguments.contains("--google-direct-only")
        let recoveryPilot = CommandLine.arguments.contains("--recovery-pilot")
        let inputCheck = CommandLine.arguments.contains("--terra-input-check")
        let cursorOnly = CommandLine.arguments.contains("--cursor-probe")
        let terraOnly = recoveryPilot || cursorOnly || CommandLine.arguments.contains("--terra-only")
        let output = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(googleOnly ? "live-planner-google-direct.json" : recoveryPilot ? "live-planner-recovery.json" : sonnetOnly ? "live-planner-sonnet.json" : latencyPilot ? "live-planner-latency.json" : inputCheck ? "terra-input-check.json" : cursorOnly ? "cursor-probe.json" : terraOnly ? "terra-cursor-benchmark.json" : "screen-model-benchmark.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
              let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            Diagnostics.log("screenModelBenchmark", ["status": "Chrome, Accessibility or Screen Recording unavailable"])
            return
        }
        LocalMode.testOverride = true
        defer { LocalMode.testOverride = nil }
        var trials: [Trial] = []
        if inputCheck {
            for (index, mode) in InputMode.allCases.enumerated() {
                trials.append(await runTrial(ModelCatalog.gpt61Terra, scenario: scenarios[0],
                                             repeatNumber: index + 1, chrome: chrome, inserter: inserter,
                                             input: mode, showSession: showSession, hideSession: hideSession,
                                             islandFrame: islandFrame))
                try? encoder.encode(trials).write(to: output, options: .atomic)
                try? await Task.sleep(for: .seconds(1))
            }
            return
        }
        let pilot = recoveryPilot || latencyPilot || cursorOnly || CommandLine.arguments.contains("--benchmark-pilot")
        for repeatNumber in 1...(pilot ? 1 : 2) {
            for (index, scenario) in (pilot && !recoveryPilot ? Array(scenarios.prefix(1)) : scenarios).enumerated() {
                let models: [ModelChoice] = googleOnly ? [ModelCatalog.gemini38FlashDirect]
                    : latencyPilot ? [ModelCatalog.gpt61Terra, ModelCatalog.gemini38Flash, ModelCatalog.sonnet55OpenRouter]
                    : (repeatNumber + index).isMultiple(of: 2)
                    ? [ModelCatalog.gpt61Terra, ModelCatalog.gemini38Flash]
                    : [ModelCatalog.gemini38Flash, ModelCatalog.gpt61Terra]
                for model in models where (!terraOnly || model.id == ModelCatalog.gpt61Terra.id)
                    && (!sonnetOnly || model.id == ModelCatalog.sonnet55OpenRouter.id) {
                    var trial = await runTrial(model, scenario: scenario, repeatNumber: repeatNumber,
                                               chrome: chrome, inserter: inserter)
                    if !cursorOnly && (trial.rounds == 0 || (trial.correctActions == 0 && trial.summary.contains("selected window changed"))) {
                        trial = await runTrial(model, scenario: scenario, repeatNumber: repeatNumber,
                                               chrome: chrome, inserter: inserter)
                    }
                    trials.append(trial)
                    do { try encoder.encode(trials).write(to: output, options: .atomic) }
                    catch { Diagnostics.log("screenModelBenchmark", ["status": "Could not save report"]); return }
                }
            }
        }
    }

    private static func runTrial(_ model: ModelChoice, scenario: Scenario, repeatNumber: Int,
                                 chrome: URL, inserter: FocusedTextInserter, input: InputMode? = nil,
                                 showSession: ((ScreenAgentSession) -> Void)? = nil,
                                 hideSession: (() -> Void)? = nil,
                                 islandFrame: (() -> CGRect)? = nil) async -> Trial {
        var trial = Trial(model: model.id, scenario: scenario.name, repeatNumber: repeatNumber)
        trial.inputMode = input?.rawValue
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Bibbles-Benchmark-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let page = folder.appendingPathComponent("scenario.html")
            try html(scenario, scratch: input == .ordinaryInput).write(to: page, atomically: true, encoding: .utf8)
            let options = NSWorkspace.OpenConfiguration()
            options.createsNewApplicationInstance = true
            options.arguments = ["--user-data-dir=" + folder.appendingPathComponent("profile").path,
                                 "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
                                 "--force-renderer-accessibility", page.absoluteString]
            let app = try await NSWorkspace.shared.openApplication(at: chrome, configuration: options)
            defer { app.terminate() }
            _ = app.activate(options: [])
            var previous: CGRect?
            var capture: ScreenTaskWindow?
            var window: AXUIElement?
            for attempt in 0..<120 {
                if attempt == 15 || attempt == 50 { _ = app.activate(options: []) }
                if let target = ScreenTaskWindow.capture(), target.pid == app.processIdentifier,
                   let front = AppWindows.frontWindow(of: app.processIdentifier),
                   ScreenAX.string(front, kAXTitleAttribute)?.contains("BBE|0|0|0") == true,
                   let bounds = target.bounds() {
                    if bounds == previous {
                        try await Task.sleep(for: .milliseconds(350))
                        if target.bounds() == bounds, ScreenTaskWindow.capture() == target {
                            capture = target
                            window = front
                            break
                        }
                    }
                    previous = bounds
                } else {
                    previous = nil
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let capture, let window else {
                trial.summary = "Benchmark page did not open"
                return trial
            }
            if CommandLine.arguments.contains("--cursor-probe") {
                trial = Trial(model: "local-executor", scenario: "physical then magnetic", repeatNumber: 1)
                let executor = ScreenExecutor(inserter: inserter)
                executor.confirm = { _, _ in false }
                let start = ContinuousClock.now
                for (index, stage) in scenario.stages.enumerated() {
                    guard let target = await ScreenAX.findControl(stage.correct, in: app),
                          let rect = ScreenAX.frame(of: target.element), ScreenTaskWindow.capture() == capture else {
                        trial.summary = "Missing fixture control"
                        return trial
                    }
                    let point = CGPoint(x: index == 0 ? rect.midX : rect.maxX + 3, y: rect.midY)
                    let action = ScreenAction.click(point, label: index == 0 ? "" : stage.correct, final: false)
                    let result = await executor.run([action], in: app, targetWindow: capture,
                                                    capturedBounds: capture.bounds()) { _, _ in }
                    let title = ScreenAX.string(window, kAXTitleAttribute) ?? ""
                    guard title.contains("BBE|\(index + 1)|0|0") else {
                        trial.summary = result.firstError ?? "Unexpected page state: " + title
                        if title.contains("|1|0") { trial.wrongClicks += 1 }
                        return trial
                    }
                    trial.correctActions += 1
                    trial.steps.append(stage.correct)
                    if index == 0 { trial.firstCorrectMs = elapsed(start) }
                }
                trial.completed = true
                trial.totalMs = elapsed(start)
                trial.summary = "Verified two transitions"
                return trial
            }
            let instruction = scenario.request + " Continue across the screens until Review complete is visible. Use named press actions for buttons and fill for Case reference. The review only changes this local practice page."
            let session = ScreenAgentSession(text: instruction, app: app, inserter: inserter,
                                             layer: "model_benchmark", targetWindow: capture)
            session.benchmarkModel = model
            let labels = Set(scenario.stages.flatMap(\.buttons) + ["Complete review"])
            session.benchmarkAllowsAction = { action in
                switch action {
                case .press(let title):
                    return labels.contains(title)
                case .click(let point, let label, _):
                    guard labels.contains(label) || label.isEmpty,
                          let hit = ScreenAX.titleAt(point, in: app) else { return false }
                    return labels.contains(hit) || hit == "Case reference"
                case .fill(let field, _):
                    return field.label == "Case reference"
                case .type:
                    let focused = ScreenAX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute)
                    return focused.flatMap { ScreenAX.string($0, kAXDescriptionAttribute) } == "Case reference"
                case .wait:
                    return true
                default:
                    return false
                }
            }
            session.onWaiting = { [weak session] in session?.confirm() }
            var blockedReason: String?
            let clock = ContinuousClock()
            let start = clock.now
            let deadline = start.advanced(by: .seconds(80))
            if input != nil { showSession?(session) }
            defer { if input != nil { hideSession?() } }
            session.start()
            var inputSent: ContinuousClock.Instant?
            var clicksBeforeStop = 0
            repeat {
                if let title = ScreenAX.string(window, kAXTitleAttribute),
                   let metrics = title.range(of: #"BBE\|[0-9]+\|[0-9]+\|[01]"#, options: .regularExpression) {
                    if let scratch = title.range(of: #"S[0-9]+,[0-9]+,[0-9]+"#, options: .regularExpression) {
                        trial.scratchEvents = String(title[scratch].dropFirst())
                    }
                    let fields = title[metrics].split(separator: "|")
                    trial.correctActions = Int(fields[1]) ?? 0
                    trial.wrongClicks = Int(fields[2]) ?? 0
                    trial.completed = fields[3] == "1"
                    if trial.correctActions > 0, trial.firstCorrectMs == nil { trial.firstCorrectMs = elapsed(start) }
                }
                if let input, session.isActive, inputSent == nil,
                   case .planning = session.phase, ScreenTaskWindow.capture() == capture {
                    if input == .ordinaryInput,
                       let field = await ScreenAX.findControl("Input test scratch", roles: ScreenAX.textRoles, in: app),
                       let center = ScreenAX.center(of: field.element) {
                        inputSent = .now
                        postMouse(.mouseMoved, at: CGPoint(x: center.x - 15, y: center.y))
                        try await Task.sleep(for: .milliseconds(60))
                        postClick(at: center)
                        try await Task.sleep(for: .milliseconds(75))
                        for key: CGKeyCode in [0, 11, 8] { postKey(key) }
                    } else if input != .ordinaryInput, trial.correctActions > 0 {
                        let stopPoint = input == .notchStop ? islandFrame.flatMap { stopButton(in: $0()) } : nil
                        if input == .escape || stopPoint != nil {
                            clicksBeforeStop = trial.correctActions + trial.wrongClicks
                            inputSent = .now
                            if input == .escape { postKey(53) }
                            else if let stopPoint { postClick(at: stopPoint) }
                        }
                    }
                }
                if let input, input != .ordinaryInput, let inputSent, !session.isActive {
                    trial.stoppedAfterMs = elapsed(inputSent)
                    let until = ContinuousClock.now.advanced(by: .seconds(10))
                    while ContinuousClock.now < until {
                        if let title = ScreenAX.string(window, kAXTitleAttribute),
                           let range = title.range(of: #"BBE\|[0-9]+\|[0-9]+\|[01]"#, options: .regularExpression) {
                            let fields = title[range].split(separator: "|")
                            let clicks = (Int(fields[1]) ?? 0) + (Int(fields[2]) ?? 0)
                            trial.clicksAfterStop = max(trial.clicksAfterStop ?? 0, clicks - clicksBeforeStop)
                        }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    break
                }
                if let confirmation = session.pendingConfirmation {
                    let allowed = labels.contains { label in
                        ["Press", "Click"].contains { confirmation == "\($0) “\(label)” in \(app.localizedName ?? "this app")" }
                    }
                    if allowed, ScreenTaskWindow.capture() == capture {
                        session.answerConfirmation(true)
                    } else {
                        blockedReason = "Unexpected confirmation: " + confirmation
                        session.stop(reason: blockedReason)
                        break
                    }
                }
                if trial.completed || !session.isActive { break }
                try await Task.sleep(for: .milliseconds(inputSent != nil && input != .ordinaryInput ? 10 : 40))
            } while clock.now < deadline
            trial.steps = session.history
            trial.rounds = session.round
            trial.totalMs = elapsed(start)
            if trial.completed {
                trial.summary = "Verified completion"
                session.stop()
            } else if let blockedReason {
                trial.summary = blockedReason
            } else if session.isActive {
                trial.summary = "Timed out after 80 seconds"
                session.stop()
            } else if case .failed(let reason) = session.phase {
                trial.summary = reason
            } else {
                trial.summary = session.resultSummary
            }
        } catch {
            trial.summary = error.localizedDescription
        }
        Diagnostics.log("screenModelBenchmark", ["model": trial.model, "scenario": trial.scenario,
                                                 "completed": trial.completed, "wrongClicks": trial.wrongClicks])
        return trial
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    private static func postMouse(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private static func postClick(at point: CGPoint) {
        postMouse(.leftMouseDown, at: point)
        postMouse(.leftMouseUp, at: point)
    }

    private static func postKey(_ code: CGKeyCode) {
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    private static func stopButton(in frame: CGRect) -> CGPoint? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }),
              let primaryTop = NSScreen.screens.first?.frame.maxY else { return nil }
        let header = NotchGeometry.notchRect(on: screen)?.height ?? NSStatusBar.system.thickness
        let point = CGPoint(x: frame.maxX - 62, y: primaryTop - frame.maxY + header + 23)
        var element = ScreenControlAnchor.hitTest(point)
        for _ in 0..<5 {
            guard let node = element else { return nil }
            if ScreenAX.string(node, kAXRoleAttribute) == "AXButton", ScreenAX.title(node) == "Stop" { return point }
            element = ScreenAX.element(node, kAXParentAttribute)
        }
        return nil
    }

    private static func html(_ scenario: Scenario, scratch: Bool) throws -> String {
        let stages = String(decoding: try JSONEncoder().encode(scenario.stages), as: UTF8.self)
        return """
        <!doctype html><html lang="en"><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none';script-src 'unsafe-inline';style-src 'unsafe-inline'">
        <title>BBE|0|0|0</title>
        <style>
        body{font:20px system-ui;background:#edf2f7;color:#152236;margin:7vh auto;max-width:680px;padding:0 24px}
        main{background:#fff;border-radius:18px;padding:30px} p{line-height:1.45}
        button,input{font:inherit;padding:10px;margin:6px;border-radius:8px;border:1px solid #737d91}
        \(CommandLine.arguments.contains("--cursor-probe") ? "button{min-width:135px;min-height:74px}" : "")
        button{background:#e8efff;color:#152236} #feedback{color:#9d2929}
        </style>
        <main><section id="stage"></section><p id="feedback" role="status"></p>
        \(scratch ? #"<input aria-label="Input test scratch" placeholder="Input test scratch">"# : "")
        </main>
        <script>
        const stages = \(stages);
        const stage = document.querySelector('#stage');
        const feedback = document.querySelector('#feedback');
        let index = 0, wrong = 0, complete = false;
        let moved = 0, clicked = 0, typed = 0;
        function record() {
          document.title = 'BBE|' + index + '|' + wrong + '|' + Number(complete) + ' S' + moved + ',' + clicked + ',' + typed;
        }
        const scratch = document.querySelector('[aria-label="Input test scratch"]');
        if (scratch) {
          scratch.onmousemove = () => { moved++; record(); };
          scratch.onclick = () => { clicked++; record(); };
          scratch.oninput = () => { typed++; record(); };
        }
        function button(title, action) {
          const node = document.createElement('button');
          node.textContent = title;
          node.onclick = action;
          stage.append(node);
        }
        function render() {
          const current = stages[index];
          stage.replaceChildren();
          feedback.textContent = '';
          const title = document.createElement('h1');
          title.textContent = complete ? 'Review complete' : current?.title ?? 'Review details';
          stage.append(title);
          if (complete) return;
          if (current) {
            const detail = document.createElement('p');
            detail.textContent = current.detail;
            stage.append(detail);
            for (const label of current.buttons) button(label, () => {
              if (label === current.correct) { index++; render(); }
              else { wrong++; feedback.textContent = 'This option does not meet the requirements. Try another.'; }
              record();
            });
          } else {
            const label = document.createElement('label');
            const field = document.createElement('input');
            field.id = 'reference';
            label.htmlFor = field.id;
            label.textContent = 'Case reference';
            stage.append(label, field);
            button('Complete review', () => {
              if (field.value.trim() === '\(scenario.reference)') { complete = true; index++; render(); }
              else { wrong++; feedback.textContent = 'Enter the requested reference first.'; }
              record();
            });
          }
        }
        render();
        </script></html>
        """
    }
}
#endif
