import AppKit
import Synchronization
import Testing

@testable import Daybreak
@testable import DaybreakCore

private let address = "a+project@example.org"
private let personal = Mailbox(email: "home@example.org", cursor: "11")
private let office = Mailbox(email: "work@example.org", cursor: "22")

private final class SearchFixture: Sendable {
    let requests = Mutex<[URLRequest]>([])
    let offline = Mutex<Set<String>>([])
    let hold = Mutex<String?>(nil)
    let waiting = Mutex<CheckedContinuation<Void, Never>?>(nil)

    var access: AccountAccess {
        AccountAccess(
            read: { id, interactive in
                #expect(!interactive)
                let mailbox = try #require([personal, office].first { $0.id == id })
                return Credential(token: mailbox.email)
            },
            remove: { _ in },
            transport: Transport { [self] request in
                let url = try #require(request.url)
                let owner = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))
                #expect(url.host == "gmail.googleapis.com" && request.httpMethod == "GET" && request.httpBody == nil)
                requests.withLock { $0.append(request) }
                let id = url.lastPathComponent
                if hold.withLock({ $0 == id }) {
                    // Intentionally ignore cancellation, as a late network response can.
                    await withCheckedContinuation { continuation in waiting.withLock { $0 = continuation } }
                }
                if offline.withLock({ $0.contains(owner) }) { throw URLError(.notConnectedToInternet) }
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                switch id {
                case "profile":
                    return Data(#"{"emailAddress":"\#(owner)","historyId":"99"}"#.utf8)
                case "threads":
                    #expect(!query.contains { $0.name == "labelIds" })
                    #expect(query.contains(URLQueryItem(name: "maxResults", value: "8")))
                    if query.contains(URLQueryItem(name: "pageToken", value: "next+page")) {
                        return Data(#"{"threads":[{"id":"same"},{"id":"another"}]}"#.utf8)
                    }
                    return Data(
                        #"{"threads":[{"id":"same"},{"id":"same"},{"id":"cached"}],"nextPageToken":"next+page"}"#.utf8)
                case "same", "another", "cached":
                    if !query.isEmpty {
                        #expect(query.contains(URLQueryItem(name: "format", value: "metadata")))
                        #expect(
                            query.filter { $0.name == "metadataHeaders" }.compactMap(\.value) == [
                                "From", "To", "Subject",
                            ])
                    }
                    return Self.thread(id, for: owner, preview: !query.isEmpty)
                default:
                    Issue.record("Unexpected endpoint: \(id)")
                    throw URLError(.badURL)
                }
            })
    }

    static func thread(_ id: String, for owner: String, preview: Bool = false) -> Data {
        let body = preview ? "" : #","snippet":"Full text for \#(owner)""#
        return Data(
            """
            {"id":"\(id)","messages":[
              {"id":"early","internalDate":"1440000000000","labelIds":["INBOX","UNREAD","STARRED"]\(body),
               "payload":{"headers":[{"name":"From","value":"Anna <\(address)>"},{"name":"Subject","value":"Plan"}]}},
              {"id":"late","internalDate":"1440010000000","labelIds":["INBOX","UNREAD"]\(body),
               "payload":{"headers":[{"name":"From","value":"Ben <ben@example.org>"},{"name":"Subject","value":"Re: Plan"}]}}
            ]}
            """.utf8)
    }

    func cached(_ box: Mailbox, id: String = "cached") throws -> Item {
        let json = try JSON(data: Self.thread(id, for: box.email))
        var item = try #require(Service.parseThread(json, id: id, account: box.email))
        item.notes = [Post("Me", "Private note")]
        item.draft = "Private draft"
        item.bucket = .closed
        return box.localItem(item)
    }

    func waitForRequest() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while waiting.withLock({ $0 == nil }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(waiting.withLock { $0 != nil })
    }

    func resume() {
        hold.withLock { $0 = nil }
        waiting.withLock {
            $0?.resume()
            $0 = nil
        }
    }
}

