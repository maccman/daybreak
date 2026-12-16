import Foundation
import Testing

@testable import DaybreakCore

private func event(_ id: String, agent: String = "Checks", title: String = "Ready", time: TimeInterval = 1) throws
    -> Item
{
    try AgentNotice(
        source: .claude, agent: agent, thread: "main", event: id, title: title, body: "Review \(id)",
        date: Date(timeIntervalSince1970: time)
    ).item()
}

@Test func recurringRunPersistsAndReopens() throws {
    let first = try event("1", title: "Earlier subject")
    let second = try event("2", time: 2)
    var inbox = Inbox()
    #expect(inbox.receive([first, first]) == 1)
    inbox.items[0].bucket = .closed
    inbox.items[0].unread = false
    inbox.items[0].document = "Keep me"
    #expect(inbox.receive([first]) == 0)
    #expect(inbox.unreadNotifications == 0)
    #expect(inbox.items[0].bucket == .closed)
    #expect(inbox.receive([second]) == 1)
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(inbox))
    #expect(loaded.unreadNotifications == 1)
    #expect(loaded.items[0].bucket == .needs)
    #expect(loaded.items[0].document == "Keep me")
    #expect(loaded.items[0].posts.map(\.text) == ["Review 1", "Review 2"])
    #expect(loaded.filtered(search: "Earlier subject").map(\.id) == [second.id])
    #expect(loaded.items[0].title == "Ready")
    #expect(loaded.items[0].markdown.contains("Earlier subject"))
}

@Test func agentsAndOneOffsStaySeparate() throws {
    var db = Inbox()
    let a = try AgentNotice.parse(["notify", "Subject", "Message", "--agent", "My worker"]) { Data() }.item()
    let b = try AgentNotice.parse(["notify", "Subject", "Message", "--agent", "My worker"]) { Data() }.item()
    #expect(a.source == .local && a.sender == "My worker")
    #expect(a.id != b.id)
    let inputs = [a, b, try event("1"), try event("1", agent: "Different")]
    #expect(db.receive(inputs) == 4)
    #expect(db.unreadNotifications == 4)
    #expect(db.items.allSatisfy { $0.bucket == .needs && $0.priority == 3 && $0.destination == .agent })
}

@Test func conversationFiltersCombineIndependentlyOfScope() throws {
    var inbox = Inbox()
    var blocker = try event("1")
    blocker.decision = InboxDecision(attention: .urgent, category: .blocker, confidence: 1, categoryConfidence: 1)
    var read = try event("2", agent: "Pipeline")
    read.unread = false
    var update = try event("3", agent: "QA")
    update.bucket = .seeing
    inbox.items = [blocker, read, update] + Samples.make()
    var filters = InboxFilters()
    filters.reportsOnly = true
    #expect(inbox.filtered(filters: filters).count == 3)
    filters.unreadOnly = true
    #expect(inbox.filtered(filters: filters).count == 2)
    #expect(inbox.filtered(bucket: .needs, filters: filters).map(\.id) == [blocker.id])
    filters.category = .blocker
    #expect(inbox.filtered(filters: filters).map(\.id) == [blocker.id])
    filters.source = .gmail
    #expect(inbox.filtered(filters: filters).isEmpty)
    filters = .init()
    #expect(inbox.filtered(filters: filters).count == inbox.items.count)
}

@Test func respectSnoozeAndHide() throws {
    var db = Inbox()
    db.receive([try event("1")])
    db.items[0].bucket = .later
    db.items[0].wake = Date(timeIntervalSince1970: 10)
    db.receive([try event("2", time: 2)])
    #expect(db.unreadNotifications == 0)
    #expect(db.items[0].bucket == .later)
    db.wakeDue(Date(timeIntervalSince1970: 11))
    #expect(db.unreadNotifications == 1)
    db.items[0].bucket = .hidden
    db.receive([try event("3", time: 3)])
    #expect(db.items[0].bucket == .hidden)
    #expect(db.unreadNotifications == 0)
}

@Test func queueFromClosedAppAndValidateInput() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let args = [
        "notify", "--agent", "Daily", "--thread", "digest", "--source", "codex", "--title", "Build passed", "--id", "9",
    ]
    let notice = try AgentNotice.parse(args) { Data("One\nTwo 🕊".utf8) }
    try notice.enqueue(in: dir)
    try notice.enqueue(in: dir)
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    let reports = try store.reports()
    #expect(reports.count == 2)
    var inbox = Inbox()
    #expect(inbox.receive(Array(reports.values)) == 1)
    try store.save(inbox)
    var reopened = try store.load()
    #expect(reopened.receive(Array(try store.reports().values)) == 0)
    #expect(reopened.items[0].source == .codex)
    #expect(reopened.items[0].posts[0].text == "One\nTwo 🕊")
    #expect(reopened.unreadNotifications == 1)
    for bad in [
        ["notify", "X", ""], ["notify", "X\nY", "body"], ["notify", "--agent"],
        ["notify", "X", "Y", "--source", "slack"], ["notify", "X", "Y", "--thread", " "],
    ] {
        #expect(throws: Problem.self) { try AgentNotice.parse(bad) { Data() } }
    }
    #expect(throws: Problem.self) { try AgentNotice.parse(args) { Data([0xff]) } }
    #expect(throws: Problem.self) { try AgentNotice.parse(args) { Data(repeating: 65, count: 1_000_001) } }
}

