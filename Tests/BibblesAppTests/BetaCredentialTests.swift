import Auth
import Foundation
import LocalAuthentication
import Security
import XCTest
@testable import BibblesApp

final class BetaCredentialTests: XCTestCase {
    func testAuthRefreshUsesAppTransport() async throws {
        let session = CountingURLProtocol.session(status: 400)
        defer { session.invalidateAndCancel() }
        let auth = AuthClient(
            url: try XCTUnwrap(URL(string: "https://example.test/auth/v1")),
            localStorage: EmptyAuthStorage(),
            fetch: { try await AccountSession.fetchAuth($0, using: session) },
            autoRefreshToken: false
        )

        do {
            _ = try await auth.refreshSession(refreshToken: "synthetic-token")
            XCTFail("Expected the mocked refresh request to be rejected")
        } catch {
            let request = try XCTUnwrap(CountingURLProtocol.requests.first)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/auth/v1/token")
            XCTAssertEqual(request.url?.query, "grant_type=refresh_token")
        }
    }

    func testDevelopmentKeepsExistingCredentials() {
        let scope = CredentialScope.resolve(isPrivateBeta: false, signingHash: Data([1]), build: "3")
        XCTAssertEqual(scope.authService, "com.bibbles.desktop.auth")
        XCTAssertEqual(scope.routerService, "com.bibbles.dev.router")
        XCTAssertFalse(scope.disallowsInteraction)
    }

    func testBetaCannotReadDevelopmentOrOtherBuildCredentials() {
        let first = CredentialScope.resolve(isPrivateBeta: true, signingHash: Data([1, 2]), build: "3")
        let same = CredentialScope.resolve(isPrivateBeta: true, signingHash: Data([1, 2]), build: "4")
        let changed = CredentialScope.resolve(isPrivateBeta: true, signingHash: Data([1, 3]), build: "3")
        XCTAssertEqual(first, same, "Reinstalling identical code must keep its beta session")
        XCTAssertNotEqual(first.authService, changed.authService)
        XCTAssertNotEqual(first.routerService, changed.routerService)
        XCTAssertTrue(first.authService.hasPrefix("com.bibbles.desktop.beta.auth."))
        XCTAssertTrue(first.routerService.hasPrefix("com.bibbles.desktop.beta.router."))
        XCTAssertTrue(first.disallowsInteraction)
    }

    func testMissingSigningHashNeverFallsBackToDevelopment() {
        let scope = CredentialScope.resolve(isPrivateBeta: true, signingHash: nil, build: "3/../../")
        XCTAssertEqual(scope.authService, "com.bibbles.desktop.beta.auth.build-3")
        XCTAssertEqual(scope.routerService, "com.bibbles.desktop.beta.router.build-3")
    }

    func testReadsAreScopedAndCannotShowAuthenticationUI() throws {
        for status in [errSecSuccess, errSecItemNotFound, errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
            let storage = BetaAuthStorage(service: "test.beta.auth", keychain: StubKeychain(readStatus: status))
            let query = storage.query(key: "session")
            XCTAssertEqual(query[kSecAttrService as String] as? String, "test.beta.auth")
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, "session")
            XCTAssertEqual((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed, true)
            XCTAssertEqual(try storage.retrieve(key: "session"), status == errSecSuccess ? Data([42]) : nil)
        }
    }

    func testUnexpectedReadFailureIsReported() {
        let storage = BetaAuthStorage(service: "test", keychain: StubKeychain(readStatus: errSecNotAvailable))
        XCTAssertThrowsError(try storage.retrieve(key: "session"))
    }

    func testSaveUpdatesOnlyDuplicateAndNeverDeletesToBypassACL() throws {
        try BetaAuthStorage(service: "test", keychain: StubKeychain()).store(key: "session", value: Data([42]))
        try BetaAuthStorage(service: "test", keychain: StubKeychain(addStatus: errSecDuplicateItem))
            .store(key: "session", value: Data([42]))
        let denied = BetaAuthStorage(service: "test", keychain: StubKeychain(
            addStatus: errSecDuplicateItem, updateStatus: errSecInteractionNotAllowed))
        XCTAssertThrowsError(try denied.store(key: "session", value: Data([42])))
        let unavailable = BetaAuthStorage(service: "test", keychain: StubKeychain(addStatus: errSecNotAvailable))
        XCTAssertThrowsError(try unavailable.store(key: "session", value: Data([42])))
    }

    func testRemoveIsIdempotentButReportsDeniedAccess() throws {
        try BetaAuthStorage(service: "test", keychain: StubKeychain(removeStatus: errSecItemNotFound))
            .remove(key: "session")
        XCTAssertThrowsError(try BetaAuthStorage(service: "test", keychain: StubKeychain(removeStatus: errSecInteractionNotAllowed))
            .remove(key: "session"))
    }
}

private struct EmptyAuthStorage: AuthLocalStorage {
    func store(key: String, value: Data) throws {}
    func retrieve(key: String) throws -> Data? { nil }
    func remove(key: String) throws {}
}

/// No real Keychain reads, writes or deletion in the regression suite.
private struct StubKeychain: BetaKeychainAccess {
    var readStatus: OSStatus = errSecSuccess
    var addStatus: OSStatus = errSecSuccess
    var updateStatus: OSStatus = errSecSuccess
    var removeStatus: OSStatus = errSecSuccess

    private func check(_ query: [String: Any]) {
        XCTAssertEqual((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed, true)
        XCTAssertNotNil(query[kSecAttrService as String])
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "session")
    }
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        check(query)
        XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
        return (readStatus, Data([42]))
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        check(attributes)
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(attributes[kSecValueData as String] as? Data, Data([42]))
        return addStatus
    }
    func update(_ query: [String: Any], value: Data) -> OSStatus {
        check(query)
        XCTAssertEqual(addStatus, errSecDuplicateItem)
        XCTAssertEqual(value, Data([42]))
        return updateStatus
    }
    func remove(_ query: [String: Any]) -> OSStatus {
        check(query)
        return removeStatus
    }
}
