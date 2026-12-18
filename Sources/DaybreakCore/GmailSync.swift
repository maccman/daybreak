import Foundation

package struct MailBatch: Sendable {
    package var mailbox: Mailbox
    package var items: [Item]
    package var initial: Bool
    package var arrivals: Set<String> = []
    package var historyExpired = false
    // A failed background request must not discard already fetched live mail.
    package var recentError: (any Error)?
}

extension Service {
    // Leave quota for history, read changes and user-initiated sends between batches.
    static let mailBatchSize = 16
    // Gmail charges 120 units per full thread against 6,000 per user/minute.
    // Pace eight at a time after the first page, leaving room for live traffic.
    static let continuationSize = 8
    static let continuationInterval: TimeInterval = 11

    /// Most polls end at the verified profile. Only build the local thread
    /// index and read history when the mailbox changed or has unfinished work.
    package func pollMail(_ previous: Mailbox, in inbox: Inbox) async throws -> MailBatch? {
        let profile = try await mailProfile(checking: previous)
        if profile.cursor == previous.cursor, !previous.importing, previous.starredInboxListed == true,
            previous.recentHistory != nil
        {
            return nil
        }
        return try await syncMail(
            profile: profile, previous: previous, known: inbox.gmailThreadIDs(for: previous), older: false)
    }

    package func syncMail(previous: Mailbox?, known: Set<String>, older: Bool = false) async throws -> MailBatch {
        let profile = try await mailProfile(checking: previous)
        return try await syncMail(profile: profile, previous: previous, known: known, older: older)
    }

    private func syncMail(profile: Mailbox, previous: Mailbox?, known: Set<String>, older: Bool) async throws
        -> MailBatch
    {
        let previous = previous?.withoutAutomaticHistory(known: known)
        var mailbox = profile
        mailbox.starredInboxListed = previous?.starredInboxListed
        mailbox.recentHistory = previous?.recentHistory
        mailbox.recoveryStart = previous?.recoveryStart
        mailbox.historyStart = previous?.earliest ?? mailbox.syncedAt
        if older { return try await earlierMail(mailbox, previous: previous, known: known) }

        let connecting = previous?.preparing ?? true
        let (delta, expired) = try await liveChanges(previous: previous, mailbox: &mailbox, known: known)
        var stars: [String] = []
        if connecting || mailbox.starredInboxListed != true || expired {
            stars = try await listThreads(labels: ["INBOX", "STARRED"])
            mailbox.starredInboxListed = true
        }
        // Keep the newest 20 intact and include a small first batch of older stars.
        let limit: Int
        if connecting {
            limit = Self.initialInboxSize + Self.continuationSize
        } else {
            limit = previous?.pending == nil && !mailbox.loadingRecent ? Self.mailBatchSize : Self.continuationSize
        }
        let plan = GmailImport(
            changes: delta, listedStars: stars, pending: previous?.pending, known: known, limit: limit)
        let started = Date.now
        let items = try await fetchThreads(ids: plan.ids, mailbox: mailbox)
        let loadingOlder = previous?.loadingOlder == true
        var batch = MailBatch(
            mailbox: mailbox, items: items, initial: connecting || loadingOlder, historyExpired: expired)
        let recent = try await includeRecentMail(in: &batch, plan: plan, started: started)
        (batch.items, batch.arrivals) = plan.resolve(batch.items, recent: recent)
        batch.mailbox.pending = plan.checkpoint(started: started)
        // Make the first page usable before scheduling the one-time recent pass.
        if mailbox.recentHistory == nil, !loadingOlder {
            let end = mailbox.syncedAt
            batch.mailbox.recentHistory = .init(
                window: DateInterval(start: end.addingTimeInterval(-30 * 86400), end: end),
                nextBatch: GmailImport.nextDownload(after: plan.ids.count, started: started))
        }
        return batch
    }

