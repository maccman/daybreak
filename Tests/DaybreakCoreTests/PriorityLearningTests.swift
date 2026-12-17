import Foundation
import Testing

@testable import DaybreakCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86400

private func notice(
    _ id: Int, subject: String? = nil, account: String = "me@example.org",
    sender: String = "builds@example.org", score: Double = 0.8, kind: MailKind = .update
) -> Item {
    let title = subject ?? "Deployment \(id) completed"
    var post = Post("Builds", "An internal build URL.", at: now, id: "message-\(id)")
    post.mail = Envelope(
        from: sender, to: [account], cc: [], replyTo: ["different@example.org"],
        messageID: post.id, references: [], attachments: [])
    var item = Item(
        id: "gmail:\(account):\(id)", source: .gmail, sender: post.author, title: title, posts: [post],
        destination: .gmail(thread: "\(id)", to: sender, messageID: post.id, subject: title), revision: post.id)
    item.mailAccount = account
    item.bucket = .seeing
    item.priority = 2
    item.mailSignals = MailSignals(request: 0, response: 0, priority: score, kind: kind, kindConfidence: 1)
    return item
}

@Test func repeatedFeedbackChangesPriorityWithoutChangingInboxRouting() throws {
    var db = Inbox()
    let third = notice(3)
    let fourth = notice(4)
    let unrelated = notice(5, sender: "news@example.org", score: 0.78)
    db.items = [notice(1), notice(2), third, fourth, unrelated]
    let initial = db.items
    #expect(db.filtered(priorityAt: now).last == unrelated)
    #expect(db.correctPriority(initial[0], to: false, at: now) == true)
    #expect(db.filtered(priorityAt: now).first == unrelated)
    #expect(db.correctPriority(initial[1], to: false, at: now) == true)
    #expect(InboxFocus(db).includes(fourth, at: now))
    #expect(db.correctPriority(third, to: false, at: now) == true)
    let focus = InboxFocus(db)
    #expect(db.filtered(priorityAt: now) == [unrelated])
    #expect(db.items[3] == fourth && fourth.inInbox && fourth.unread)
    #expect(db.filtered().count == 5)
    let overview = InboxOverview(inbox: db, index: ConversationIndex(items: db.items, team: []), now: now)
    #expect(overview.priorityUnread == 1 && overview.unread == 5)
    let impact = focus.impact(in: db, index: ConversationIndex(items: db.items, team: []), at: now)
    #expect(impact.removed == 1 && impact.added == 0)
    #expect(focus.includes(notice(6, subject: "Deployment 6 failed"), at: now))
    #expect(focus.includes(notice(6, account: "other@example.org"), at: now))
    #expect(focus.includes(notice(6, kind: .other), at: now))
    #expect(focus.includes(notice(6, sender: "another@example.org"), at: now))
    let data = try JSONEncoder().encode(db.priorityCorrections)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("Deployment") && !text.contains("internal build") && !text.contains("different@"))
    let later = now + day
    #expect(db.correctPriority(fourth, to: true, at: later) == true)
    #expect(InboxFocus(db).includes(notice(6), at: later))
    let first = PriorityMetrics(db, from: now, until: later)
    #expect(first.removed == 3 && first.repeated == 2 && first.promoted == 0)
    let second = PriorityMetrics(db, from: later, until: later + day)
    #expect(second.promoted == 1 && second.missedByLearning == 1)
    #expect(second.unwantedByLearning == 0)
}

