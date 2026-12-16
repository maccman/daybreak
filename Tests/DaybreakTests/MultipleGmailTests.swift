import Foundation
import Synchronization
import Testing

@testable import Daybreak
@testable import DaybreakCore

private let home = "home@example.org"
private let work = "work@example.org"

/// Both accounts deliberately use the same thread, message and attachment IDs.
private final class FakeGmail: Sendable {
    let credentials = Mutex<[String: String]>([:])
    let requests = Mutex<[String]>([])
    let locked = Mutex<Set<String>>([])
    let sent = Mutex<Set<String>>([])

    var access: AccountAccess {
        AccountAccess(
            read: { [self] connection, interactive in
                if !interactive && locked.withLock({ $0.contains(connection.key) }) {
                    throw Vault.InteractionRequired()
                }
                guard let email = credentials.withLock({ $0[connection.key] }) else { throw SyncFailure.signIn }
                return Credential(token: email)
            },
            save: { [self] key, credential in credentials.withLock { $0[key] = credential.token } },
            remove: { [self] key in credentials.withLock { $0[key] = nil } },
            transport: Transport { [self] request in try respond(request) })
    }

    private func respond(_ request: URLRequest) throws -> Data {
        let url = try #require(request.url)
        let email = String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7))
        let cursor = email == home ? "101" : "202"
        let path = url.lastPathComponent
        requests.withLock { $0.append(email + "/" + path) }
        switch path {
        case "profile":
            return Data(#"{"emailAddress":"\#(email)","historyId":"\#(cursor)"}"#.utf8)
        case "threads":
            if url.query?.contains("before:") == true { return Data("{}".utf8) }
            return Data(#"{"threads":[{"id":"same"}]}"#.utf8)
        case "history":
            #expect(url.query?.contains("startHistoryId=" + cursor) == true)
            return Data(#"{"historyId":"\#(cursor)"}"#.utf8)
        case "same":
            if sent.withLock({ $0.contains(email) }) {
                return Data(
                    #"{"messages":[{"id":"out","labelIds":["SENT"],"snippet":"Sent","internalDate":"2"}]}"#.utf8)
            }
            return Data(
                """
                {"messages":[{"id":"in","labelIds":["INBOX","UNREAD"],"snippet":"Review","internalDate":"1",
                "payload":{"headers":[{"name":"From","value":"customer@example.org"},
                {"name":"To","value":"\(email)"},{"name":"Subject","value":"Project"},
                {"name":"Message-ID","value":"<original@example.org>"}],
                "parts":[{"filename":"report.txt","body":{"attachmentId":"part","size":16}}]}}]}
                """.utf8)
        case "part":
            return Data(#"{"data":"\#(Data(email.utf8).base64URL)"}"#.utf8)
        case "modify":
            #expect(url.path.hasSuffix("/threads/same/modify"))
            return Data("{}".utf8)
        case "sendAs":
            return Data(#"{"sendAs":[{"sendAsEmail":"\#(email)","isPrimary":true,"displayName":"Office"}]}"#.utf8)
        case "send":
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body["threadId"] == "same")
            let raw = try #require(Data(urlEncoded: body["raw"] ?? ""))
            #expect(
                String(decoding: raw, as: UTF8.self).hasPrefix("From: Office <\(work)>\r\nTo: customer@example.org"))
            _ = sent.withLock { $0.insert(email) }
            return Data(#"{"id":"out","threadId":"same"}"#.utf8)
        default: throw Problem("Unexpected Gmail request: " + path)
        }
    }
}

@MainActor private func waitForSync(_ model: Model) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !model.syncing.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(model.syncing.isEmpty)
}

@MainActor private func withMailboxes(_ run: (Model, FakeGmail, Mailbox, Mailbox) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let server = FakeGmail()
    let model = Model(folder: folder, access: server.access)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    try await model.connect(.gmail, credential: Credential(token: home), slackQuery: nil)
    try await model.connect(.gmail, credential: Credential(token: work), slackQuery: nil)
    try await waitForSync(model)
    let first = try #require(model.db.mailbox(for: home))
    let second = try #require(model.db.mailbox(for: work))
    try #require(model.issues.isEmpty && model.db.items.count == 2)
    #expect(first.cursor == "101" && second.cursor == "202")
    #expect(first.id != second.id && model.db.accounts == [.gmail])
    #expect(first.importing && second.importing)
    #expect(model.db.items[0].id != model.db.items[1].id)
    #expect(model.db.items.allSatisfy { $0.revision == "in" })
    #expect(model.db.synced.count == 2)
    try await run(model, server, first, second)
}

@Test @MainActor func gmailPredatingMailboxUpgradesUsingTheOriginalCredentialAndThreadIDs() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var legacy = Inbox()
    legacy.accounts = [.gmail]
    legacy.synced["Gmail"] = .now
    var thread = Item(
        id: "gmail:same", source: .gmail, sender: "Customer", title: "Project",
        posts: [Post("Customer", "Review", id: "in")],
        destination: .gmail(thread: "same", to: "customer@example.org", messageID: "", subject: "Project"),
        link: URL(string: "https://mail.google.com/mail/u/0/#inbox/same"), revision: "in")
    thread.saved = true
    thread.notes = [Post("Me", "Private note")]
    legacy.items = [thread]
    legacy.rules = [Rule(.gmail, sender: thread.correspondent, bucket: .later)]
    try JSONEncoder().encode(legacy).write(to: folder.appendingPathComponent("inbox.json"))
    let server = FakeGmail()
    server.credentials.withLock { $0["Gmail"] = home }
    server.locked.withLock { $0 = ["Gmail"] }
    let model = Model(folder: folder, access: server.access)
    defer { model.stop() }
    #expect(model.db.connections == [.gmail])
    await model.restoreGmail()
    model.refresh(manual: false)
    try await waitForSync(model)
    #expect(model.keychainRequired == [.gmail] && model.db.mailbox == nil)
    #expect(model.db.items.first?.mailAccount == nil)
    await #expect(throws: Problem.self) {
        try await model.connect(.gmail, credential: Credential(token: work), slackQuery: nil)
    }
    await #expect(throws: Problem.self) {
        try await model.connect(.gmail, credential: Credential(token: work), slackQuery: nil, reconnecting: .gmail)
    }
    #expect(server.credentials.withLock { $0 } == ["Gmail": home])
    model.refresh(manual: true)
    try await waitForSync(model)
    #expect(model.issues.isEmpty && model.keychainRequired.isEmpty)
    #expect(model.db.mailbox?.id == .gmail && model.db.mailbox?.cursor == "101")
    #expect(model.db.items.map(\.id) == [thread.id] && model.db.items.first?.mailAccount == home)
    #expect(model.db.items.first?.saved == true && model.db.items.first?.notes == thread.notes)
    #expect(model.db.rules.first?.mailAccount == home)
    #expect(model.db.items.first?.link == Service.gmailLink(thread: "same", account: home))
    try await model.connect(.gmail, credential: Credential(token: work), slackQuery: nil)
    try await waitForSync(model)
    model.save()
    let saved = try model.store.load()
    #expect(saved.mailboxes.map(\.email) == [home, work])
    #expect(saved.items.count == 2 && saved.items.first?.id == thread.id)
    #expect(saved.items.last?.notes.isEmpty == true)
}

