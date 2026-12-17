import Auth
import Foundation

/// Public copy is selected from known cases, never from a server/SDK's text.
struct UserFacingIssue: Equatable {
    enum Operation: String { case general, chat, speech, screen, drawing, account, billing, attachment }
    enum Kind: String { case connection, timeout, signIn, allowance, busy, permission, unavailable, input, interrupted, stopped, unknown }
    enum Action: String {
        case retry, signIn, account, accessibility, screenRecording, microphone, permissions
        var title: String {
            switch self {
            case .retry: return "Try again"
            case .signIn: return "Sign in"
            case .account: return "View account"
            default: return "Open Settings"
            }
        }
    }
    let kind: Kind
    let title: String
    let message: String
    var action: Action? = nil

    var symbol: String {
        switch kind {
        case .connection: return "wifi.slash"
        case .timeout, .busy: return "clock"
        case .signIn: return "person.crop.circle"
        case .permission: return "lock.shield"
        case .stopped: return "pause.circle"
        case .interrupted: return "text.bubble"
        default: return "info.circle"
        }
    }

    static let stopped = Self(kind: .stopped, title: "Stopped", message: "You’re in control. Your question is still here.")

    static func present(_ error: Error, operation: Operation = .general) -> Self {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if let local = error as? LocalBackendError {
            return Self(kind: .unavailable, title: "Local mode", message: local.localizedDescription)
        }
        #endif
        if error is CancellationError { return .stopped }
        #if !BIBBLES_DISTRIBUTION
        if let error = error as? LocalScreenPlannerError {
            return Self(kind: .input, title: "Screen Agent Local mode", message: error.localizedDescription)
        }
        #endif
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return .stopped
            case .timedOut: return Self(kind: .timeout, title: "Taking longer than expected", message: "The connection timed out. Please try again when you’re ready.", action: .retry)
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
                return Self(kind: .connection, title: "Let’s reconnect", message: "Check your internet connection, then try again. Bibbles won’t bypass connection security.", action: .retry)
            default: break
            }
        }
        if let error = error as? WorkerError {
            switch error {
            case .signInRequired: return Self(kind: .signIn, title: "Sign in to continue", message: "Your session needs a fresh sign-in.", action: .signIn)
            case .limitReached: return Self(kind: .allowance, title: "Monthly allowance reached", message: error.errorDescription ?? "Check Account for your remaining allowance.", action: .account)
            case .rateLimited: return Self(kind: .busy, title: "A little breathing room", message: error.errorDescription ?? "Please wait a moment before trying again.", action: .retry)
            case .incompleteResponse: return Self(kind: .interrupted, title: "Answer interrupted", message: "The answer stopped before it finished. Any text received stays available.", action: .retry)
            case .accountDeletionUnavailable: return Self(kind: .unavailable, title: "Your account is safe", message: "We couldn’t finish the subscription and account checks. Please try deleting your account again later, or contact support.", action: .account)
            case .updateRequired: return Self(kind: .unavailable, title: "An update is ready", message: "Download the latest Bibbles from bibbles.in to keep going.", action: .account)
            case .payloadTooLarge: return Self(kind: .input, title: "Try a smaller area", message: "Select a smaller screen region and ask again.")
            case .unsupportedImage: return Self(kind: .input, title: "Couldn’t prepare the image", message: "Try a different screenshot or a smaller screen region.")
            default: return unavailable(operation)
            }
        }
        if let error = error as? AuthError { return auth(code: error.errorCode.rawValue) }
        if let error = error as? AccountError {
            return Self(kind: .input, title: "Let’s get you signed in", message: error == .alreadyRegistered
                        ? "This email already has an account. Sign in or reset your password."
                        : "Sign-in couldn’t finish. Please try again or use another sign-in option.")
        }
        if let error = error as? ScreenCaptureServiceError {
            if case .permissionRequired = error {
                return Self(kind: .permission, title: "Let Bibbles see this screen", message: "Enable Bibbles in Privacy & Security → Screen & System Audio Recording. Reopen Bibbles if macOS asks.", action: .screenRecording)
            }
            return Self(kind: .input, title: "Let’s look again", message: "Move your pointer onto the screen you want help with, then ask again.")
        }
        if let error = error as? ScreenSketch.SketchError {
            return Self(kind: .input, title: "Drawing paused", message: error.localizedDescription)
        }
        if let error = error as? ScreenTaskGuideError {
            return Self(kind: .input, title: "Screen Guide", message: error.localizedDescription)
        }
        if let error = error as? WindowGuideError {
            if error == .permission {
                return Self(kind: .permission, title: "Let Bibbles inspect this window", message: error.localizedDescription, action: .accessibility)
            }
            return Self(kind: .input, title: "Window guidance", message: error.localizedDescription)
        }
        if let error = error as? FocusedTextInsertionError {
            if case .accessibilityPermissionRequired = error {
                return Self(kind: .permission, title: "Allow typing into your apps", message: "Enable Bibbles in Privacy & Security → Accessibility, then try again.", action: .accessibility)
            }
            return Self(kind: .input, title: "Choose where to type", message: "Click an editable text field and try again. If text is available below, you can copy it instead.")
        }
        if error is MicrophoneCaptureError {
            return Self(kind: .input, title: "Check your microphone", message: "Make sure a microphone is connected and available to Bibbles.", action: .microphone)
        }
        if let error = error as? TranscriptionStreamError {
            switch error {
            case .missingAPIKey: return present(WorkerError.signInRequired)
            case .noAudio: return Self(kind: .input, title: "I didn’t catch that", message: "Hold the shortcut while speaking, then release it when you’re done.")
            case .finalizationTimedOut, .audioBacklog:
                return Self(kind: .timeout, title: "Your words need a moment", message: "The recording couldn’t finish processing. Use the transcript if one is available, or record again.")
            default: return Self(kind: .connection, title: "Recording interrupted", message: "The voice connection didn’t finish. Please record again; any available transcript can still be used.")
            }
        }
        if error is BetaAuthStorage.StorageError {
            return Self(kind: .unavailable, title: "Sign-in couldn’t be saved", message: "Unlock your login Keychain, then sign in again. Your password isn’t needed inside Bibbles.", action: .signIn)
        }
        if error is ChatDocumentError {
            return Self(kind: .input, title: "Try another file", message: "Choose a text file or a PDF with selectable text.")
        }
        if let error = error as? BillingError {
            return Self(kind: .unavailable, title: "Account update paused", message: error.errorDescription ?? "Please check Account before trying again.", action: .account)
        }
        if let error = error as? VisionGroundingError {
            if case .missingAPIKey = error { return present(WorkerError.signInRequired) }
            return Self(kind: .input, title: "Couldn’t pinpoint that", message: "Move your pointer closer to the item, or select a smaller screen area and ask again.")
        }
        if error is VisualExplanationError || error is FormFillError || error is ScreenWriterError || error is TextFixError {
            return Self(kind: .input, title: "Let’s try a clearer request", message: "Bibbles couldn’t prepare a reliable result. Try a more specific instruction.")
        }
        if let error = error as? ChatConversationStore.ResearchStartError {
            return Self(kind: error == .alreadyRunning ? .busy : .input,
                        title: "Research", message: error.localizedDescription)
        }
        if let error = error as? ResearchJob.Failure {
            return Self(kind: .input, title: "Research needs attention", message: error.localizedDescription)
        }
        if let error = error as? ChatServiceError {
            switch error {
            case .missingKey: return present(WorkerError.signInRequired)
            case .emptyResponse, .outputLimit: return Self(kind: .interrupted, title: "No complete answer yet", message: "Bibbles couldn’t finish the answer. You can try again.", action: .retry)
            default: return unavailable(operation)
            }
        }
        if let error = error as? MacActionError {
            switch error {
            case .accessibilityDenied:
                return Self(kind: .permission, title: "Allow Mac control", message: "Enable Bibbles in Privacy & Security → Accessibility, then ask again.", action: .accessibility)
            case .releaseShortcut:
                return Self(kind: .input, title: "Release the shortcut", message: "Let go of the shortcut keys before asking again.")
            case .calendarAccessDenied, .remindersAccessDenied, .automationDenied:
                return Self(kind: .permission, title: "Permission needed", message: error.errorDescription ?? "Review Bibbles permissions in System Settings.", action: .permissions)
            case .saveOutcomeUncertain:
                return Self(kind: .interrupted, title: "Save needs checking", message: error.localizedDescription)
            case .appNotFound: return Self(kind: .input, title: "App not found", message: "Check that the app is installed, then ask again with its name.")
            case .nothingFound: return Self(kind: .input, title: "Nothing matched", message: "Try a more specific file name or location.")
            default: return Self(kind: .input, title: "Action not completed", message: "Bibbles couldn’t complete that action. Check the app’s current state before asking again.")
            }
        }
        if let error = error as? FileActionError {
            if error == .uncertain {
                return Self(kind: .interrupted, title: "Rename needs checking",
                            message: error.localizedDescription)
            }
            return Self(kind: .input, title: "File action paused", message: "Check the file name, location and access permissions before asking again.")
        }
        return unavailable(operation)
    }

    static func auth(code: String) -> Self {
        let message: String
        switch code {
        case "invalid_credentials": message = "Check your email and password, or reset your password."
        case "email_not_confirmed": message = "Check your email to confirm your account, then sign in."
        case "email_exists", "user_already_exists": message = "This email already has an account. Sign in or reset your password."
        case "weak_password": message = "Choose a stronger password and try again."
        case "otp_expired", "flow_state_expired": message = "That code or sign-in link has expired. Request a new one."
        case "over_email_send_rate_limit", "over_request_rate_limit": message = "Please wait a moment before requesting another sign-in email."
        default: message = "Sign-in couldn’t finish. Try again or use another sign-in option."
        }
        return Self(kind: .input, title: "Let’s get you signed in", message: message)
    }

    static func unavailable(_ operation: Operation) -> Self {
        if operation == .drawing {
            return Self(kind: .unavailable, title: "Drawing service unavailable", message: "The drawing service couldn’t return a sketch. You can still draw local shapes. Try “draw a house” or “draw a star”.")
        }
        if operation == .attachment {
            return Self(kind: .input, title: "Couldn’t open that file", message: "Check access to the file, or choose another text file or searchable PDF.")
        }
        if operation == .speech {
            return Self(kind: .unavailable, title: "Audio paused", message: "The voice couldn’t play. You can still read or copy the answer.")
        }
        return Self(kind: .unavailable, title: "Couldn’t finish this time", message: "Bibbles couldn’t complete the request. Please try again when you’re ready.", action: operation == .chat ? .retry : nil)
    }

    static func message(for error: Error, operation: Operation = .general) -> String {
        let issue = present(error, operation: operation)
        Diagnostics.log("recovery", diagnosticFields(error, operation: operation, issue: issue))
        return issue.message
    }

    static func diagnosticFields(_ error: Error, operation: Operation, issue: Self) -> [String: String] {
        let error = error as NSError
        let domain = [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain].contains(error.domain)
            ? error.domain : "other"
        return ["kind": issue.kind.rawValue, "operation": operation.rawValue,
                "domain": domain, "code": String(error.code)]
    }
}
