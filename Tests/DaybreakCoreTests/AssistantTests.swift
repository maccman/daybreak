import Foundation
import Testing

@testable import DaybreakCore

private func notice(_ run: String, time: TimeInterval) throws -> Item {
    try AgentNotice(
        source: .claude, agent: "Nightly checks", thread: "checks", event: run,
        title: "Test status", body: "Result \(run)", date: Date(timeIntervalSince1970: time)
    ).item()
}

@Test func reportsAndDirectConversationsUseInboxBuckets() throws {
    var db = Inbox()
    let report = try notice("one", time: 1)
    var direct = Item(id: "direct", source: .codex, sender: "Codex", title: "Question", posts: [], destination: .agent)
    direct.recordAgentTurn(Post("You", "Question", mine: true), purpose: .chat, reading: true)
    db.items = [Samples.support(), direct]
    #expect(db.receive([report]) == 1)
    #expect(db.items.filter(\.inInbox).count == 3)
    #expect(db.items.filter(\.isNotification).map(\.id) == [report.id])
    #expect(direct.bucket == .active && !direct.unread)
    for bucket in [Bucket.closed, .later, .hidden] {
        db.items[2].bucket = bucket
        #expect(!db.items[2].inInbox)
    }
    db.items[2].bucket = .closed
    #expect(db.receive([try notice("two", time: 2)]) == 1)
    #expect(db.items.filter(\.inInbox).count == 3)
    #expect(db.items[2].posts.count == 2 && db.items[2].unread)
}

@Test func legacyNotesStayPrivateAcrossRecurringRuns() throws {
    var db = Inbox()
    var report = try notice("one", time: 1)
    report.unread = false
    let before = report
    report.notes = [Post("You", "Private question", mine: true), Post("Claude", "Private answer")]
    #expect(report.posts == before.posts && report.preview == before.preview)
    #expect(report.markdown == before.markdown && report.date == before.date)
    #expect(report.revision == before.revision && !report.unread && report.bucket == before.bucket)
    db.items = [report]
    db.preferences.decisionSources = [.local]
    #expect(db.candidate(report) == db.candidate(before))
    #expect(db.receive([try notice("two", time: 2)]) == 1)
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    #expect(loaded.items[0].notes.map(\.text) == ["Private question", "Private answer"])
    #expect(loaded.items[0].preview == "Result two")
    #expect(loaded.unreadNotifications == 1)
}

@Test func directRepliesPreserveExistingPrivateNotes() {
    var item = Item(id: "direct", source: .codex, sender: "Codex", title: "Question", posts: [], destination: .agent)
    item.notes = [Post("Claude", "Private answer")]
    item.recordAgentTurn(Post("Codex", "Visible reply"), purpose: .chat, reading: false)
    #expect(item.unread && item.bucket == .needs)
    #expect(item.posts.map(\.text) == ["Visible reply"])
    #expect(item.notes.map(\.text) == ["Private answer"])
    #expect(!item.markdown.contains("Private answer"))
}

@Test func privateHistoryExcludedFromDraftsAndOtherAgentRequests() {
    var item = Samples.support()
    let target = Audience.customer(postID: item.posts[0].id)
    item.write("Unsent team post", for: .team)
    item.write("Unsent customer email", for: target)
    item.draft = "Full editor text"
    let messages = item.posts
    item.notes = [Post("Claude", "Private context")]
    #expect(item.posts == messages && item.text(for: target) == "Unsent customer email")
    #expect(item.text(for: .team) == "Unsent team post" && item.draft == "Full editor text")
    for purpose in [Agent.Purpose.chat, .draft, .document] {
        let prompt = Agent.prompt(item: item, instruction: "Help", purpose: purpose, voice: "", examples: [])
        #expect(!prompt.contains("Private context"))
        #expect(prompt.contains("Full editor text") == (purpose == .draft))
        #expect(!prompt.contains("Unsent team post") && !prompt.contains("Unsent customer email"))
    }
}