@Test func learningProtectsImportantMailAndHonorsRecentConflicts() {
    var db = Inbox()
    db.items = [notice(1), notice(2)]
    let first = db.items[0]
    db.correctPriority(first, to: false, at: now)
    db.emphasizePriority(first)
    db.emphasizePriority(first)
    #expect(InboxFocus(db).includes(notice(3), at: now))
    db.correctPriority(db.items[1], to: false, at: now)
    let focus = InboxFocus(db)
    #expect(!focus.includes(notice(3), at: now))
    for protect: (inout Item) -> Void in [
        { $0.pinned = true }, { $0.draft = "unsent" },
        { $0.reason = "Your rule for Builds" }, { $0.reason = "Snooze ended" },
        { $0.reason = "Request for you" }, { $0.reason = "Team reply" },
        { $0.mailSignals?.important = 0.95 },
        { $0.mailSignals = .init(request: 0.6, response: 0, priority: 0.8, kind: .update, kindConfidence: 1) },
        { $0.mailSignals = .init(request: 0, response: 0.88, priority: 0.8, kind: .update, kindConfidence: 1) },
        { $0.posts[0].mail?.hasPasscodeHeader = true },
        { $0.posts.insert(Post("You", "Following up", mine: true), at: 0) },
        {
            $0.posts[0].mail?.hints = MailHints(
                promoted: false, list: false, automated: false, important: false, starred: true)
        },
        {
            $0.bucket = .needs
            $0.priority = 4
        },
    ] {
        var item = notice(3)
        protect(&item)
        #expect(focus.assess(item, at: now).included && focus.assess(item, at: now).adjustment == 0)
    }
    // Later corrections can undo a preference without multiplying the same vote.
    #expect(db.correctPriority(first, to: true, at: now) == true)
    #expect(db.correctPriority(first, to: true, at: now) == false)
    #expect(db.priorityCorrections?.count == 2)
    #expect(InboxFocus(db).includes(notice(3), at: now))
}

@Test func positiveSenderPreferenceDecaysAndAppliesToReviewedImportsInTheSameAccount() {
    var db = Inbox()
    let box = Mailbox(email: "me@example.org", cursor: "1")
    db.mailboxes = [box]
    let examples = ["Introduction", "Next steps", "Proposal"].enumerated().map {
        notice($0.offset, subject: $0.element, score: 0.1, kind: .other)
    }
    db.items = examples
    for example in examples { #expect(db.correctPriority(example, to: true, at: now) == true) }
    var fresh = notice(9, subject: "Revised terms", score: 0.1, kind: .other)
    let focus = InboxFocus(db)
    #expect(focus.includes(fresh, at: now))
    #expect(!focus.includes(notice(10, score: 0.1), at: now))
    #expect(!focus.includes(notice(10, account: "second@example.org", score: 0.1, kind: .other), at: now))
    var corrected = db
    corrected.items.append(fresh)
    let impact = focus.impact(in: corrected, index: ConversationIndex(items: corrected.items, team: []), at: now)
    #expect(impact.added == 1 && impact.removed == 0)
    corrected.correctPriority(fresh, to: false, at: now)
    #expect(PriorityMetrics(corrected, from: now, until: now + day).unwantedByLearning == 1)
    fresh.initialGmailImport = true
    #expect(focus.includes(fresh, at: now))
    var unreviewed = fresh
    unreviewed.mailSignals = nil
    #expect(!focus.includes(unreviewed, at: now))
    #expect(!focus.includes(fresh, at: now + 8 * day))
    fresh.initialGmailImport = nil
    for age in [31.0, 61, 90] {
        let later = now + age * day
        fresh.posts[0].date = later
        #expect(!focus.includes(fresh, at: later))
    }
    #expect(focus.learning.match(fresh, at: now + 90 * day).score == 0)
    db.removeConnection(box.id)
    #expect(db.priorityCorrections?.isEmpty == true)
    #expect(!InboxFocus(db).includes(fresh, at: fresh.date))
}

@Test func priorityCorrectionPersistsAcrossRefetchButExpiresOnNewMessage() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = Persistence(url: directory.appendingPathComponent("inbox.sqlite"))
    var db = Inbox()
    let mail = notice(1)
    db.merge([mail])
    try store.save(db)
    db = try store.load()
    #expect(db.priorityCorrections == nil && db.items[0].priorityOverride == nil)
    db.correctPriority(mail, to: false, at: now)
    try store.save(db)
    db = try store.load()
    db.merge([mail])
    #expect(!InboxFocus(db).includes(db.items[0], at: now))
    #expect(db.priorityCorrections?.count == 1)
    var next = mail
    next.revision = "new"
    next.posts[0].id = next.revision
    db.merge([next])
    #expect(db.items[0].priorityOverride == nil && InboxFocus(db).includes(db.items[0], at: now))
    #expect(db.correctPriority(mail, to: false, at: now) == false)
    #expect(InboxFocus(db).learning.match(next, at: now).score == 0)
}

