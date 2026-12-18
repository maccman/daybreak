import Foundation
import Testing

@testable import DaybreakCore

@Test func gmailCheckpointKeepsQueuedMessageIDsAndStarProvenance() throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let pending = Mailbox.Pending(
        ids: ["queued", "overlap", "oldStar"], initial: false, arrivals: ["queued": ["original"]],
        sent: ["overlap": ["sent"]], starredOnly: ["oldStar"], processed: 12, nextBatch: start)
    let changes = GmailChanges(
        cursor: "20", ids: ["a", "b", "queued"], starred: ["newStar", "queued"],
        arrivals: ["a": ["latest"], "queued": ["next"]])
    let plan = GmailImport(
        changes: changes, listedStars: ["overlap", "oldStar", "listed", "listed"], pending: pending, known: [], limit: 2
    )
    #expect(plan.ids == ["a", "b"])
    let next = try #require(plan.checkpoint(started: start))
    #expect(next.ids == ["queued", "newStar", "overlap", "oldStar", "listed"])
    #expect(next.processed == 14)
    #expect(next.arrivals == ["queued": ["original", "next"]])
    #expect(next.sent == ["overlap": ["sent"]])
    #expect(next.starredOnly == ["newStar", "oldStar", "listed"])
    #expect(next.nextBatch == start.addingTimeInterval(Service.continuationInterval))

    let resumed = GmailImport(
        changes: GmailChanges(cursor: "21", ids: ["oldStar"]), listedStars: [], pending: next, known: [], limit: 1)
    #expect(resumed.ids == ["oldStar"])
    #expect(resumed.checkpoint(started: start)?.starredOnly == ["newStar", "listed"])
}

@Test func recentHistoryUsesOnlySpareSlotsAndTracksOverlappingLiveFetches() {
    let window = DateInterval(start: .now, duration: 100)
    var history = Mailbox.RecentHistory(
        window: window, ids: ["known", "first", "next", "overlap"], nextBatch: .now)
    let original = history
    #expect(history.takeBatch(live: ["overlap"], known: ["known"], limit: 1).isEmpty)
    #expect(history == original)
    let recent = history.takeBatch(live: ["overlap"], known: ["known"], limit: 2)
    #expect(recent == ["first", "overlap"])
    #expect(history.ids == ["next", "overlap"] && history.processed == 2)
    #expect(history.takeBatch(live: [], known: ["overlap"], limit: 2) == ["next"])
    #expect(history.ids == [] && history.processed == 4)
}

@Test func exactDeliveryWinsOverBothRecentAndEarlierListings() throws {
    let mailbox = Mailbox(email: "alex@example.org", cursor: "10")
    let pending = Mailbox.Pending(
        ids: ["thread"], initial: true, arrivals: ["thread": ["arrived"]], older: true, processed: 16, nextBatch: .now)
    let plan = GmailImport(changes: GmailChanges(cursor: "11"), listedStars: [], pending: pending, known: [], limit: 8)
    let message: [String: Any] = ["id": "arrived", "labelIds": ["INBOX"]]
    let thread = try #require(Service.parseThread(JSON(["messages": [message]]), id: "thread", account: mailbox.email))
    var item = mailbox.localItem(thread)
    let fresh = plan.resolve([item], recent: ["thread"])
    #expect(fresh.arrivals == [item.id] && fresh.items == [item])
    item.revision = "different"
    let recent = plan.resolve([item], recent: ["thread"])
    #expect(recent.arrivals.isEmpty && recent.items.first?.initialGmailImport == true)
    let earlier = plan.resolve([item], recent: [])
    #expect(earlier.arrivals.isEmpty && earlier.items.first?.historyOnly == true)
    #expect(plan.checkpoint(started: .now) == nil)
}