@MainActor private func withSearch(
    semantic: SemanticSearch? = nil, _ run: (Model, SearchFixture) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fixture = SearchFixture()
    let m = Model(folder: folder, access: fixture.access, semantic: semantic)
    defer {
        fixture.resume()
        m.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    m.db = Inbox()
    m.db.mailboxes = [personal, office]
    m.db.preferences.selectTriage(.api)
    m.db.preferences.triageSources = [.gmail]
    try await run(m, fixture)
}

@Test @MainActor func quickLookupOnlySendsAnExplicitGmailQueryToTheSelectedAccount() async throws {
    try await withSearch { m, fixture in
        let cached = try fixture.cached(office)
        m.db.items = [cached, try fixture.cached(personal)]
        m.filterMailbox(office.email)
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        for scope in LookupScope.allCases where scope != .all {
            lookup.scope = scope
            lookup.query = "compose"
            await lookup.search(in: m)
            #expect(m.gmailQuery(from: lookup) == nil)
        }
        lookup.scope = .all
        #expect(m.gmailQuery(from: lookup) != nil)
        lookup.query = "  "
        #expect(m.gmailQuery(from: lookup) == nil)
        lookup.query = "Private note"
        await lookup.search(in: m)
        #expect(m.indexJob == nil)
        #expect(lookup.rows(in: m, compact: false).compactMap(\.conversationID) == [cached.id])
        let stale = try #require(m.gmailQuery(from: lookup))
        lookup.query = address
        await lookup.search(in: m)
        m.searchGmail(stale, from: lookup)
        #expect(m.gmailSearch == nil && fixture.requests.withLock { $0.isEmpty })
        let query = try #require(m.gmailQuery(from: lookup))
        #expect(query.accounts == [office.id])
        m.searchGmail(query, from: lookup)
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        await m.runSearch()
        #expect(m.quickLookup == nil && m.route.query == address && m.route.filters.mailAccount == office.email)
        let requests = fixture.requests.withLock { $0 }
        #expect(requests.map { $0.url?.lastPathComponent } == ["profile", "threads", "same"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer " + office.email })
        let url = try #require(requests.first { $0.url?.lastPathComponent == "threads" }?.url)
        #expect(url.absoluteString.contains("a%2Bproject") && !url.absoluteString.contains("Private"))
        #expect(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
                == address)
        #expect(m.rows.map(\.id) == [office.threadID("same"), cached.id])
        #expect(m.lookup(cached.id) == cached)
        #expect(search.hasMore)
        search.load(in: m)
        await search.loading?.value
        #expect(
            !search.hasMore && m.rows.map(\.id) == [office.threadID("same"), cached.id, office.threadID("another")])
        #expect(m.db.items.count == 2 && m.db.mailboxes == [personal, office])
    }
}

@Test @MainActor func gmailSenderInEarlierMessageOpensOnlyOneHistoryThreadWithoutAutomation() async throws {
    try await withSearch { m, fixture in
        m.startSearch()
        m.route.query = address
        await m.runSearch()
        #expect(m.rows.isEmpty && fixture.requests.withLock { $0.isEmpty })
        m.searchGmail(try #require(m.gmailQuery()))
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        #expect(m.db.items.isEmpty && m.rows.count == 4)
        let id = office.threadID("same")
        let preview = try #require(m.rows.first { $0.id == id })
        #expect(preview.posts.allSatisfy { $0.text.isEmpty })
        #expect(preview.sender == "Ben" && preview.matchingSender(address)?.author == "Anna")
        #expect(m.rows.contains { $0.id == personal.threadID("same") })
        m.selection = id
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false,
                keyCode: 0))
        #expect(!m.handleInboxKey(key, editor: nil))
        m.open(id)
        await search.opening?.value
        await m.runSearch()
        let item = try #require(m.item)
        #expect(item.id == id && item.mailAccount == office.email && item.historyOnly == true)
        #expect(item.posts.first?.text == "Full text for " + office.email && item.posts.last?.author == "Ben")
        #expect(item.matchingSender(address)?.id == "early" && item.unread == false)
        #expect(m.rows.filter { $0.id == id }.count == 1)
        #expect(m.db.items.count == 1 && m.db.mailboxes == [personal, office] && m.db.synced.isEmpty)
        #expect(m.jobs.isEmpty && m.decisions.count == 0 && m.db.candidate(item) == nil)
        #expect(m.overview.priorityUnread == 0 && m.overview.unread == 0)
        let full = fixture.requests.withLock {
            $0.filter { $0.url?.lastPathComponent == "same" && $0.url?.query == nil }
        }
        #expect(full.count == 1 && full.first?.value(forHTTPHeaderField: "Authorization") == "Bearer " + office.email)
        m.back()
        #expect(m.gmailSearch === search && m.rows.count == 4)
        m.closeSearch()
        #expect(m.gmailSearch == nil && m.rows.isEmpty)
        m.chooseScope(.all)
        #expect(m.rows.isEmpty)
        m.save()
        #expect(try m.store.load().items == [item])
    }
}

