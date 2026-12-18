import DaybreakCore
import Foundation
import Observation

@MainActor protocol GoogleSigningIn: AnyObject {
    func signIn(id: String, secret: String, purpose: GoogleAccess.Purpose) async throws -> Credential
    func cancel()
}

extension GoogleLogin: GoogleSigningIn {}

/// One sheet owns one connection attempt at a time, including its browser sign-in.
@MainActor @Observable final class AccountSetup: Identifiable {
    let source: Source
    let reconnecting: Connection?
    let desktop: DesktopClient?
    private let makeLogin: () -> any GoogleSigningIn
    private var login: (any GoogleSigningIn)?
    private(set) var task: Task<Void, Never>?
    private(set) var issue: (any Error)?
    private(set) var advanced = false
    var client = ""
    var secret = ""
    var oauth = true {
        didSet {
            secret = ""
            issue = nil
        }
    }

    init(
        source: Source, reconnecting: Connection? = nil, desktop: DesktopClient? = Credential.desktopClient,
        makeLogin: @escaping () -> any GoogleSigningIn = { GoogleLogin() }
    ) {
        self.source = source
        self.reconnecting = reconnecting
        self.desktop = desktop
        self.makeLogin = makeLogin
    }

    var google: Bool { source == .gmail && oauth }
    var builtIn: Bool { source == .gmail && !advanced && desktop != nil }
    var canConnect: Bool {
        task == nil && (builtIn || (!secret.trimmed.isEmpty && (!google || !client.trimmed.isEmpty)))
    }

    func toggleAdvanced() {
        advanced.toggle()
        oauth = true
    }

    func importClient(_ read: () throws -> DesktopClient?) {
        do {
            guard let imported = try read() else { return }
            client = imported.id
            secret = imported.secret
            issue = nil
        } catch { issue = error }
    }

    func connect(to model: Model, onConnected: @escaping () -> Void) {
        guard canConnect else { return }
        issue = nil
        let selectedClient = builtIn ? desktop : nil
        let id = selectedClient?.id ?? client.trimmed
        let token = selectedClient?.secret ?? secret.trimmed
        task = Task { [google] in
            defer {
                if !Task.isCancelled {
                    login = nil
                    task = nil
                }
            }
            guard !Task.isCancelled else { return }
            do {
                let credential: Credential
                if google {
                    let auth = makeLogin()
                    login = auth
                    credential = try await auth.signIn(id: id, secret: token, purpose: .gmail)
                    try Task.checkCancellation()
                    login = nil
                } else {
                    credential = Credential(token: token)
                }
                try await model.connect(source, credential: credential, reconnecting: reconnecting)
                if !Task.isCancelled { onConnected() }
            } catch {
                if !Task.isCancelled { issue = error }
            }
        }
    }

    func cancel() {
        task?.cancel()
        login?.cancel()
        login = nil
        task = nil
        secret = ""
    }
}
