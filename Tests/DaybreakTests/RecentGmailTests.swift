import Foundation
import Synchronization
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func recentGmailResumesNewestFirstAndLetsLiveMailJumpTheQueue() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let total = 1016
    let listings = Mutex<[String]>([])
    let downloads = Mutex<[String]>([])
    let transport = Transport { request in
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let id = url.lastPathComponent
        switch id {
        case "profile": return Data(#"{"emailAddress":"work@example.org","historyId":"51"}"#.utf8)
        case "history":
            if parameter("startHistoryId") == "51" { return Data(#"{"historyId":"52"}"#.utf8) }
            if parameter("startHistoryId") == "52" {
                return Data(
                    """
                    {"historyId":"53","history":[{"messagesAdded":[
                        {"message":{"threadId":"t998","id":"mt998","labelIds":["INBOX"]}}]}]}
                    """.utf8)
            }
            #expect(parameter("startHistoryId") == "53")
            return Data(#"{"historyId":"53"}"#.utf8)
        case "threads":
            if query.contains(where: { $0.value == "STARRED" }) {
                return Data(#"{"threads":[{"id":"t5"},{"id":"t45"},{"id":"old"}]}"#.utf8)
            }
            if let search = parameter("q") { listings.withLock { $0.append(search) } }
            let offset = Int(parameter("pageToken") ?? "") ?? 0
            let limit = try #require(Int(parameter("maxResults") ?? ""))
            let end = min(offset + limit, total)
            var ids = (offset..<end).map { ["id": "t" + String($0)] }
            if offset > 0 { ids.append(["id": "t" + String(offset - 1)]) }
            var page: [String: Any] = ["threads": ids]
            if end < total { page["nextPageToken"] = String(end) }
            return try JSONSerialization.data(withJSONObject: page)
        default:
            downloads.withLock { $0.append(id) }
            let number = Int(id.dropFirst()) ?? 0
            let sent = number >= 20 && number % 4 == 0
            let star = ["t5", "t45", "old"].contains(id)
            let labels = sent ? #""SENT""# : #""INBOX","UNREAD""# + (star ? #","STARRED""# : "")
            let age = id == "old" ? 86400 * 60 : id == "t998" ? 0 : number * 1500
            let date = Int(Date.now.timeIntervalSince1970) - age
            return Data(
                """
                {"messages":[{"id":"m\(id)","labelIds":[\(labels)],"internalDate":"\(date)000",
                "payload":{"headers":[{"name":"From","value":"\(sent ? "work" : "sender")@example.org"},
                {"name":"Subject","value":"Record\(id)"}]}}]}
                """.utf8)
        }
    }
    let access = AccountAccess(transport: transport)
    let model = Model(folder: folder, access: access)
    model.db = Inbox()
    var box = try await Service(token: "fixture", transport: transport).verifiedMailbox(previous: nil)
    // Include mail from the part of the last second before the sign-in cursor.
    let second = Int(Date.now.timeIntervalSince1970)
    box.syncedAt = Date(timeIntervalSince1970: Double(second) + 0.75)
    model.db.mailboxes = [box]
    @discardableResult
    func sync(_ model: Model) async throws -> MailBatch {
        let (items, batch) = try await model.collect(box.id, token: "fixture")
        model.integrate(items, batch: batch)
        return try #require(batch)
    }
    let first = try await sync(model)
    #expect(first.items.count == 22 && first.mailbox.loadingRecent)
    #expect(listings.withLock { $0.isEmpty })
    let history = try await sync(model)
    #expect(history.arrivals.isEmpty && history.mailbox.processed == 8)
    #expect(Set(history.items.map(\.id)) == Set((20..<28).map { box.threadID("t\($0)") }))
    #expect(history.mailbox.remaining == total - 21 - 8)
    model.save()
    model.stop()

    let restored = Model(folder: folder, access: access)
    defer { restored.stop() }
    #expect(restored.nextRefresh == nil)
    await restored.restoreGmail { _, _ in Credential(token: "fixture") }
    #expect(restored.nextRefresh == history.mailbox.nextBatch)
    let mixed = try await sync(restored)
    #expect(mixed.items.first?.id == box.threadID("t998") && mixed.arrivals == [box.threadID("t998")])
    #expect(mixed.items.count == 8 && mixed.mailbox.processed == 15)
    for _ in 0..<total where restored.db.mailboxes.first?.importing == true {
        let batch = try await sync(restored)
        #expect(batch.arrivals.isEmpty && batch.items.count <= 8)
    }
    restored.save()
    let saved = try restored.store.load()
    let complete = try #require(saved.mailboxes.first)
    #expect(!complete.importing && complete.earliest == box.earlierWindow.start)
    #expect(saved.items.count == total + 1)
    #expect(try restored.store.search("recordt1012") == [box.threadID("t1012")])
    #expect(try restored.store.search("recordt1015") == [box.threadID("t1015")])
    restored.chooseScope(.all)
    #expect(restored.rows.contains { $0.id == box.threadID("t1015") })
    #expect(!restored.rows.contains { $0.id == box.threadID("t1012") })
    restored.chooseScope(.priority)
    #expect(Set(restored.rows.map(\.id)) == Set(["t5", "t45", "old", "t998"].map(box.threadID)))
    #expect(restored.overview.priorityUnread == 4)
    let historical = try #require(restored.lookup(box.threadID("t21")))
    restored.togglePin(historical)
    #expect(restored.rows.contains { $0.id == historical.id })
    let idle = try await sync(restored)
    #expect(idle.items.isEmpty && !idle.mailbox.importing)
    let dates =
        "after:\(Int(complete.earliest.timeIntervalSince1970)) before:\(second + 1)"
    #expect(listings.withLock { $0 == Array(repeating: "{in:inbox in:sent} " + dates, count: 3) })
    #expect(downloads.withLock { $0.count == total + 1 && Set($0).count == $0.count })
}
