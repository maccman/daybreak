import Foundation
import Testing

@testable import DaybreakCore

private let me = "alex@example.org"
private let kim = "kim@example.org"

private func sentInbox(_ engine: TriageEngine = .onDevice, to: [String] = [kim]) -> Inbox {
    var db = Inbox()
    let box = Mailbox(email: me, cursor: "1")
    db.mailboxes = [box]
    db.preferences.selectTriage(engine)
    db.preferences.triageSources = [.gmail]
    var post = Post("You", "Can you send the signed agreement by Friday?", mine: true, id: "sent")
    post.mail = Envelope(
        from: me, to: to, cc: [], replyTo: [], messageID: "<sent@example.org>", references: [],
        attachments: [])
    var item = Item(
        id: box.threadID("contract"), source: .gmail, sender: kim, title: "Contract",
        posts: [post], destination: .gmail(thread: "contract", to: kim, messageID: "", subject: "Contract"),
        revision: post.id)
    item.mailAccount = me
    item.unread = false
    db.merge([item])
    return db
}

private func review(action: Double = 0.95, request: Double = 0.95) -> InboxDecision {
    InboxDecision(
        attention: .action, category: .review, confidence: action, categoryConfidence: 1,
        signals: MailSignals(request: request, response: 0, priority: 0.9), actionProbability: action)
}

@Test(arguments: [TriageEngine.onDevice, .appleIntelligence])
func sentRequestsWaitWithoutChangingTheSendersInbox(_ engine: TriageEngine) async throws {
    var db = sentInbox(engine)
    let sent = db.items[0]
    let input = try #require(db.candidate(sent))
    #expect(input.sent && input.evidence.message == sent.posts[0].text)
    #expect(input.evidence.previousMessage == nil && input.evidence.gmailContext == nil)
    #expect(await db.existingMail(contacts: [], automaticSince: .distantPast) == [input])
    #expect(db.apply(review(), for: input) == true)
    let item = db.items[0]
    #expect(item.followUps.map(\.section) == [.waiting])
    #expect(item.followUps.first?.person == kim)
    #expect(!item.awaitingMe && !item.unread && item.bucket == .active)
    #expect(item.reason == sent.reason && item.priority == sent.priority && !item.isPriority(at: .now))
    #expect(item.mailSignals == nil && item.decision == nil && item.privateAsks == nil && item.requests.isEmpty)
    #expect(item.posts == sent.posts)
    db = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    #expect(db.merge([sent], arrivals: [sent.id]).isEmpty)
    #expect(db.items[0].followUps.map(\.section) == [.waiting])
    #expect(await db.existingMail(contacts: [], automaticSince: .distantPast).isEmpty)

    // A new message invalidates the prediction even before AI finishes.
    var reply = sent
    var post = Post("Kim", "Here it is. Can you countersign?", id: "reply")
    post.mail = Envelope(
        from: kim, to: [me], cc: [], replyTo: [kim], messageID: "<reply@example.org>",
        references: ["<sent@example.org>"], attachments: [])
    reply.posts.append(post)
    reply.revision = post.id
    db.merge([reply])
    #expect(db.items[0].followUps.isEmpty)
    #expect(db.apply(review(), for: input) == false)
    let next = try #require(db.candidate(db.items[0]))
    #expect(!next.sent && db.apply(review(), for: next))
    #expect(db.items[0].followUps.map(\.section) == [.yourTurn])
}

@Test func sentFYIsAndWeakPredictionsStayOutAndAreNotRequeued() throws {
    let fyi = InboxDecision(
        attention: .information, category: .update, confidence: 1, categoryConfidence: 1,
        signals: MailSignals(request: 0.99, response: 0), actionProbability: 0.95)
    for decision in [fyi, review(action: 0.40), review(request: 0.1)] {
        var db = sentInbox()
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(decision, for: input) == true)
        #expect(db.items[0].followUps.isEmpty && db.candidate(db.items[0]) == nil)
    }
}

