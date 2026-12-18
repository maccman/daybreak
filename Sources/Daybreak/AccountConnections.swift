import DaybreakCore
import Foundation

extension Model {
    func connect(_ source: Source, credential: Credential, reconnecting: Connection? = nil)
        async throws
    {
        guard writable else { throw Problem("The local inbox must be writable to connect an account.") }
        guard reconnecting == nil || reconnecting?.source == source else {
            throw Problem("Check the selected account.")
        }
        // Adding Gmail doesn't need to wait for any existing account's import.
        let target = source == .gmail ? reconnecting : Connection.service(source)
        if let target, !syncing.insert(target).inserted { throw Problem("Already syncing.") }
        var start: Connection?
        defer {
            if let target { syncing.remove(target) }
            if let start { startSync(start, mode: .automatic) }
        }
        let service = Service(token: credential.token, transport: access.transport)
        let incoming: [Item]
        let connection: Connection
        var updated: Inbox
        if source == .gmail {
            let prior = reconnecting.flatMap { db.mailbox(for: $0) }
            guard reconnecting == nil || prior != nil else {
                throw Problem("Account disconnected.")
            }
            let verified = try await service.verifiedMailbox(previous: prior)
            updated = db
            if let prior {
                guard db.mailbox(for: prior.id)?.email == verified.email else { throw Problem("Account disconnected.") }
                connection = prior.id
            } else {
                connection = try updated.addMailbox(verified).id
            }
            incoming = []
        } else {
            connection = Connection.service(source)
            incoming = try await service.sync(source)
            updated = db
            if !updated.services.contains(source) { updated.services.append(source) }
        }
        try Task.checkCancellation()
        try access.save(connection.key, credential)
        syncTokens[connection] = nil
        lastIdleCheck[connection] = nil
        let firstConnection = db.mailboxes.isEmpty
        // Older versions let people enable a service before connecting it.
        // A hidden choice must not send imported mail to a provider on first connect.
        if !db.connections.contains(where: { $0.source == source }),
            updated.preferences.triageSources?.contains(source) == true
        {
            updated.preferences.triageSources?.remove(source)
        }
        updated.setPaused(false, for: connection)
        updated.preferences.showSample = false
        db = updated
        selection = nil
        issues[connection] = nil
        keychainRequired.remove(connection)
        retries[connection] = nil
        if let mailbox = db.mailbox(for: connection) {
            if firstConnection {
                navigate(Route())
                backStack = []
                forwardStack = []
            }
            if mailbox.preparing { db.synced[connection] = nil }
            save()
            if reconnecting != nil { photos.forgetGoogle(account: mailbox.email) }
            updateBrandAccess()
            photos.refresh(account: mailbox.email, credential: credential, transport: access.transport)
            notify("Connected \(accountName(connection))")
            start = connection
        } else {
            db.synced[connection] = .now
            merge(incoming)
            save()
            notify("Connected \(source.rawValue) · \(incoming.count) threads")
        }
    }

    func disconnect(_ connection: Connection) {
        guard writable, db.connections.contains(connection), !syncing.contains(connection) else { return }
        let source = connection.source
        let email = db.mailbox(for: connection)?.email
        if source == .gmail && (posting != nil || checking != nil || composing != nil) {
            error = "Finish composing or sending before disconnecting this account."
            return
        }
        do {
            try access.remove(connection.key)
            syncTokens[connection] = nil
            lastIdleCheck[connection] = nil
            keychainRequired.remove(connection)
            let name = accountName(connection)
            if let email {
                for item in db.items where !item.sample && item.mailAccount == email { summaries.cancel(id: item.id) }
            }
            db.removeConnection(connection)
            decisions.cancel(source: source, account: email)
            if !db.connections.contains(where: { $0.source == source }) {
                summaries.clear(source: source)
                db.preferences.triageSources?.remove(source)
                if route.filters.source == source { route.filters.source = nil }
            }
            for id in jobs.keys where lookup(id) == nil { jobs[id]?.cancel() }
            if let email {
                if route.filters.mailAccount == email { route.filters.mailAccount = nil }
                attachments.clear(account: email)
                photos.forgetGoogle(account: email)
            }
            if source == .gmail {
                if db.mailboxes.isEmpty {
                    route.scope = nil
                }
                updateBrandAccess()
            }
            if route.thread != nil && item == nil { route.thread = nil }
            issues[connection] = nil
            retries[connection] = nil
            backStack.removeAll()
            forwardStack.removeAll()
            forgetUndo { _ in true }
            selection = nil
            save()
            notify("Disconnected \(name)")
        } catch { self.error = error.localizedDescription }
    }

    func toggleSync(_ connection: Connection) {
        let pause = !paused(connection)
        db.setPaused(pause, for: connection)
        if connection.source == .gmail { updateBrandAccess() }
        if pause {
            syncTokens[connection] = nil
            decisions.cancel(source: connection.source, account: db.mailbox(for: connection)?.email)
        } else {
            refresh(manual: true, only: connection)
        }
        save()
    }
    func paused(_ connection: Connection) -> Bool { db.paused(connection) }

}
