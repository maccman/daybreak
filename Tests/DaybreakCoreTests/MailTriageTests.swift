import Foundation
import Testing

@testable import DaybreakCore

private let cloudEngines = TriageEngine.allCases.filter { $0 != .local && !$0.runsOnMac }

private func incoming(
    _ title: String = "A short update", body: String = "Here is the latest.",
    from: String = "sender@example.org", labels: [String] = [], list: Bool = false,
    extraHeaders: [[String: String]] = []
) throws -> Item {
    let headers =
        [
            ["name": "From", "value": from],
            ["name": "Subject", "value": title],
            ["name": "To", "value": "me@example.org"],
        ] + (list ? [["name": "List-Unsubscribe", "value": "<https://example.org/private-token>"]] : [])
    let message: [String: Any] = [
        "id": "revision", "labelIds": ["INBOX", "UNREAD"] + labels, "internalDate": "1780000000000",
        "payload": [
            "headers": headers + extraHeaders, "mimeType": "text/plain", "body": ["data": Data(body.utf8).base64URL],
        ],
    ]
    let thread = try JSON(data: JSONSerialization.data(withJSONObject: ["messages": [message]]))
    return try #require(Service.parseThread(thread, id: "thread", account: "me@example.org"))
}

private func sorted(_ item: Item, contacts: Set<String> = []) -> Inbox {
    var inbox = Inbox()
    inbox.preferences.selectTriage(.api)
    inbox.preferences.triageSources = [.gmail]
    inbox.merge([item], contacts: contacts)
    return inbox
}

@Test func bulkHintsLeaveMailVisibleAndAvailableForReview() throws {
    for item in try [
        incoming("Shop now before it’s gone!", body: "Save 50% off. Unsubscribe"),
        incoming("Something new?", labels: ["CATEGORY_PROMOTIONS"], list: true),
        incoming("Your package has been delivered", body: "How was your delivery?", from: "no-reply@example.org"),
        incoming("This week's picks", body: "https://news.substack.com/redirect/123?code=123", list: true),
        incoming("Activity", labels: ["CATEGORY_SOCIAL"], list: true),
        incoming("Our newsletter", body: "Store news https://example.org/passcode/info Unsubscribe", list: true),
        incoming(
            "Autopay tips", body: "Prevent a failed payment with our new feature.",
            labels: ["CATEGORY_PROMOTIONS"], list: true),
        incoming("Help guide", body: "If your payment failed, try again.", labels: ["CATEGORY_PROMOTIONS"], list: true),
    ] {
        let inbox = sorted(item)
        let result = inbox.items[0]
        #expect(result.bucket == .seeing && result.unread)
        #expect(inbox.candidate(result) != nil)
        #expect(inbox.filtered(search: item.title).first?.id == item.id)
        #expect(!String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("private-token"))
    }
}

@Test func passcodeHeadersWithholdExcerptsWithoutStoringTokensOrChangingPriority() async throws {
    let body = "Utilisez 101010 pour continuer."
    let plain = try incoming("Connexion", body: body)
    let baseline = localReview(plain)
    let baselineInput = try #require(baseline.candidate(baseline.items[0]))
    for name in ["OTP-Token", "oTp-ToKeN", "One-Time-Code", "ONE-TIME-CODE"] {
        let item = try incoming(
            "Connexion", body: body,
            extraHeaders: [
                ["name": name, "value": #""101010"; origin="https://private-origin.example"; token=:cHJpdmF0ZQ==:"#]
            ])
        let data = try JSONEncoder().encode(item)
        let encoded = String(decoding: data, as: UTF8.self)
        #expect(!encoded.contains("private-origin") && !encoded.contains("cHJpdmF0ZQ"))
        let restored = try JSONDecoder().decode(Item.self, from: data)
        let local = localReview(restored)
        let input = try #require(local.candidate(local.items[0]))
        #expect(input.evidence == baselineInput.evidence)
        #expect(local.items[0].priorityRank(at: item.date) == baseline.items[0].priorityRank(at: plain.date))
        for engine in cloudEngines {
            var cloud = local
            cloud.preferences.selectTriage(engine)
            cloud.preferences.triageSources = [.gmail]
            #expect(cloud.candidate(cloud.items[0]) == nil)
            #expect(await cloud.existingMail(contacts: []).isEmpty)
        }
    }
}

@Test func refetchedPasscodeHeaderInvalidatesQueuedCloudReview() throws {
    let ordinary = try incoming(extraHeaders: [["name": "X-OTP-Token-Info", "value": "receipt"]])
    var db = sorted(ordinary)
    let queued = try #require(db.candidate(db.items[0]))
    let refreshed = try incoming(extraHeaders: [
        ["name": "OTP-Token", "value": ""], ["name": "OTP-Token", "value": "malformed"],
    ])
    var expected = db.items[0]
    expected.posts[0].mail?.hasPasscodeHeader = true
    #expect(db.merge([refreshed]).isEmpty)
    #expect(db.items[0] == expected)
    #expect(!db.isCurrent(queued))
    #expect(db.apply(routine(), for: queued) == false)
    #expect(db.merge([ordinary]).isEmpty)
    #expect(db.items[0] == expected)
}

@Test func refetchedBodyCanRevealAPasscodeBeyondAnUnchangedExcerpt() throws {
    let text = "123456 " + String(repeating: "a", count: 9000)
    var db = sorted(try incoming(body: text))
    let input = try #require(db.candidate(db.items[0]))
    let refreshed = try incoming(body: text + " Your sign-in code expires in five minutes.")
    #expect(db.merge([refreshed]).isEmpty)
    #expect(!db.isCurrent(input) && db.candidate(db.items[0]) == nil)
}

@Test func refreshingLabelsKeepsTheLocalConversationAndDoesNotQueueNewWork() throws {
    let mail = try incoming()
    var db = sorted(mail)
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(routine(automated: 0.1), for: input) == true)
    db.items[0].reason = Triage.moved
    db.items[0].bucket = .closed
    db.items[0].draft = "Keep this draft"
    db.items[0].unread = false
    db.items[0].lastReadPostID = mail.revision
    let before = db.items[0]
    let starred = try incoming(labels: ["STARRED", "IMPORTANT", "CATEGORY_PROMOTIONS"])
    #expect(db.merge([starred]).isEmpty)
    var expected = before
    expected.posts[0].mail?.hints = starred.posts[0].mail?.hints
    #expect(db.items[0] == expected && db.items[0].hasGmailStar)
    #expect(db.merge([mail]).isEmpty)
    #expect(db.items[0] == before)
    var hidden = sorted(mail)
    #expect(hidden.apply(routine(), for: input) == true)
    #expect(hidden.items[0].bucket == .hidden)
    #expect(hidden.merge([starred]).isEmpty)
    #expect(hidden.items[0].inInbox && hidden.items[0].decision == routine())
}

@Test func accessCodeNoticesStayOutOfCloudTriageEvenWithAnOlderRoute() async throws {
    for item in try [
        incoming("Your one-time passcode", from: "no-reply@example.org"),
        incoming("Account update", body: "Here is your one-time code.", from: "no-reply@example.org"),
        incoming("Welcome", body: "Your one-time\ncode is [example]", from: "no-reply@example.org"),
        incoming("Account access", body: "Your one‑time code is [example]", from: "no-reply@example.org"),
        incoming("Re: Account access", body: "Your pass code is 123456.", labels: ["STARRED"]),
        incoming("Your OTP", body: "123456", labels: ["IMPORTANT"]),
    ] {
        var db = localReview(item)
        #expect(db.items[0].inInbox && db.items[0].bucket == .seeing)
        #expect(db.candidate(db.items[0]) != nil)
        db.items[0].mailRoute = .mixed
        for provider in cloudEngines {
            db.preferences.selectTriage(provider)
            db.preferences.triageSources = [.gmail]
            #expect(db.candidate(db.items[0]) == nil)
            #expect(await db.existingMail(contacts: [item.correspondent]).isEmpty)
        }
    }
}

