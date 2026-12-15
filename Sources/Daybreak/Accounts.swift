import AppKit
import CryptoKit
import DaybreakCore
import Network
import Security

struct Credential: Codable, Sendable {
    var token: String
    var clientID: String?
    var secret: String?
    var refresh: String?

    func access() async throws -> String {
        guard let refresh, let clientID, let secret else { return token }
        return try await Self.exchange([
            "client_id": clientID, "client_secret": secret, "refresh_token": refresh, "grant_type": "refresh_token",
        ]).token
    }

    static func exchange(_ fields: [String: String]) async throws -> Credential {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let data = try await Transport.live.fetch(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let token = json["access_token"] as? String
        else {
            throw Problem("No Google access token returned.")
        }
        return Credential(
            token: token, clientID: fields["client_id"], secret: fields["client_secret"],
            refresh: json["refresh_token"] as? String)
    }
}

enum Vault {
    static let decisions = "OpenAI Decisions"
    static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "org.daybreak.inbox",
            kSecAttrAccount as String: account,
        ]
    }
    static func get(_ source: Source) throws -> Credential {
        try get(source.rawValue)
    }
    static func get(_ account: String) throws -> Credential {
        var query = query(account)
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data else {
            throw Problem("Can’t read \(account) in Keychain. Reconnect the account.")
        }
        return try JSONDecoder().decode(Credential.self, from: bytes)
    }
    static func set(_ source: Source, _ credential: Credential) throws {
        try set(source.rawValue, credential)
    }
    static func set(_ account: String, _ credential: Credential) throws {
        var query = query(account)
        let data = try JSONEncoder().encode(credential)
        let change = [kSecValueData as String: data]
        var result = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if result == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(query as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("Can’t save credentials to Keychain (\(result)).") }
    }
    static func remove(_ source: Source) throws {
        try remove(source.rawValue)
    }
    static func remove(_ account: String) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw Problem("Unable to remove Keychain entry.")
        }
    }
}

/// A one-use PKCE callback, listening only on an ephemeral IPv4 loopback port.
@MainActor final class GoogleLogin {
    private var listener: NWListener?
    private var pending: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private let state = UUID().uuidString
    private var redirect = ""

    func signIn(id: String, secret: String) async throws -> Credential {
        let verifier = UUID().uuidString + UUID().uuidString
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let socket = try NWListener(using: params)
        listener = socket
        let code = try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            socket.stateUpdateHandler = { [weak self] status in
                Task { @MainActor in
                    guard let self else { return }
                    switch status {
                    case .ready:
                        guard let port = self.listener?.port?.rawValue else {
                            self.cancel()
                            return
                        }
                        self.redirect = "http://127.0.0.1:\(port)/"
                        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                        let fields = [
                            "client_id": id, "redirect_uri": self.redirect, "response_type": "code",
                            "scope":
                                "https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.send",
                            "code_challenge_method": "S256", "code_challenge": challenge, "state": self.state,
                            "access_type": "offline", "prompt": "consent",
                        ]
                        url.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
                        if let address = url.url { NSWorkspace.shared.open(address) }
                    case .failed: self.cancel()
                    default: break
                    }
                }
            }
            socket.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                    Task { @MainActor in self?.receive(data, from: connection) }
                }
            }
            socket.start(queue: .main)
            timeout = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(180))
                    self?.cancel()
                } catch {}
            }
        }
        let credential = try await Credential.exchange([
            "client_id": id, "client_secret": secret, "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": redirect,
        ])
        guard credential.refresh != nil else { throw Problem("Google did not grant offline access. Try again.") }
        return credential
    }

    private func receive(_ data: Data?, from connection: NWConnection) {
        guard let data, let request = String(data: data, encoding: .utf8), request.hasPrefix("GET /?"),
            let target = request.split(separator: " ").dropFirst().first,
            let fields = URLComponents(string: String(target))?.queryItems,
            fields.first(where: { $0.name == "state" })?.value == state
        else {
            connection.cancel()
            return
        }
        let code = fields.first(where: { $0.name == "code" })?.value
        let message =
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nReturn to Daybreak to finish connecting your account."
        connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
        if let code {
            pending?.resume(returning: code)
            pending = nil
        }
        cancel()
        NSApp.activate(ignoringOtherApps: true)
    }
    func cancel() {
        pending?.resume(throwing: Problem("Google sign-in cancelled or timed out."))
        pending = nil
        timeout?.cancel()
        listener?.cancel()
        listener = nil
    }
}
