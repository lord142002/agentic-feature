#if BIBBLES_DEVELOPER
import AppKit
import Carbon

/// The model describes intent; this boundary decides whether macOS input is permitted.
enum LiveSecurity {
    static let restrictedBundles: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable",
        "com.apple.keychainaccess", "com.apple.passwords",
        "com.apple.scripteditor2", "com.apple.automator",
        "com.apple.activitymonitor", "com.apple.diskutility", "com.apple.console",
        "com.apple.securityagent", "com.apple.authorizationhost", "com.apple.loginwindow",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.lastpass.lastpass", "com.dashlane.dashlane"
    ]

    static func restricted(bundleID: String?, name: String) -> Bool {
        let id = (bundleID ?? "").lowercased()
        let cleaned = ScreenApps.cleaned(name)
        return restrictedBundles.contains(id) || ScreenApps.isNeverSwitch(name)
            || ["passwords", "1password", "bitwarden", "lastpass", "dashlane"].contains(cleaned)
            || id.hasPrefix("com.1password.") || id.hasPrefix("com.bitwarden.")
    }

    static func secureInput() -> Bool { IsSecureEventInputEnabled() }

    @MainActor static func captureAllowed(_ app: NSRunningApplication) -> Bool {
        !restricted(bundleID: app.bundleIdentifier, name: app.localizedName ?? "")
            && !secureInput()
    }

    static func sensitiveTitle(_ title: String) -> Bool {
        let text = title.lowercased()
        return ["sign in", "sign-in", "log in", "log-in", "authentication", "security verification",
                "verification code", "password manager", "online banking", "bank account", "payment verification",
                "secure checkout", "authorize payment"].contains(where: text.contains)
    }

    @MainActor static func contextProblem(in app: NSRunningApplication) -> String? {
        guard AXIsProcessTrusted() else { return "Accessibility permission was revoked." }
        guard !secureInput() else { return "Secure keyboard input is active. Finish the protected interaction yourself." }
        guard !restricted(bundleID: app.bundleIdentifier, name: app.localizedName ?? "") else {
            return "This protected app requires manual interaction."
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, !app.isTerminated else {
            return "The active app changed. Refresh the screen before continuing."
        }
        return nil
    }

    @MainActor static func inputProblem(in app: NSRunningApplication) -> String? {
        if let problem = contextProblem(in: app) { return problem }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.05)
        if let window = ScreenAX.element(root, kAXFocusedWindowAttribute), sensitiveTitle(ScreenAX.title(window)) {
            return "This authentication or financial window requires manual interaction."
        }
        if let field = ScreenAX.element(root, kAXFocusedUIElementAttribute) {
            let role = ScreenAX.string(field, kAXRoleAttribute) ?? ""
            let subrole = ScreenAX.string(field, kAXSubroleAttribute)
            if let handoff = LiveHandoff.reason(role: role, subrole: subrole, label: "") { return handoff }
            if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) {
                let title = ScreenAX.title(field)
                if let handoff = LiveHandoff.reason(role: role, subrole: subrole, label: title) { return handoff }
            }
        }
        return nil
    }

    /// Why only the user may type into this box (a password, a code), for a box the app itself doesn't name as having
    /// the keyboard, so `inputProblem` can't see it.
    @MainActor static func handoff(for box: AXUIElement) -> String? {
        let label = [ScreenAX.title(box), ScreenAX.string(box, kAXPlaceholderValueAttribute) ?? ""].joined(separator: " ")
        return LiveHandoff.reason(role: ScreenAX.string(box, kAXRoleAttribute) ?? "",
                                  subrole: ScreenAX.string(box, kAXSubroleAttribute), label: label)
    }

    @MainActor static func onDisplay(_ point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        let top = ScreenGeometry.primaryHeight
        return NSScreen.screens.contains { screen in
            CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                   width: screen.frame.width, height: screen.frame.height).contains(point)
        }
    }

    /// Pre-dispatch budget independent of model completion events; a new transcript can
    /// start an intent, while the session quota can never be reset by the model.
    ///
    /// 40 a spoken request and 600 a session (asked for, 21 Dec): 12 and 120 stopped real tasks (a form, a table)
    /// halfway. Loops are caught sooner by `LiveLoopGuard` (3 steps in a row that change nothing).
    struct Budget {
        static let intentLimit = 40
        static let sessionLimit = 600
        static let actionsPerSecond = 12
        private var intentActions = 0
        private var sessionActions = 0
        private var recent: [ContinuousClock.Instant] = []
        private var lastSpeech: ContinuousClock.Instant?

        mutating func heard(at now: ContinuousClock.Instant = .now) -> Bool {
            let newIntent = lastSpeech.map { $0.duration(to: now) >= .seconds(2) } ?? true
            lastSpeech = now
            if newIntent { intentActions = 0 }
            return newIntent
        }

        mutating func reserve(_ cost: Int, now: ContinuousClock.Instant = .now) -> String? {
            guard cost > 0, cost <= Self.intentLimit - intentActions else {
                return "Action limit for this spoken request reached. Ask the user to continue."
            }
            guard cost <= Self.sessionLimit - sessionActions else { return "Live session action limit reached. Restart Live." }
            recent.removeAll { $0.duration(to: now) >= .seconds(1) }
            guard recent.count + cost <= Self.actionsPerSecond else { return "Action rate limit reached. Wait for the user or the current screen to settle." }
            recent.append(contentsOf: repeatElement(now, count: cost))
            intentActions += cost
            sessionActions += cost
            return nil
        }
    }
}
#endif