@Test func passcodeInURLDoesNotBlockTriageOfAnUnresolvedThread() throws {
    var db = sorted(try incoming("Notes", body: "Read more at https://example.org/passcode/info"))
    db.items[0].mailRoute = .mixed
    let input = try #require(db.candidate(db.items[0]))
    #expect(!input.evidence.message.contains("passcode"))
}

@Test func phrasingCannotSkipReviewOrManufactureUrgency() throws {
    for (subject, body) in [
        ("Account update", "Your payment failed."),
        ("Account update", "We couldn't process your payment."),
        ("Account update", "Your card was declined."),
        ("Contract", "Your signature is required by Friday."),
        ("Domain status", "Your domain will be deleted in 48 hours."),
        ("No action required", "Your subscription was renewed."),
        ("What to do if your payment failed", "Read our guide."),
        ("Payment failed", "Your payment was declined. Unsubscribe"),
        ("Please approve the budget", "Review requested"),
        ("Security alert", "Service outage"),
    ] {
        let item = try incoming(
            subject, body: body, from: "no-reply@example.org", labels: ["CATEGORY_UPDATES"], list: true)
        for db in [localReview(item), sorted(item)] {
            let mail = db.items[0]
            #expect(mail.bucket == .seeing && mail.unread && mail.mailRoute == .mixed)
            #expect(!mail.awaitingMe && db.candidate(mail) != nil)
        }
    }
}

@Test func weakSignalsOnlyQualifyForOptionalTriage() throws {
    for item in try [
        incoming("Read this before you go", body: "See https://example.org/?urgent&payment=failed"),
        incoming("Something happened", from: "no-reply@example.org"),
        incoming("Today's post", list: true),
        incoming("Our announcement", labels: ["CATEGORY_PROMOTIONS"]),
    ] {
        var inbox = sorted(item)
        #expect(inbox.items[0].bucket == .seeing)
        let input = try #require(inbox.candidate(inbox.items[0]))
        #expect(!input.evidence.message.contains("https://"))
        inbox.preferences.triageSources = [.local]
        #expect(inbox.candidate(inbox.items[0]) == nil)
    }
}

@Test(arguments: cloudEngines)
func cloudReviewsFamiliarSendersAndConversationsWithoutHidingThemAsRoutine(engine: TriageEngine) async throws {
    let sender = "alerts@example.org"
    let promo = try incoming("Our newsletter", from: sender, list: true)
    var reply = promo
    reply.id = "gmail:outgoing"
    reply.destination = .gmail(thread: "outgoing", to: sender, messageID: "", subject: reply.title)
    reply.posts[0].mine = true
    reply.posts[0].text = "Private earlier message"
    reply.posts[0].mail = Envelope(
        from: "me@example.org", to: [sender], cc: [], replyTo: [], messageID: "", references: [], attachments: [])
    var ongoing = promo
    ongoing.posts.insert(reply.posts[0], at: 0)
    for (batch, contacts) in try [
        ([promo], Set([sender.uppercased()])), ([promo, reply], []), ([ongoing], []),
        ([incoming("Re: Our newsletter")], []), ([incoming(labels: ["STARRED"])], []),
        ([incoming(labels: ["IMPORTANT"])], []),
    ] {
        var db = Inbox()
        db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        db.preferences.selectTriage(engine)
        db.preferences.triageSources = [.gmail]
        db.merge(batch, contacts: contacts)
        let input = try #require(db.candidate(db.items[0]))
        #expect(input.evidence.message == "Here is the latest.")
        #expect(input.evidence.gmailContext == nil && input.evidence.previousMessage == nil)
        #expect(await db.existingMail(contacts: contacts) == [input])
        #expect(db.apply(routine(), for: input) == true)
        #expect(db.items[0].decision == routine() && db.items[0].inInbox)
    }
}

@Test func cloudReviewStillRespectsSenderRules() throws {
    let sender = "alerts@example.org"
    let promo = try incoming("Our newsletter", from: sender, list: true)
    var db = sorted(promo, contacts: [sender])
    db.rules = [Rule(.gmail, sender: sender, bucket: .hidden, mailAccount: promo.mailAccount)]
    var next = promo
    next.revision = "next"
    db.merge([next])
    #expect(db.items[0].bucket == .hidden && db.candidate(db.items[0]) == nil)
}

@Test func newReplyInAReadConversationCanBecomeACloudFollowUp() throws {
    let prior = try incoming("Proof", body: "Earlier message")
    var db = sorted(prior, contacts: [prior.correspondent])
    db.items[0].lastReadPostID = prior.revision
    var reply = try incoming("Re: Proof", body: "Can you approve the proof?")
    reply.revision = "reply"
    reply.posts[0].id = reply.revision
    reply.posts.insert(prior.posts[0], at: 0)
    db.merge([reply])
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.message == "Can you approve the proof?" && input.evidence.previousMessage == nil)
    let result = InboxDecision(
        attention: .action, category: .review, confidence: 0.98, categoryConfidence: 0.92,
        signals: .init(request: 0.97, response: 0.02))
    #expect(db.apply(result, for: input) == true)
    #expect(db.items[0].awaitingMe && db.items[0].lastReadPostID == prior.revision)
}

private func routine(
    confidence: Double = 0.98, automated: Double? = 0.99, important: Double? = 0.01,
    request: Double = 0, response: Double = 0, category: InboxCategory = .update
) -> InboxDecision {
    InboxDecision(
        attention: .routine, category: category, confidence: confidence, categoryConfidence: 0.96,
        signals: MailSignals(request: request, response: response, automated: automated, important: important))
}

@Test func onlyHighConfidenceLowRiskAutomatedMailCanDisappear() throws {
    let original = sorted(try incoming())
    let input = try #require(original.candidate(original.items[0]))
    for decision in [
        routine(confidence: 0.94), routine(automated: 0.94), routine(important: 0.06), routine(request: 0.11),
        routine(response: 0.11), routine(automated: nil), routine(important: nil), routine(category: .blocker),
        routine(category: .decision),
    ] {
        var db = original
        #expect(db.apply(decision, for: input) == true)
        #expect(db.items[0].inInbox && db.items[0].unread)
    }
    var db = original
    #expect(db.apply(routine(), for: input) == true)
    #expect(db.items[0].bucket == .hidden && db.items[0].unread)
    #expect(db.items[0].reason == "OpenAI · Routine update")
    #expect(db.filtered(search: "latest").count == 1)
    #expect(db.apply(routine(), for: input) == false)
}

@Test func localWorkOrManualRoutingCancelsClassification() throws {
    let original = sorted(try incoming())
    let input = try #require(original.candidate(original.items[0]))
    for edit: (inout Item) -> Void in [
        { $0.draft = "reply" },
        { $0.notes = [Post("You", "Check this")] }, { $0.write("Discuss", for: .team) },
        { $0.reason = Triage.moved }, { $0.reason = "Team reply" },
    ] {
        var db = original
        edit(&db.items[0])
        #expect(db.apply(routine(), for: input) == false)
        #expect(db.items[0].inInbox)
    }
}

