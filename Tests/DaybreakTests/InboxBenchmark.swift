#if INBOX_BENCHMARK
    import Foundation
    import Testing

    @testable import Daybreak
    @testable import DaybreakCore

    /// Run only via scripts/benchmark-inbox.sh. No network, user store, rendering or encoder.
    @Test @MainActor func benchmarkInbox() async throws {
        print("BENCH,size,trial,action,ms,writes,conversations,lists,overviews,literal,scheduled")
        for count in [10_000, 50_000] {
            for trial in 1...3 {
                try await runInboxTrial(count: count, trial: trial)
            }
        }
    }

    private let now = Date(timeIntervalSince1970: 1_750_000_000)
    private let box = Mailbox(
        email: "alex@example.org", cursor: "1", syncedAt: now,
        connectionID: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!)
    private let teammate = "sam@example.org"

    private func message(_ n: Int, team: Bool = false) -> Item {
        let sender = team ? teammate : "customer\(n)@example.org"
        let id = (team ? "team" : "thread") + String(n)
        let subject = "Invoice \(n)"
        let text =
            team ? "Resolve internally ticket-\(n)." : "Please check the delivery address before shipping order \(n)."
        let date = now.addingTimeInterval(Double(-(n * 7919 % 50000) - (team ? 0 : 1)))
        var post = Post(sender, text, at: date, id: id)
        let messageID = "<\(id)@example.org>"
        post.mail = Envelope(
            from: sender, to: [box.email], cc: [], replyTo: [sender], messageID: messageID,
            references: [], attachments: [], authenticated: true,
            teamReference: team ? Envelope.reference("<thread\(n)@example.org>") : nil)
        var item = Item(
            id: box.threadID(id), source: .gmail, sender: sender, title: subject, posts: [post],
            destination: .gmail(thread: id, to: sender, messageID: messageID, subject: subject), revision: post.id)
        item.mailAccount = box.email
        return item
    }

    private func fixture(_ count: Int) -> Inbox {
        var db = Inbox()
        db.directory = [Identity(name: "Sam", handle: "sam", email: teammate)]
        db.teammates = [teammate]
        db.mailboxes = [box]
        db.items = (0..<count).map { message($0) }
        for n in stride(from: 0, to: count, by: 10) { db.items.append(message(n, team: true)) }
        return db
    }

    @MainActor private func runInboxTrial(count: Int, trial: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let m = Model(folder: folder, contactPermission: nil, semantic: SemanticSearch { nil })
        defer {
            m.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        m.writable = false
        m.clock = now
        m.route.scope = .all
        m.db = fixture(count)
        m.indexJob?.cancel()

        func counters() async -> [Int] {
            [
                m.dbGeneration, m.conversationBuilds, m.listBuilds, m.overviewBuilds, await m.finder.rebuilds,
                m.indexSchedules,
            ]
        }
        func measure(_ name: String, _ operation: @MainActor () async throws -> Void) async rethrows {
            let before = await counters()
            let start = ContinuousClock.now
            try await operation()
            let ms = start.duration(to: .now) / .milliseconds(1)
            // Count scheduling but never wait for the background debounce or run inference.
            m.indexJob?.cancel()
            let work = zip(await counters(), before).map { String($0 - $1) }.joined(separator: ",")
            print("BENCH,\(count),\(trial),\(name),\(ms),\(work)")
        }
        func renderState(_ read: Int) {
            precondition(m.rows.count == count && m.overview.unread == count - read)
            precondition(m.conversations.parent.count == count / 10)
        }
        func search(_ query: String, _ expected: String) async throws {
            let hits = try await m.localSearch(query, filters: .init(), limit: 100)
            precondition(hits.items.map(\.id) == [box.threadID(expected)])
        }

        await measure("cold-open") {
            m.open(box.threadID("thread0"))
            renderState(1)
            precondition(m.item?.lastReadPostID == "team0")
        }
        try await measure("cold-search") { try await search("ticket-0.", "thread0") }
        try await measure("warm-search") { try await search("ticket-0.", "thread0") }
        await measure("warm-open") {
            m.open(box.threadID("thread10"))
            renderState(2)
            precondition(m.item?.lastReadPostID == "team10")
        }
        await measure("mark-read") {
            m.toggleRead(m.lookup(box.threadID("thread1"))!)
            renderState(3)
        }
        try await measure("search-after-read") { try await search("ticket-0.", "thread0") }
        await measure("type-five") {
            var text = ""
            for letter in "hello" {
                text.append(letter)
                m.edit(box.threadID("thread10")) { $0.write(text, for: .team) }
                renderState(3)
            }
        }
        try await measure("search-draft") { try await search("hello", "thread10") }
        var next = box
        next.cursor = "2"
        let incoming = [message(count), message(count, team: true), message(count + 1)]
        await measure("small-sync") {
            m.integrate(MailBatch(mailbox: next, items: incoming, initial: false))
            precondition(m.conversations.parent.count == count / 10 + 1)
            precondition(m.rows.count >= count && m.overview.unread >= count - 3)
        }
        try await measure("search-after-sync") { try await search("ticket-\(count).", "thread\(count)") }
    }
#endif