@Test func newHistoryMeasuresPredictionsWithoutAnOlderManualChoice() throws {
    var db = Inbox()
    let mail = notice(1)
    db.items = [mail]
    db.correctPriority(mail, to: false, at: now)
    db.priorityCorrections = nil
    #expect(db.items[0].priorityOverride == false)
    db.correctPriority(mail, to: true, at: now)
    let event = try #require(db.priorityCorrections?.last)
    #expect(event.baseline && event.personalized)
}

@Test func priorityWeighsConsequencesAndKeepsRoutineNoticesInAll() {
    var item = notice(1)
    item.mailSignals = MailSignals(
        request: 0.1, response: 0.04, automated: 0.99, important: 0.9, priority: 0.8, kind: .update, kindConfidence: 0.9
    )
    for imported in [true, false] {
        item.initialGmailImport = imported
        #expect(item.isPriority(at: now))
        var routine = item
        routine.mailSignals?.important = 0.1
        #expect(!routine.isPriority(at: now) && routine.inInbox)
        routine.mailSignals?.kind = .newsletter
        #expect(!routine.isPriority(at: now))
        var request = item
        request.mailSignals = .init(request: 0.95, response: 0, automated: 0.91, important: 0.5, priority: 0.6)
        #expect(request.isPriority(at: now))
        request.mailSignals?.priority = 0.2
        #expect(!request.isPriority(at: now))
        request.pinned = true
        #expect(request.isPriority(at: now))
    }
}

@Test func priorityGroupsOnlyRelatedAuthenticatedNoticesAndKeepsEveryThread() {
    var older = notice(1, subject: "Order 422 pending after 2 hours")
    older.posts[0].mail?.authenticated = true
    older.posts[0].date = now - 3600
    var newer = notice(2, subject: "Order 422 pending after 4 hours")
    newer.posts[0].mail?.authenticated = true
    let other = notice(3, subject: "Order 422 completed")
    let list = PriorityList([older, other, newer])
    #expect(list.rows == [newer, other])
    #expect(list.related[newer.id] == [older])
    #expect(list.visible(limit: 1, expanded: []) == [newer])
    #expect(list.visible(limit: 1, expanded: [newer.id]) == [newer, older])
    for protect: (inout Item) -> Void in [
        { $0.pinned = true }, { $0.priorityOverride = true }, { $0.draft = "My draft" },
        { $0.mailAccount = "other@example.org" }, { $0.posts[0].mail?.authenticated = false },
        {
            $0.posts[0].mail?.hints = .init(
                promoted: false, list: false, automated: true, important: false, starred: true)
        },
        { $0.posts.insert(Post("Me", "Checking", mine: true), at: 0) },
        { $0.mailSignals?.kind = .other }, { $0.title = "Order 422 failed after 4 hours" },
    ] {
        var copy = newer
        protect(&copy)
        #expect(PriorityList([older, copy]).rows.count == 2)
    }
    var signup = newer
    signup.title = "Registration for one@example.org"
    older.title = "Registration for two@example.org"
    #expect(PriorityList([signup, older]).rows.count == 1)
}

@Test func repeatedFeedbackLowersSimilarAutomatedRequestsWithoutHidingWork() {
    var db = Inbox()
    db.items = (1...4).map { id in
        var item = notice(id, subject: "Account review \(id)")
        item.mailSignals = .init(
            request: 0.91, response: 0.02, automated: 0.95, important: 0.6, priority: 0.7,
            kind: .update, kindConfidence: 0.9)
        item.initialGmailImport = true
        item.bucket = id == 4 ? .needs : .seeing
        return item
    }
    for i in 0..<3 {
        #expect(db.correctPriority(db.items[i], to: false, at: now) == true)
    }
    var next = db.items[3]
    let focus = InboxFocus(db)
    #expect(focus.includes(next, at: now) && focus.assess(next, at: now).adjustment < 0)
    next.mailSignals?.important = 0.95
    #expect(focus.assess(next, at: now).adjustment == 0)
}
