import DaybreakCore
import Foundation

extension Model {
    var canPrepareMail: Bool {
        writable && !restoringGmail && !photos.loading
            && db.activeMailboxes.contains { !keychainRequired.contains($0.id) }
    }

    struct MailReview: Equatable {
        let engine: TriageEngine
        let accounts: Set<String>

        func includes(_ item: Item, in window: ClosedRange<Date>) -> Bool {
            guard let account = item.mailAccount else { return false }
            return accounts.contains(account) && window.contains(item.date)
        }
    }

    // A full scan is needed on launch, enable, resume or recovery, even if Gmail
    // has no changes. Ordinary imports append just their new rows below.
    var mailReview: MailReview? {
        guard canPrepareMail, db.preferences.triage.runsOnMac, db.canTriageExistingMail,
            decisions.retryAfter <= clock
        else { return nil }
        let ready = db.activeMailboxes.filter { !keychainRequired.contains($0.id) }
        return MailReview(engine: db.preferences.triage, accounts: Set(ready.map(\.email)))
    }

    // A batch can arrive between UI clock ticks. Capture the actual end once
    // per scan so newly downloaded threads qualify, but future timestamps don't.
    private var reviewWindow: ClosedRange<Date> {
        let end = Date.now
        return end.addingTimeInterval(-30 * 86400)...end
    }

    func prepareMail() async {
        // Stop must survive a new sync. Starting a manual subset must not
        // change the task identity and enqueue the rest of the inbox.
        guard let review = mailReview, decisions.existingMail?.stopped != true else { return }
        let window = reviewWindow
        let inputs = await db.existingMail(contacts: [], automaticSince: window.lowerBound)
        guard !Task.isCancelled, review == mailReview else { return }
        let eligible = inputs.filter { input in
            guard let item = lookup(input.id) else { return false }
            return review.includes(item, in: window)
        }
        if !eligible.isEmpty { try? triageExistingMail(eligible, automatic: true) }
    }

    // Render the local inbox before attempting any Keychain or network access.
    func restoreGmail(read: (@Sendable (Connection, Bool) async throws -> Credential)? = nil) async {
        guard restoringGmail else { return }
        defer {
            restoringGmail = false
            updateBrandAccess()
        }
        for box in db.activeMailboxes {
            guard !Task.isCancelled else { return }
            do {
                let credential = try await (read ?? access.read)(box.id, false)
                guard !Task.isCancelled, active(box.id) else { continue }
                photos.refresh(account: box.email, credential: credential, transport: access.transport)
            } catch is Vault.InteractionRequired {
                if !Task.isCancelled, active(box.id) { requireKeychain(box.id) }
            } catch {
                // Regular sync handles a missing or invalid account.
            }
        }
    }

    private func active(_ connection: Connection) -> Bool {
        db.connections.contains(connection) && !paused(connection)
    }

    private func requireKeychain(_ connection: Connection) {
        syncTokens[connection] = nil
        keychainRequired.insert(connection)
        if connection.source == .gmail { updateBrandAccess() }
        issues[connection] = Vault.InteractionRequired().localizedDescription
        retries[connection] = nil
    }

    func lastSync(_ connection: Connection) -> Date? {
        lastIdleCheck[connection] ?? db.synced[connection]
    }

    private func interval(_ connection: Connection) -> TimeInterval {
        db.preferences.refreshSchedule.interval(for: connection.source, active: appActive)
    }

    var syncWarning: Connection? {
        db.connections.first { connection in
            issues[connection] != nil || paused(connection)
                || (db.preferences.refreshMinutes > 0 && !syncing.contains(connection)
                    && clock.timeIntervalSince(lastSync(connection) ?? .distantPast) > interval(connection) + 90)
        }
    }

    func accountName(_ connection: Connection) -> String {
        if db.mailboxes.count > 1, let box = db.mailbox(for: connection) { return box.email }
        return connection.source.rawValue
    }

    func syncStatus(_ connection: Connection) -> String {
        let name = accountName(connection)
        let last =
            lastSync(connection).map { "Last synced " + $0.formatted(.relative(presentation: .named)) }
            ?? "No successful sync"
        if paused(connection) { return "\(name) paused · \(last)" }
        if keychainRequired.contains(connection) { return "\(name) needs Keychain access" }
        if issues[connection] == nil { return "\(name) out of date · \(last)" }
        if retries[connection]?.retryAt == nil { return "\(name) needs attention · \(last)" }
        let reason = retries[connection]?.offline == true ? "offline" : "will retry"
        return "\(name) \(reason) · \(last)"
    }

    func becameActive() {
        appActive = true
        refresh(manual: false, immediateGmail: true)
    }