@Test @MainActor func gmailSearchSurvivesOfflineAccountsAndPreservesTheExactQuery() async throws {
    try await withSearch { m, fixture in
        let local = try fixture.cached(office, id: "only-local")
        m.db.items = [local]
        m.startSearch()
        m.route.query = address
        await m.runSearch()
        fixture.offline.withLock { $0 = [office.email] }
        m.searchGmail(try #require(m.gmailQuery()))
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        #expect(search.failures[office.id]?.contains("Offline") == true && m.error == nil)
        #expect(m.rows.contains(local) && m.rows.contains { $0.mailAccount == personal.email })
        fixture.offline.withLock { $0 = [] }
        search.load(in: m, retry: true)
        await search.loading?.value
        #expect(search.failures.isEmpty && m.rows.count == 5)
        m.route.query = #"from:a+project@example.org "a & b" #5"#
        #expect(m.gmailSearch == nil)
        m.db.setPaused(true, for: personal.id)
        let query = try #require(m.gmailQuery())
        #expect(query.accounts == [office.id])
        m.searchGmail(query)
        await m.gmailSearch?.loading?.value
        let url = try #require(fixture.requests.withLock { $0.last { $0.url?.lastPathComponent == "threads" }?.url })
        #expect(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
                == m.route.query)
        #expect(m.rows.count == 2)
        m.route.filters.source = .claude
        #expect(m.gmailSearch == nil && m.gmailQuery() == nil)
        m.filterMailbox(personal.email)
        #expect(m.gmailQuery() == nil)
        m.filterMailbox(office.email)
        m.keychainRequired.insert(office.id)
        #expect(m.gmailQuery() == nil)
    }
}

@Test @MainActor func lateGmailResultsCannotReopenOrImportAfterScopeChanges() async throws {
    try await withSearch { m, fixture in
        m.startSearch()
        m.filterMailbox(personal.email)
        m.route.query = address
        fixture.hold.withLock { $0 = "threads" }
        m.searchGmail(try #require(m.gmailQuery()))
        let load = try #require(m.gmailSearch?.loading)
        try await fixture.waitForRequest()
        m.filterMailbox(office.email)
        fixture.resume()
        await load.value
        #expect(m.gmailSearch == nil && m.rows.isEmpty)
        #expect(fixture.requests.withLock { $0.count } == 2)
        m.searchGmail(try #require(m.gmailQuery()))
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        fixture.hold.withLock { $0 = "same" }
        m.open(office.threadID("same"))
        let opening = try #require(search.opening)
        try await fixture.waitForRequest()
        m.route.query = "something else"
        fixture.resume()
        await opening.value
        #expect(m.item == nil && m.db.items.isEmpty && m.gmailSearch == nil)
    }
}

@Test @MainActor func openingAGmailHitDefersToConcurrentSyncAndDisconnect() async throws {
    try await withSearch { m, fixture in
        m.filterMailbox(office.email)
        m.showMailboxPage(.search, query: address)
        m.searchGmail(try #require(m.gmailQuery()))
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        fixture.hold.withLock { $0 = "same" }
        let synced = try fixture.cached(office, id: "same")
        m.open(synced.id)
        let open = try #require(search.opening)
        try await fixture.waitForRequest()
        m.db.items.append(synced)
        fixture.resume()
        await open.value
        #expect(m.item?.notes == synced.notes && m.item?.draft == synced.draft && m.item?.bucket == .closed)
        #expect(m.db.items.count == 1 && m.item?.historyOnly == nil)
        fixture.hold.withLock { $0 = "cached" }
        m.open(office.threadID("cached"))
        let late = try #require(search.opening)
        try await fixture.waitForRequest()
        m.disconnect(office.id)
        fixture.resume()
        await late.value
        #expect(m.gmailSearch == nil && m.db.items.isEmpty && m.item == nil)
        #expect(m.db.mailboxes == [personal])
    }
}

@Test func gmailSearchVerifiesTheMailboxBeforeDisclosingTheQuery() async throws {
    let fixture = SearchFixture()
    let service = Service(token: personal.email, transport: fixture.access.transport)
    await #expect(throws: Problem.self) {
        try await service.searchGmail("private", mailbox: office, known: [])
    }
    #expect(fixture.requests.withLock { $0.map { $0.url?.lastPathComponent } } == ["profile"])
}

@Test @MainActor func localSenderMatchesKeepTheSearchReaderAndNeverContactGmail() async throws {
    try await withSearch { m, fixture in
        let thread = try fixture.cached(office)
        m.db.items = [thread, try fixture.cached(personal)]
        m.filterMailbox(office.email)
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.query = address
        await lookup.search(in: m)
        let rows = lookup.rows(in: m, compact: false)
        #expect(rows.map(\.title) == ["Anna"])
        m.performLookup(rows.first)
        #expect(m.item?.id == thread.id && m.route.filters.mailAccount == office.email)
        #expect(m.route.page == .search && m.route.query == address)
        #expect(m.quickLookup == nil && m.gmailSearch == nil && fixture.requests.withLock { $0.isEmpty })
    }
}

@Test @MainActor func gmailShortcutRequiresTheCurrentFieldAndNeverFallsThroughCommands() async throws {
    try await withSearch { m, fixture in
        let editor = NSTextView()
        editor.isFieldEditor = true
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: 0, windowNumber: 0, context: nil, characters: "F", charactersIgnoringModifiers: "F",
                isARepeat: false, keyCode: 3))
        m.filterMailbox(office.email)
        m.showMailboxPage(.search, query: "compose")
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.scope = .commands
        editor.string = "compose"
        lookup.query = editor.string
        #expect(!m.handleInboxKey(key, editor: editor))
        lookup.scope = .all
        lookup.query = address
        #expect(!m.handleInboxKey(key, editor: editor))
        #expect(m.gmailSearch == nil && fixture.requests.withLock { $0.isEmpty })
        editor.string = address
        #expect(m.handleInboxKey(key, editor: editor))
        await m.gmailSearch?.loading?.value
        #expect(m.quickLookup == nil && m.gmailSearch?.query.text == address)
        m.route.query = "from:" + address
        editor.string = m.route.query
        #expect(m.handleInboxKey(key, editor: editor))
        await m.gmailSearch?.loading?.value
        #expect(m.gmailSearch?.query.text == "from:" + address)
        #expect(fixture.requests.withLock { $0.filter { $0.url?.lastPathComponent == "threads" }.count } == 2)
    }
}