    /// Advance the background checkpoint only after its whole download succeeds.
    /// On failure, keep live changes and any overlap with the listing for classification.
    private func includeRecentMail(in batch: inout MailBatch, plan: GmailImport, started: Date) async throws -> Set<
        String
    > {
        guard batch.mailbox.loadingRecent, var history = batch.mailbox.recentHistory else { return [] }
        var recent = Set<String>()
        do {
            // Commit an expired cursor's replacement before retrying any background work.
            if !batch.historyExpired, plan.ids.count < plan.limit {
                if history.ids == nil {
                    var seen = plan.known
                    history.ids = try await listThreads(window: history.window).filter { seen.insert($0).inserted }
                }
                recent = history.takeBatch(live: plan.ids, known: plan.known, limit: plan.limit)
                let downloads = recent.subtracting(plan.ids)
                if !downloads.isEmpty {
                    batch.items += try await fetchThreads(ids: downloads, mailbox: batch.mailbox)
                }
            }
            if history.ids != nil, batch.mailbox.recoveryStart == nil {
                batch.mailbox.historyStart = min(batch.mailbox.earliest, history.window.start)
            }
            history.nextBatch = GmailImport.nextDownload(after: plan.ids.union(recent).count, started: started)
            batch.mailbox.recentHistory = history
        } catch {
            guard !plan.ids.isEmpty else { throw error }
            try Task.checkCancellation()
            batch.recentError = error
        }
        return recent
    }

    private func liveChanges(previous: Mailbox?, mailbox: inout Mailbox, known: Set<String>) async throws
        -> (changes: GmailChanges, expired: Bool)
    {
        guard let previous, !previous.preparing else {
            // Replay deliveries during sign-in from the original profile cursor.
            if let previous, !previous.cursor.isEmpty {
                mailbox.cursor = previous.cursor
                mailbox.syncedAt = previous.syncedAt
            } else {
                mailbox.historyStart = mailbox.syncedAt
            }
            return (try await GmailChanges(cursor: mailbox.cursor, ids: recentInbox()), false)
        }
        do {
            let delta = try await changes(previous.cursor, known: known)
            mailbox.cursor = delta.cursor
            return (delta, false)
        } catch MailError.missing {
            // Refresh stars after a gap. Recover other mail only on explicit request.
            mailbox.recoveryStart = previous.recoveryStart ?? previous.syncedAt
            mailbox.historyStart = mailbox.syncedAt
            return (GmailChanges(cursor: mailbox.cursor), true)
        }
    }

    private func earlierMail(_ profile: Mailbox, previous: Mailbox?, known: Set<String>) async throws -> MailBatch {
        guard let previous, !previous.importing else {
            throw Problem("Wait for the current Gmail import to finish.")
        }
        var mailbox = profile
        let window = previous.earlierWindow
        async let incoming = listThreads(labels: ["INBOX"], window: window)
        async let outgoing = listThreads(labels: ["SENT"], window: window)
        var seen = previous.recoveryStart == nil ? known : Set<String>()
        if let start = previous.recoveryStart, window.start <= start { mailbox.recoveryStart = nil }
        let ids = try await (incoming + outgoing).filter { seen.insert($0).inserted }
        // Leave the live cursor untouched until we have actually consumed its changes.
        mailbox.cursor = previous.cursor
        mailbox.syncedAt = previous.syncedAt
        mailbox.historyStart = window.start
        if ids.count > Self.mailBatchSize {
            mailbox.pending = .init(
                ids: Array(ids.dropFirst(Self.mailBatchSize)), initial: true, older: true,
                processed: Self.mailBatchSize,
                nextBatch: GmailImport.nextDownload(after: Self.mailBatchSize, started: .now))
        }
        var items = try await fetchThreads(ids: Set(ids.prefix(Self.mailBatchSize)), mailbox: mailbox)
        for i in items.indices {
            if case .gmail(let id, _, _, _) = items[i].destination, !known.contains(id), !items[i].hasStarInInbox {
                items[i].historyOnly = true
            }
        }
        return MailBatch(mailbox: mailbox, items: items, initial: true)
    }
}
