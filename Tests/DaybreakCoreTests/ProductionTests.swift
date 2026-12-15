import Foundation
import Testing

@testable import DaybreakCore

private func fixture() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

@Test func googleDesktopAndOptionalContacts() throws {
    let json = #"{"installed":{"client_id":"example.apps.googleusercontent.com","client_secret":"sample"}}"#
    #expect(try DesktopClient.read(Data(json.utf8)).secret == "sample")
    #expect(throws: Problem.self) {
        try DesktopClient.read(Data(json.replacingOccurrences(of: "installed", with: "web").utf8))
    }
    #expect(GoogleAccess.requested(includeContacts: false) == "\(GoogleAccess.mail) \(GoogleAccess.profile)")
    #expect(GoogleAccess.requested(includeContacts: true).hasSuffix(" " + GoogleAccess.contacts))
    for value in [
        "https://lh3.googleusercontent.com.other.org/a", "http://lh3.googleusercontent.com/a",
        "https://a@lh3.googleusercontent.com/a", "file:///tmp/portrait",
    ] {
        #expect(!PhotoContact.trustedPhoto(try #require(URL(string: value))))
    }
}

@Test func photosUseTheConnectedAccountAndUniqueAddresses() async throws {
    let api = Service(
        token: "sample",
        transport: Transport { req in
            let url = try #require(req.url)
            #expect(url.host == "people.googleapis.com")
            #expect(req.httpMethod == "GET")
            if url.path == "/v1/people/me" {
                return Data(
                    #"{"names":[{"displayName":"Owner"}],"photos":[{"url":"https://lh3.googleusercontent.com/me"}],"emailAddresses":[{"value":"ignored@example.com"}]}"#
                        .utf8)
            }
            #expect(url.path == "/v1/people/me/connections")
            if url.query?.contains("pageToken=next") == true {
                return Data(
                    #"{"connections":[{"names":[{"displayName":"Other"}],"emailAddresses":[{"value":"shared@example.com"}]},{"emailAddresses":[{"value":"first@example.com"}],"photos":[{"default":true,"url":"https://lh3.googleusercontent.com/p"}]}]}"#
                        .utf8)
            }
            return Data(
                #"{"connections":[{"names":[{"displayName":"Friend"}],"emailAddresses":[{"value":"SHARED@example.com"},{"value":"friend@example.com"}],"photos":[{"url":"https://tracker.example.com/p"},{"url":"https://lh3.googleusercontent.com/ok","metadata":{"primary":true}}]}],"nextPageToken":"next"}"#
                    .utf8)
        })
    let own = try await api.ownProfile(account: "Owner@example.com")
    #expect(own.email == "owner@example.com" && own.name == "Owner")
    #expect(own.photo?.lastPathComponent == "me")
    let contacts = try await api.googleContacts()
    #expect(contacts.map(\.email).sorted() == ["first@example.com", "friend@example.com"])
    #expect(contacts.compactMap(\.photo).map(\.lastPathComponent) == ["ok"])
}

@Test func gmailReadActionsOnlyChangeUnread() async throws {
    for read in [true, false] {
        let api = Service(
            token: "sample",
            transport: Transport { request in
                #expect(
                    request.url?.absoluteString
                        == "https://gmail.googleapis.com/gmail/v1/users/me/threads/abc123/modify")
                #expect(request.httpMethod == "POST")
                let data = try #require(request.httpBody)
                let json = try JSONDecoder().decode([String: [String]].self, from: data)
                #expect(json == [read ? "removeLabelIds" : "addLabelIds": ["UNREAD"]])
                return Data("{}".utf8)
            })
        try await api.setMailRead(read, thread: "abc123")
        await #expect(throws: Problem.self) { try await api.setMailRead(read, thread: "../other") }
    }
}

@Test func temporaryErrorsBackOffUntilSignInNeeded() {
    var retry = SyncRetry()
    let now = Date()
    retry.failed(URLError(.notConnectedToInternet), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(30) && retry.offline)
    retry.failed(URLError(.timedOut), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(60) && !retry.offline)
    retry.failed(SyncFailure.throttle(1800), now: now, jitter: 0)
    #expect(retry.retryAt == now.addingTimeInterval(1800))
    retry.failed(SyncFailure.signIn, now: now)
    #expect(retry.retryAt == nil)
}

