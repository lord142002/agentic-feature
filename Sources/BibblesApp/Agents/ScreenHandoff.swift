#if BIBBLES_DEVELOPER
import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import Speech

@MainActor
final class SpokenHandoffCode {
    private let engine = AVAudioEngine()
    private var speech: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var completion: ((String?) -> Void)?
    private var tapped = false

    func start(expectedLength: Int?, completion: @escaping (String?) -> Void) throws {
        let recognizer = SFSpeechRecognizer()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            completion(nil)
            return
        }
        self.completion = completion
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { finish(nil); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        tapped = true
        do { try engine.start() }
        catch { stop(); throw error }
        speech = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let code = result.flatMap { ScreenHandoff.spokenCode($0.bestTranscription.formattedString) }
            let isFinal = result?.isFinal == true || error != nil
            Task { @MainActor in
                guard let self else { return }
                if let code, expectedLength.map({ code.count == $0 }) ?? isFinal { self.finish(code) }
                else if isFinal { self.finish(nil) }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.finish(nil)
        }
    }

    func stop() {
        completion = nil
        timeout?.cancel()
        timeout = nil
        speech?.cancel()
        speech = nil
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        engine.stop()
    }

    private func finish(_ code: String?) {
        let reply = completion
        stop()
        reply?(code)
    }
}

/// A moment only the user can get past: a one-time code, a CAPTCHA, a password,
/// an approval on their phone, a link in their email. Bibbles never guesses these:
/// it says what's needed ("Almost done"), waits, and carries on (Verify, Continue…)
/// once the user has done it, typed the code, or said the code.
struct ScreenHandoff: Equatable {
    enum Kind: String, Equatable {
        case code, captcha, password, approve
        case emailLink = "email_link"
        case other
    }

    var kind: Kind
    /// What the user does, in their words ("Enter the 6-digit code sent to your email").
    var ask: String
    /// What Bibbles does after ("Click Verify").
    var then: String?

    /// The step added to the task plan, marked as the user's.
    var userStep: String {
        switch kind {
        case .code: return "Enter the code (you)"
        case .captcha: return "Solve the “I'm not a robot” check (you)"
        case .password: return "Type your password (you)"
        case .approve: return "Approve it on your phone (you)"
        case .emailLink: return "Open the link in your email (you)"
        case .other: return String(ask.prefix(50)) + " (you)"
        }
    }

    /// The code can be typed by Bibbles when the user says it.
    var acceptsSpokenCode: Bool { kind == .code }