@Test(arguments: cloudEngines)
func openingOrPinningKeepsCloudReviewAndProtectsMail(engine: TriageEngine) async throws {
    var original = localReview(try incoming())
    original.preferences.selectTriage(engine)
    original.preferences.triageSources = [.gmail]
    let input = try #require(original.candidate(original.items[0]))
    for edit: (inout Item) -> Void in [
        { $0.pinned = true },
        {
            $0.lastReadPostID = $0.revision
            $0.unread = false
        },
    ] {
        for result in [routine(), unsolicited()] {
            var db = original
            edit(&db.items[0])
            let before = db.items[0]
            #expect(db.isCurrent(input))
            #expect(await db.existingMail(contacts: []) == [input])
            #expect(db.apply(result, for: input) == true)
            let after = db.items[0]
            #expect(after.decision == result && after.inInbox)
            #expect(after.pinned == before.pinned && after.unread == before.unread)
            if before.pinned == true {
                #expect(
                    after.reason == before.reason && after.priority == before.priority && after.bucket == before.bucket)
            }
        }
    }
}

@Test func aStarOnAnEarlierPostAndNewContactsProtectAgainstAutomaticHides() throws {
    var conversation = try incoming()
    var prior = try incoming(labels: ["STARRED"]).posts[0]
    prior.id = "earlier"
    conversation.posts.insert(prior, at: 0)
    for result in [routine(), unsolicited()] {
        var db = sorted(conversation)
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(result, for: input) == true)
        #expect(db.items[0].isPriority(at: conversation.date.addingTimeInterval(10 * 86400)))
        for contacts: Set<String>? in [nil, ["SENDER@example.org"]] {
            var fresh = sorted(try incoming())
            let queued = try #require(fresh.candidate(fresh.items[0]))
            #expect(fresh.apply(result, for: queued, contacts: contacts) == true)
            #expect(fresh.items[0].inInbox)
        }
    }
}

private func legacyHide() throws -> Item {
    var item = try incoming("Account update", body: "We couldn't process your payment.", list: true)
    item.reason = Triage.automated
    item.mailRoute = .bulk
    item.bucket = .hidden
    item.priority = 1
    return item
}

@Test func onlyDeviceCanRevisitUntouchedLegacyHides() async throws {
    var db = localReview(try incoming())
    let hidden = try legacyHide()
    db.items = [hidden]
    let inputs = await db.existingMail(contacts: [], automaticSince: hidden.date)
    let input = try #require(inputs.first)
    let alert = prediction(action: 0.98, waiting: 0.95, priority: 0.83)
    for edit: (inout Item) -> Void in [
        { $0.reason = Triage.moved }, { $0.document = "Notes" }, { $0.bucket = .closed }, { $0.bucket = .later },
        { $0.lastReadPostID = "read" }, { $0.decision = routine() }, { $0.draft = "Draft" },
        { $0.historyOnly = true }, { $0.mailSignals = routine().signals },
    ] {
        var changed = db
        edit(&changed.items[0])
        #expect(changed.apply(alert, for: input) == false)
        #expect(await changed.existingMail(contacts: []).isEmpty)
    }
    for engine in cloudEngines {
        var cloud = db
        cloud.preferences.selectTriage(engine)
        cloud.preferences.triageSources = [.gmail]
        #expect(cloud.candidate(hidden) == nil)
        #expect(await cloud.existingMail(contacts: []).isEmpty)
    }
    var quiet = db
    #expect(quiet.apply(prediction(action: 0.01, waiting: 0, priority: 0.02), for: input) == true)
    #expect(quiet.items[0].bucket == .hidden && quiet.items[0].unread)
    #expect(await quiet.existingMail(contacts: []).isEmpty)
    var news = db
    #expect(news.apply(prediction(action: 0.01, waiting: 0, priority: 0.8), for: input) == true)
    #expect(news.items[0].bucket == .seeing && news.items[0].isPriority(at: hidden.date))
    #expect(db.apply(alert, for: input) == true)
    #expect(db.items[0].awaitingMe && db.items[0].unread && db.items[0].isPriority(at: hidden.date))
    #expect(await db.existingMail(contacts: []).isEmpty)
}

@Test func refusalsIncompleteAndInvalidEvidenceFailSafely() throws {
    let complete = """
        {"answers":[
            {"type":"choice","name":"attention","choice":"routine","confidence":0.99},
            {"type":"choice","name":"category","choice":"Update","confidence":0.99},
            {"type":"choice","name":"kind","choice":"update","confidence":0.94},
            {"type":"predicate","name":"request","probability":0.01},
            {"type":"predicate","name":"response","probability":0.02},
            {"type":"predicate","name":"important","probability":0.03},
            {"type":"predicate","name":"automated","probability":0.97}
        ]}
        """
    #expect(try Decisions.decode(Data(complete.utf8), mail: true).canHide)
    for (original, replacement) in [
        ("kind", "category"), ("update", "unsupported"), ("0.94", "1.1"),
        ("automated", "important"), ("0.97", "1.01"), ("predicate", "refusal"), ("0.03", "-0.1"),
        (#",{"type":"predicate","name":"automated","probability":0.97}"#, ""),
    ] {
        let modified = complete.singleLine.replacingOccurrences(of: ", ", with: ",").replacingOccurrences(
            of: original, with: replacement)
        #expect(throws: DecisionError.invalid) { try Decisions.decode(Data(modified.utf8), mail: true) }
    }
    let missing =
        #"{"attention":"routine","category":"Update","confidence":1,"categoryConfidence":1,"signals":{"request":0,"response":0}}"#
    #expect(throws: Problem.self) { try CLITriage(agent: .codex, path: "").decode(missing, mail: true) }
    let old = try JSONDecoder().decode(InboxDecision.self, from: Data(missing.utf8))
    #expect(!old.canHide)
}

@Test func teamRepliesBringBackOnlyAutomaticHides() throws {
    var db = sorted(try incoming())
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(routine(), for: input) == true)
    var manual = db.items[0]
    manual.reason = Triage.moved
    manual.receiveTeamReply()
    #expect(manual.bucket == .hidden)
    db.items[0].receiveTeamReply()
    #expect(db.items[0].bucket == .needs && db.items[0].unread)
    #expect(db.candidate(db.items[0]) == nil)
    var promo = try legacyHide()
    #expect(promo.bucket == .hidden)
    promo.receiveTeamReply()
    #expect(promo.bucket == .needs)
}

@Test func mailEvidenceEndsOnACompleteUTF8Scalar() throws {
    let title = String(repeating: "x", count: 319) + "🌻"
    let body = String(repeating: "y", count: 1598) + "🌻"
    let db = sorted(try incoming(title, body: body))
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.subject.utf8.count == 319)
    #expect(input.evidence.message.utf8.count == 1598)
}

@Test func replyReferencesDoNotPreventCloudReview() throws {
    var message = try incoming("December edition", body: "View this post on the web at https://substack.com/redirect/1")
    message.posts[0].mail = Envelope(
        from: "sender@example.org", to: ["me@example.org"], cc: [], replyTo: [], messageID: "",
        references: ["<prior@example.org>"], attachments: [])
    let db = sorted(message)
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.message.trimmed == "View this post on the web at")
    #expect(!String(decoding: try JSONEncoder().encode(input.evidence), as: UTF8.self).contains("prior@example.org"))
}

private func existingInbox() throws -> Inbox {
    var db = Inbox()
    db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    for i in 0..<16 {
        var row = try incoming(from: "person\(i)@example.org")
        row.destination = .gmail(thread: String(i), to: row.correspondent, messageID: "", subject: row.title)
        row.posts[0].date = Date(timeIntervalSince1970: Double(i))
        db.merge([row])
    }
    return db
}

