import AppKit
import DaybreakCore
import SwiftUI

@MainActor @Observable final class Model {
    var db: Inbox {
        didSet {
            dbGeneration &+= 1
            cachedList = nil
            cachedOverview = nil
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
            guard key == searchRequest else { return }
            let hits = try await finder.find(
                key.query, in: db, generation: key.generation, filters: key.filters, index: conversations,
                limit: key.limit + 1)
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
    var syncing: Set<Source> = []
    var issues: [Source: String] = [:]
    var retries: [Source: SyncRetry] = [:]
    var sending: Set<String> = []
    var jobs: [String: Task<Void, Never>] = [:]
    var clock = Date()
    let photos: Portraits
    let writer: InboxWriter
    let store: Persistence
    var writable = true
    @ObservationIgnored private var saveJob: Task<Void, Never>?
    @ObservationIgnored private var noticeJob: Task<Void, Never>?

    var reportIssue = false
    var readBoundary: (thread: String, post: String)?

    @ObservationIgnored private var positions: [String: Int] = [:]
    @ObservationIgnored private var cachedIndex: (generation: Int, value: ConversationIndex)?
    @ObservationIgnored private var cachedOverview: (generation: Int, value: InboxOverview)?
    @ObservationIgnored private var cachedList: (generation: Int, key: ListRequest, items: [Item])?

    init(folder: URL = LocalPaths.support) {
        photos = Portraits(folder: folder)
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
        positions = [:]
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

    // Offsets survive typing and read flags. Check the ID before using an offset,
    // since a disconnect, restore or account change can reorder the inbox.
    private func position(_ id: String) -> Int? {
        if let i = positions[id], db.items.indices.contains(i), db.items[i].id == id { return i }
        positions = db.itemPositions
        return positions[id]
    }

    func lookup(_ id: String) -> Item? {
        guard let i = position(id) else { return nil }
        return db.items[i]
    }

    func edit(_ id: String, _ change: (inout Item) -> Void) {
        guard let i = position(id) else { return }
        change(&db.items[i])
    }

    var item: Item? { route.thread.flatMap(lookup) }
    var activeID: String? { route.thread ?? active?.id }
    var active: Item? {
        if let thread = route.thread { return lookup(thread) }
        let list = rows
        guard let selection else { return list.first }
        return list.first { $0.id == selection } ?? list.first
    }

    var conversations: ConversationIndex {
        if let cachedIndex, cachedIndex.generation == dbGeneration { return cachedIndex.value }
        let index = ConversationIndex(items: db.items, team: db.team, reusing: cachedIndex?.value)
        cachedIndex = (dbGeneration, index)
        return index
    }

    var overview: InboxOverview {
        if let cachedOverview, cachedOverview.generation == dbGeneration { return cachedOverview.value }
        let value = InboxOverview(inbox: db, index: conversations)
        cachedOverview = (dbGeneration, value)
        return value
    }

    var rows: [Item] {
        if route.page == .search, route.thread != nil, !route.query.trimmed.isEmpty {
            return results.prefix(searchLimit).compactMap { lookup($0.id) }
        }
        if let key = searchRequest {
            return resultsFor == key ? Array(results.prefix(searchLimit)) : []
        }
        if route.page == .people { return [] }
        let key = ListRequest(route, newest: newest)
        if let cachedList, cachedList.generation == dbGeneration, cachedList.key == key { return cachedList.items }
        let items = db.filtered(
            bucket: key.needsOnly ? .needs : key.page.bucket, filters: key.filters,
            newest: key.newest, index: conversations, including: key.includes)
        cachedList = (dbGeneration, key, items)
        return items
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
}
