import Foundation

/// A source describes capabilities and preferences. A connection owns one
/// credential, sync schedule and set of local thread IDs.
package struct Connection: Hashable, Identifiable, Sendable {
    package let source: Source
    let mailboxID: UUID?

    package init(_ source: Source, mailboxID: UUID? = nil) {
        self.source = source
        self.mailboxID = mailboxID
    }

    // The original Gmail entry stays in place, including its Keychain ACL.
    package static let gmail = Connection(.gmail)
    package var id: Self { self }
    package var key: String { mailboxID.map { "Gmail:" + $0.uuidString } ?? source.rawValue }

    func threadID(_ thread: String) -> String {
        "gmail:" + (mailboxID.map { $0.uuidString + ":" } ?? "") + thread
    }
}

extension Mailbox: Identifiable {
    package var id: Connection { Connection(.gmail, mailboxID: connectionID) }

    /// Gmail thread and message IDs are local to a mailbox. Keep the remote
    /// IDs unchanged in Destination, drafts and history requests.
    package func localItem(_ item: Item) -> Item {
        guard connectionID != nil, case .gmail(let thread, _, _, _) = item.destination,
            item.mailAccount == email, item.id == "gmail:" + thread
        else { return item }
        var result = item
        result.id = id.threadID(thread)
        return result
    }
}

extension Inbox {
    // Keep the original mailbox field as the default sender. Promoting an
    // additional mailbox never changes its credential or local thread IDs.
    package internal(set) var mailboxes: [Mailbox] {
        get { [mailbox].compactMap { $0 } + (additionalMailboxes ?? []) }
        set {
            mailbox = newValue.first
            additionalMailboxes = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }

    package var connections: [Connection] {
        accounts.flatMap { source in
            source == .gmail && mailbox != nil ? mailboxes.map(\.id) : [Connection(source)]
        }
    }

    // Inboxes predating Mailbox only recorded the source and its Keychain key.
    package var needsGmailProfile: Bool { mailbox == nil && accounts.contains(.gmail) }

    package mutating func restoreGmailProfile(_ verified: Mailbox) {
        guard needsGmailProfile, verified.id == .gmail else { return }
        mailbox = verified
        normalizeMailOwnership()
    }

    package func mailbox(for email: String?) -> Mailbox? {
        guard let email else { return nil }
        if mailbox?.email == email { return mailbox }
        return additionalMailboxes?.first { $0.email == email }
    }

    package func mailbox(for connection: Connection) -> Mailbox? {
        guard connection.source == .gmail else { return nil }
        return mailboxes.first { $0.id == connection }
    }

    package func threadID(for draft: MailDraft) -> String? {
        guard let thread = draft.thread else { return nil }
        guard mailbox == nil || mailbox(for: draft.from) != nil else { return nil }
        let connection = mailbox(for: draft.from)?.id ?? .gmail
        return connection.threadID(thread)
    }

    package func paused(_ connection: Connection) -> Bool {
        if let id = connection.mailboxID { return preferences.pausedMailboxes?.contains(id) == true }
        return preferences.pausedSources?.contains(connection.source) == true
    }

    package mutating func setPaused(_ paused: Bool, for connection: Connection) {
        if let id = connection.mailboxID {
            var ids = preferences.pausedMailboxes ?? []
            if paused { ids.insert(id) } else { ids.remove(id) }
            preferences.pausedMailboxes = ids
        } else {
            var sources = preferences.pausedSources ?? []
            if paused { sources.insert(connection.source) } else { sources.remove(connection.source) }
            preferences.pausedSources = sources
        }
    }

    package var activeMailboxes: [Mailbox] { mailboxes.filter { !paused($0.id) } }

    /// Bind data from the old single-account schema before adding another
    /// mailbox. Preserve existing draft and conversation references verbatim.
    package mutating func normalizeMailOwnership() {
        guard let email = mailbox?.email, additionalMailboxes == nil else { return }
        for i in items.indices where items[i].source == .gmail && !items[i].sample {
            if items[i].mailAccount?.isEmpty != false { items[i].mailAccount = email }
            if case .gmail(let thread, _, _, _) = items[i].destination, items[i].link?.path == "/mail/u/0" {
                items[i].link = Service.gmailLink(thread: thread, account: email)
            }
        }
        for i in rules.indices where rules[i].source == .gmail && rules[i].mailAccount == nil {
            rules[i].mailAccount = email
        }
        for i in drafts.indices where drafts[i].from.isEmpty && drafts[i].thread != nil {
            outbox?[i].from = email
        }
    }

    package mutating func addMailbox(_ verified: Mailbox) throws -> Mailbox {
        guard !needsGmailProfile else {
            throw Problem("Sync or reconnect your original Gmail account before adding another address.")
        }
        guard mailbox(for: verified.email) == nil else {
            throw Problem("This Gmail account is already connected. Choose Manage → Reconnect to update it.")
        }
        normalizeMailOwnership()
        var added = verified
        added.connectionID = UUID()
        added.localAutomationOnly = mailbox != nil
        mailboxes.append(added)
        if !accounts.contains(.gmail) { accounts.append(.gmail) }
        return added
    }

    package mutating func updateMailbox(_ updated: Mailbox) {
        guard let i = mailboxes.firstIndex(where: { $0.id == updated.id && $0.email == updated.email }) else { return }
        mailboxes[i] = updated
    }

    package mutating func setLocalAutomationOnly(_ enabled: Bool, for connection: Connection) {
        guard var box = mailbox(for: connection) else { return }
        box.localAutomationOnly = enabled
        updateMailbox(box)
    }

    package mutating func removeConnection(_ connection: Connection) {
        setPaused(false, for: connection)
        guard let previous = mailbox(for: connection) else {
            if connection.source != .gmail || (connection == .gmail && needsGmailProfile) { remove(connection.source) }
            return
        }
        synced[connection.key] = nil
        let wasDefault = mailbox?.id == connection
        mailboxes.removeAll { $0.id == connection }
        if wasDefault {
            mailbox?.preferAll = previous.preferAll
            mailbox?.welcomeDismissed = previous.welcomeDismissed
        }
        items.removeAll { !$0.sample && $0.source == .gmail && $0.mailAccount == previous.email }
        rules.removeAll { $0.source == .gmail && $0.mailAccount == previous.email }
        outbox?.removeAll { $0.from == previous.email }
        if mailbox == nil {
            accounts.removeAll { $0 == .gmail }
            rules.removeAll { $0.source == .gmail }
        }
    }
}