@Test func existingGmailRequiresConsentAndLeavesProtectedThreadsAlone() async throws {
    var db = try existingInbox()
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.preferences.selectTriage(.codex)
    db.preferences.triageSources = [.gmail]
    db.items[0].reason = Triage.moved
    db.items[1].bucket = .hidden
    db.items[2].bucket = .later
    db.items[3].bucket = .closed
    db.items[4].pinned = true
    db.items[5].draft = "Working draft"
    db.items[6].lastReadPostID = "read"
    db.items[7].mailAccount = "another@example.org"
    db.items[8].decision = routine()
    db.items[9].mailSignals = routine().signals
    db.items[10].write("Private", for: .team)
    db.items[11].mailRoute = .important
    db.items[12].notes = [Post("Me", "Local note")]
    let inputs = await db.existingMail(contacts: ["PERSON13@example.org"])
    #expect(inputs.map(\.id) == ["15", "14", "13", "11", "6", "4"].map(db.mailboxes[0].threadID))
    let first = try #require(inputs.first)
    #expect(db.canStillTriage(first, protectedBy: MailProtection(db, contacts: [])))
    #expect(db.canStillTriage(first, protectedBy: MailProtection(db, contacts: ["person15@example.org"])))
    db.rules = [Rule(.gmail, sender: db.items[15].correspondent, bucket: .needs, mailAccount: db.items[15].mailAccount)]
    #expect(!db.canStillTriage(first, protectedBy: MailProtection(db, contacts: [])))
    db.setPaused(true, for: db.mailboxes[0].id)
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.setPaused(false, for: db.mailboxes[0].id)
    db.preferences.selectTriage(.api)
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.preferences.triageSources = [.gmail]
    #expect(!db.canStillTriage(first, protectedBy: MailProtection(db, contacts: [])))
    db.mailboxes = []
    #expect(await db.existingMail(contacts: []).isEmpty)
}

@Test func completedExistingDecisionsSurviveReloadWithoutRebilling() async throws {
    var db = try existingInbox()
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    let inputs = await db.existingMail(contacts: [])
    try #require(inputs.count == 16)
    for input in inputs.prefix(3) {
        let decision = InboxDecision(
            attention: .routine, category: .update, confidence: 0.5, categoryConfidence: 0.5,
            signals: routine().signals)
        #expect(db.apply(decision, for: input) == true)
    }
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let remaining = await loaded.existingMail(contacts: [])
    #expect(remaining == Array(inputs.dropFirst(3)))
    #expect(loaded.items.allSatisfy { $0.inInbox && $0.unread && $0.decision == nil })
    #expect(!loaded.canStillTriage(inputs[0], protectedBy: MailProtection(loaded, contacts: [])))
    db.items[0].revision = "changed"
    #expect(!db.canStillTriage(inputs[15], protectedBy: MailProtection(db, contacts: [])))
}

@Test func deliveryHintsDoNotVetoModelJudgments() throws {
    for list in [true, false] {
        var db = localReview(try incoming("Notice", list: list))
        let item = db.items[0]
        #expect(item.isPriority(at: item.date) == !list)
        let input = try #require(db.candidate(item))
        var info = db
        #expect(info.apply(prediction(action: 0.02, waiting: 0, priority: 0.66), for: input) == true)
        #expect(info.items[0].isPriority(at: item.date) && !info.items[0].awaitingMe)
        #expect(db.apply(prediction(action: 0.84, waiting: 0.95, priority: 0.65), for: input) == true)
        #expect(db.items[0].isPriority(at: item.date) && db.items[0].awaitingMe)
    }
}

@Test func importedPriorityUsesRelevanceIndependentlyOfFollowUpState() throws {
    let box = Mailbox(email: "me@example.org", cursor: "1")
    var mail = try box.localItem(incoming())
    mail.posts[0].mail?.authenticated = true
    var db = Inbox()
    db.mailboxes = [box]
    db.directory = [Identity(email: mail.correspondent)]
    db.teammates = [mail.correspondent]
    db.preferences.selectTriage(.onDevice)
    db.preferences.triageSources = [.gmail]
    db.merge([mail], initial: true)
    let input = try #require(db.candidate(db.items[0]))
    let focus = InboxFocus(db)
    #expect(!focus.includes(db.items[0], at: mail.date))
    var info = db
    #expect(info.apply(prediction(action: 0.05, waiting: 0.03, priority: 0.99), for: input) == true)
    #expect(focus.includes(info.items[0], at: mail.date))
    #expect(!info.items[0].awaitingMe)
    #expect(db.apply(prediction(action: 0.99, waiting: 0.99, priority: 0.99), for: input) == true)
    #expect(db.items[0].inInbox && db.items[0].awaitingMe)
    #expect(focus.includes(db.items[0], at: mail.date))
    #expect(!focus.includes(db.items[0], at: mail.date - 1))
    #expect(!focus.includes(db.items[0], at: mail.date + 7 * 86400 + 1))
    for change: (inout Item) -> Void in [
        { $0.priorityOverride = false }, { $0.posts[0].mine = true },
        { $0.bucket = .later }, { $0.bucket = .closed }, { $0.historyOnly = true },
    ] {
        var item = db.items[0]
        change(&item)
        #expect(!focus.includes(item, at: mail.date))
    }
    db.items[0].ignoredSuggestion = db.items[0].revision
    db.items[0].followUpRevision = nil
    #expect(!db.items[0].awaitingMe && focus.includes(db.items[0], at: mail.date))
    db.items[0].receiveTeamReply(isNew: false)
    #expect(focus.includes(db.items[0], at: mail.date))
    db.items[0].receiveTeamReply()
    #expect(focus.includes(db.items[0], at: mail.date))
}

@Test func legacySavedFlagDoesNotChangePriorityOrTriage() throws {
    let db = localReview(try incoming())
    let original = db.items[0]
    let data = try JSONEncoder().encode(StoredThread(item: original))
    var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(legacy["saved"] as? Bool == false)
    legacy["saved"] = true
    let restored = try JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(restored == original)
    #expect(!restored.isPriority(at: original.date.addingTimeInterval(8 * 86400)))
    #expect(db.candidate(restored) != nil)
}

@Test func olderMailInPriorityNeedsExplicitUserActivity() throws {
    var db = sorted(try incoming())
    let now = db.items[0].date.addingTimeInterval(8 * 86400)
    #expect(!db.items[0].isPriority(at: now))
    db.items[0].pinned = true
    #expect(db.items[0].isPriority(at: now))
    db.items[0].pinned = nil
    db.items[0].bucket = .later
    db.items[0].wake = now
    db.wakeDue(now)
    #expect(db.items[0].isPriority(at: now))
}

@Test func rankUsesContinuousRelevanceRatherThanOfferWords() throws {
    var db = localReview(try incoming("Holiday sale ends tonight", labels: ["CATEGORY_PROMOTIONS"]))
    let when = db.items[0].date
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(prediction(action: 0, waiting: 0, priority: 0.73), for: input) == true)
    let ranked = db.items[0]
    var other = ranked
    other.title = "Contract terms"
    other.posts[0].text = "Can you please approve by Friday?"
    other.posts[0].mail?.hints = nil
    #expect(ranked.priorityRank(at: when) == other.priorityRank(at: when))
    other.mailSignals?.priority = 0.72
    #expect(ranked.priorityRank(at: when) > other.priorityRank(at: when))
    other.draft = "Reviewing"
    #expect(ranked.priorityRank(at: when) < other.priorityRank(at: when))
}

private func localReview(_ item: Item) -> Inbox {
    let box = Mailbox(email: "me@example.org", cursor: "1")
    var db = sorted(box.localItem(item))
    db.mailboxes = [box]
    db.preferences.selectTriage(.onDevice)
    db.preferences.triageSources = [.gmail]
    return db
}

private func prediction(action: Double, waiting: Double, priority: Double) -> InboxDecision {
    InboxDecision(
        attention: action >= 0.5 ? .action : .routine, category: .update, confidence: 0.45,
        categoryConfidence: 0.3, signals: .init(request: waiting, response: 0.01, priority: priority),
        actionProbability: action)
}