@Test(arguments: TriageEngine.allCases.filter { !$0.runsOnMac && $0 != .local })
func cloudSentMailIsASeparateRevocablePermission(_ engine: TriageEngine) async throws {
    var db = sentInbox(engine)
    let sent = db.items[0]
    #expect(!db.preferences.reviewSentMail && db.candidate(sent) == nil)
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.preferences.reviewSentMail = true
    db = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let input = try #require(db.candidate(sent))
    #expect(await db.existingMail(contacts: [], automaticSince: .distantPast).isEmpty)
    #expect(await db.existingMail(contacts: []) == [input])
    let data = String(decoding: try JSONEncoder().encode(input.evidence), as: UTF8.self)
    #expect(!data.contains(me) && !data.contains(kim))
    var allowed = db
    #expect(allowed.apply(review(), for: input) == true)
    #expect(allowed.items[0].followUps.map(\.section) == [.waiting])
    var uncertain = db
    #expect(uncertain.apply(review(action: 0.79, request: 0.99), for: input) == true)
    #expect(uncertain.items[0].followUps.isEmpty)
    for change: (inout Inbox) -> Void in [
        { $0.preferences.reviewSentMail = false }, { $0.setPaused(true, for: $0.mailboxes[0].id) },
        { $0.items[0].posts[0].mail?.hasPasscodeHeader = true },
        { $0.items[0].posts[0].text += " Your verification code is 123456." },
        { $0.items[0].posts[0].mail?.teamReference = "internal" },
        { $0.items[0].draft = "Private draft" }, { $0.items[0].historyOnly = true },
        { $0.items[0].move(to: .closed) }, { $0.items[0].manualFollowUp = .yourTurn },
        {
            $0.preferences.triageSources = []
            $0.preferences.triageSources = [.gmail]
        },
        {
            $0.preferences.selectTriage(engine == .api ? .jev : .api)
            $0.preferences.triageSources = [.gmail]
        },
    ] {
        var copy = db
        change(&copy)
        #expect(copy.candidate(copy.items[0]) == nil)
        #expect(copy.apply(review(), for: input) == false)
    }
}

@Test func noSuggestionsForSelfTeamOrExplicitWork() throws {
    let own = sentInbox(to: [me])
    #expect(own.candidate(own.items[0]) == nil)
    var group = sentInbox()
    group.directory = [Identity(name: "Kim", handle: "kim", email: kim)]
    group.teammates = [kim]
    #expect(group.candidate(group.items[0]) == nil)
    var db = sentInbox()
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(review(), for: input) == true)
    try db.items[0].track(Ask(owner: kim, title: "Sign", due: "2027-01-02"), postID: "sent")
    let entries = db.items[0].followUps
    #expect(entries.count == 1 && entries.first?.request?.privateOnly == true)
    #expect(entries.first?.request?.ask.due == "2027-01-02")
    #expect(!db.items[0].canSetFollowUp)
    db.items[0].move(to: .closed)
    #expect(db.items[0].followUps.map(\.section) == [.waiting])
}

@Test func sentDeviceReviewOnlyScoresRecipientWork() throws {
    var db = sentInbox()
    let input = try #require(db.candidate(db.items[0]))
    var questions: [String] = []
    let decision = try Decisions.onDevice(input.evidence) { question in
        questions.append(question.name)
        if question.name == "attention" { return [0.1, 0.8, 0.1, 0] }
        #expect(question.instructions == MailSignals.sentRequestQuestion)
        return [0.05, 0.95]
    }
    #expect(questions == ["attention", "request"])
    #expect(db.apply(decision, for: input) == true)
    #expect(db.items[0].followUps.map(\.section) == [.waiting])
    for asks in [true, false] {
        for outstanding in [true, false] {
            var local = sentInbox(.appleIntelligence)
            let apple = try #require(local.candidate(local.items[0]))
            let result = AppleTriage.SentReview(asksRecipient: asks, outstanding: outstanding).decision
            #expect(local.apply(result, for: apple) == true)
            #expect((local.items[0].conversationFollowUp == .waiting) == (asks && outstanding))
        }
    }
}

@Test func mixedMailBatchKeepsTheRightQuestionForEachMessage() async throws {
    var db = sentInbox(.api)
    db.preferences.reviewSentMail = true
    let sent = try #require(db.candidate(db.items[0]))
    var incoming = db.items[0]
    incoming.posts = [Post("Kim", "Please double-check this.", id: "other")]
    incoming.revision = "other"
    incoming.id = "other"
    Triage.sort(&incoming, rules: [])
    let received = try #require(db.candidate(incoming))
    let api = Decisions(
        transport: Transport { request in
            let json = try JSON(data: #require(request.httpBody))
            let questions = json["questions"].items.filter { $0["name"].text.hasSuffix("_request") }
            #expect(
                questions.map { $0["instructions"].items.first?["text"].text.components(separatedBy: "\n").first } == [
                    MailSignals.requestQuestion, MailSignals.sentRequestQuestion,
                ])
            return Data(#"{"answers":[]}"#.utf8)
        })
    _ = try await api.classifyMail([received, sent], credential: .key("test"))
}