    /// "Enter the 6-digit code…" → 6 (so listening can stop as soon as it's all said).
    var expectedLength: Int? {
        guard let range = ask.range(of: #"\b([4-8])-digit"#, options: .regularExpression) else { return nil }
        return Int(ask[range].prefix(1))
    }

    /// For the next look: what the user did, and what's left.
    var doneByUser: String {
        "The user did this themselves: \(ask). Now finish the task: if the button that sends it (Verify, Continue, Next, Submit) "
            + "is still there, press it, then do whatever is left. Don't ask for the code again unless the page says it was wrong."
    }

    // MARK: From the planner

    /// "needs_user": {"kind":"code","ask":"Enter the 6-digit code sent to your email","then":"Click Verify"}
    static func from(_ value: Any?) -> ScreenHandoff? {
        if let text = value as? String {
            let ask = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ask.isEmpty ? nil : ScreenHandoff(kind: kind(for: ask), ask: String(ask.prefix(140)))
        }
        guard let object = value as? [String: Any] else { return nil }
        let ask = ((object["ask"] ?? object["what"] ?? object["message"]) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return nil }
        let kind = (object["kind"] as? String).flatMap { Kind(rawValue: $0.lowercased()) } ?? kind(for: ask)
        let then = (object["then"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScreenHandoff(kind: kind, ask: String(ask.prefix(140)), then: then?.isEmpty == false ? String(then!.prefix(80)) : nil)
    }

    static func kind(for text: String) -> Kind {
        let lower = text.lowercased()
        if ["captcha", "not a robot", "i'm not a robot", "verify you are human", "are you human"].contains(where: lower.contains) { return .captcha }
        if ["code", "otp", "one-time", "one time", "pin", "digit"].contains(where: lower.contains) { return .code }
        if ["password", "passcode"].contains(where: lower.contains) { return .password }
        if ["approve", "authenticator", "on your phone", "push notification", "confirm it's you", "confirm it is you"].contains(where: lower.contains) { return .approve }
        if ["link", "check your email", "check your inbox", "confirm your email"].contains(where: lower.contains) { return .emailLink }
        return .other
    }

    // MARK: Seen on the screen (no AI)

    /// Words on the screen that mean the next move is the user's. Checked after the plan
    /// said "done", so a sign-up that ends on "Verify your email" isn't called finished.
    static func detect(screenText: String, codeBoxes: Int = 0) -> ScreenHandoff? {
        let text = screenText.lowercased()
        func has(_ words: [String]) -> Bool { words.contains(where: text.contains) }
        if has(["i'm not a robot", "i am not a robot", "recaptcha", "hcaptcha", "verify you are human", "are you a robot", "complete the captcha"]) {
            return ScreenHandoff(kind: .captcha, ask: "Tick “I'm not a robot” and solve the check", then: "Continue")
        }
        let codeWords = ["verification code", "verify your email", "verify your phone", "enter the code", "enter code", "6-digit code",
                         "6 digit code", "one-time code", "one time code", "one-time password", "otp", "security code",
                         "we sent a code", "we've sent a code", "we have sent a code", "sent a code to", "enter the 6", "enter the 4",
                         "two-factor", "2-step verification", "authentication code", "confirmation code"]
        if codeBoxes >= 4 || has(codeWords) && (codeBoxes > 0 || has(["code", "otp"])) {
            return ScreenHandoff(kind: .code, ask: codeAsk(from: text), then: "Click Verify")
        }
        if has(["check your email", "check your inbox", "we sent you a link", "we've sent you a link", "verification link",
                "click the link in", "confirm your email address"]) {
            return ScreenHandoff(kind: .emailLink, ask: "Open the link in the email they sent you", then: "Carry on here")
        }
        if has(["approve the sign-in", "approve this sign in", "check your phone", "tap yes on your phone", "open your authenticator"]) {
            return ScreenHandoff(kind: .approve, ask: "Approve the sign-in on your phone", then: "Carry on here")
        }
        return nil
    }

    /// "Enter the 6-digit code sent to you@…" when the page says where it went.
    static func codeAsk(from text: String) -> String {
        var ask = "Enter the code they sent you"
        if let digits = text.range(of: #"\b([4-8])[- ]digit"#, options: .regularExpression) {
            let number = text[digits].prefix(1)
            ask = "Enter the \(number)-digit code they sent you"
        }
        if let email = text.range(of: #"[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}"#, options: .regularExpression) {
            ask = ask.replacingOccurrences(of: "they sent you", with: "sent to \(text[email])")
        } else if text.contains("phone") || text.contains("sms") || text.contains("text message") {
            ask = ask.replacingOccurrences(of: "they sent you", with: "sent to your phone")
        }
        return ask
    }

    // MARK: Said by the user

    /// "4 8 2 9 1 5", "482915", "the code is four eight two nine one five", "double five…",
    /// "char aath do…" → "482915". Nil unless it's clearly a 4–8 character code.
    static func spokenCode(_ text: String) -> String? {
        // "it's" / "code's" before folding (which splits off the "s").
        let spoken = text.lowercased().replacingOccurrences(of: #"['’]s\b"#, with: " is", options: .regularExpression)
        var words = ToolGateText.fold(spoken).lowercased()
            .replacingOccurrences(of: #"[,.;:!?"“”'’-]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        let fillers: Set<String> = ["the", "code", "is", "it's", "its", "my", "otp", "pin", "number", "type", "enter", "it", "please",
                                    "bibbles", "hey", "ok", "okay", "and", "then", "hai", "h", "ye", "yeh", "mera", "wala", "kar", "do-it"]
        let digits: [String: String] = [
            "zero": "0", "oh": "0", "o": "0", "one": "1", "won": "1", "two": "2", "to": "2", "too": "2", "three": "3", "four": "4",
            "for": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "ate": "8", "nine": "9",
            // Hindi / Hinglish
            "shunya": "0", "ek": "1", "do": "2", "teen": "3", "char": "4", "chaar": "4", "paanch": "5", "panch": "5",
            "chhe": "6", "che": "6", "chah": "6", "saat": "7", "sat": "7", "aath": "8", "ath": "8", "nau": "9", "no": "9"
        ]
        words.removeAll { fillers.contains($0) }
        guard !words.isEmpty, words.count <= 12 else { return nil }
        var code = ""
        var repeatNext = 1
        for word in words {
            if word == "double" { repeatNext = 2; continue }
            if word == "triple" { repeatNext = 3; continue }
            let piece: String
            if let digit = digits[word] { piece = digit }
            else if word.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }), word.count <= 8,
                    word.contains(where: \.isNumber) || word.count == 1 {
                piece = word.uppercased()
            } else { return nil }
            code += String(repeating: piece, count: piece.count == 1 ? repeatNext : 1)
            repeatNext = 1
        }
        guard (4...8).contains(code.count), code.contains(where: \.isNumber) else { return nil }
        return code
    }
}

/// The code boxes on the page: one box, or a row of 4–8 one-character boxes.
@MainActor
struct ScreenCodeBoxes {
    var elements: [AXUIElement]
    var values: [String]
    /// A row of one-character boxes, not one long field.
    var isSplit: Bool { elements.count >= 4 }

    /// Every box holds its character (split), or the one box holds a 4–8 character code.
    var isFilled: Bool {
        if isSplit { return values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).count == 1 } }
        let code = (values.first ?? "").filter { !$0.isWhitespace && $0 != "-" }
        return (4...8).contains(code.count) && code.allSatisfy { $0.isLetter || $0.isNumber }
    }