@Test func importantLabelDoesNotTurnSubscriptionsIntoRequests() async throws {
    for (label, subject) in [
        ("CATEGORY_PROMOTIONS", "What do you think?"), ("CATEGORY_UPDATES", "Weekly news"),
    ] {
        var mail = try incoming(
            subject, body: "Please confirm by Friday. How did we do?",
            labels: ["IMPORTANT", label], list: true)
        mail.posts.insert(mail.posts[0], at: 0)
        var db = localReview(mail)
        #expect(db.items[0].inInbox && db.items[0].bucket == .seeing)
        #expect(!db.items[0].isPriority(at: mail.date))
        let candidates = await db.existingMail(contacts: [mail.correspondent], automaticSince: mail.date)
        let input = try #require(candidates.first)
        #expect(input.evidence.gmailContext?.contains("mailing list") == true)
        #expect(input.evidence.previousMessage != nil)
        let encoded = String(decoding: try JSONEncoder().encode(input.evidence), as: UTF8.self)
        #expect(!encoded.contains("mailing list") && !encoded.contains("previousMessage"))
        #expect(db.apply(prediction(action: 0.96, waiting: 0.97, priority: 0.02), for: input) == true)
        #expect(!db.items[0].awaitingMe && !db.items[0].isPriority(at: mail.date))
        #expect(db.items[0].inInbox && db.items[0].unread)
        #expect(await db.existingMail(contacts: []).isEmpty)
    }
    let starred = try incoming("Digest", labels: ["STARRED", "CATEGORY_PROMOTIONS"], list: true)
    let db = localReview(starred)
    #expect(db.items[0].isPriority(at: starred.date) && !db.items[0].awaitingMe)
}

@Test func deviceReviewSeparatesPriorityFromWaitingAndCanOverruleLocalPredictions() throws {
    let question = try incoming("Any ideas?", labels: ["IMPORTANT"])
    var db = localReview(question)
    #expect(db.items[0].bucket == .seeing && !db.items[0].awaitingMe)
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(prediction(action: 0.04, waiting: 0.03, priority: 0.01), for: input) == true)
    #expect(db.items[0].bucket == .seeing && !db.items[0].isPriority(at: question.date))

    let unmarked = try incoming("Notes", body: "Here are the revised terms.")
    db = localReview(unmarked)
    let info = try #require(db.candidate(db.items[0]))
    #expect(db.apply(prediction(action: 0.06, waiting: 0.04, priority: 0.92), for: info) == true)
    #expect(db.items[0].isPriority(at: unmarked.date) && !db.items[0].awaitingMe)

    let alert = try incoming("Account status", labels: ["CATEGORY_UPDATES"])
    db = localReview(alert)
    let problem = try #require(db.candidate(db.items[0]))
    #expect(db.apply(prediction(action: 0.98, waiting: 0.95, priority: 0.89), for: problem) == true)
    #expect(db.items[0].decision == nil)
    #expect(db.items[0].isPriority(at: alert.date) && db.items[0].awaitingMe)
    let loaded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    #expect(loaded.items[0].awaitingMe)
    var next = alert
    next.revision = "updated"
    db.merge([next])
    #expect(!db.items[0].awaitingMe)
    #expect(db.apply(prediction(action: 1, waiting: 1, priority: 1), for: problem) == false)
}

@Test func automaticReviewStartsWithPersonalThreadsWhileManualReviewKeepsDateOrder() async throws {
    let personal = try incoming("Notes")
    var update = try incoming("Weekly news", labels: ["IMPORTANT", "CATEGORY_PROMOTIONS"], list: true)
    update.destination = .gmail(thread: "newsletter", to: update.correspondent, messageID: "", subject: update.title)
    update.posts[0].date = personal.date.addingTimeInterval(60)
    var db = localReview(personal)
    db.merge([update])
    let automatic = await db.existingMail(contacts: [], automaticSince: personal.date)
    let manual = await db.existingMail(contacts: [])
    let box = db.mailboxes[0]
    #expect(automatic.map(\.id) == [box.threadID("thread"), box.threadID("newsletter")])
    #expect(manual.map(\.id) == [box.threadID("newsletter"), box.threadID("thread")])
}

@Test func privateHistoryPassCannotRunOnCloudOrChangeUserChoices() async throws {
    let mail = try incoming("Review", body: "Please review the agreement.")
    var db = localReview(mail)
    db.items[0].lastReadPostID = mail.revision
    let inputs = await db.existingMail(contacts: [], automaticSince: mail.date)
    let input = try #require(inputs.first)
    #expect(await db.existingMail(contacts: [], automaticSince: mail.date.addingTimeInterval(1)).isEmpty)
    for edit: (inout Item) -> Void in [
        { $0.document = "Notes" }, { $0.draft = "Started" }, { $0.bucket = .later },
        { $0.reason = Triage.moved }, { $0.reason = "Team reply" }, { $0.posts[0].mine = true },
        { $0.historyOnly = true }, { $0.ignoredSuggestion = $0.revision },
    ] {
        var changed = db
        edit(&changed.items[0])
        #expect(changed.apply(prediction(action: 1, waiting: 1, priority: 1), for: input) == false)
    }
    for engine in cloudEngines {
        db.preferences.selectTriage(engine)
        db.preferences.triageSources = [.gmail]
        #expect(await db.existingMail(contacts: [], automaticSince: mail.date).isEmpty)
        #expect(!db.isCurrent(input))
    }
}

@Test func deviceReviewCanCorrectOldKeywordRequests() async throws {
    var db = localReview(try incoming("No action required", labels: ["CATEGORY_UPDATES", "IMPORTANT"], list: true))
    db.items[0].mailRoute = .urgent
    db.items[0].bucket = .needs
    db.items[0].priority = 4
    db.items[0].reason = "Time-sensitive request"
    let item = db.items[0]
    let inputs = await db.existingMail(contacts: [])
    let input = try #require(inputs.first)
    #expect(db.apply(prediction(action: 0.02, waiting: 0, priority: 0.01), for: input) == true)
    #expect(db.items[0].bucket == .seeing && !db.items[0].isPriority(at: item.date))
    #expect(db.items[0].posts == item.posts && db.items[0].unread == item.unread)
    #expect(await db.existingMail(contacts: []).isEmpty)
}

@Test(arguments: [
    #"<a href="https://example.org/unsubscribe/unique-token">Settings</a>"#,
    #"<a href="https://example.org/unique-token"><span style="color:blue">Unsubscribe</span></a>"#,
])
func unsubscribeLinkInHTMLIsASignalEvenWhenLinkTextIsGeneric(_ html: String) throws {
    let data = Data(html.utf8).base64URL
    let thread = try JSON(
        data: Data(
            """
            {"messages":[{"id":"sample","labelIds":["INBOX","IMPORTANT"],"payload":{
              "headers":[{"name":"From","value":"any@example.org"},{"name":"Subject","value":"Curious?"}],
              "mimeType":"text/html","body":{"data":"\(data)"}}}]}
            """.utf8))
    let item = try #require(Service.parseThread(thread, id: "sample", account: "me@example.org"))
    #expect(item.hasUnsubscribeLink)
    #expect(!item.preview.contains("unique-token"))
    let db = localReview(item)
    #expect(db.items[0].mailKind == .newsletter)
    #expect(!db.items[0].isPriority(at: item.date))
    #expect(db.candidate(db.items[0])?.evidence.gmailContext?.contains("unsubscribe link") == true)
}

