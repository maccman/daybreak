// Synthetic threads only. See docs/PILOT.md for the optimized build command.
// Times cover actor search and sorting, excluding SwiftUI rendering and debounce.
import Foundation

@main struct Fixture {
    static func main() async throws {
        guard CommandLine.arguments.count == 2, let count = Int(CommandLine.arguments[1]),
            (5000...100000).contains(count)
        else {
            print("Supply a thread count from 5000 to 100000.")
            return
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

        let search = InboxSearch()
        let idx = ConversationIndex(items: restored.items, team: [])
        for term in ["test4999", "nomatch99"] {
            var durations = [Int]()
            for _ in 0..<21 {
                let start = Date()
                let found = try await search.find(term, in: restored, generation: 0, database: file, index: idx)
                precondition(found.count == (term == "test4999" ? 1 : 0))
                durations.append(Int(Date().timeIntervalSince(start) * 1000))
            }
            print(
                "Search actor + FTS + fallback, ms", term, durations, "warm p95", durations.dropFirst().sorted()[18])
        }
    }
}