@Test func negativeSentLookupSurvivesRestartAndRequiresSeparateReview() throws {
    var draft = MailDraft()
    draft.to = "test@example.com"
    draft.text = "Review this text"
    draft.attempted = .now
    #expect(throws: Problem.self) { try draft.retryCopy() }
    draft.missingFromSentAt = .now
    let saved = try JSONDecoder().decode(MailDraft.self, from: JSONEncoder().encode(draft))
    #expect(saved.attempted != nil)
    let again = try saved.retryCopy()
    #expect(again.messageID == draft.messageID && again.attempted == nil && again.missingFromSentAt == nil)
    draft.accepted = "gmail-id"
    #expect(throws: Problem.self) { try draft.retryCopy() }
}

@Test func privateSnapshotRestoreKeepsCurrentSendLocksAndPausesSync() throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = InboxWriter(url: folder.appendingPathComponent("inbox.sqlite"))
    var db = Inbox()
    db.accounts = [.gmail]
    db.mailbox = Mailbox(email: "owner@example.org", cursor: "old")
    db.items = Samples.make()
    db.items[0].document = "Private note"
    var draft = MailDraft()
    draft.text = "Not sent"
    db.keep(draft)
    var stale = MailDraft()
    stale.text = "Previously drafted"
    db.keep(stale)
    try writer.backup(db)
    let file = try #require(writer.backups().first)
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    db.mailbox?.email = "other@example.org"
    #expect(throws: Problem.self) { try writer.restore(file, current: db) }
    db.mailbox = Mailbox(email: "owner@example.org", cursor: "new")
    db.items[0].document = nil
    var pending = MailDraft()
    pending.text = "Unconfirmed"
    pending.attempted = .now
    db.outbox = [draft, pending]
    let restored = try writer.restore(file, current: db)
    #expect(restored.preferences.pausedSources == [.gmail])
    #expect(restored.mailbox?.cursor == "old" && restored.items[0].document == "Private note")
    #expect(restored.drafts.contains(pending) && restored.drafts.contains(draft))
    #expect(restored.drafts.first { $0.id == stale.id }?.attempted != nil)
    #expect(try writer.load().drafts == restored.drafts)
    #expect(try writer.backups().count == 2)
    for _ in 0..<7 { try writer.backup(restored) }
    #expect(try writer.backups().count == 7)
    try writer.clearBackups()
    #expect(try writer.backups().isEmpty)
    #expect(try writer.load().items[0].document == "Private note")
}

@Test func invalidReportQuarantinedAndRecoverable() throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    let notice = try AgentNotice.parse(["notify", "Test", "Recovered"]) { Data() }
    let queued = try notice.enqueue(in: folder)
    try Data("{malformed".utf8).write(to: queued)
    var rejected = 0
    let found = try store.reports { rejected += 1 }
    #expect(found.isEmpty && rejected == 1)
    #expect(!FileManager.default.fileExists(atPath: queued.path))
    let moved = store.rejectedReports.appendingPathComponent(queued.lastPathComponent)
    try JSONEncoder().encode(notice).write(to: moved)
    try store.retryRejected()
    #expect(try store.reports().values.first?.title == "Test")
}

@Test func explicitRunOutcomesOnlyAlertOnTransitions() throws {
    var inbox = Inbox()
    func run(_ status: String, _ id: Int) throws -> Item {
        try AgentNotice.parse(["notify", "Backup", "Run \(id)", "--thread", "daily", "--status", status]) { Data() }
            .item()
    }
    #expect(throws: Problem.self) {
        try AgentNotice.parse(["notify", "Title", "Body", "--status", "success"]) { Data() }
    }
    inbox.receive([try run("success", 1)])
    #expect(inbox.items.first?.bucket == .seeing)
    inbox.items[0].unread = false
    inbox.receive([try run("success", 2)])
    #expect(inbox.unreadNotifications == 0)
    inbox.receive([try run("failure", 3)])
    #expect(inbox.unreadNotifications == 1 && inbox.items.first?.bucket == .needs)
    inbox.items[0].bucket = .closed
    inbox.items[0].unread = false
    inbox.receive([try run("failure", 4)])
    #expect(inbox.items[0].bucket == .closed && !inbox.items[0].unread)
    inbox.receive([try run("success", 5)])
    #expect(inbox.items[0].reason == "Check recovered" && inbox.unreadNotifications == 1)
    #expect(inbox.items[0].posts.count == 5)
}