    /// The boxes in the app's front window (nil when there are none).
    static func read(in app: NSRunningApplication) -> ScreenCodeBoxes? { scan(in: app).boxes }

    /// One walk of the front window: its words (for "Enter the code we sent…") and its code boxes.
    static func scan(in app: NSRunningApplication) -> (text: String, boxes: ScreenCodeBoxes?) {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = ScreenAX.element(root, kAXFocusedWindowAttribute) else { return ("", nil) }
        var words: [String] = []
        var wordCount = 0
        var fields: [(element: AXUIElement, frame: CGRect, value: String, name: String)] = []
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 3_000 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let role = ScreenAX.string(element, kAXRoleAttribute) ?? ""
            if wordCount < 4_000, ["AXStaticText", "AXHeading", "AXButton", "AXLink", "AXImage"].contains(role) {
                let text = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                    .compactMap { ScreenAX.string(element, $0 as String) }
                    .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
                if !text.isEmpty, text.count < 400 { words.append(text); wordCount += text.count }
            }
            if role == "AXTextField" {
                if let frame = Self.frame(of: element), frame.width > 8 {
                    let name = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
                        .compactMap { ScreenAX.string(element, $0 as String) }.joined(separator: " ").lowercased()
                    fields.append((element, frame, ScreenAX.string(element, kAXValueAttribute) ?? "", name))
                }
                continue
            }
            if depth < 30 { queue += ScreenAX.children(element).map { ($0, depth + 1) } }
        }
        let text = words.joined(separator: "\n")
        // A row of small boxes of the same size: the split code.
        let small = fields.filter { $0.frame.width < 90 && $0.frame.height < 120 }
        let rows = Dictionary(grouping: small) { Int(($0.frame.midY / 12).rounded()) }
        if let row = rows.values.filter({ (4...8).contains($0.count) }).max(by: { $0.count < $1.count }) {
            let sorted = row.sorted { $0.frame.minX < $1.frame.minX }
            return (text, ScreenCodeBoxes(elements: sorted.map(\.element), values: sorted.map(\.value)))
        }
        // One field named like a code.
        if let one = fields.first(where: { field in
            ["code", "otp", "one-time", "verification", "pin"].contains(where: field.name.contains)
        }) {
            return (text, ScreenCodeBoxes(elements: [one.element], values: [one.value]))
        }
        return (text, nil)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let rawPosition = ScreenAX.value(element, kAXPositionAttribute), let rawSize = ScreenAX.value(element, kAXSizeAttribute),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(rawPosition, to: AXValue.self), .cgPoint, &position)
        AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    /// Types a code the user said: clicks the first box, then each character as a key
    /// (split boxes move on by themselves), or pastes it when a character has no key.
    func type(_ code: String, in app: NSRunningApplication, inserter: FocusedTextInserter) async -> Bool {
        guard let first = elements.first else { return false }
        app.activate(options: [.activateIgnoringOtherApps])
        try? await Task.sleep(nanoseconds: 250_000_000)
        AXUIElementSetAttributeValue(first, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if let middle = ScreenAX.center(of: first) { ScreenAX.click(at: middle) }
        try? await Task.sleep(nanoseconds: 250_000_000)
        let keys = code.map { ScreenKeys.parse(String($0).lowercased()) }
        if keys.allSatisfy({ $0 != nil }) {
            for key in keys.compactMap({ $0 }) {
                ScreenAX.postKey(key.code, flags: key.flags)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        } else {
            do { try inserter.paste(code, restoringClipboard: true) } catch { return false }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        return true
    }
}
#endif