@Test(arguments: cloudEngines)
func oldCloudConsentDoesNotExpandToMoreGmail(engine: TriageEngine) async throws {
    var db = try existingInbox()
    db.preferences.selectTriage(engine)
    if engine == .geminiOAuth { db.preferences.geminiProject = "daybreak-test" }
    db.preferences.triageSources = [.gmail, .local]
    let current = try #require(db.candidate(db.items[0]))
    let data = try JSONEncoder().encode(db.preferences)
    var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old.removeValue(forKey: "cloudGmailConsent")
    db.preferences = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: old))
    #expect(db.preferences.needsGmailConsent)
    #expect(db.preferences.triageSources == [.local])
    #expect(!db.isCurrent(current))
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.preferences.triageSources?.insert(.gmail)
    #expect(db.isCurrent(current))
    #expect(!db.preferences.needsGmailConsent)
}

@Test func unsubscribeDetectionRequiresALinkOrListHeader() throws {
    for body in ["Unsubscribe from these emails?", "Please help me unsubscribe from the digest."] {
        let db = localReview(try incoming(body: body))
        #expect(!db.items[0].hasAutomationHints)
    }
    for body in ["https://example.com/opt-out?id=123", "mailto:unsubscribe@example.com", "https://a.org/unsubscribe"] {
        let db = localReview(try incoming(body: body))
        #expect(db.items[0].hasUnsubscribeLink)
        #expect(db.candidate(db.items[0])?.evidence.gmailContext?.contains("unsubscribe link") == true)
        let cloud = sorted(try incoming(body: body))
        let evidence = try #require(cloud.candidate(cloud.items[0])?.evidence)
        #expect(!evidence.message.contains(body) && evidence.gmailContext == nil)
    }
}

@Test func codeDescriptionBeyondOutgoingExcerptStillStaysLocal() throws {
    for body in [
        String(repeating: "x", count: 1580) + " 654321 is your one-time code.",
        "654321 " + String(repeating: "x", count: 10000) + " Your one-time code expires soon.",
        "654321\n\n-- \nEnter the verification code above.",
    ] {
        let db = sorted(try incoming("Account", body: body))
        #expect(db.candidate(db.items[0]) == nil)
    }
}

@Test func localSectionsUseDeliveryEvidenceWithoutChangingRouting() throws {
    let link = "https://example.org/unsubscribe/unique"
    let cases: [(Item, MailKind)] = try [
        (incoming(list: true), .newsletter),
        (incoming(body: link), .newsletter),
        (incoming(labels: ["CATEGORY_PROMOTIONS"]), .promotion),
        (incoming(body: link, labels: ["CATEGORY_PROMOTIONS"], list: true), .promotion),
        (incoming(extraHeaders: [["name": "List-ID", "value": "Design Weekly"]]), .newsletter),
        (incoming(labels: ["CATEGORY_UPDATES"], list: true), .update),
        (incoming(labels: ["CATEGORY_SOCIAL"]), .update),
        (incoming(body: link, extraHeaders: [["name": "Auto-Submitted", "value": "auto-generated"]]), .update),
        (incoming("Re: Our newsletter", body: link), .other),
        (incoming("Newsletter", body: "Can you help me unsubscribe?"), .other),
        (incoming(), .other),
    ]
    for (message, expected) in cases {
        var db = Inbox()
        db.merge([message])
        let item = db.items[0]
        #expect(item.mailKind == expected)
        #expect(item.bucket == .seeing && item.unread && db.candidate(item) == nil)
        db.items[0].lastReadPostID = item.revision
        db.items[0].unread = false
        #expect(db.items[0].mailKind == expected)
    }
    let newsletter = try incoming(body: link)
    #expect(sorted(newsletter, contacts: [newsletter.correspondent]).items[0].mailKind == .other)
    var legacy = newsletter
    legacy.posts[0].mail?.hints = nil
    #expect(sorted(legacy).items[0].mailKind == .newsletter)
}

@Test func mailKindIsIndependentOfCategoryAndDoesNotOverrideActionOrUserChoices() throws {
    let original = sorted(try incoming("Friday edition", labels: ["CATEGORY_UPDATES"]))
    let input = try #require(original.candidate(original.items[0]))
    #expect(original.items[0].mailKind == .update)
    for (kind, confidence, expected) in [
        (MailKind.newsletter, 0.7, MailKind.newsletter), (.newsletter, 0.69, .update), (.other, 0.92, .other),
    ] {
        var db = original
        let result = InboxDecision(
            attention: .information, category: .other, confidence: 0.9, categoryConfidence: 0.2,
            signals: .init(
                request: 0, response: 0, automated: 0.9, important: 0, kind: kind, kindConfidence: confidence))
        #expect(db.apply(result, for: input) == true)
        #expect(db.items[0].decision == nil && db.items[0].mailKind == expected)
        let restored = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
        #expect(restored.items[0].mailKind == expected)
    }
    var db = original
    let alert = InboxDecision(
        attention: .action, category: .finance, confidence: 0.97, categoryConfidence: 0.9,
        signals: .init(request: 0.97, response: 0, automated: 1, important: 1, kind: .update, kindConfidence: 1))
    #expect(db.apply(alert, for: input) == true)
    #expect(db.items[0].mailKind == .other && db.items[0].awaitingMe)
    #expect(db.items[0].isPriority(at: db.items[0].date))

    for bucket in [Bucket.seeing, .hidden, .needs] {
        var ruled = Inbox()
        ruled.rules = [Rule(.gmail, phrase: "Friday", bucket: bucket, mailAccount: original.items[0].mailAccount)]
        ruled.merge(original.items)
        #expect(ruled.items[0].mailKind == .other)
    }
}

@Test func routineMailRemainsDiscoverableAfterCloudTriageUntilManuallyMoved() throws {
    var db = sorted(try incoming(list: true))
    let input = try #require(db.candidate(db.items[0]))
    var receipt = routine(category: .finance)
    receipt.signals?.kind = .update
    receipt.signals?.kindConfidence = 0.99
    #expect(db.apply(receipt, for: input) == true)
    let item = db.items[0]
    #expect(item.bucket == .hidden && item.mailKind == .update && item.unread)
    let index = ConversationIndex(items: db.items, team: db.team)
    let overview = InboxOverview(inbox: db, index: index)
    #expect(overview.updatesUnread == 1 && overview.newslettersUnread == 0 && overview.unread == 0)
    for edit: (inout Item) -> Void in [
        { $0.reason = Triage.moved }, { $0.historyOnly = true }, { $0.source = .github },
        { $0.bucket = .later }, { $0.bucket = .closed }, { $0.receiveTeamReply() },
        { $0.posts.insert(Post("You", "Thanks", mine: true), at: 0) },
    ] {
        var changed = item
        edit(&changed)
        #expect(changed.mailKind == .other)
    }
    var next = try incoming("New reply")
    next.revision = "second"
    db.merge([next])
    #expect(db.items[0].mailKind == .other && db.items[0].mailSignals == nil)
    #expect(db.apply(receipt, for: input) == false)
}

@Test func previousTriageCanPopulateSectionsWithoutResubmission() async throws {
    var db = localReview(try incoming())
    db.items[0].mailSignals = routine().signals
    #expect(db.items[0].mailKind == .update)
    db.items[0].mailSignals = .init(request: 0, response: 0, priority: 0.03)
    db.items[0].decision = .init(attention: .routine, category: .update, confidence: 0.96, categoryConfidence: 0.88)
    #expect(db.items[0].mailKind == .update)
    #expect(await db.existingMail(contacts: []).isEmpty)
    db.items[0].posts[0].mail?.hints?.unsubscribe = true
    #expect(db.items[0].mailKind == .newsletter)
    db.items[0].mailSignals?.automated = 0.02
    #expect(db.items[0].mailKind == .other)
}