@Test @MainActor func legacyGmailCanReconnectAfterCredentialLossOrDisconnectWhilePaused() async throws {
    let server = FakeGmail()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var access = server.access
    let fetch = access.transport.fetch
    access.transport.fetch = { request in
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer " + work {
            throw Problem("Temporary Gmail error")
        }
        return try await fetch(request)
    }
    let model = Model(folder: folder, access: access)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    model.db.accounts = [.gmail, .slack]
    server.credentials.withLock { $0["Gmail"] = work }
    await #expect(throws: Problem.self) {
        try await model.connect(.gmail, credential: Credential(token: home), slackQuery: nil, reconnecting: .gmail)
    }
    #expect(server.credentials.withLock { $0 } == ["Gmail": work] && model.db.needsGmailProfile)
    model.db.setPaused(true, for: .gmail)
    model.refresh(manual: true, only: .gmail)
    #expect(model.syncing.isEmpty)
    model.disconnect(.gmail)
    #expect(model.db.connections == [Connection(.slack)] && !model.db.paused(.gmail))
    model.db.accounts.append(.gmail)
    try await model.connect(.gmail, credential: Credential(token: home), slackQuery: nil, reconnecting: .gmail)
    try await waitForSync(model)
    #expect(model.db.mailbox?.id == .gmail && model.db.mailbox?.email == home)
    #expect(server.credentials.withLock { $0 } == ["Gmail": home])
    #expect(model.db.items.map(\.id) == ["gmail:same"])
}