    func wake(fromSleep: Bool = true) {
        for connection in db.connections where retries[connection]?.offline == true {
            retries[connection]?.retryAt = .now
        }
        tick()
        refresh(manual: false, immediateGmail: fromSleep)
    }

    @discardableResult func importReports() -> Bool {
        guard writable else { return false }
        do {
            let files = try store.reports { [weak self] in self?.reportIssue = true }
            guard !files.isEmpty else { return false }
            var updated = db
            var changed = Set<String>()
            _ = updated.receive(Array(files.values), changed: &changed)
            // Keep files in place on failure. Stable IDs make the next import idempotent.
            try writer.save(updated)
            db = updated
            let received = changed.count
            if received > 0 { classify(changed) }
            for file in files.keys { try FileManager.default.removeItem(at: file) }
            if received > 0 {
                notify(received == 1 ? "New agent notification" : "\(received) new agent notifications")
            }
            return true
        } catch {
            self.error = "Unable to import local reports. \(error.localizedDescription)"
            return false
        }
    }
    func tick() {
        clock = .now
        if db.items.contains(where: { ($0.wake ?? .distantFuture) <= clock }) { db.wakeDue(clock) }
    }

    func connect(_ source: Source, credential: Credential, slackQuery: String?, reconnecting: Connection? = nil)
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
            if let start { startSync(start, manual: false) }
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
            incoming = try await service.sync(source, slackQuery: slackQuery ?? db.preferences.slackSearch)
            updated = db
            if !updated.services.contains(source) { updated.services.append(source) }
            if source == .slack, let slackQuery { updated.preferences.slackSearch = slackQuery }
        }
        try Task.checkCancellation()
        try access.save(connection.key, credential)
        syncTokens[connection] = nil
        lastIdleCheck[connection] = nil
        let firstConnection = db.mailboxes.isEmpty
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
                    useBrandLogos = false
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

    private func historyDeadline(_ connection: Connection) -> Date {
        db.synced[connection]?.addingTimeInterval(600) ?? .distantPast
    }

    // A foreground check can bypass the ordinary delay, never a retry or an
    // import checkpoint. The same deadlines drive the timer and event handlers.
    func nextSync(_ connection: Connection, immediateGmail: Bool = false) -> Date? {
        guard db.preferences.refreshMinutes > 0, !paused(connection), !syncing.contains(connection),
            !keychainRequired.contains(connection), !restoringGmail
        else { return nil }
        let box = db.mailbox(for: connection)
        if let retry = retries[connection] {
            guard let date = retry.retryAt else { return nil }
            return max(date, box?.nextBatch ?? .distantPast)
        }
        if let box, box.importing { return box.nextBatch ?? .distantPast }
        let deadline = lastSync(connection)?.addingTimeInterval(interval(connection)) ?? .distantPast
        guard box != nil, db.preferences.refreshSchedule == .automatic else { return deadline }
        return immediateGmail ? .distantPast : min(deadline, historyDeadline(connection))
    }

    var nextRefresh: Date? {
        db.connections.compactMap { nextSync($0) }.min()
    }

    func waitForRefresh() async {
        guard let deadline = nextRefresh else { return }
        while deadline > .now {
            do {
                try await Task.sleep(
                    for: .seconds(max(0, deadline.timeIntervalSinceNow)), tolerance: .milliseconds(100))
            } catch { return }
        }
        guard !Task.isCancelled else { return }
        refresh(manual: false)
    }

    func periodicCheck() {
        tick()
        importReports()
        // Recheck wall-clock deadlines if the system clock jumped during a sleep.
        refresh(manual: false)
    }

    func refresh(manual: Bool, only: Connection? = nil, immediateGmail: Bool = false) {
        // Local reports have a separate timer and distributed notification.
        let imported = (manual || immediateGmail) && importReports()
        if db.connections.isEmpty {
            if manual && !imported {
                if db.items.contains(where: { $0.isNotification }) {
                    notify("No new agent notifications")
                } else {
                    showSettings(.connections)
                }
            }
            return
        }
        for connection in db.connections where only == nil || only == connection {
            if !manual {
                guard let date = nextSync(connection, immediateGmail: immediateGmail), date <= .now else { continue }
            }
            startSync(connection, manual: manual)
        }
    }

    func loadEarlierMail(_ window: DateInterval, for connection: Connection) {
        guard writable, let mailbox = db.mailbox(for: connection), !mailbox.importing,
            mailbox.earlierWindow == window, !paused(connection), !syncing.contains(connection)
        else {
            notify("Gmail changed. Check the date range and try again.")
            return
        }
        if let wait = retries[connection]?.blockedUntil, wait > .now {
            notify("Gmail is rate limited. Try again later.")
            return
        }
        startSync(connection, manual: true, older: true)
    }

    private func syncToken(for connection: Connection, credential: Credential) async throws -> String {
        guard connection.source == .gmail else { return try await credential.access() }
        if let cached = syncTokens[connection]?.validToken(for: credential) { return cached }
        let refreshed = try await credential.refreshed(using: access.transport)
        if active(connection) { syncTokens[connection] = SyncToken(credential, refreshed: refreshed) }
        return refreshed.token
    }

    private func startSync(_ connection: Connection, manual: Bool, older: Bool = false) {
        guard active(connection), !syncing.contains(connection) else { return }
        if let wait = retries[connection]?.blockedUntil, wait > Date.now { return }
        syncing.insert(connection)
        Task {
            defer { syncing.remove(connection) }
            do {
                let credential: Credential
                do {
                    credential = try await access.read(connection, manual)
                } catch is Vault.InteractionRequired {
                    if active(connection) { requireKeychain(connection) }
                    return
                } catch {
                    guard active(connection) else { return }
                    keychainRequired.remove(connection)
                    throw SyncFailure.signIn
                }
                guard active(connection) else { return }
                let unlocked = keychainRequired.remove(connection) != nil
                if let email = db.mailbox(for: connection)?.email, unlocked || photos.google[email] == nil {
                    photos.refresh(account: email, credential: credential, transport: access.transport)
                    if unlocked { updateBrandAccess() }
                }
                let token = try await syncToken(for: connection, credential: credential)
                guard active(connection) else { return }
                // Keep the usual durable history checkpoint at least every ten
                // minutes, even when every intervening profile check is idle.
                let poll =
                    !manual && connection.source == .gmail && db.preferences.refreshSchedule == .automatic
                    && historyDeadline(connection) > .now
                let (incoming, batch) = try await collect(connection, token: token, older: older, poll: poll)
                guard active(connection) else { return }
                if poll && batch == nil {
                    lastIdleCheck[connection] = .now
                    issues[connection] = nil
                    retries[connection] = nil
                    return
                }
                let finishingHistory = older || (db.mailbox(for: connection)?.loadingOlder == true)
                integrate(incoming, batch: batch)
                if let error = batch?.recentError { throw error }
                lastIdleCheck[connection] = nil
                db.synced[connection] = .now
                issues[connection] = nil
                retries[connection] = nil
                if batch?.historyExpired == true {
                    notify("\(accountName(connection)) may have missed mail. Use Load Earlier Mail in Search.")
                } else if finishingHistory && batch?.mailbox.importing == false {
                    notify(
                        older && incoming.isEmpty
                            ? "No additional mail in those 30 days" : "Earlier Gmail is ready in Search")
                } else if manual {
                    if let count = batch?.mailbox.remaining, count > 0 {
                        notify("Importing Gmail · \(count) threads remaining")
                    } else if let mailbox = batch?.mailbox, mailbox.loadingRecent {
                        notify(mailbox.importDescription)
                    } else {
                        notify("\(accountName(connection)) is up to date")
                    }
                }
            } catch {
                guard active(connection) else { return }
                syncTokens[connection] = nil
                retries[connection, default: SyncRetry()].failed(error, now: .now)
                issues[connection] = error.localizedDescription
                if manual { self.error = "\(accountName(connection)) · \(error.localizedDescription)" }
            }
        }
    }

    func collect(_ connection: Connection, token: String, older: Bool = false, poll: Bool = false) async throws -> (
        [Item], MailBatch?
    ) {
        let service = Service(token: token, transport: access.transport)
        guard connection.source == .gmail else {
            return (try await service.sync(connection.source, slackQuery: db.preferences.slackSearch), nil)
        }
        guard let box = db.mailbox(for: connection) else { throw Problem("Account disconnected.") }
        if poll {
            let batch = try await service.pollMail(box, in: db)
            return (batch?.items ?? [], batch)
        }
        let ids = db.gmailThreadIDs(for: box)
        let batch = try await service.syncMail(previous: box, known: ids, older: older)
        return (batch.items, batch)
    }

    func integrate(_ incoming: [Item], batch: MailBatch?) {
        guard let batch else {
            merge(incoming)
            return
        }
        var mailbox = batch.mailbox
        guard let current = db.mailbox(for: mailbox.id), current.email == mailbox.email else { return }
        // Permission can change while the request is in flight.
        mailbox.localAutomationOnly = current.localAutomationOnly
        db.updateMailbox(mailbox)
        mergeMail(batch.items, arrivals: batch.arrivals, initial: batch.initial)
    }

    func mergeMail(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        var archives: [(id: String, draft: MailDraft)] = []
        for draft in db.drafts where draft.attempted != nil {
            if let matched = items.first(where: {
                $0.mailAccount == draft.from && $0.posts.contains(where: draft.matches)
            }) {
                // Sync can find the sent copy while the delivery task is still fetching the thread.
                if delivering?.message.id == draft.id { delivering?.reconciled = true }
                db.outbox?.removeAll { $0.id == draft.id }
                if draft.archiveAfterSend == true {
                    archives.append((draft.intent?.root ?? db.threadID(for: draft) ?? matched.id, draft))
                }
                if let intent = draft.intent {
                    edit(intent.root) { root in
                        if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
                    }
                    if let delivering, delivering.message.id == draft.id {
                        continueWriting(after: delivering, in: intent.root)
                    }
                    continue
                }
                edit(matched.id) {
                    if draft.record.update == nil && $0.draft == draft.text {
                        $0.draft = ""
                        $0.draftedBy = nil
                    }
                }
            }
        }
        merge(items, arrivals: arrivals, initial: initial)
        // Merging a new revision can reopen a thread. Archive only if the confirmed
        // send is still the last message, including any linked team discussion.
        for (id, draft) in archives {
            guard let root = lookup(id), root.mailAccount == draft.from,
                let latest = conversations.latest(in: root), draft.matches(latest)
            else { continue }
            archiveSent(root)
            if firstMessage?.message.id == draft.id { notify("Sent and archived in Daybreak") }
        }
    }

    func merge(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        let contacts = items.contains { $0.source == .gmail } ? Set(photos.contacts.map(\.email)) : []
        // A reply can be scored before the teammate is added. Confirming its
        // delivery should surface the parent without queuing a second review.
        let listedArrivals = (arrivals ?? []).filter { lookup($0)?.initialGmailImport == true }
        var confirmed = [String]()
        let changed = Set(
            db.merge(items, contacts: contacts, arrivals: arrivals ?? [], initial: initial) {
                confirmed.append($0)
            })
        // A listing may have been classified before Gmail history confirmed its delivery.
        if !confirmed.isEmpty { messageHooks.enqueue(confirmed, in: self) }
        let activity = changed.union(listedArrivals.filter { lookup($0)?.initialGmailImport != true })
        guard !activity.isEmpty else { return }
        let index = conversations
        var parents = [String: Bool]()
        for id in activity {
            guard let parent = index.parent[id], let child = lookup(id), child.historyOnly != true,
                initial || child.initialGmailImport != true, child.posts.last?.mine == false
            else { continue }
            // An imported discussion is part of the initial page. A later team
            // reply brings its parent back even when the parent revision is unchanged.
            parents[parent] = parents[parent] == true || child.initialGmailImport != true
        }
        for (id, hasNewReply) in parents {
            decisions.cancel(id: id)
            edit(id) { $0.receiveTeamReply(isNew: hasNewReply) }
        }
        let roots = changed.filter { index.parent[$0] == nil }
        let delivered = arrivals.map { roots.intersection($0) } ?? roots
        let eligible = roots.filter { index.discussions[$0] == nil }
        classify(eligible.intersection(delivered))
        if let review = mailReview, decisions.existingMail?.stopped != true {
            // The 30-day download mixes imported threads with live arrivals.
            // Only the first page of the connection has batch.initial set.
            let window = reviewWindow
            let history = eligible.subtracting(delivered).compactMap(lookup).filter {
                $0.initialGmailImport == true && review.includes($0, in: window)
            }
            .sorted { $0.date > $1.date }
            let inputs = history.compactMap { db.candidate($0) }
            if !inputs.isEmpty { try? triageExistingMail(inputs, automatic: true) }
        }
        guard !initial, db.preferences.autoDraft else { return }
        var remaining = 3
        for item in db.items where delivered.contains(item.id) && item.bucket == .needs && item.draft.isEmpty {
            guard item.posts.last?.mine == false else { continue }
            if let box = db.mailbox(for: item.mailAccount), db.preferences.messageHooks?[box.id.key] != nil {
                continue
            }
            guard db.mailbox(for: item.mailAccount)?.localAutomationOnly != true, db.replyDraft(for: item) == nil else {
                continue
            }
            if item.usesTimeline {
                let conversation = Conversation(item: item, linked: index.discussions[item.id] ?? [], team: db.team)
                guard conversation.replyContext != nil else { continue }
                suggestReply(in: conversation)
            } else {
                ask(item, instruction: "Draft a concise reply.", purpose: .draft)
            }
            remaining -= 1
            if remaining == 0 { break }
        }
    }
}