@Test func searchIncludesUnsavedSubstringsAndDiscardsStaleHits() async throws {
    let folder = fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    let search = InboxSearch()
    var db = Inbox()
    db.items = Samples.make()
    db.items[0].draft = "obsoleteword"
    try store.save(db)
    let index = ConversationIndex(items: db.items, team: [])
    db.items[0].draft = "VisibleText"
    db.items[1].draft = "VisibleText"
    let obsolete = try await search.find("obsoleteword", in: db, generation: 0, index: index)
    #expect(obsolete.isEmpty)
    let newest = try await search.find("IBLEtex", in: db, generation: 0, index: index, limit: 1)
    #expect(newest.count == 1)
    db.items[0].draft = ""
    let changed = try await search.find("IBLEtex", in: db, generation: 1, index: index)
    #expect(changed.map(\.id) == [db.items[1].id])
}

@Test func oldInformationalReportsKeepUnreadAndManualOverrides() throws {
    let decision = InboxDecision(attention: .routine, category: .update, confidence: 0.96, categoryConfidence: 0.9)
    var db = Inbox()
    for reason in ["Codex · " + decision.label, Triage.moved] {
        var report = try AgentNotice.parse(["notify", "News", "Update"]) { Data() }.item()
        report.decision = decision
        report.priority = 1
        report.reason = reason
        db.items.append(report)
    }
    db.normalizeReportRouting()
    #expect(db.items.map(\.bucket) == [.seeing, .needs])
    #expect(db.unreadNotifications == 2)
}

@Test func oauthUsesLoopbackAndRejectsAmbiguousCallbacks() throws {
    let address = try GoogleAccess.authorization(
        clientID: "example", port: 5789, state: "nonce", challenge: "test", contacts: false)
    let fields = try #require(URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems)
    let params = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
    #expect(address.host == "accounts.google.com")
    #expect(params["redirect_uri"] == "http://127.0.0.1:5789/")
    #expect(params["scope"] == GoogleAccess.requested(includeContacts: false))
    #expect(params["access_type"] == "offline" && params["code_challenge_method"] == "S256")
    #expect(params["client_secret"] == nil && params["code_verifier"] == nil)
    func parse(_ query: String) -> GoogleAccess.Callback? {
        GoogleAccess.callback("GET /?\(query) HTTP/1.1", state: "nonce")
    }
    #expect(parse("code=hello%2Bworld&state=nonce") == .granted("hello+world"))
    #expect(parse("state=nonce&error=access_denied") == .denied)
    #expect(parse("code=1&state=other") == nil)
    #expect(parse("code=1&state=nonce&state=other") == nil)
    #expect(parse("code=1&code=2&state=nonce") == nil)
}
@Test func initialGmailReadStateComesFromLabels() throws {
    let msg = ["id": "msg", "payload": ["headers": [["name": "From", "value": "alex@example.org"]]]] as [String: Any]
    for unread in [true, false] {
        var entry = msg
        entry["labelIds"] = unread ? ["INBOX", "UNREAD"] : ["INBOX"]
        let thread = JSON(["messages": [entry]])
        let item = try #require(Service.parseThread(thread, id: "abc"))
        #expect(item.unread == unread)
    }
}

@Test func searchPagesAreDeterministicWhenTimestampsMatch() async throws {
    let search = InboxSearch()
    var inbox = Inbox()
    inbox.items = ["c", "a", "b"].map { id in
        let post = Post("Example", "Common term", at: .distantPast)
        return Item(id: id, source: .local, sender: "Example", title: "Tie", posts: [post], destination: .agent)
    }
    let index = ConversationIndex(items: inbox.items, team: [])
    let page = try await search.find("common", in: inbox, generation: 0, index: index, limit: 2)
    #expect(page.map(\.id) == ["a", "b"])
    let all = try await search.find("common", in: inbox, generation: 0, index: index, limit: 3)
    #expect(all.map(\.id) == ["a", "b", "c"])
    let empty = try await search.find("common", in: inbox, generation: 0, index: index, limit: 0)
    #expect(empty.isEmpty)
}
