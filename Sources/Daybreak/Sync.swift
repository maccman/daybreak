import DaybreakCore
import Foundation

extension Model {
    var canCleanUpMail: Bool {
        writable && !restoringGmail && !photos.loading && !keychainRequired.contains(.gmail)
    }

    enum MailPreparation { case waiting, local, device }
    var mailPreparation: MailPreparation {
        guard canCleanUpMail, db.mailbox != nil else { return .waiting }
        return db.preferences.triage == .onDevice && db.preferences.triageSources?.contains(.gmail) == true
            && !paused(.gmail) ? .device : .local
    }

    func prepareMail() async {
        guard mailPreparation != .waiting else { return }
        let changes = await db.mailCleanup(contacts: Set(photos.contacts.map(\.email)))
        guard !Task.isCancelled else { return }
        if !changes.isEmpty { db.applyMailCleanup(changes, contacts: Set(photos.contacts.map(\.email))) }
        // Resume only on this Mac. A stopped pass stays stopped for this session.
        guard mailPreparation == .device, decisions.existingMail?.stopped != true else { return }
        let inputs = await db.existingMail(contacts: [], automaticSince: clock.addingTimeInterval(-30 * 86400))
        guard !Task.isCancelled, mailPreparation == .device, !inputs.isEmpty else { return }
        try? triageExistingMail(inputs, automatic: true)
    }

    // Render the local inbox before attempting any Keychain or network access.
    func restoreGmail(read: @Sendable (Source, Bool) async throws -> Credential = Vault.read) async {
        guard restoringGmail else { return }
        defer {
            restoringGmail = false
            updateBrandAccess()
        }
        guard let account = db.mailbox?.email, !paused(.gmail) else { return }
        do {
            let credential = try await read(.gmail, false)
            guard !Task.isCancelled, account == db.mailbox?.email, !paused(.gmail) else { return }
            photos.refresh(account: account, credential: credential)
        } catch is Vault.InteractionRequired {
            guard !Task.isCancelled, account == db.mailbox?.email, !paused(.gmail) else { return }
            requireKeychain(.gmail)
        } catch {
            // Regular sync handles a missing or invalid account.
        }
    }

    private func requireKeychain(_ source: Source) {
        keychainRequired.insert(source)
        if source == .gmail { updateBrandAccess() }
        issues[source] = Vault.InteractionRequired().localizedDescription
        retries[source] = nil
    }

