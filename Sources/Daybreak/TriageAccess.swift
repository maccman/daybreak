import DaybreakCore
import Foundation
import Security

/// Only an explicit test reads the credential. Showing Settings only queries for its presence.
@MainActor struct TriageAccess {
    var contains: (DecisionAPI) -> Bool = { api in
        SecItemCopyMatching(Vault.query(Vault.account(for: api)) as CFDictionary, nil) == errSecSuccess
    }
    var read: (DecisionAPI) throws -> Credential = { try Vault.get(Vault.account(for: $0)) }
    var save: (DecisionAPI, Credential) throws -> Void = { try Vault.set(Vault.account(for: $0), $1) }
    var remove: (DecisionAPI) throws -> Void = { try Vault.remove(Vault.account(for: $0)) }
    var desktopClient: () -> DesktopClient? = { Credential.desktopClient }
    var makeLogin: () -> any GoogleSigningIn = { GoogleLogin() }
    var session = GeminiSession.shared
    var verify: @MainActor (DecisionAPI, DecisionCredential) async throws -> InboxDecision = { api, credential in
        try await Decisions().test(api: api, credential: credential)
    }

    func test(_ api: DecisionAPI, replacement: Credential?, project: String) async throws -> InboxDecision {
        let entry = try replacement ?? read(api)
        let credential: DecisionCredential
        if api == .geminiOAuth {
            guard entry.projectID == project else { throw DecisionError.noKey }
            // Testing another account must leave an active grant's token refresh alone.
            let selectedSession = replacement == nil ? session : GeminiSession()
            credential = try await selectedSession.access(entry)
        } else {
            credential = .key(entry.token)
        }
        try Task.checkCancellation()
        return try await verify(api, credential)
    }
}
