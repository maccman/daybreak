import AppKit
import DaybreakCore
import DaybreakMetal
import SwiftUI

@MainActor @Observable final class Model {
    var db: Inbox {
        didSet {
            dbGeneration &+= 1
            cachedMatches.removeAll()
            cachedList = nil
            cachedOverview = nil
            invalidateGmailSearch()
            messageHooks.checkAccess(in: self)
            scheduleSave()
            scheduleIndex()
        }
    }
    private(set) var dbGeneration = 0
    let finder = InboxSearch()
    let searchFile: ModelFile
    var semantic: SemanticSearch?
    var searchInstalled = false
    var searchDownload: Double?
    var searchFailure: String?
    var searchRemovalFailure: String?
    var removingSearch = false
    @ObservationIgnored var searchTransfer: Task<Void, Never>?
    @ObservationIgnored var indexJob: Task<Void, Never>?
    var searchRevision = 0
    var searchReady = false
    var indexing: (done: Int, total: Int)?
    var related: [String: RelatedMessage] = [:] {
        didSet { cachedMatches.removeAll() }
    }
    var gmailSearch: GmailSearch? {
        didSet { oldValue?.cancel() }
    }
    var quickLookup: Lookup? {
        didSet { if quickLookup != nil { gmailSearch?.cancelOpening() } }
    }
    var recentIDs: [String] = []
    var toggleSidebar = 0
    var searchLimit = 100
    struct SearchRequest: Equatable {
        var query: String
        var filters: InboxFilters
        var generation: Int
        var limit: Int
    }
    var searchRequest: SearchRequest? {
        guard route.page == .search, !route.query.trimmed.isEmpty else { return nil }
        return SearchRequest(query: route.query, filters: route.filters, generation: dbGeneration, limit: searchLimit)
    }
    private var resultsFor: SearchRequest?
    private var results: [Item] = []
    var searching: Bool { searchRequest != nil && searchRequest != resultsFor }
    var hasMore: Bool { !searching && searchRequest != nil && results.count > searchLimit }
    func runSearch() async {
        guard let key = searchRequest else {
            results = []
            related = [:]
            resultsFor = nil
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(35))
            guard key == searchRequest else { return }
            let hits = try await localSearch(key.query, filters: key.filters, limit: key.limit + 1)
            if !Task.isCancelled && key == searchRequest {
                results = hits.items
                related = hits.related
                resultsFor = key
            }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    // Resolve only visible search rows, and share the same targets with the open reader.
    @ObservationIgnored private var cachedMatches: [String: [MessageMatch]] = [:]
    var selectedMatch: MessageMatch.ID?
    var searchPhrase: SearchPhrase? {
        route.page == .search ? SearchPhrase(route.query) : nil
    }

    func matches(in item: Item) -> [MessageMatch] {
        guard let phrase = searchPhrase else { return [] }
        let passage = related[item.id]
        if let cached = cachedMatches[item.id] { return cached }
        // A sender lookup targets the actual envelope, even when later mail quotes the address.
        guard item.matchingSender(route.query) == nil else { return [] }
        let conversation = Conversation(item: item, linked: conversations.discussions[item.id] ?? [], team: db.team)
        let hits = conversation.matches(phrase, related: passage)
        cachedMatches[item.id] = hits
        return hits
    }

    var readerSearch: ReaderSearch? {
        guard let phrase = searchPhrase, let item else { return nil }
        let hits = matches(in: item)
        guard !hits.isEmpty else { return nil }
        let index = hits.firstIndex { $0.id == selectedMatch } ?? 0
        return ReaderSearch(thread: item.id, phrase: phrase, matches: hits, index: index)
    }

    var openingUnread: UnreadRange?
    var route = Route() {
        didSet {
            if oldValue.page != route.page || oldValue.query != route.query || oldValue.filters != route.filters {
                gmailSearch = nil
                related = [:]
                selectedMatch = nil
            }
            if oldValue.thread != route.thread {
                selectedMatch = nil
                gmailSearch?.cancelOpening()
                recipientReview = nil
            }
            // Back and Forward restore routes without calling open again.
            if let openingUnread, openingUnread.thread != route.thread { self.openingUnread = nil }
        }
    }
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
    let summaries: SummaryQueue
    let deviceModel: DeviceModel
    let decisions: DecisionQueue
    var message: String?
    var error: String?
    // Only the current notice offers a button. Keyboard undo survives notices and their timers.
    var reversal: Reversal?
    var undoHistory: [Reversal] = []
    var showKeys = false
    var showSamples = false
    var customSnooze: Item?
    var newAgent: Source?
    var composing: MailDraft? {
        didSet {
            if composing != nil {
                gmailSearch?.cancelOpening()
                previewSendID = nil
                recipientReview = nil
            }
        }
    }
    var previewSendID: UUID?
    var firstMessage: OutgoingMessage? {
        guard let id = previewSendID, let outgoing = pendingSend?.outgoing ?? delivering,
            outgoing.message.id == id, outgoing.message.thread == nil, outgoing.message.intent == nil
        else { return nil }
        return outgoing
    }
    var newMessage: MailDraft? {
        guard let composing, composing.thread == nil else { return nil }
        return composing
    }
    var draftRow: MailDraft? {
        if let newMessage { return db.drafts.first { $0.id == newMessage.id } ?? newMessage }
        return visibleDrafts.first { $0.thread == nil && $0.intent == nil && $0.attempted == nil && $0.id != posting }
    }
    func leaveNewMessage() {
        previewSendID = nil
        if newMessage != nil { composing = nil }
    }
    var pendingSend: PendingSend?
    var delivering: OutgoingMessage?
    var posting: UUID? { pendingSend?.message.id ?? delivering?.message.id }
    var checking: UUID?
    struct RecipientReview: Identifiable {
        let id: Audience
    }
    var recipientReview: RecipientReview?
    struct ComposeFocus: Equatable {
        let thread: String
        let audience: Audience?
        var reviewRecipients = false
    }
    var focusCompose: ComposeFocus?

    func focusComposer(for item: Item, team: Bool, reviewRecipients: Bool = false) {
        var audience: Audience?
        if item.usesTimeline {
            let conversation = Conversation(item: item, linked: conversations.discussions[item.id] ?? [], team: db.team)
            if reviewRecipients {
                guard let latest = conversation.latestReply, outgoing(in: item)?.message.intent?.audience != latest
                else { return }
                audience = latest
            } else if team {
                guard !conversation.members.isEmpty else { return }
                audience = .team
            } else {
                audience = conversation.replyAudience ?? (conversation.internalOnly ? .team : nil)
                guard audience != nil else { return }
            }
        } else if team {
            return
        }
        if route.thread == nil { open(item.id) }
        focusCompose = ComposeFocus(thread: item.id, audience: audience, reviewRecipients: reviewRecipients)
    }
    var focusSearch = 0
    var restoringGmail = false
    var appActive = false
    var lastIdleCheck: [Connection: Date] = [:]
    @ObservationIgnored var syncTokens: [Connection: SyncToken] = [:]
    var keychainRequired: Set<Connection> = [] {
        didSet { invalidateGmailSearch() }
    }
    var syncing: Set<Connection> = []
    var issues: [Connection: String] = [:]
    var retries: [Connection: SyncRetry] = [:]
    var sending: Set<String> = []
    var jobs: [String: Task<Void, Never>] = [:]
    var clock = Date()
    let access: AccountAccess
    let attachments: AttachmentStore
    let photos: Portraits
    let writer: InboxWriter
    let store: Persistence
    @ObservationIgnored var mcpBridge: MCPBridge?
    @ObservationIgnored var mcpFeed = MCPFeed()
    let messageHooks = MessageHooks()
    var writable = true
    @ObservationIgnored private var saveJob: Task<Void, Never>?
    @ObservationIgnored private var noticeJob: Task<Void, Never>?

    var reportIssue = false

    @ObservationIgnored private var positions: [String: Int] = [:]
    @ObservationIgnored private var positionsGeneration: Int?
    @ObservationIgnored private var cachedIndex: (generation: Int, value: ConversationIndex)?
    @ObservationIgnored private var cachedOverview: (generation: Int, clock: Date, value: InboxOverview)?
    @ObservationIgnored private var cachedList: (generation: Int, key: ListRequest, list: PriorityList)?

    init(
        folder: URL = LocalPaths.support,
        contactPermission: ContactPhotoPermission? = ContactPhotoPermission.production(),
        summaries: SummaryQueue = SummaryQueue(), access: AccountAccess = AccountAccess(),
        semantic: SemanticSearch? = nil, decisions: DecisionQueue? = nil
    ) {
        searchFile = .search(in: folder)
        self.summaries = summaries
        self.access = access
        attachments = AttachmentStore(access: access)
        let classifier = DeviceClassifier(folder: folder)
        deviceModel = DeviceModel(classifier: classifier)
        self.decisions =
            decisions
            ?? DecisionQueue(
                onDevice: { try await classifier.classify($0) }, credential: Vault.decisionCredential)
        photos = Portraits(folder: folder, permission: contactPermission)
        store = Persistence(url: folder.appendingPathComponent("inbox-v2.sqlite"))
        writer = InboxWriter(url: store.url)
        do { db = try writer.load() } catch {
            db = Inbox()
            writable = false
            self.error =
                "Couldn’t load the inbox. Your data has been preserved and saving is paused.\n\(error.localizedDescription)"
        }
        db.normalizeReportRouting()
        db.protectExistingReplyDrafts()
        db.wakeDue(.now)
        photos.updateLocalAccess(enabled: useMacPhotos)
        restoringGmail = !db.activeMailboxes.isEmpty
        updateBrandAccess()
        searchInstalled = searchFile.installed
        if let semantic {
            self.semantic = semantic
        } else if db.preferences.semanticSearch == true {
            setSemanticSearch(searchInstalled)
        }
    }

    func updateBrandAccess() {
        let blocked = db.mailboxes.contains { paused($0.id) || keychainRequired.contains($0.id) }
        photos.useBrandLogos = !db.mailboxes.isEmpty && !restoringGmail && !blocked
    }

    var useMacPhotos: Bool {
        photos.supportsAppleContacts && db.preferences.useMacPhotos != false && !db.connections.isEmpty
    }

    func refreshContactPhotos() async {
        photos.updateLocalAccess(enabled: useMacPhotos)
        if appActive { await photos.requestLocalPhotos() }
    }

    func scheduleSave() {
        saveJob?.cancel()
        saveJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard let self, self.writable else { return }
                self.writer.enqueue(self.db) {
                    [weak self] problem in
                    self?.error = "Couldn’t save the inbox. " + problem
                }
            } catch {}
        }
    }
    func save() {
        guard writable else { return }
        saveJob?.cancel()
        do { try writer.save(db) } catch { self.error = "Couldn’t save changes. \(error.localizedDescription)" }
    }
    func stop() {
        syncTokens.removeAll()
        gmailSearch = nil
        messageHooks.stop()
        mcpBridge = nil
        mcpFeed = MCPFeed()
        cancelPendingSend()
        summaries.clear()
        attachments.clear()
        decisions.cancel()
        deviceModel.cancel()
        searchTransfer?.cancel()
        indexJob?.cancel()
        for job in jobs.values { job.cancel() }
        save()
    }

    // Offsets survive typing and read flags. Check the ID before using an offset,
    // since a disconnect, sample reset or account change can reorder the inbox.
    private func position(_ id: String) -> Int? {
        if let i = positions[id], db.items.indices.contains(i), db.items[i].id == id { return i }
        // Remote previews are expected misses. Rebuild at most once per generation.
        if positionsGeneration == dbGeneration { return nil }
        positions = db.itemPositions
        positionsGeneration = dbGeneration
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

    @ObservationIgnored private var cachedFocus: (generation: Int, value: InboxFocus)?
    var inboxFocus: InboxFocus {
        if let cachedFocus, cachedFocus.generation == dbGeneration { return cachedFocus.value }
        let value = InboxFocus(db)
        cachedFocus = (dbGeneration, value)
        return value
    }

    var overview: InboxOverview {
        if let cachedOverview, cachedOverview.generation == dbGeneration, cachedOverview.clock == clock {
            return cachedOverview.value
        }
        let value = InboxOverview(inbox: db, index: conversations, now: clock)
        cachedOverview = (dbGeneration, clock, value)
        return value
    }

    /// Give the first screen a clear end without changing routing, search or read state.
    private let priorityPageSize = 12
    var priorityRemainder: Int {
        guard inboxScope == .priority, !route.expandedPriority, route.filters == .init() else { return 0 }
        return max(0, listing.rows.count - priorityPageSize)
    }

    // The detail list can include multiple assigned requests per thread.
    // Keep the sidebar and keyboard order identical, with one stop per thread.
    var followUpEntries: [FollowUp] {
        let query = route.followUpQuery.trimmed
        let entries = overview.followUps.filter { entry in
            guard (entry.section == .history) == route.history,
                let item = lookup(entry.itemID), route.filters.matches(item)
            else { return false }
            guard !query.isEmpty else { return true }
            return [entry.title, entry.detail, entry.person, item.title, item.sender, entry.request?.ask.owner ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        if route.history { return entries }
        return entries.filter { $0.section == .yourTurn } + entries.filter { $0.section == .waiting }
    }

    var priorityNotices: [String: [Item]] {
        guard inboxScope == .priority else { return [:] }
        return listing.related
    }

    var rows: [Item] {
        if let key = searchRequest {
            let local: [Item]
            if resultsFor == key {
                local = Array(results.prefix(searchLimit))
            } else if route.thread != nil, resultsFor?.query == key.query, resultsFor?.filters == key.filters {
                // Opening a result marks it read. Keep the list in place during that refresh.
                local = results.prefix(searchLimit).compactMap { visibleItem($0.id) }
            } else {
                local = []
            }
            guard let gmailSearch else { return local }
            let gmail = gmailSearch.rows(in: self)
            let seen = Set(gmail.map(\.id))
            return gmail + local.filter { !seen.contains($0.id) }
        }
        if route.page == .people { return [] }
        if route.page == .followUps {
            var seen = Set<String>()
            return followUpEntries.compactMap { seen.insert($0.itemID).inserted ? lookup($0.itemID) : nil }
        }
        let result = listing
        guard inboxScope == .priority else { return result.rows }
        let limit = route.expandedPriority || route.filters != .init() ? result.rows.count : priorityPageSize
        return result.visible(limit: limit, expanded: route.expandedNotices)
    }

    private var listing: PriorityList {
        let key = ListRequest(route, newest: newest, scope: inboxScope, now: clock)
        if let cachedList, cachedList.generation == dbGeneration, cachedList.key == key {
            return cachedList.list
        }
        let items = db.filtered(
            bucket: key.page.bucket, filters: key.filters,
            newest: key.newest, index: conversations, priorityAt: key.scope == .priority ? clock : nil,
            including: { key.includes($0) })
        let list = PriorityList(items, groupNotices: key.scope == .priority && !key.newest)
        cachedList = (dbGeneration, key, list)
        return list
    }

    func notify(_ text: String, undo: Reversal? = nil) {
        noticeJob?.cancel()
        if let undo, undoHistory.last?.id != undo.id {
            undoHistory.append(undo)
            if undoHistory.count > 30 { undoHistory.removeFirst() }
        }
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