@Test @MainActor func gmailSignInRejectsDuplicatesAndWrongReconnectWithoutOverwritingEitherToken() async throws {
    try await withMailboxes { model, server, first, second in
        let original = server.credentials.withLock { $0 }
        #expect(original == [first.id.key: home, second.id.key: work])
        await #expect(throws: Problem.self) {
            try await model.connect(.gmail, credential: Credential(token: home), slackQuery: nil)
        }
        await #expect(throws: Problem.self) {
            try await model.connect(
                .gmail, credential: Credential(token: work), slackQuery: nil, reconnecting: first.id)
        }
        #expect(server.credentials.withLock { $0 } == original)
        #expect(model.db.mailboxes == [first, second])
        model.toggleSync(first.id)
        #expect(model.nextImport == second.nextBatch)
        model.refresh(manual: true)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: first.id) == first)
        #expect(model.db.mailbox(for: second.id)?.importing == false)
        try await model.connect(.gmail, credential: Credential(token: home), slackQuery: nil, reconnecting: first.id)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: home)?.id == first.id)
        #expect(model.db.mailbox(for: home)?.importing == false)
        #expect(model.db.mailboxes.count == 2 && model.db.items.count == 2)
        #expect(server.requests.withLock { $0.filter { $0.hasSuffix("/same") }.count } == 2)
    }
}