private func unsolicited(_ confidence: Double = 0.96) -> InboxDecision {
    // Even a personalized pitch can contain a direct question.
    InboxDecision(
        attention: .action, category: .task, confidence: 0.98, categoryConfidence: 0.92,
        signals: .init(request: 0.97, response: 0.02, priority: 0.95, kind: .outreach, kindConfidence: confidence))
}

@Test func clearColdPitchGoesToPromotionsAndCanBeRecovered() throws {
    let mail = try incoming("Museum platform", body: "We're raising a seed round. Are you free for an introduction?")
    for engine in TriageEngine.allCases where engine != .local {
        var db = localReview(mail)
        db.preferences.selectTriage(engine)
        db.preferences.triageSources = [.gmail]
        let input = try #require(db.candidate(db.items[0]))
        var pitch = unsolicited()
        if engine.runsOnMac { pitch.actionProbability = 0.99 }
        #expect(db.apply(pitch, for: input) == true)
        let row = db.items[0]
        #expect(row.bucket == .promotions && row.unread && row.reason == Triage.coldOutreach)
        #expect(row.followUpRevision == nil && row.mailKind == .promotion && !row.isPriority(at: row.date))
        let counts = InboxOverview(inbox: db, index: ConversationIndex(items: db.items, team: []))
        #expect(counts.promotionsUnread == 1 && db.filtered(bucket: .hidden).isEmpty)
        #expect(
            counts.unread == 0 && counts.awaitingMe == 0 && counts.newslettersUnread == 0 && counts.updatesUnread == 0)
        #expect(db.filtered(search: "Museum").first?.id == row.id)
        #expect(db.candidate(row) == nil)
        db.items[0].receiveTeamReply()
        #expect(db.items[0].bucket == .needs)
    }
}

@Test func previousOutreachOptOutNoLongerOverridesGmailTriage() throws {
    var db = sorted(try incoming("Introduction", body: "We're raising a seed round. Are you free for a call?"))
    let data = try JSONEncoder().encode(db.preferences)
    var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old["hideColdOutreach"] = false
    db.preferences = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: old))
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(unsolicited(), for: input) == true)
    #expect(db.items[0].bucket == .promotions)
    let saved = try JSONEncoder().encode(db.preferences)
    #expect(!String(decoding: saved, as: UTF8.self).contains("hideColdOutreach"))
}

@Test func firstContactAndUncertainOutreachRemainVisible() throws {
    let mail = try incoming("Interested in a license", body: "Could you send us a quote?")
    var customer = unsolicited()
    customer.signals?.kind = .other
    var answer = unsolicited()
    answer.signals = .init(request: 0.97, response: 0.97, kind: .outreach, kindConfidence: 0.99)
    for decision in [customer, unsolicited(0.84), answer] {
        var db = sorted(mail)
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(decision, for: input) == true)
        #expect(db.items[0].awaitingMe)
    }
}

@Test func coldPitchPredictionCannotOverrideLocalRelationshipOrStar() throws {
    let original = try incoming()
    var sent = original
    sent.id = "gmail:other"
    sent.destination = .gmail(thread: "other", to: sent.correspondent, messageID: "", subject: sent.title)
    sent.posts[0].mine = true
    sent.posts[0].mail = Envelope(
        from: "me@example.org", to: [], cc: ["Sender@Example.org"], replyTo: [], messageID: "", references: [],
        attachments: [])
    var exchange = original
    exchange.posts.insert(sent.posts[0], at: 0)
    var contact = localReview(original)
    contact.items = []
    contact.merge([original], contacts: ["SENDER@example.org"])
    var batch = localReview(original)
    batch.items = []
    batch.merge([original, sent])
    for var db in try [
        contact, batch, localReview(exchange), localReview(incoming(labels: ["STARRED"])),
        localReview(incoming("Your verification code")),
    ] {
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(unsolicited(), for: input) == true)
        #expect(db.items[0].inInbox)
    }

    var db = sorted(original)
    let queued = try #require(db.candidate(db.items[0]))
    for contacts: Set<String>? in [nil, ["Sender@example.org"]] {
        var updated = db
        #expect(updated.apply(unsolicited(), for: queued, contacts: contacts) == true)
        #expect(updated.items[0].inInbox)
    }
    db.merge([sent])
    #expect(db.apply(unsolicited(), for: queued) == true)
    #expect(db.items[0].inInbox)
}

private func pitchWithAttachment() throws -> Inbox {
    var item = try incoming("Museum platform", body: "We are raising funds. https://example.org/private-token")
    item.posts[0].mail = Envelope(
        from: "sender@example.org", to: ["me@example.org"], cc: [], replyTo: [], messageID: "", references: [],
        attachments: [MailPart(id: "secret", name: "deck.pdf", size: 6, bytes: Data("secret".utf8))])
    var db = localReview(item)
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    return db
}

@Test func attachmentPitchUsesCloudExcerptsWithoutCompetingLocalReview() async throws {
    var db = try pitchWithAttachment()
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.subject == "Museum platform")
    #expect(input.evidence.message.trimmed == "We are raising funds.")
    #expect(await db.existingMail(contacts: []) == [input])
    #expect(await db.outreachCandidates(since: .distantPast, contacts: []).isEmpty)
    #expect(db.apply(unsolicited(), for: input) == true)
    #expect(db.items[0].bucket == .promotions && db.items[0].reason == Triage.coldOutreach)
}

@Test func previousAttachmentPredictionGetsOnlyOnePrivateTextReview() async throws {
    var db = try pitchWithAttachment()
    db.items[0].mailSignals = routine().signals
    #expect(await db.outreachCandidates(since: .distantPast, contacts: ["sender@example.org"]).isEmpty)
    let inputs = await db.outreachCandidates(since: .distantPast, contacts: [])
    let input = try #require(inputs.first)
    #expect(input.text.trimmed == "Museum platform\n\nWe are raising funds.")
    var declined = db
    declined.applyOutreach(false, for: input, contacts: [])
    #expect(declined.items[0].inInbox)
    #expect(await declined.outreachCandidates(since: .distantPast, contacts: []).isEmpty)
    db.applyOutreach(true, for: input, contacts: [])
    #expect(db.items[0].bucket == .promotions && db.items[0].unread)
    #expect(db.items[0].posts[0].mail?.attachments.first?.bytes == Data("secret".utf8))
    db.items[0].bucket = .seeing
    db.items[0].reason = Triage.moved
    #expect(await db.outreachCandidates(since: .distantPast, contacts: []).isEmpty)
}

@Test func privatePitchReviewRechecksConsentAndLocalChanges() async throws {
    var db = try pitchWithAttachment()
    db.items[0].mailSignals = routine().signals
    let inputs = await db.outreachCandidates(since: .distantPast, contacts: [])
    let input = try #require(inputs.first)
    let changes: [(inout Inbox) -> Void] = [
        { $0.preferences.triageSources = [] },
        { $0.setPaused(true, for: $0.mailboxes[0].id) }, { $0.preferences.selectTriage(.local) },
        { $0.items[0].draft = "Sure!" }, { $0.items[0].revision = "new" },
        { $0.items[0].reason = Triage.moved }, { $0.items[0].bucket = .later },
        { $0.rules = [Rule(.gmail, sender: "sender@example.org", bucket: .seeing, mailAccount: "me@example.org")] },
    ]
    for change in changes {
        var updated = db
        change(&updated)
        let prior = updated.items
        updated.applyOutreach(true, for: input, contacts: [])
        #expect(updated.items == prior)
    }
    var updated = db
    updated.applyOutreach(true, for: input, contacts: ["sender@example.org"])
    #expect(updated.items == db.items)
}

