import AppKit
import DaybreakCore
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, Hashable {
    case inbox = "Inbox"
    case workspace = "Drafts & saved"
    case people = "People"
    case later = "Later"
    case hidden = "Hidden"
    case seeing = "Following"
    case followUps = "Follow-ups"
    case archive = "Archive"
    case search = "Search"
    var bucket: Bucket? {
        switch self {
        case .later: .later
        case .hidden: .hidden
        case .seeing: .seeing
        case .archive: .closed
        default: nil
        }
    }
}
enum SettingsSection: Hashable { case general, connections, agents, triage, skills }

struct Route: Equatable {
    var page: Page = .inbox
    var needsOnly = false
    var history = false
    var thread: String?
    var query = ""
    var filters = InboxFilters()
}

extension InboxFilters {
    var labels: [String] {
        [reportsOnly ? "Agent reports" : nil, unreadOnly ? "Unread" : nil, source?.rawValue, category?.rawValue]
            .compactMap { $0 }
    }
}

struct Reversal {
    var item: Item
    var route: Route
    var rule: UUID?
}

@MainActor @Observable final class Model {
    var db: Inbox {
        didSet {
            dbGeneration &+= 1
            scheduleSave()
        }
    }
    private(set) var dbGeneration = 0
    private let finder = InboxSearch()
    var searchLimit = 100
    struct SearchRequest: Equatable {
        var query: String
        var filters: InboxFilters
        var generation: Int
        var limit: Int
    }
    var searchRequest: SearchRequest? {
        guard route.page == .search, route.thread == nil, !route.query.trimmed.isEmpty else { return nil }
        return SearchRequest(query: route.query, filters: route.filters, generation: dbGeneration, limit: searchLimit)
    }
    private var resultsFor: SearchRequest?
    private var results: [Item] = []
    var searching: Bool { searchRequest != nil && searchRequest != resultsFor }
    var hasMore: Bool { !searching && searchRequest != nil && results.count > searchLimit }
    func runSearch() async {
        guard let key = searchRequest else {
            results = []
            resultsFor = nil
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(35))
            let hits = try await finder.find(
                key.query, in: db, generation: key.generation, database: store.url,
                filters: key.filters, index: conversations, limit: key.limit + 1)
            if !Task.isCancelled && key == searchRequest {
                results = hits
                resultsFor = key
            }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    var route = Route()
    // Window selection is independent of inbox navigation and its back stack.
    var settingsSection: SettingsSection = .general
    var settingsRequest = 0
    func showSettings(_ section: SettingsSection) {
        settingsSection = section
        settingsRequest += 1
    }

    var backStack: [Route] = []
    var forwardStack: [Route] = []
    var selection: String?
    var newest = false
    let updates = Updates()
    let decisions = DecisionQueue { try Vault.get(Vault.decisions).token }
    var message: String?
    var error: String?
    var reversal: Reversal?
    var showKeys = false
    var showNew = false
    var composing: MailDraft?
    var posting: UUID?
    var checking: UUID?
    var focusCompose = 0
    var focusSearch = 0
    func startSearch() {
        navigate(Route(page: .search))
        focusSearch += 1
    }
    var syncing: Set<Source> = []
    var issues: [Source: String] = [:]
    var retries: [Source: SyncRetry] = [:]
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
    var sending: Set<String> = []
    var jobs: [String: Task<Void, Never>] = [:]
    var clock = Date()
    let photos = Portraits()
    let writer: InboxWriter
    let store: Persistence
    var writable = true
    @ObservationIgnored private var saveJob: Task<Void, Never>?
    @ObservationIgnored private var noticeJob: Task<Void, Never>?

    init() {
        let folder = LocalPaths.support
        store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
        writer = InboxWriter(url: store.url)
        do { db = try writer.load() } catch {
            db = Inbox()
            writable = false
            self.error =
                "Couldn’t load the inbox. Your data has been preserved and saving is paused.\n\(error.localizedDescription)"
        }
        db.normalizeReportRouting()
        if writable && db.preferences.automaticBackups != false
            && FileManager.default.fileExists(atPath: store.url.path)
        {
            scheduleSave()
        }
        db.wakeDue(.now)
        photos.configureLocal(db.preferences.useMacPhotos == true)
        if let email = db.mailbox?.email, !paused(.gmail), let credential = try? Vault.get(.gmail) {
            photos.refresh(account: email, credential: credential)
        }
    }

    func scheduleSave() {
        saveJob?.cancel()
        saveJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard let self, self.writable else { return }
                self.writer.enqueue(self.db, backup: self.db.preferences.automaticBackups != false) {
                    [weak self] problem in
                    self?.error = "Couldn’t save or back up the inbox. " + problem
                }
            } catch {}
        }
    }
    func save() {
        guard writable else { return }
        saveJob?.cancel()
        do { try writer.save(db) } catch { self.error = "Couldn’t save changes. \(error.localizedDescription)" }
    }
    var canRestore: Bool {
        writable && syncing.isEmpty && jobs.isEmpty && sending.isEmpty && posting == nil && checking == nil
            && composing == nil
    }
    func restore(_ file: URL) throws {
        guard canRestore else { throw Problem("Finish editing, syncing and sending before restoring.") }
        saveJob?.cancel()
        let recovered = try writer.restore(file, current: db)
        decisions.reset()
        cachedIndex = nil
        results = []
        resultsFor = nil
        readBoundary = nil
        db = recovered
        issues = [:]
        retries = [:]
        route = Route()
        selection = nil
        backStack = []
        forwardStack = []
        reversal = nil
        notify("Inbox restored. Check Connections before resuming sync.")
    }
    func stop() {
        decisions.cancel()
        for job in jobs.values { job.cancel() }
        save()
    }
    var item: Item? { db.items.first { $0.id == route.thread } }
    var activeID: String? {
        if let thread = route.thread { return thread }
        let list = rows
        return list.first(where: { $0.id == selection })?.id ?? list.first?.id
    }
    var active: Item? {
        let id = activeID
        return db.items.first { $0.id == id }
    }

    var visibleItems: [Item] {
        let index = conversations
        return db.items.filter { (db.preferences.showSample || !$0.sample) && index.parent[$0.id] == nil }
    }
    // Joining mail requires hashing Message-IDs. A draft edit leaves transport
    // revisions unchanged. Confirmation always rebuilds from the live inbox.
    @ObservationIgnored private var cachedIndex:
        (members: [Identity], revisions: [String: String], value: ConversationIndex)?
    var conversations: ConversationIndex {
        let members = db.team
        if members.isEmpty { return ConversationIndex(items: [], team: []) }
        let revisions = Dictionary(
            uniqueKeysWithValues: db.items.compactMap { item -> (String, String)? in
                guard !item.sample, item.usesTimeline else { return nil }
                return (item.id, (item.mailAccount ?? "") + "/" + item.revision)
            })
        if let cachedIndex, cachedIndex.members == members, cachedIndex.revisions == revisions {
            return cachedIndex.value
        }
        let value = ConversationIndex(items: db.items, team: members)
        cachedIndex = (members, revisions, value)
        return value
    }
    var rows: [Item] {
        if route.page == .search, route.thread != nil, !route.query.trimmed.isEmpty {
            let ids = Dictionary(uniqueKeysWithValues: db.items.map { ($0.id, $0) })
            return results.prefix(searchLimit).compactMap { ids[$0.id] }
        }
        if let key = searchRequest {
            return resultsFor == key ? Array(results.prefix(searchLimit)) : []
        }
        let index = conversations
        var items = db.filtered(
            bucket: route.needsOnly ? .needs : route.page.bucket,
            filters: route.filters,
            newest: newest || route.page != .inbox
        ).filter { index.parent[$0.id] == nil }
        if !index.discussions.isEmpty {
            items.sort {
                if !newest && route.page == .inbox && $0.priority != $1.priority {
                    return $0.priority > $1.priority
                }
                return (index.latest(in: $0)?.date ?? $0.date) > (index.latest(in: $1)?.date ?? $1.date)
            }
        }
        switch route.page {
        case .inbox:
            return items.filter(\.inInbox)
        case .workspace:
            return items.filter { $0.hasConversationDraft || $0.saved || !$0.draft.isEmpty || $0.document != nil }
        case .followUps:
            return items.filter { item in
                item.followUps.contains { ($0.section == .history) == route.history }
            }
        case .people: return []
        default: return items
        }
    }
    // The main window can still be showing a sample when Settings hides or resets it.
    func clearSampleNavigation() {
        let ids = Set(db.items.lazy.filter(\.sample).map(\.id))
        if let thread = route.thread, ids.contains(thread) { route.thread = nil }
        if let selection, ids.contains(selection) { self.selection = nil }
        backStack.removeAll { $0.thread.map(ids.contains) == true }
        forwardStack.removeAll { $0.thread.map(ids.contains) == true }
        if backStack.last == route { backStack.removeLast() }
        if reversal?.item.sample == true {
            reversal = nil
            message = nil
        }
    }

    func navigate(_ next: Route) {
        guard route != next else { return }
        backStack.append(route)
        if backStack.count > 60 { backStack.removeFirst() }
        forwardStack = []
        route = next
        selection = nil
    }
    func back() {
        if let last = backStack.popLast() {
            forwardStack.append(route)
            selection = route.thread
            route = last
            if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        } else {
            route = Route()
            selection = nil
        }
    }
    func forward() {
        if let next = forwardStack.popLast() {
            backStack.append(route)
            route = next
            selection = nil
        }
    }
    func edit(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = db.items.firstIndex(where: { $0.id == id }) else { return }
        change(&db.items[i])
    }
    var readBoundary: (thread: String, post: String)?
    func open(_ id: String) {
        guard let root = db.items.first(where: { $0.id == id }) else { return }
        let timeline =
            root.usesTimeline
            ? Conversation(item: root, linked: conversations.discussions[id] ?? [], team: db.team).posts : root.posts
        readBoundary = root.firstUnread(in: timeline).map { (id, $0) }
        edit(id) {
            $0.unread = false
            $0.lastReadPostID = timeline.last?.id
        }
        if route.thread != nil {
            route.thread = id
        } else {
            var next = route
            next.thread = id
            navigate(next)
        }
    }
    func step(_ delta: Int) {
        let list = rows
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == (route.thread ?? selection) } ?? (delta > 0 ? -1 : list.count)
        let id = list[min(max(index + delta, 0), list.count - 1)].id
        if route.thread != nil { open(id) } else { selection = id }
    }
    func notify(_ text: String, undo: Reversal? = nil) {
        noticeJob?.cancel()
        reversal = undo
        message = text
        noticeJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
                self?.message = nil
            } catch {}
        }
    }
    func move(_ item: Item, to bucket: Bucket, until: Date? = nil, rule: Rule? = nil) {
        decisions.cancel(id: item.id)
        let undo = Reversal(item: item, route: route, rule: rule?.id)
        let list = rows
        let pos = list.firstIndex { $0.id == item.id } ?? 0
        if let rule { db.rules.append(rule) }
        edit(item.id) {
            $0.bucket = bucket
            $0.wake = until
            if bucket != .needs && bucket != .seeing { $0.unread = false }
            if bucket == .needs { $0.priority = 3 }
            if bucket == .seeing { $0.priority = 1 }
            $0.reason = until.map { "Snoozed until " + $0.formatted() } ?? Triage.moved
        }
        if route.thread == item.id { back() }
        let remaining = rows
        selection = remaining.isEmpty ? nil : remaining[min(pos, remaining.count - 1)].id
        notify(until.map { "Snoozed until " + $0.formatted() } ?? "Moved to \(bucket.label)", undo: undo)
    }
    func undo() {
        guard let previous = reversal else { return }
        guard db.items.first(where: { $0.id == previous.item.id })?.revision == previous.item.revision else {
            notify("This conversation changed. Review the latest message.")
            return
        }
        if let id = previous.rule { db.rules.removeAll { $0.id == id } }
        edit(previous.item.id) {
            $0.priority = previous.item.priority
            $0.bucket = previous.item.bucket
            $0.reason = previous.item.reason
            $0.wake = previous.item.wake
            $0.unread = previous.item.unread
        }
        route = previous.route
        selection = previous.item.id
        reversal = nil
        message = nil
    }
    func tomorrow() -> Date {
        let date = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date)!
    }
    func write(_ text: String, for id: String) {
        edit(id) {
            $0.draft = text
            $0.draftedBy = nil
        }
    }
    func export(_ item: Item, content: String? = nil) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(item.title.replacingOccurrences(of: "/", with: "-").prefix(80)) + ".md"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try (content ?? item.markdown).write(to: url, atomically: true, encoding: .utf8)
                notify("Markdown saved")
            } catch { self.error = error.localizedDescription }
        }
    }
    var reportIssue = false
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
    func merge(_ items: [Item], automate: Bool = true) {
        let changed = db.merge(items)
        guard !changed.isEmpty else { return }
        let index = ConversationIndex(items: db.items, team: db.team)
        for id in changed {
            guard let parent = index.parent[id], let latest = items.first(where: { $0.id == id })?.posts.last,
                !latest.mine
            else { continue }
            edit(parent) {
                $0.unread = true
                if ![.hidden, .later].contains($0.bucket) {
                    $0.bucket = .needs
                    $0.reason = "Team reply"
                }
            }
        }
        guard automate else { return }
        classify(Set(changed.filter { index.parent[$0] == nil }))
        guard db.preferences.autoDraft else { return }
        for item in db.items.filter({
            index.parent[$0.id] == nil && changed.contains($0.id) && $0.bucket == .needs && $0.draft.isEmpty
                && db.replyDraft(for: $0) == nil
        }).prefix(3) {
            ask(item, instruction: "Draft a concise reply.", purpose: .draft)
        }
    }
    func classify(_ ids: Set<String>) {
        guard !ids.isEmpty, db.preferences.triageSources?.isEmpty == false else { return }
        for item in db.items where ids.contains(item.id) {
            guard let input = db.candidate(item) else { continue }
            decisions.submit(
                input, current: { [weak self] in self?.db.isCurrent(input) == true },
                deliver: { [weak self] result in self?.db.apply(result, for: input) })
        }
    }

    func send(_ item: Item) {
        guard !item.source.agent, !sending.contains(item.id), !item.draft.trimmed.isEmpty else { return }
        guard let current = db.items.first(where: { $0.id == item.id }),
            current.canSend(reviewed: item)
        else {
            error = "This thread changed. Review the current draft before sending."
            return
        }
        if item.source == .gmail && !item.sample {
            compose(reply: item)
            return
        }
        sending.insert(item.id)
        Task {
            defer { sending.remove(item.id) }
            do {
                if !item.sample {
                    guard db.accounts.contains(item.source) else { throw Problem("Account disconnected.") }
                    let token = try await Vault.get(item.source).access()
                    try await Service(token: token).reply(to: item, text: item.draft)
                }
                edit(item.id) {
                    $0.posts.append(Post("You", item.draft, mine: true))
                    $0.draft = ""
                    $0.draftedBy = nil
                    $0.bucket = .active
                    $0.reason = "You replied last"
                    $0.wake = nil
                }
                save()
                notify(item.sample ? "Sample reply saved locally" : "Sent via \(item.source.rawValue)")
            } catch {
                self.error =
                    "Delivery unconfirmed. Check \(item.source.rawValue) before retrying.\n\(error.localizedDescription)"
            }
        }
    }
    func chat(_ source: Source, text: String) {
        var item = Item(
            id: UUID().uuidString, source: source, sender: source.rawValue, title: String(text.prefix(65)),
            posts: [], destination: .agent)
        item.unread = false
        db.items.append(item)
        navigate(Route(thread: item.id))
        ask(item, instruction: text, purpose: .chat)
    }
    func ask(_ item: Item, instruction: String, purpose: Agent.Purpose) {
        guard jobs[item.id] == nil, !instruction.trimmed.isEmpty else { return }
        let prefs = db.preferences
        let source = purpose == .chat && Source.agents.contains(item.source) ? item.source : prefs.agent
        let path = prefs.paths[source.rawValue] ?? ""
        var examples: [String] = []
        if purpose == .draft && prefs.learnVoice && !item.sample && !item.source.agent {
            examples = db.items.filter {
                $0.source == item.source && !$0.sample && $0.correspondent == item.correspondent
            }
            .flatMap(\.posts).filter(\.mine).sorted { $0.date > $1.date }.prefix(3).map { String($0.text.prefix(500)) }
        }
        let prompt = Agent.prompt(
            item: item, instruction: instruction, purpose: purpose, voice: prefs.voice, examples: examples)
        if purpose == .chat {
            edit(item.id) {
                $0.recordAgentTurn(Post("You", instruction, mine: true), purpose: purpose, reading: true)
            }
        }
        jobs[item.id] = Task {
            defer { jobs[item.id] = nil }
            do {
                let result = try await Agent.run(source, path: path, prompt: prompt)
                try Task.checkCancellation()
                let reading = route.thread == item.id
                edit(item.id) {
                    let response = Post(source.rawValue, result)
                    if purpose == .document && $0.document == nil && $0.revision == item.revision {
                        $0.document = result
                    } else if purpose == .draft && $0.draft == item.draft && $0.revision == item.revision {
                        $0.draft = result
                        $0.draftedBy = source.rawValue
                    } else {
                        $0.recordAgentTurn(response, purpose: purpose, reading: reading)
                    }
                }
                if !reading { notify("\(source.rawValue) finished · \(item.title)") }
            } catch {
                if purpose == .chat {
                    edit(item.id) {
                        $0.bucket = .needs
                        $0.reason = "No answer yet"
                    }
                }
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
