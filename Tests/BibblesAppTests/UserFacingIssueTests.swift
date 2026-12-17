import Auth
import XCTest
@testable import BibblesApp

final class UserFacingIssueTests: XCTestCase {
    func testUnknownServerAndSDKPayloadsNeverReachUIOrDiagnostics() {
        let secret = "sensitive-token-and-private-content"
        let error = NSError(domain: secret, code: 98765, userInfo: [NSLocalizedDescriptionKey: secret])
        for operation in [UserFacingIssue.Operation.general, .chat, .speech, .screen, .account, .billing, .attachment] {
            let issue = UserFacingIssue.present(error, operation: operation)
            XCTAssertFalse((issue.title + issue.message).contains(secret))
            XCTAssertFalse(issue.message.contains("98765"))
            let fields = UserFacingIssue.diagnosticFields(error, operation: operation, issue: issue)
            XCTAssertFalse(fields.values.joined().contains(secret))
            XCTAssertEqual(fields["domain"], "other")
        }
        let errors: [Error] = [ChatServiceError.provider(secret), ChatServiceError.server(503, secret),
                               TranscriptionStreamError.server(secret), VisionGroundingError.server(status: 500, message: secret),
                               FormFillError.server(500, secret), MacActionError.failed(secret)]
        for error in errors {
            XCTAssertFalse(UserFacingIssue.present(error).message.contains(secret))
            XCTAssertFalse(error.localizedDescription.contains(secret))
        }
    }

    func testNetworkTimeoutAndTLSFailuresAreActionableWithoutBypass() {
        XCTAssertEqual(UserFacingIssue.present(URLError(.timedOut)).kind, .timeout)
        XCTAssertEqual(UserFacingIssue.present(URLError(.notConnectedToInternet)).action, .retry)
        let tls = UserFacingIssue.present(URLError(.serverCertificateUntrusted))
        XCTAssertEqual(tls.kind, .connection)
        XCTAssertTrue(tls.message.contains("won’t bypass"))
        XCTAssertFalse(tls.message.contains("-1202"))
    }

    func testSignInQuotaRateLimitAndPermissionsHaveDifferentRecovery() {
        XCTAssertEqual(UserFacingIssue.present(WorkerError.signInRequired).action, .signIn)
        XCTAssertEqual(UserFacingIssue.present(WorkerError.limitReached("screen_help")).action, .account)
        XCTAssertEqual(UserFacingIssue.present(WorkerError.rateLimited(retryAfter: 5)).action, .retry)
        XCTAssertEqual(UserFacingIssue.present(ScreenCaptureServiceError.permissionRequired).action, .screenRecording)
        XCTAssertEqual(UserFacingIssue.present(FocusedTextInsertionError.accessibilityPermissionRequired).action, .accessibility)
        XCTAssertEqual(UserFacingIssue.present(MacActionError.accessibilityDenied).action, .accessibility)
        XCTAssertNil(UserFacingIssue.present(MacActionError.releaseShortcut).action)
        XCTAssertFalse(WorkerError.limitReached("private-server-counter-secret").localizedDescription.contains("private-server"))
    }

    func testCancelledRequestsAreNotFailures() {
        XCTAssertEqual(UserFacingIssue.present(CancellationError()), .stopped)
        XCTAssertEqual(UserFacingIssue.present(URLError(.cancelled)), .stopped)
        XCTAssertNil(UserFacingIssue.stopped.action)
    }

    func testAuthUsesKnownCodesNotUntrustedMessages() {
        let error = AuthError.weakPassword(message: "private-provider-text", reasons: [])
        XCTAssertFalse(UserFacingIssue.present(error, operation: .account).message.contains("private-provider-text"))
        XCTAssertTrue(UserFacingIssue.auth(code: "invalid_credentials").message.contains("email and password"))
        XCTAssertTrue(UserFacingIssue.auth(code: "otp_expired").message.contains("expired"))
        XCTAssertFalse(UserFacingIssue.auth(code: "unknown-private-code").message.contains("unknown-private"))
    }

    func testAudioFailureKeepsUserOnWrittenAnswer() {
        let issue = UserFacingIssue.present(NSError(domain: "audio", code: -1), operation: .speech)
        XCTAssertEqual(issue.title, "Audio paused")
        XCTAssertTrue(issue.message.contains("read or copy"))
    }

    @MainActor
    func testRecoveryDoesNotEraseLastGoodAnswerOrSavedText() {
        let model = InteractionModel()
        model.transition(to: .answer("A useful answer"))
        model.setActions(cancel: true, retry: true, useTranscriptAnyway: true)
        model.fail(URLError(.networkConnectionLost), operation: .chat)
        model.offerRecoveryText("Saved partial answer")
        XCTAssertEqual(model.lastAnswer, "A useful answer")
        XCTAssertEqual(model.recoveryText, "Saved partial answer")
        XCTAssertFalse(model.canRetry, "A message must not enable replay of an unrelated action")
        XCTAssertFalse(model.canCancel)
        XCTAssertFalse(model.canUseTranscriptAnyway)
        XCTAssertEqual(model.issue?.kind, .connection)
        model.fail(CancellationError())
        XCTAssertEqual(model.state.headline, "Stopped")
        XCTAssertTrue(model.showAgain())
        XCTAssertNil(model.issue)
    }
}
