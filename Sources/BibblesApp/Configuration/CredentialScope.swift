import Foundation
import Security

/// A private beta must never inherit the development app's Keychain ACLs or keys.
/// Ad-hoc builds have no stable signing identity, so each changed executable gets
/// its own scope. Moving/reinstalling the identical build keeps the same scope.
struct CredentialScope: Equatable {
    let authService: String
    let routerService: String
    let disallowsInteraction: Bool

    static func resolve(isPrivateBeta: Bool, signingHash: Data?, build: String) -> Self {
        guard isPrivateBeta else {
            return Self(authService: "com.bibbles.desktop.auth",
                        routerService: "com.bibbles.dev.router", disallowsInteraction: false)
        }
        let identity = signingHash.map { $0.map { String(format: "%02x", $0) }.joined() }
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "build-" + build.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return Self(authService: "com.bibbles.desktop.beta.auth.\(identity)",
                    routerService: "com.bibbles.desktop.beta.router.\(identity)",
                    disallowsInteraction: true)
    }

    static let current: Self = {
        #if BIBBLES_DISTRIBUTION
        let isBeta = true
        #else
        let isBeta = Bundle.main.bundleIdentifier == "com.bibbles.desktop.beta"
        #if BIBBLES_DEVELOPER
        if Bundle.main.bundleIdentifier == "com.bibbles.desktop.agentic.dev" {
            return Self(authService: "com.bibbles.desktop.agentic.dev.auth",
                        routerService: "com.bibbles.desktop.agentic.dev.router", disallowsInteraction: false)
        }
        #endif
        #endif
        var hash: Data?
        if isBeta {
            var code: SecCode?
            if SecCodeCopySelf([], &code) == errSecSuccess, let code {
                var staticCode: SecStaticCode?
                var info: CFDictionary?
                if SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
                   let staticCode,
                   SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess {
                    hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
                }
            }
        }
        return resolve(isPrivateBeta: isBeta, signingHash: hash,
                       build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
    }()
}