@Test func noticeBatchesHandleLateAndDuplicateEventsWithoutReopeningOldWork() throws {
    var inbox = Inbox()
    let first = try event("1", time: 1)
    let second = try event("2", time: 2)
    let third = try event("3", time: 3)
    let other = try event("4", agent: "Other", time: 4)
    #expect(inbox.receive([third, first, third]) == 2)
    inbox.items[0].bucket = .closed
    inbox.items[0].unread = false
    var changed = Set<String>()
    #expect(inbox.receive([other, second, second, first], changed: &changed) == 2)
    #expect(changed == [other.id])
    #expect(inbox.items[0].posts.map(\.text) == ["Review 1", "Review 2", "Review 3"])
    #expect(inbox.items[0].revision == third.revision)
    #expect(inbox.items[0].bucket == .closed && !inbox.items[0].unread)
}

@Test func explicitAttentionSurvivesImportAndSkipsModelTriage() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = Persistence(url: dir.appendingPathComponent("inbox.sqlite"))
    let args = ["notify", "--agent", "Build", "--source", "codex", "--thread", "release"]
    let fyi = try AgentNotice.parse(args + ["--id", "1", "--attention", "fyi", "Passed", "All clear."]) { Data() }
    try fyi.enqueue(in: dir)
    try fyi.enqueue(in: dir)
    var db = Inbox()
    db.preferences.decisionSources = [.local]
    #expect(db.receive(Array(try store.reports().values)) == 1)
    try store.save(db)
    db = try store.load()
    let info = try #require(db.items.first)
    #expect(info.reportAttention == .fyi && info.priority == 2)
    #expect(info.bucket == .seeing && info.inInbox && !info.isPriority(at: .now))
    #expect(info.unread && db.candidate(info) == nil)
    #expect(!info.awaitingMe && info.trackedEntries.isEmpty)
    let action = try AgentNotice.parse(args + ["--id", "2", "--attention", "action", "Ship?", "Review QA."]) { Data() }
    db.receive([try action.item()])
    #expect(db.items.count == 1 && db.items[0].posts.count == 2)
    #expect(db.items[0].reportAttention == .action && db.items[0].priority == 3)
    #expect(db.items[0].bucket == .needs && db.items[0].isPriority(at: .now))
    #expect(db.candidate(db.items[0]) == nil)
    let automatic = try AgentNotice.parse(args + ["--id", "3", "Release", "Check results."]) { Data() }.item()
    db.receive([automatic])
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.items[0].reportAttention == nil)
    let later = try AgentNotice.parse(args + ["--id", "4", "--attention", "fyi", "Done", "Shipped."]) { Data() }
    db.receive([try later.item()])
    #expect(!db.isCurrent(input))
    #expect(db.items[0].bucket == .seeing && db.items[0].posts.count == 4)
}

@Test func explicitAttentionHonorsLocalOverridesAndNewerEvents() throws {
    var inbox = Inbox()
    var notice = AgentNotice(
        source: .local, agent: "Checks", thread: "build", event: "one", title: "Complete",
        body: "Passed", date: .now, attention: .fyi)
    inbox.rules = [Rule(.local, sender: "Checks", bucket: .needs)]
    inbox.receive([try notice.item()])
    #expect(inbox.items[0].bucket == .needs && inbox.items[0].isPriority(at: .now))
    inbox.rules = []
    inbox.items[0].bucket = .hidden
    let later = try AgentNotice.parse([
        "notify", "--thread", "build", "--agent", "Checks", "--attention", "action",
        "Review", "QA is blocked.",
    ]) { Data() }.item()
    inbox.receive([later])
    #expect(inbox.items[0].bucket == .hidden)
    inbox.items[0].bucket = .later
    notice = AgentNotice(
        source: .local, agent: "Checks", thread: "build", event: "three", title: "Done",
        body: "Released", date: Date.now.addingTimeInterval(1), attention: .fyi)
    inbox.receive([try notice.item()])
    #expect(inbox.items[0].bucket == .later && inbox.items[0].reportAttention == .fyi)
    inbox.receive([
        try AgentNotice(
            source: .local, agent: "Checks", thread: "build", event: "late", title: "Older",
            body: "Review", date: .distantPast, attention: .action
        ).item()
    ])
    #expect(inbox.items[0].reportAttention == .fyi)
}

@Test func invalidReportAttentionIsRejectedAtBothBoundaries() throws {
    for invalid in [
        ["--attention", "urgent"], ["--attention", "fyi", "--attention", "action"],
        ["--attention", "action", "--thread", "a", "--status", "success"],
    ] {
        #expect(throws: Problem.self) { try AgentNotice.parse(["notify", "Test", "Check"] + invalid) { Data() } }
    }
    var notice = try AgentNotice.parse(["notify", "--thread", "test", "--status", "failure", "Test", "Check"]) {
        Data()
    }
    notice.attention = .fyi
    #expect(throws: Problem.self) { try notice.item() }
}