    var syncWarning: Source? {
        db.accounts.first { source in
            issues[source] != nil || paused(source)
                || (db.preferences.refreshMinutes > 0 && !syncing.contains(source)
                    && clock.timeIntervalSince(db.synced[source.rawValue] ?? .distantPast)
                        > Double(db.preferences.refreshMinutes * 60 + 90))
        }
    }
    func syncStatus(_ source: Source) -> String {
        let last =
            db.synced[source.rawValue].map { "Last synced " + $0.formatted(.relative(presentation: .named)) }
            ?? "No successful sync"
        if paused(source) { return "\(source.rawValue) paused · \(last)" }
        if keychainRequired.contains(source) { return "\(source.rawValue) needs Keychain access" }
        if issues[source] == nil { return "\(source.rawValue) out of date · \(last)" }
        if retries[source]?.retryAt == nil { return "\(source.rawValue) needs attention · \(last)" }
        let reason = retries[source]?.offline == true ? "offline" : "will retry"
        return "\(source.rawValue) \(reason) · \(last)"
    }
    func wake() {
        for source in db.accounts where retries[source]?.offline == true { retries[source]?.retryAt = .now }
        tick()
        refresh(manual: false)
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
            if received > 0 {
                classify(changed)
                summarizeArrivals(changed)
            }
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

    func connect(_ source: Source, credential: Credential, slackQuery: String?) async throws {
        guard writable else { throw Problem("The local inbox must be writable to connect an account.") }
        guard !syncing.contains(source) else { throw Problem("Already syncing.") }
        syncing.insert(source)
        defer { syncing.remove(source) }
        let service = Service(token: credential.token)
        let mailbox: Mailbox?
        let incoming: [Item]
        if source == .gmail {
            mailbox = try await service.verifiedMailbox(previous: db.mailbox)
            incoming = []
        } else {
            mailbox = nil
            incoming = try await service.sync(source, slackQuery: slackQuery ?? db.preferences.slackSearch)
        }
        try Task.checkCancellation()
        try Vault.set(source, credential)
        if !db.accounts.contains(source) { db.accounts.append(source) }
        if source == .slack, let slackQuery { db.preferences.slackSearch = slackQuery }
        db.preferences.pausedSources?.remove(source)
        db.preferences.showSample = false
        selection = nil
        issues[source] = nil
        keychainRequired.remove(source)
        retries[source] = nil
        if let mailbox {
            let firstConnection = db.mailbox == nil
            db.mailbox = mailbox
            if firstConnection {
                navigate(Route())
                backStack = []
                forwardStack = []
            }
            if mailbox.cursor.isEmpty { db.synced[source.rawValue] = nil }
            save()
            photos.forgetGoogle()
            updateBrandAccess()
            photos.refresh(account: mailbox.email, credential: credential)
            notify("Connected Gmail")
            // Start after this method releases the connection lock.
            Task { startSync(.gmail, manual: false) }
        } else {
            db.synced[source.rawValue] = .now
            merge(incoming)
            save()
            notify("Connected \(source.rawValue) · \(incoming.count) threads")
        }
    }
    func disconnect(_ source: Source) {
        do {
            try Vault.remove(source)
            keychainRequired.remove(source)
            decisions.cancel(source: source)
            summaries.clear(source: source)
            db.preferences.triageSources?.remove(source)
            for item in db.items where item.source == source { jobs[item.id]?.cancel() }
            db.remove(source)
            if source == .gmail {
                route.scope = nil
                attachments.clear()
                useBrandLogos = false
                photos.forgetGoogle()
            }
            db.preferences.pausedSources?.remove(source)
            if route.thread != nil && item == nil { route.thread = nil }
            if route.filters.source == source { route.filters.source = nil }
            issues[source] = nil
            retries[source] = nil
            backStack.removeAll()
            forwardStack.removeAll()
            reversal = nil
            selection = nil
            save()
            notify("Disconnected \(source.rawValue)")
        } catch { self.error = error.localizedDescription }
    }
    func toggleSync(_ source: Source) {
        var paused = db.preferences.pausedSources ?? []
        if !paused.insert(source).inserted { paused.remove(source) }
        db.preferences.pausedSources = paused
        if source == .gmail { updateBrandAccess() }
        if paused.contains(source) {
            decisions.cancel(source: source)
        } else {
            refresh(manual: true, only: source)
        }
        save()
    }
    func paused(_ source: Source) -> Bool { db.preferences.pausedSources?.contains(source) == true }
    // Continue pending imports independently of the general 30-second poll.
    // Retry, pause, Keychain and manual-only states still own their own timing.
    var nextImport: Date? {
        guard db.preferences.refreshMinutes > 0, db.accounts.contains(.gmail),
            !syncing.contains(.gmail), !paused(.gmail), !keychainRequired.contains(.gmail),
            retries[.gmail] == nil, db.mailbox?.importing == true
        else { return nil }
        return db.mailbox?.nextBatch ?? db.synced[Source.gmail.rawValue]?.addingTimeInterval(22) ?? .distantPast
    }

    func continueImport() async {
        guard let nextImport else { return }
        if nextImport > .now {
            do { try await Task.sleep(for: .seconds(max(0, nextImport.timeIntervalSinceNow))) } catch { return }
        }
        guard !Task.isCancelled, self.nextImport == nextImport else { return }
        refresh(manual: false, only: .gmail)
    }

    func refresh(manual: Bool, only: Source? = nil) {
        let imported = importReports()
        if db.accounts.isEmpty {
            if manual && !imported {
                if db.items.contains(where: { $0.isNotification }) {
                    notify("No new agent notifications")
                } else {
                    showSettings(.connections)
                }
            }
            return
        }
        for source in db.accounts where only == nil || only == source {
            if !manual {
                guard db.preferences.refreshMinutes > 0, !keychainRequired.contains(source) else { continue }
                if let retry = retries[source] {
                    guard let next = retry.retryAt, next <= clock else { continue }
                } else if source == .gmail, db.mailbox?.importing == true {
                    guard let nextImport, nextImport <= .now else { continue }
                } else if clock.timeIntervalSince(db.synced[source.rawValue] ?? .distantPast)
                    < Double(db.preferences.refreshMinutes * 60)
                {
                    continue
                }
            }
            startSync(source, manual: manual)
        }
    }

    func loadEarlierMail(_ window: DateInterval) {
        guard writable, let mailbox = db.mailbox, !mailbox.importing,
            mailbox.earlierWindow == window, !paused(.gmail), !syncing.contains(.gmail)
        else {
            notify("Gmail changed. Check the date range and try again.")
            return
        }
        if let wait = retries[.gmail]?.blockedUntil, wait > .now {
            notify("Gmail is rate limited. Try again later.")
            return
        }
        startSync(.gmail, manual: true, older: true)
    }

    private func startSync(_ source: Source, manual: Bool, older: Bool = false) {
        guard db.accounts.contains(source), !paused(source), !syncing.contains(source) else { return }
        if let wait = retries[source]?.blockedUntil, wait > Date.now { return }
        syncing.insert(source)
        Task {
            defer { syncing.remove(source) }
            do {
                let credential: Credential
                do {
                    credential = try await Vault.read(source, interactive: manual)
                } catch is Vault.InteractionRequired {
                    if db.accounts.contains(source), !paused(source) { requireKeychain(source) }
                    return
                } catch {
                    guard db.accounts.contains(source), !paused(source) else { return }
                    keychainRequired.remove(source)
                    throw SyncFailure.signIn
                }
                guard db.accounts.contains(source), !paused(source) else { return }
                if keychainRequired.remove(source) != nil, source == .gmail, let email = db.mailbox?.email {
                    photos.refresh(account: email, credential: credential)
                    updateBrandAccess()
                }
                let token = try await credential.access()
                let (incoming, batch) = try await collect(source, token: token, older: older)
                guard db.accounts.contains(source), !paused(source) else { return }
                let finishingHistory = older || (source == .gmail && db.mailbox?.loadingOlder == true)
                integrate(incoming, batch: batch)
                db.synced[source.rawValue] = .now
                issues[source] = nil
                retries[source] = nil
                if finishingHistory && batch?.mailbox.importing == false {
                    notify(
                        older && incoming.isEmpty
                            ? "No additional mail in those 30 days" : "Earlier Gmail is ready in Search")
                } else if manual {
                    if let count = batch?.mailbox.remaining, count > 0 {
                        notify("Importing Gmail · \(count) threads remaining")
                    } else {
                        notify("\(source.rawValue) is up to date")
                    }
                }
            } catch {
                guard db.accounts.contains(source), !paused(source) else { return }
                retries[source, default: SyncRetry()].failed(error, now: .now)
                issues[source] = error.localizedDescription
                if manual { self.error = "\(source.rawValue) · \(error.localizedDescription)" }
            }
        }
    }

    func collect(_ source: Source, token: String, older: Bool = false) async throws -> ([Item], MailBatch?) {
        let service = Service(token: token)
        guard source == .gmail else {
            return (try await service.sync(source, slackQuery: db.preferences.slackSearch), nil)
        }
        let ids = Set(
            db.items.compactMap { item -> String? in
                if case .gmail(let thread, _, _, _) = item.destination { return thread }
                return nil
            })
        let batch = try await service.syncMail(previous: db.mailbox, known: ids, quickStart: true, older: older)
        return (batch.items, batch)
    }

    func integrate(_ incoming: [Item], batch: MailBatch?) {
        if let batch {
            var mailbox = batch.mailbox
            // The reader can change these while the request is in flight.
            mailbox.welcomeDismissed = db.mailbox?.welcomeDismissed
            mailbox.preferAll = db.mailbox?.preferAll
            db.mailbox = mailbox
            reconcile(incoming)
        }
        merge(incoming, importing: batch?.initial == true ? batch?.arrivals : nil)
    }

    func reconcile(_ items: [Item]) {
        for draft in db.drafts where draft.attempted != nil {
            if let matched = items.first(where: { $0.posts.contains(where: draft.matches) }) {
                db.outbox?.removeAll { $0.id == draft.id }
                if let intent = draft.intent {
                    edit(intent.root) { root in
                        if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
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
    }

    func merge(_ items: [Item], importing arrivals: Set<String>? = nil) {
        let contacts = items.contains { $0.source == .gmail } ? Set(photos.contacts.map(\.email)) : []
        let changed = Set(db.merge(items, contacts: contacts))
        guard !changed.isEmpty else { return }
        let index = conversations
        var parents = Set<String>()
        for id in changed {
            guard let parent = index.parent[id], let child = lookup(id), child.historyOnly != true,
                child.posts.last?.mine == false
            else { continue }
            parents.insert(parent)
        }
        for id in parents {
            decisions.cancel(id: id)
            edit(id) { $0.receiveTeamReply() }
        }
        let roots = changed.filter { index.parent[$0] == nil }
        summarizeArrivals(arrivals.map { roots.intersection($0) } ?? roots)
        let eligible = roots.filter { index.discussions[$0] == nil }
        classify(arrivals.map { eligible.intersection($0) } ?? eligible)
        if let arrivals, db.preferences.triage == .onDevice,
            db.preferences.triageSources?.contains(.gmail) == true
        {
            let history = eligible.subtracting(arrivals).compactMap(lookup).sorted { $0.date > $1.date }
            let inputs = history.compactMap { db.candidate($0) }
            if !inputs.isEmpty { try? triageExistingMail(inputs, automatic: true) }
        }
        guard arrivals == nil, db.preferences.autoDraft else { return }
        var remaining = 3
        for item in db.items where roots.contains(item.id) && item.bucket == .needs && item.draft.isEmpty {
            guard db.replyDraft(for: item) == nil else { continue }
            ask(item, instruction: "Draft a concise reply.", purpose: .draft)
            remaining -= 1
            if remaining == 0 { break }
        }
    }
}
