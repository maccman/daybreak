// Synthetic threads only. See docs/PILOT.md for the optimized build command.
// Times cover inbox operations only. SwiftUI rendering, debounce and network calls are excluded.
import Foundation

@main struct Fixture {
    static func main() async throws {
        guard CommandLine.arguments.count == 2, let count = Int(CommandLine.arguments[1]),
            (5000...100000).contains(count)
        else {
            print("Supply a thread count from 5000 to 100000.")
            return
        }
        func measure(_ label: String, _ run: () throws -> Void) rethrows {
            let elapsed = try ContinuousClock().measure(run)
            print(label, (elapsed / .milliseconds(1)).formatted(.number.precision(.fractionLength(1))), "ms")
        }
        let dir = FileManager.default.temporaryDirectory
        let file = dir.appendingPathComponent("scale-\(UUID().uuidString)/inbox.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let db = Persistence(url: file)
        let account = "alex@example.org"
        var batch = [Item]()

        for n in 0..<count {
            let other = "test\(n)@example.org"
            let subject = "Information about test #\(n)"
            var post = Post(
                other, String(repeating: "Sample email for the local migration test. ", count: 15),
                id: "p\(n)")
            post.mail = Envelope(
                from: other, to: [account], cc: [], replyTo: [other], messageID: "<p\(n)@example.org>",
                references: [], attachments: [])
            var item = Item(
                id: "gmail:t\(n)", source: .gmail, sender: other, title: subject, posts: [post],
                destination: .gmail(
                    thread: "t\(n)", to: other, messageID: "<p\(n)@example.org>", subject: subject),
                revision: post.id)
            item.mailAccount = account
            batch.append(item)
        }
        var inbox = Inbox()
        let t0 = Date()
        inbox.merge(batch)
        let t1 = Date()
        try db.save(inbox)
        let t2 = Date()
        let second = Persistence(url: file)
        var restored = try second.load()
        let t3 = Date()
        precondition(restored.items.count == count)
        let hits = try second.search("test4999")
        precondition(hits == ["gmail:t4999"])
        let t4 = Date()
        restored.items[30].draft = "edited billable trial"
        try second.save(restored)
        let t5 = Date()
        let changed = try second.search("billable")
        precondition(changed == ["gmail:t30"])
        print(
            count,
            "synthetic threads, merge, first write, reopen, targeted search, one local edit in milliseconds",
            zip([t0, t1, t2, t3, t4], [t1, t2, t3, t4, t5]).map { Int($1.timeIntervalSince($0) * 1000) })
        let a = try FileManager.default.attributesOfItem(atPath: file.path)
        precondition((a[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        measure("Replay unchanged sync") {
            let changes = restored.merge(batch)
            precondition(changes.isEmpty)
        }
        try measure("Save 100 read flags") {
            for n in 0..<100 { restored.items[n].unread.toggle() }
            try second.save(restored)
        }
        try measure("Save 100 changed drafts") {
            for n in 0..<100 { restored.items[n].draft = "Draft number " + String(n) }
            try second.save(restored)
        }
        let editedIDs = try second.search("draft")
        precondition(editedIDs.count == 100)
        let search = InboxSearch()
        let idx = ConversationIndex(items: restored.items, team: [])
        for (term, expected) in [("test4999", 1), ("nomatch99", 0), ("sample", 100)] {
            var durations = [Double]()
            for _ in 0..<21 {
                let start = ContinuousClock.now
                let found = try await search.find(term, in: restored, generation: 0, index: idx)
                precondition(found.count == expected)
                durations.append(start.duration(to: .now) / .milliseconds(1))
            }
            let p95 = durations.dropFirst().sorted()[18]
            print(
                "Search", term, "first", durations[0].formatted(.number.precision(.fractionLength(2))),
                "ms, warm p95", p95.formatted(.number.precision(.fractionLength(2))), "ms")
        }

        // Mixed priorities and timestamps exercise sorting even with providers arriving out of order.
        for i in restored.items.indices {
            restored.items[i].priority = i % 4 + 1
            restored.items[i].posts[0].date = Date(timeIntervalSince1970: Double((i * 7919) % count))
        }
        measure("Order inbox") {
            let ordered = restored.filtered(index: idx, including: \.inInbox)
            precondition(ordered.count == count && ordered.first?.priority == 4)
        }
        let reports = try (0..<500).map { i in
            try AgentNotice(
                source: .local, agent: "Checks", thread: "check\(i)", event: "run",
                title: "Check complete", body: "Example", date: .now
            ).item()
        }
        measure("Import 500 notifications") {
            precondition(restored.receive(reports) == reports.count)
        }
    }
}