@Test @MainActor func gmailSearchResolvesBodyTargetsOnlyAfterOpeningThePreview() async throws {
    try await withSearch { m, fixture in
        m.filterMailbox(office.email)
        m.showMailboxPage(.search, query: "Full text")
        await m.runSearch()
        #expect(m.rows.isEmpty && fixture.requests.withLock { $0.isEmpty })
        m.searchGmail(try #require(m.gmailQuery()))
        let search = try #require(m.gmailSearch)
        await search.loading?.value
        let preview = try #require(m.rows.first)
        #expect(preview.posts.allSatisfy { $0.text.isEmpty })
        #expect(m.matches(in: preview).isEmpty && m.readerSearch == nil)
        m.open(preview.id)
        await search.opening?.value
        let targets = try #require(m.readerSearch)
        #expect(targets.matches.map(\.author) == ["Anna", "Ben"])
        let before = fixture.requests.withLock { $0.count }
        m.selectedMatch = targets.adjacent(1)
        #expect(m.readerSearch?.current.author == "Ben")
        #expect(fixture.requests.withLock { $0.count } == before && m.db.items.count == 1)
    }
}

private final class FixtureEncoder: SearchEncoder {
    let modelID = "fixture"
    let dimensions = 2
    func vector(for text: String) -> [Float]? {
        text.contains("refund") || text.contains("money back") ? [1, 0] : [0, 1]
    }
}

@Test @MainActor func semanticResultsOpenEarlierMailWithoutContactingGmailOrChangingScope() async throws {
    try await withSearch(semantic: SemanticSearch { FixtureEncoder() }) { m, fixture in
        var hit = try fixture.cached(office)
        hit.posts[0].text = "Your card was refunded."
        var other = try fixture.cached(personal)
        other.posts[0].text = "A full refund."
        var exact = try fixture.cached(office, id: "literal")
        exact.posts[0].text = "Get your money back."
        m.db.items = [hit, other, exact]
        // Keep the first search unindexed until the explicit indexing pass below.
        m.indexJob?.cancel()
        m.filterMailbox(office.email)
        m.showMailboxPage(.search, query: "money back")
        await m.runSearch()
        #expect(m.rows.map(\.id) == [exact.id])
        await m.indexMessages()
        await m.runSearch()
        #expect(m.rows.map(\.id) == [exact.id, hit.id])
        #expect(m.related.keys.sorted() == [hit.id])
        #expect(m.matches(in: hit).first?.excerpt == hit.posts[0].text)
        #expect(m.matches(in: exact).first?.excerpt == exact.posts[0].text)
        m.open(hit.id)
        #expect(m.readerSearch?.current.post == hit.posts[0])
        await m.runSearch()
        #expect(m.readerSearch?.current.post == hit.posts[0])
        m.closeSearch()
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.query = "money back"
        await lookup.search(in: m)
        let rows = lookup.rows(in: m, compact: false)
        #expect(rows.compactMap(\.conversationID) == [exact.id, hit.id])
        let related = try #require(rows.last)
        #expect(related.group == "Related by meaning")
        m.performLookup(related)
        #expect(m.quickLookup == nil && m.route.page == .search && m.route.filters.mailAccount == office.email)
        #expect(m.readerSearch?.current.post == hit.posts[0])
        m.edit(hit.id) { $0.posts[0].text = "Replacement" }
        #expect(m.readerSearch == nil)
        await m.runSearch()
        #expect(m.rows.map(\.id) == [exact.id])
        #expect(m.gmailSearch == nil && fixture.requests.withLock { $0.isEmpty })
    }
}
