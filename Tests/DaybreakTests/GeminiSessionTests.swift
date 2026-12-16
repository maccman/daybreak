import CryptoKit
import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

private func fields(_ request: URLRequest) throws -> [String: String] {
    #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
    #expect(request.httpMethod == "POST")
    var parts = URLComponents()
    parts.percentEncodedQuery = String(decoding: try #require(request.httpBody), as: UTF8.self)
    return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

private actor TokenService {
    private(set) var calls = 0
    private(set) var challenge: String?

    func exchange(_ request: URLRequest) throws -> Data {
        let form = try fields(request)
        #expect(form["client_id"] == "test.apps.googleusercontent.com")
        #expect(form["client_secret"] == "client+secret")
        calls += 1
        if form["grant_type"] == "authorization_code" {
            let verifier = try #require(form["code_verifier"])
            challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            #expect(form["code"] == "auth+code")
            #expect(form["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
            return Data(
                """
                {"access_token":"first","refresh_token":"refresh+test","scope":"\(GoogleAccess.cloud)","expires_in":3600}
                """.utf8)
        }
        #expect(form["grant_type"] == "refresh_token")
        #expect(form["refresh_token"] == "refresh+test")
        return Data(#"{"access_token":"updated","expires_in":3600}"#.utf8)
    }
}

@Test @MainActor func geminiBrowserGrantUsesItsOwnScopesAndPKCE() async throws {
    let service = TokenService()
    var challenge: String?
    let login = GoogleLogin(transport: Transport { try await service.exchange($0) }) { url in
        guard url.host == "accounts.google.com",
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return false }
        let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        #expect(params["scope"] == "https://www.googleapis.com/auth/cloud-platform")
        #expect(params["access_type"] == "offline" && params["code_challenge_method"] == "S256")
        #expect(params["client_secret"] == nil && params["code_verifier"] == nil)
        challenge = params["code_challenge"]
        guard let state = params["state"], !state.isEmpty,
            let redirect = params["redirect_uri"], redirect.hasPrefix("http://127.0.0.1:"),
            let callback = URL(string: redirect + "?state=" + state + "&code=auth%2Bcode")
        else { return false }
        Task { do { _ = try await URLSession.shared.data(from: callback) } catch { Issue.record(error) } }
        return true
    }
    let timeout = Task {
        try await Task.sleep(for: .seconds(5))
        login.cancel()
    }
    defer { timeout.cancel() }
    var grant = try await login.signIn(id: "test.apps.googleusercontent.com", secret: "client+secret", purpose: .gemini)
    #expect(challenge != nil)
    #expect(await service.challenge == challenge)
    #expect(grant.refresh == "refresh+test" && grant.scopes == [GoogleAccess.cloud])
    grant.projectID = "daybreak-test"
    let session = GeminiSession(transport: Transport { try await service.exchange($0) })
    #expect(try await session.access(grant) == .google(accessToken: "first", project: "daybreak-test"))
    #expect(await service.calls == 1)
    #expect(throws: Problem.self) { try GoogleAccess.Purpose.gemini.validate([GoogleAccess.mail]) }
    #expect(throws: Problem.self) { try GoogleAccess.Purpose.gmail.validate([GoogleAccess.cloud]) }
}

@Test func geminiRefreshIsSharedAcrossJobsAndNeverAcrossGrants() async throws {
    let service = TokenService()
    let session = GeminiSession(
        transport: Transport { request in
            try await Task.sleep(for: .milliseconds(15))
            return try await service.exchange(request)
        })
    let expired = Credential(
        token: "old", clientID: "test.apps.googleusercontent.com", secret: "client+secret",
        refresh: "refresh+test", scopes: [GoogleAccess.cloud], expiresAt: .distantPast, projectID: "daybreak-test")
    let expected = DecisionCredential.google(accessToken: "updated", project: "daybreak-test")
    try await withThrowingTaskGroup(of: DecisionCredential.self) { group in
        for _ in 0..<4 { group.addTask { try await session.access(expired) } }
        for try await value in group { #expect(value == expected) }
    }
    #expect(try await session.access(expired) == expected)
    #expect(await service.calls == 1)
    var other = expired
    other.projectID = "new-project"
    #expect(try await session.access(other) == .google(accessToken: "updated", project: "new-project"))
    #expect(await service.calls == 2)
    other.scopes = [GoogleAccess.mail]
    await #expect(throws: DecisionError.noKey) { try await session.access(other) }
    let revoked = GeminiSession(transport: Transport { _ in throw SyncFailure.signIn })
    await #expect(throws: DecisionError.noKey) { try await revoked.access(expired) }
}

@Test @MainActor func cancelledGeminiLoginNeverExchangesACode() async throws {
    let login = GoogleLogin(
        transport: Transport { _ in
            Issue.record("Cancelled login exchanged a code")
            throw DecisionError.invalid
        }, open: { _ in false })
    await #expect(throws: Problem.self) {
        try await login.signIn(id: "test.apps.googleusercontent.com", secret: "unused", purpose: .gemini)
    }
}