@Test @MainActor func gmailRelaunchAndDisconnectPreserveOtherAccountAndIndependentTimers() async throws {
    try await withMailboxes { model, server, first, second in
        model.retries[first.id, default: SyncRetry()].failed(SyncFailure.throttle(120), now: .now)
        #expect(model.nextImport == second.nextBatch)
        model.syncing.insert(second.id)
        #expect(model.nextImport == nil)
        model.syncing.remove(second.id)
        model.save()
        let restored = Model(folder: model.store.url.deletingLastPathComponent(), access: server.access)
        defer { restored.stop() }
        server.locked.withLock { $0 = [first.id.key] }
        await restored.restoreGmail()
        #expect(restored.keychainRequired == [first.id])
        #expect(restored.nextImport == second.nextBatch)
        #expect(restored.syncStatus(first.id).contains(home))
        #expect(restored.db.mailboxes == [first, second])
        restored.refresh(manual: true, only: second.id)
        try await waitForSync(restored)
        #expect(restored.db.mailbox(for: home) == first)
        #expect(restored.db.mailbox(for: work)?.importing == false)
        for item in restored.db.items {
            var draft = try MailDraft(reply: item, from: #require(item.mailAccount), all: true)
            draft.text = "Private draft"
            restored.db.keep(draft)
            restored.db.rules.append(
                Rule(.gmail, sender: item.correspondent, bucket: .later, mailAccount: item.mailAccount))
        }
        restored.route.filters.mailAccount = home
        restored.disconnect(first.id)
        let remaining = try restored.store.load()
        #expect(restored.route.filters.mailAccount == nil && restored.keychainRequired.isEmpty)
        #expect(remaining.mailbox?.id == second.id && remaining.connections == [second.id])
        #expect(remaining.items.map(\.mailAccount) == [work])
        #expect(remaining.rules.map(\.mailAccount) == [work])
        #expect(remaining.drafts.map(\.from) == [work])
        #expect(remaining.synced.count == 1 && remaining.synced[second.id.key] != nil)
        #expect(server.credentials.withLock { $0 } == [second.id.key: work])
        restored.refresh(manual: true)
        try await waitForSync(restored)
        #expect(restored.issues.isEmpty && restored.db.items.count == 1)
    }
}

@Test @MainActor func remainingMailboxCanEnableAndRevokeExternalAutomationIndependently() async throws {
    try await withMailboxes { model, _, first, second in
        model.disconnect(first.id)
        model.db.preferences.autoDraft = true
        let settings = Connections(m: model)
        let toggle = settings.externalAutomation(for: second.id)
        #expect(!toggle.wrappedValue)
        toggle.wrappedValue = true
        #expect(toggle.wrappedValue)
        model.save()
        #expect(try model.store.load().mailbox?.localAutomationOnly == false)
        toggle.wrappedValue = false
        model.save()
        let saved = try model.store.load()
        #expect(saved.mailbox?.localAutomationOnly == true && saved.preferences.autoDraft)
    }
}

@Test @MainActor func revokingExternalAutomationKeepsActiveAndQueuedLocalMail() async throws {
    try await withMailboxes { model, _, _, second in
        let toggle = Connections(m: model).externalAutomation(for: second.id)
        var item = try #require(model.db.items.first { $0.mailAccount == second.email })
        for engine in [TriageEngine.onDevice, .appleIntelligence, .api, .claude] {
            toggle.wrappedValue = true
            model.db.preferences.selectTriage(engine)
            model.db.preferences.triageSources = [.gmail]
            let inputs = try (0..<2).map { index in
                item.id = "mail-\(index)"
                return try #require(DecisionInput(item, rules: [], preferences: model.db.preferences))
            }
            try model.decisions.submitExistingMail(
                inputs, automatic: engine.runsOnMac, current: { _ in true }, deliver: { _, _ in })
            #expect(model.decisions.count == 2)
            toggle.wrappedValue = false
            let expected = engine.runsOnMac ? 2 : 0
            #expect(model.decisions.count == expected)
            #expect(model.decisions.existingMail?.remaining == expected)
            model.decisions.cancel()
        }
    }
}

@Test @MainActor func repliesAttachmentsAndReadActionsUseTheOwningMailbox() async throws {
    try await withMailboxes { model, server, first, second in
        model.chooseScope(.all)
        #expect(model.rows.count == 2)
        model.route.filters.mailAccount = work
        let item = try #require(model.rows.first)
        #expect(model.rows.count == 1 && item.mailAccount == work)
        model.compose()
        #expect(model.composing?.from == work)
        model.route.filters.mailAccount = home
        let personal = try #require(model.rows.first)
        model.compose(reply: item)
        var reply = try #require(model.composing)
        #expect(reply.from == work && reply.thread == "same" && reply.cc.isEmpty)
        model.composing = nil
        reply.text = "Confirmed"
        var unrelated = try MailDraft(reply: personal, from: home, all: true)
        unrelated.text = "Different draft"
        unrelated.accepted = "out"
        unrelated.attempted = .now
        model.db.keep(unrelated)
        model.db.keep(reply)
        #expect(model.db.replyDraft(for: item) == reply && model.db.replyDraft(for: personal) == unrelated)
        let part = try #require(item.posts.last?.mail?.attachments.first)
        for box in [first, second] {
            let file = MailAttachment(account: box.email, message: "in", part: part, connection: box.id)
            let url = try await model.attachments.url(for: file)
            #expect(try Data(contentsOf: url) == Data(box.email.utf8))
        }
        model.markMail(item, thread: "same", read: true)
        try await waitForSync(model)
        #expect(model.lookup(item.id)?.unread == false && model.lookup(personal.id)?.unread == true)
        #expect(server.requests.withLock { $0.last } == work + "/modify")
        try model.queueSend(reply, delay: .zero)
        let pending = try #require(model.pendingSend)
        #expect(pending.outgoing.belongs(to: item) && !pending.outgoing.belongs(to: personal))
        await pending.job.value
        #expect(model.error == nil && model.db.drafts == [unrelated])
        #expect(server.sent.withLock { $0 } == [work])
        #expect(model.lookup(item.id)?.revision == "out")
        #expect(model.lookup(personal.id)?.revision == "in")
        #expect(model.db.items.count == 2)
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [16, 100_000_001])
@MainActor func disconnectDuringSaveOnlyInvalidatesThatAccountsAttachments(size: Int) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let server = FakeGmail()
    var access = server.access
    let fetch = access.transport.fetch
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, gate) = AsyncStream<Void>.makeStream()
    access.transport.fetch = { request in
        signal.finish()
        for await _ in resume {}
        return try await fetch(request)
    }
    let model = Model(folder: folder, access: access)
    defer {
        gate.finish()
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    model.db = Inbox()
    let first = try model.db.addMailbox(Mailbox(email: home, cursor: "1"))
    let second = try model.db.addMailbox(Mailbox(email: work, cursor: "2"))
    server.credentials.withLock { $0 = [first.id.key: home, second.id.key: work] }
    let cached = MailPart(id: "cached", name: "report.txt", size: 1, bytes: Data([1]))
    let old = MailAttachment(account: home, message: "in", part: cached, connection: first.id)
    let kept = MailAttachment(account: work, message: "in", part: cached, connection: second.id)
    let export = model.attachments.generation(for: home)
    let removedURL = try await model.attachments.url(for: old)
    let keptURL = try await model.attachments.url(for: kept)
    let target = folder.appendingPathComponent("report.txt")
    let download = MailAttachment(
        account: work, message: "in", part: MailPart(id: "part", name: "report.txt", size: size), connection: second.id)
    let save = Task { try await model.attachments.save(download, to: target) }
    for await _ in started {}
    model.disconnect(first.id)
    gate.finish()
    try await save.value
    #expect(try Data(contentsOf: target) == Data(work.utf8))
    #expect(!FileManager.default.fileExists(atPath: removedURL.path))
    #expect(try await model.attachments.url(for: kept) == keptURL)
    await #expect(throws: CancellationError.self) { try await model.attachments.url(for: old, generation: export) }
}

@Test @MainActor func earlierMailAndHistoryFailuresStayWithTheRequestedAccount() async throws {
    try await withMailboxes { model, server, first, second in
        // A stale token must fail profile validation before any history lookup.
        server.credentials.withLock { $0[first.id.key] = work }
        model.refresh(manual: true)
        try await waitForSync(model)
        #expect(model.issues[first.id] != nil && model.issues[second.id] == nil)
        #expect(model.db.mailbox(for: home) == first)
        let previous = try #require(model.db.mailbox(for: work))
        #expect(!previous.importing)
        server.requests.withLock { $0.removeAll() }
        model.loadEarlierMail(previous.earlierWindow, for: second.id)
        try await waitForSync(model)
        #expect(model.db.mailbox(for: work)?.earliest == previous.earlierWindow.start)
        #expect(model.db.mailbox(for: home) == first)
        #expect(server.requests.withLock { $0 } == [work + "/profile", work + "/threads", work + "/threads"])
    }
}

@Test @MainActor func googleContactsRefreshIndependentlyAndForgetOnlyDisconnectedAddress() async {
    await withInbox { model in
        for account in [home, work] {
            model.photos.refresh(
                account: account,
                credential: Credential(token: account, scopes: [GoogleAccess.contacts, GoogleAccess.profile]),
                transport: Transport { request in
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + account)
                    if request.url?.lastPathComponent == "me" {
                        return Data(#"{"names":[{"displayName":"Owner \#(account)"}]}"#.utf8)
                    }
                    return Data(
                        #"{"connections":[{"emailAddresses":[{"value":"friend-\#(account)"}],"names":[{"displayName":"Friend"}]}]}"#
                            .utf8)
                })
        }
        while model.photos.loading { await Task.yield() }
        #expect(model.photos.contacts.count == 2)
        #expect(model.photos.google[work]?.profile?.name == "Owner " + work)
        #expect(model.photos.google[home]?.contacts.map(\.email) == ["friend-" + home])
        model.photos.forgetGoogle(account: home)
        #expect(model.photos.google[home] == nil)
        #expect(model.photos.contacts.map(\.email) == ["friend-" + work])
    }
}
