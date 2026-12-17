#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit

/// Physical Mac smoke test. Uses a new private Safari window, production capture
/// and input, and local Accessibility and OCR readback.
@MainActor
enum SafariPythonSmokeTest {
    static func run(inserter: FocusedTextInserter) async {
        var stage = "permissions"
        func fail() -> DesktopAgentError { .observationFailed("Safari smoke failed at \(stage).") }
        do {
            guard AXIsProcessTrusted() else { throw FocusedTextInsertionError.accessibilityPermissionRequired }
            guard CGPreflightScreenCaptureAccess() else { throw ScreenCaptureServiceError.permissionRequired }
            stage = "openSafari"
            guard let safari = ScreenApps.find("Safari"),
                  let app = await ScreenApps.activate(safari),
                  app.bundleIdentifier == "com.apple.Safari" else { throw fail() }
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            let oldWindow = ScreenTaskWindow.capture()
            let windows = CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[String: Any]] ?? []
            let oldIDs = Set(windows.compactMap { row -> CGWindowID? in
                guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier else { return nil }
                return (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            })
            let executor = ScreenExecutor(inserter: inserter)
            executor.confirm = { _, _ in false }
            func execute(_ actions: [ScreenAction], window: ScreenTaskWindow?, bounds: CGRect? = nil) async throws {
                let result = await executor.run(actions, in: app, targetWindow: window, capturedBounds: bounds) { _, _ in }
                guard result.done == actions.count, result.failed == 0, !result.stopped, result.lookAgainNote == nil else {
                    throw DesktopAgentError.observationFailed(result.firstError ?? result.lookAgainNote ?? "Action did not finish.")
                }
            }
            stage = "newPrivateWindow"
            try await execute([.key("cmd+shift+n", final: false)], window: oldWindow)
            guard let window = try await poll({ () -> ScreenTaskWindow? in
                guard let candidate = ScreenTaskWindow.capture(), candidate.pid == app.processIdentifier,
                      !oldIDs.contains(candidate.id) else { return nil }
                return candidate
            }) else { throw fail() }

            stage = "loadCompiler"
            let compiler = "https://pyrun.in/practice"
            try await execute([.key("cmd+l", final: false), .type(compiler), .key("return", final: false)], window: window)
            func isCompiler() -> Bool {
                guard ScreenTaskWindow.capture() == window,
                      let focused = ScreenAX.element(appElement, kAXFocusedWindowAttribute) else { return false }
                return ScreenAX.descendants(of: focused, limit: 500) { element, role in
                    guard role == "AXWebArea", let value = ScreenAX.value(element, kAXURLAttribute) else { return false }
                    let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
                    return url?.scheme == "https" && url?.host == "pyrun.in"
                        && url?.path == "/practice" && url?.query == nil
                }.count == 1
            }
            let captureService = ScreenCaptureService()
            let ocr = VisionOCRService()
            func observe() async throws -> (CaptureDescriptor, [OCRObservation])? {
                guard ScreenTaskWindow.capture() == window else { throw ScreenTaskGuideError.changedWindow }
                guard isCompiler() else { return nil }
                let capture = try await captureService.captureTaskWindow(window)
                let text = try await ocr.recognizeText(in: capture.image, accurate: true)
                return (capture.descriptor, text)
            }
            func hasOutput() -> Bool {
                guard isCompiler(), let focused = ScreenAX.element(appElement, kAXFocusedWindowAttribute) else { return false }
                return !ScreenAX.descendants(of: focused, limit: 600) { element, role in
                    guard role == "AXStaticText", let text = ScreenAX.string(element, kAXValueAttribute) else { return false }
                    return text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == "Hello World" }
                }.isEmpty
            }
            stage = "inspectEditor"
            guard let editor = try await poll(timeout: .seconds(75), { () async throws -> (CGPoint, CGRect)? in
                guard let (descriptor, text) = try await observe(),
                      let line = text.first(where: { $0.text.contains("print(") && $0.normalizedRect.y < 0.75 }),
                      let rect = try? CoordinateMapper.globalQuartzRect(for: line.normalizedRect, descriptor: descriptor),
                      window.matches(descriptor, visibleTarget: rect),
                      let top = NSScreen.screens.first?.frame.maxY,
                      let bounds = window.bounds() else { return nil }
                return (CGPoint(x: rect.midX, y: top - rect.midY), bounds)
            }) else { throw fail() }
            stage = "enterPython"
            try await execute([.click(editor.0, label: "", final: false)], window: window, bounds: editor.1)
            guard isCompiler(), ScreenAX.focusedEditable(in: app) != nil else { throw fail() }
            let code = "print(\"Hello World\")"
            try await execute([.key("cmd+a", final: false), .type(code)], window: window)
            stage = "verifySource"
            let sourceVerified = try await poll {
                guard let (_, text) = try await observe(),
                      !text.contains(where: { $0.text == "Hello World" }), !hasOutput() else { return nil }
                let fieldValue = ScreenAX.focusedEditable(in: app).flatMap { ScreenAX.string($0, kAXValueAttribute) }
                let sourceOnScreen = text.contains { $0.text.replacingOccurrences(of: "print (", with: "print(").contains(code) }
                return fieldValue?.trimmingCharacters(in: .whitespacesAndNewlines) == code || sourceOnScreen ? true : nil
            } ?? false
            guard sourceVerified else { throw fail() }
            stage = "runPython"
            let ready = try await poll {
                guard let (_, text) = try await observe(),
                      text.contains(where: { $0.text.localizedCaseInsensitiveContains("Python 3 ready") }) else { return nil }
                return true
            } ?? false
            guard ready else { throw fail() }
            let runControls = ScreenAX.controls(of: app, deadline: Date().addingTimeInterval(2), roles: ["AXButton"])
                .filter { ScreenAX.normalized($0.control.title) == "run" }
            guard runControls.count == 1, let runControl = runControls.first,
                  let point = runControl.control.center, let bounds = window.bounds(),
                  ScreenAX.titleAt(point, in: app).map(ScreenAX.normalized) == "run" else { throw fail() }
            try await execute([.click(point, label: "", final: false)], window: window, bounds: bounds)
            stage = "verifyOutput"
            // The result pane is below the editor on a MacBook-sized display.
            // Scroll the page margin rather than the editor's nested scroller.
            let margin = CGPoint(x: bounds.minX + 12, y: bounds.midY)
            try await execute([.scroll(at: margin, dx: 0, dy: -16)], window: window, bounds: bounds)
            let outputVerified = try await poll {
                guard let (_, text) = try await observe(),
                      text.contains(where: { $0.text == "Hello World" }) || hasOutput() else { return nil }
                return true
            } ?? false
            guard outputVerified else { throw fail() }
            Diagnostics.log("safariPythonSmoke", ["result": "passed", "output": "Hello World"])
        } catch {
            Diagnostics.log("safariPythonSmoke", ["result": "failed", "stage": stage, "error": error.localizedDescription])
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    private static func poll<T>(timeout: Duration = .seconds(25), _ observation: () async throws -> T?) async throws -> T? {
        let deadline = ContinuousClock.now + timeout
        repeat {
            try Task.checkCancellation()
            if let result = try await observation() { return result }
            try await Task.sleep(for: .milliseconds(500))
        } while ContinuousClock.now < deadline
        return nil
    }
}
#endif