@Test func legacyPitchReviewStaysLocalAndClearsObsoleteFollowUp() async throws {
    var db = localReview(try incoming())
    let queued = try #require(db.candidate(db.items[0]))
    #expect(db.apply(prediction(action: 0.95, waiting: 0.99, priority: 0.9), for: queued) == true)
    #expect(db.items[0].awaitingMe)
    let inputs = await db.outreachCandidates(since: .distantPast, contacts: [])
    let input = try #require(inputs.first)
    db.applyOutreach(true, for: input, contacts: [])
    #expect(db.items[0].bucket == .promotions && !db.items[0].awaitingMe)
    #expect(await db.existingMail(contacts: []).isEmpty)
}

@Test func buyerInquiriesAndExistingRelationshipsAreProtectedEvenWhenMistakenForAPitch() async throws {
    for body in [
        "We are evaluating your software. Do you do demonstrations?",
        "Can I see a demo of your service?",
        "Could you send a quote for one of your products?",
        "Thanks for your early investment. We are raising again this quarter.",
        "As an existing customer, you can renew next month.",
        "Thank you for backing us last year. The latest report is attached.",
    ] {
        var db = sorted(try incoming("Sales", body: body))
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(unsolicited(), for: input) == true)
        #expect(db.items[0].awaitingMe)
        var attached = try pitchWithAttachment()
        attached.items[0].mailSignals = routine().signals
        attached.items[0].posts[0].text = body
        #expect(await attached.outreachCandidates(since: .distantPast, contacts: []).isEmpty)
    }
    #expect(
        !MailRoute.protectFromOutreach(subject: "Quick question", message: "Can I give you a demo of our software?"))
}

@Test func lateAIResultsRespectBothPriorityCorrectionsWithoutHidingOrChangingProviderEvidence() throws {
    for result in [routine(), unsolicited()] {
        for priority in [true, false] {
            let item = try incoming(list: priority)
            var db = sorted(item)
            let input = try #require(db.candidate(db.items[0]))
            #expect(db.correctPriority(db.items[0], to: priority, at: item.date) == true)
            #expect(db.candidate(db.items[0]) == input)
            #expect(db.apply(result, for: input) == true)
            #expect(db.items[0].inInbox && db.items[0].unread)
            #expect(InboxFocus(db).includes(db.items[0], at: item.date) == priority)
        }
    }
}

@Test func promotionsDistinguishCampaignsFromEditorialAndTransactionalMail() throws {
    let labeled = try incoming(labels: ["CATEGORY_PROMOTIONS"], list: true)
    for (kind, expected) in [
        (MailKind.update, MailKind.update), (.newsletter, .newsletter), (.other, .other), (.promotion, .promotion),
    ] {
        var db = sorted(labeled)
        #expect(db.items[0].mailKind == .promotion && db.items[0].inInbox)
        var decision = routine()
        decision.signals?.kind = kind
        decision.signals?.kindConfidence = 0.95
        let input = try #require(db.candidate(db.items[0]))
        #expect(db.apply(decision, for: input) == true)
        let row = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(db.items[0]))
        #expect(row.mailKind == expected && row.unread)
        #expect(row.bucket == (kind == .promotion ? .promotions : .hidden))
    }

    // A campaign without a Gmail label is discoverable even if it doesn't
    // qualify for automatic filtering. A real request still takes precedence.
    let original = sorted(try incoming("Save 20% on your next order"))
    let input = try #require(original.candidate(original.items[0]))
    for (kindConfidence, expected) in [(0.7, MailKind.promotion), (0.69, .other)] {
        var db = original
        let result = InboxDecision(
            attention: .information, category: .other, confidence: 0.9, categoryConfidence: 0.4,
            signals: .init(request: 0, response: 0, kind: .promotion, kindConfidence: kindConfidence))
        #expect(db.apply(result, for: input) == true)
        #expect(db.items[0].inInbox && db.items[0].mailKind == expected)
    }
    var db = original
    var action = unsolicited()
    action.signals?.kind = .promotion
    #expect(db.apply(action, for: input) == true)
    #expect(db.items[0].awaitingMe && db.items[0].mailKind == .other)
}

@Test func upgradeRecoversFilteredPitchesAndOlderCampaignsWithoutResubmission() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    var db = localReview(try incoming("Introduction"))
    var pitch = db.items[0]
    pitch.bucket = .hidden
    pitch.reason = Triage.coldOutreach
    pitch.mailSignals = unsolicited().signals
    var backfill = pitch
    backfill.id = "backfill"
    backfill.mailSignals = nil
    backfill.outreachCheckedRevision = backfill.revision
    backfill.unread = false
    backfill.lastReadPostID = backfill.revision
    var campaign = sorted(try incoming(labels: ["CATEGORY_PROMOTIONS"])).items[0]
    campaign.id = "promo"
    campaign.bucket = .hidden
    campaign.reason = "OpenAI · Routine update"
    campaign.decision = routine()
    campaign.mailSignals = campaign.decision?.signals
    campaign.mailSignals?.kind = .newsletter
    campaign.mailSignals?.kindConfidence = 0.98
    var manual = campaign
    manual.id = "manual"
    manual.move(to: .hidden)
    var ruled = campaign
    ruled.id = "rule"
    ruled.reason = "Your rule for sender"
    var archived = pitch
    archived.id = "archive"
    archived.move(to: .closed)
    db.items = [pitch, backfill, campaign, manual, ruled, archived]
    try store.save(db)
    let loaded = try store.load()
    #expect(loaded.items.map(\.bucket) == [.promotions, .promotions, .promotions, .hidden, .hidden, .closed])
    #expect(loaded.items.map(\.unread) == db.items.map(\.unread))
    #expect(loaded.items.map(\.mailKind) == [.promotion, .promotion, .promotion, .other, .other, .other])
    #expect(await loaded.existingMail(contacts: []).isEmpty)
    #expect(await loaded.outreachCandidates(since: .distantPast, contacts: []).isEmpty)
    try store.save(loaded)
    #expect(try Persistence(url: store.url).load().items == loaded.items)
}

@Test func onlyAutomaticPromotionsReopenForGmailStarsAndTeamReplies() throws {
    let incomingMail = try incoming()
    let starred = try incoming(labels: ["STARRED"])
    var db = sorted(incomingMail)
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(unsolicited(), for: input) == true)
    db.merge([starred])
    #expect(db.items[0].isPriority(at: starred.date) && db.items[0].mailKind == .other)

    for ruled in [true, false] {
        var manual = Inbox()
        if ruled {
            manual.rules = [
                Rule(
                    .gmail, sender: incomingMail.correspondent, bucket: .promotions,
                    mailAccount: incomingMail.mailAccount)
            ]
        }
        manual.merge([incomingMail])
        if !ruled { manual.items[0].move(to: .promotions) }
        manual.merge([starred])
        manual.items[0].receiveTeamReply()
        #expect(manual.items[0].bucket == .promotions && manual.items[0].mailKind == .promotion)
        manual.items[0].move(to: .seeing)
        #expect(manual.items[0].mailKind == .other && manual.items[0].inInbox)
    }
}

@Test func refreshingPromotionLabelsOnlyReassignsAutomaticallyFilteredMail() throws {
    let original = try incoming(list: true)
    let promoted = try incoming(labels: ["CATEGORY_PROMOTIONS"], list: true)
    var db = sorted(original)
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(routine(), for: input) == true)
    #expect(db.items[0].bucket == .hidden && db.items[0].mailKind == .newsletter)
    #expect(db.merge([promoted]).isEmpty)
    #expect(db.items[0].bucket == .promotions && db.items[0].mailKind == .promotion)
    #expect(db.merge([original]).isEmpty)
    #expect(db.items[0].bucket == .hidden && db.items[0].mailKind == .newsletter)
    db.items[0].move(to: .hidden)
    #expect(db.merge([promoted]).isEmpty)
    #expect(db.items[0].bucket == .hidden && db.items[0].mailKind == .other)
}
