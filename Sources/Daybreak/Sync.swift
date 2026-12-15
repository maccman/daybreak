import DaybreakCore
import Foundation

extension Model {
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

    func connect(_ source: Source, credential: Credential, slackQuery: String?) async throws {
        guard writable else { throw Problem("Restore the local inbox before connecting an account.") }
        guard !syncing.contains(source) else { throw Problem("Already syncing.") }
        syncing.insert(source)
        defer { syncing.remove(source) }
        let (incoming, batch) = try await collect(source, token: credential.token, slackQuery: slackQuery)
        try Task.checkCancellation()
        try Vault.set(source, credential)
        if !db.accounts.contains(source) { db.accounts.append(source) }
        if source == .slack, let slackQuery { db.preferences.slackSearch = slackQuery }
        db.preferences.pausedSources?.remove(source)
        db.preferences.showSample = false
        selection = nil
        db.synced[source.rawValue] = .now
        issues[source] = nil
        retries[source] = nil
        integrate(incoming, batch: batch)
        if source == .gmail, let email = db.mailbox?.email {
            photos.forgetGoogle()
            photos.refresh(account: email, credential: credential)
        }
        save()
        notify("Connected \(source.rawValue) · \(incoming.count) threads")
    }
    func disconnect(_ source: Source) {
        do {
            try Vault.remove(source)
            decisions.cancel(source: source)
            db.preferences.triageSources?.remove(source)
            for item in db.items where item.source == source { jobs[item.id]?.cancel() }
            db.remove(source)
            if source == .gmail { photos.forgetGoogle() }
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
        if paused.contains(source) {
            decisions.cancel(source: source)
        } else {
            refresh(manual: true, only: source)
        }
        save()
    }
    func paused(_ source: Source) -> Bool { db.preferences.pausedSources?.contains(source) == true }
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
        for source in db.accounts where (only == nil || only == source) && !syncing.contains(source) && !paused(source)
        {
            if let retry = retries[source], let wait = retry.blockedUntil, wait > Date.now { continue }
            if !manual {
                guard db.preferences.refreshMinutes > 0 else { continue }
                if let retry = retries[source] {
                    guard let next = retry.retryAt, next <= clock else { continue }
                } else if clock.timeIntervalSince(db.synced[source.rawValue] ?? .distantPast)
                    < Double(db.preferences.refreshMinutes * 60)
                {
                    continue
                }
            }
            syncing.insert(source)
            Task {
                defer { syncing.remove(source) }
                do {
                    let credential: Credential
                    do { credential = try Vault.get(source) } catch { throw SyncFailure.signIn }
                    let token = try await credential.access()
                    let (incoming, batch) = try await collect(source, token: token)
                    guard db.accounts.contains(source) else { return }
                    integrate(incoming, batch: batch)
                    db.synced[source.rawValue] = .now
                    issues[source] = nil
                    retries[source] = nil
                    if manual { notify("\(source.rawValue) is up to date") }
                } catch {
                    retries[source, default: SyncRetry()].failed(error, now: .now)
                    issues[source] = error.localizedDescription
                    if manual { self.error = "\(source.rawValue) · \(error.localizedDescription)" }
                }
            }
        }
    }
    func collect(_ source: Source, token: String, slackQuery: String? = nil) async throws -> ([Item], MailBatch?) {
        let service = Service(token: token)
        guard source == .gmail else {
            return (try await service.sync(source, slackQuery: slackQuery ?? db.preferences.slackSearch), nil)
        }
        let ids = Set(
            db.items.compactMap { item -> String? in
                if case .gmail(let thread, _, _, _) = item.destination { return thread }
                return nil
            })
        let batch = try await service.syncMail(previous: db.mailbox, known: ids)
        return (batch.items, batch)
    }

    func integrate(_ incoming: [Item], batch: MailBatch?) {
        if let batch {
            db.mailbox = batch.mailbox
            reconcile(incoming)
        }
        merge(incoming, automate: batch?.initial != true)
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

    func merge(_ items: [Item], automate: Bool = true) {
        let changed = Set(db.merge(items))
        guard !changed.isEmpty else { return }
        let index = conversations
        var parents = Set<String>()
        for id in changed {
            guard let parent = index.parent[id], lookup(id)?.posts.last?.mine == false else { continue }
            parents.insert(parent)
        }
        for id in parents {
            edit(id) {
                $0.unread = true
                if ![.hidden, .later].contains($0.bucket) {
                    $0.bucket = .needs
                    $0.reason = "Team reply"
                }
            }
        }
        guard automate else { return }
        let roots = changed.filter { index.parent[$0] == nil }
        classify(roots)
        guard db.preferences.autoDraft else { return }
        var remaining = 3
        for item in db.items where roots.contains(item.id) && item.bucket == .needs && item.draft.isEmpty {
            guard db.replyDraft(for: item) == nil else { continue }
            ask(item, instruction: "Draft a concise reply.", purpose: .draft)
            remaining -= 1
            if remaining == 0 { break }
        }
    }
}
