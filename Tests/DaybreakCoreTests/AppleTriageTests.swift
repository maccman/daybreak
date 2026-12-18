import Foundation
import Testing

@testable import DaybreakCore

private func appleInbox() -> Inbox {
    var db = Inbox()
    db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    db.preferences.selectTriage(.appleIntelligence)
    db.preferences.triageSources = [.gmail]
    var post = Post("Sam", "Could you review the attached proof?")
    post.mail = Envelope(
        from: "sam@example.org", to: ["me@example.org"], cc: [], replyTo: [], messageID: "m", references: [],
        attachments: [MailPart(id: "pdf", name: "private.pdf", size: 6, bytes: Data("secret".utf8))])
    var item = Item(
        id: "gmail:work", source: .gmail, sender: "Sam", title: "Proof", posts: [post],
        destination: .gmail(thread: "work", to: "sam@example.org", messageID: "m", subject: "Proof"),
        revision: post.id)
    item.mailAccount = db.mailboxes[0].email
    db.merge([item])
    return db
}

@Test func appleConsentSurvivesRestartAndNeverEnablesOtherProviders() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("inbox.sqlite"))
    var db = try store.load()
    #expect(db.preferences.triage == .geminiOAuth && db.preferences.triageSources == [])
    db.preferences.triageSources = [.gmail]
    db.preferences.selectTriage(.appleIntelligence)
    #expect(db.preferences.triageSources == [])
    db.preferences.triageSources = [.gmail, .local]
    try store.save(db)
    let saved = try store.load()
    #expect(saved.preferences.triage == .appleIntelligence)
    #expect(saved.preferences.triageSources == [.gmail, .local])
    #expect(!saved.preferences.needsGmailConsent)
    let json = try JSON(data: JSONEncoder().encode(saved.preferences))
    #expect(json["decisionEngine"].text == "local")
    for field in ["decisionSources", "deviceSources", "cliSources", "geminiOAuthSources", "cloudGmailConsent"] {
        #expect(json[field].value == nil)
    }
    for engine in TriageEngine.allCases where engine != .appleIntelligence {
        var prefs = saved.preferences
        prefs.selectTriage(engine)
        #expect(prefs.triage == engine && prefs.triageSources?.isEmpty != false)
        prefs.selectTriage(.appleIntelligence)
        #expect(prefs.triageSources == [])
    }
}

@Test func appleReviewUsesLocalEligibilityAndRejectsStaleResults() async throws {
    var db = appleInbox()
    let inputs = await db.existingMail(contacts: ["sam@example.org"], automaticSince: .distantPast)
    let input = try #require(inputs.first)
    #expect(input.engine.decisionAPI == nil && input.engine.agent == nil)
    let prompt = AppleTriage.prompt(input.evidence)
    #expect(prompt.contains("review the attached proof") && prompt.contains("received"))
    #expect(!prompt.contains("private.pdf") && !prompt.contains("secret") && !prompt.contains("sam@example.org"))
    let result = AppleTriage.Review(purpose: .correspondence, outstanding: true, attention: .action, category: "Review")
        .decision(mail: true)
    var moved = db
    moved.items[0].reason = Triage.moved
    #expect(moved.apply(result, for: input) == false)
    db.preferences.selectTriage(.geminiOAuth)
    db.preferences.triageSources = [.gmail]
    let cloud = try #require(db.candidate(db.items[0]))
    #expect(
        cloud.evidence
            == DecisionInput.Evidence(
                source: "Gmail", subject: "Proof", message: "Could you review the attached proof?"))
    #expect(!db.isCurrent(input))
    #expect(db.apply(result, for: input) == false)
}

@Test func appleLabelsKeepOptionalQuestionsAndRoutineUpdatesInformational() throws {
    for (purpose, kind) in [
        (AppleTriage.Purpose.newsletter, MailKind.newsletter), (.promotion, .promotion), (.automatedNotice, .update),
        (.substantiveAnswer, .other), (.unsolicitedPitch, .other),
    ] {
        var db = appleInbox()
        let input = try #require(db.candidate(db.items[0]))
        let result = AppleTriage.Review(
            purpose: purpose,
            outstanding: purpose == .newsletter || purpose == .promotion || purpose == .unsolicitedPitch,
            attention: .action, category: "Update"
        ).decision(mail: true)
        #expect(!result.canHide && result.categorical == true)
        #expect(db.apply(result, for: input) == true)
        let item = db.items[0]
        #expect(item.inInbox && item.bucket != .needs && item.mailKind == kind)
        #expect(item.mailSignals?.possibleAnswer == (purpose == .substantiveAnswer))
    }
}

@Test func appleTriageRequiresConfirmationForColdPitchesAndKeepsAccountAlerts() throws {
    let pitch = AppleTriage.Review(purpose: .unsolicitedPitch, outstanding: true, attention: .action, category: "Other")
    var db = appleInbox()
    let input = try #require(db.candidate(db.items[0]))
    #expect(db.apply(pitch.decision(mail: true, confirmedPitch: true), for: input) == true)
    #expect(db.items[0].bucket == .promotions)
    db = appleInbox()
    let alert = AppleTriage.Review(
        purpose: .automatedNotice, outstanding: true, attention: .urgent, category: "Finance")
    let current = try #require(db.candidate(db.items[0]))
    #expect(db.apply(alert.decision(mail: true), for: current) == true)
    #expect(db.items[0].bucket == .needs && db.items[0].priority == 4)
    #expect(db.items[0].decision?.category == .finance)
    #expect(db.items[0].reason == "Apple Intelligence · Time-sensitive")
    #expect(alert.decision(mail: false).signals == nil)
}

@Test @MainActor func appleQueueContinuesAfterRefusalWithoutUsingNetworkCredentialsOrD3() async throws {
    var db = appleInbox()
    var second = db.items[0]
    second.title = "Please review"
    second.destination = .gmail(thread: "second", to: "sam@example.org", messageID: "m2", subject: second.title)
    db.merge([second])
    let inputs = db.items.compactMap(db.candidate)
    try #require(inputs.count == 2)
    let queue = DecisionQueue(
        client: Decisions(
            transport: Transport { _ in
                Issue.record("Unexpected HTTP request")
                throw DecisionError.offline
            }),
        onDevice: { _ in
            Issue.record("Unexpected d3 request")
            throw Problem("Wrong provider")
        },
        appleIntelligence: { evidence in
            if evidence.subject == "Proof" { return nil }
            return AppleTriage.Review(
                purpose: .correspondence, outstanding: true, attention: .action, category: "Review"
            )
            .decision(mail: true)
        },
        credential: { _ in
            Issue.record("Unexpected credential lookup")
            throw DecisionError.noKey
        })
    try queue.submitExistingMail(
        inputs, automatic: true, current: { db.isCurrent($0) },
        deliver: { input, result in db.apply(result, for: input) })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.count == 0 && queue.issue == nil && queue.skippedCount == 0)
    #expect(queue.existingMail?.sorted == 1 && queue.existingMail?.remaining == 0)
    #expect(queue.existingMail?.refused == 1 && queue.wasRefused(inputs[0]))
    #expect(db.items[0].decision == nil && db.items[0].inInbox)
    #expect(db.items[1].bucket == .needs)
    try queue.submitExistingMail(
        [inputs[0]], automatic: true, current: db.isCurrent, deliver: { _, _ in Issue.record("Unexpected retry") })
    #expect(queue.count == 0)
    try queue.submitExistingMail(
        [inputs[0]], current: db.isCurrent, deliver: { _, _ in Issue.record("Unexpected decision") })
    #expect(queue.count == 1)
    queue.stopExistingMail()
}

@Test @MainActor func appleUnavailableLeavesLocalRoutingAndAllowsRetry() async throws {
    let db = appleInbox()
    let input = try #require(db.candidate(db.items[0]))
    let queue = DecisionQueue(
        appleIntelligence: { _ in throw Problem("Apple Intelligence is getting ready.") },
        credential: { _ in
            Issue.record("Unexpected credential lookup")
            throw DecisionError.noKey
        })
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Unexpected result") })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.issue == "Apple Intelligence is getting ready.")
    #expect(queue.takeSkipped() == [input])
}

@Test func applePriorityCheckRejectsBothTaskAndAnswerFalsePositives() throws {
    // An optional call to action can be mistaken for both a task and an answer.
    let initial = AppleTriage.Review(
        purpose: .substantiveAnswer, outstanding: true, attention: .action, category: "Update"
    ).decision(mail: true)
    for outcome in [AppleTriage.Disposition.bulletin, .completed, .optional] {
        for imported in [true, false] {
            var db = appleInbox()
            db.items[0].initialGmailImport = imported
            let input = try #require(db.candidate(db.items[0]))
            let checked = outcome.verifying(initial)
            #expect(!checked.actionable && checked.signals?.possibleAnswer == false)
            #expect(db.apply(checked, for: input) == true)
            let item = db.items[0]
            #expect(item.inInbox && item.bucket == .inbox)
            #expect(!InboxFocus(db).includes(item, at: item.date))
        }
    }
}

@Test func applePriorityCheckKeepsAnswersAndAlertsSeparateFromObligations() throws {
    for (purpose, outcome) in [
        (AppleTriage.Purpose.automatedNotice, AppleTriage.Disposition.importantAlert),
        (.substantiveAnswer, .personalReply),
    ] {
        var db = appleInbox()
        let input = try #require(db.candidate(db.items[0]))
        let initial = AppleTriage.Review(
            purpose: purpose, outstanding: true, attention: .action, category: "Update"
        ).decision(mail: true)
        #expect(db.apply(outcome.verifying(initial), for: input) == true)
        let item = db.items[0]
        #expect(item.isPriority(at: item.date) && item.bucket != .needs)
        #expect(item.mailSignals?.important == (outcome == .importantAlert ? 1 : nil))
        #expect(item.mailSignals?.possibleAnswer == (purpose == .substantiveAnswer))
        #expect(item.mailSignals?.kind == (purpose == .automatedNotice ? .update : .other))
    }
    let informational = AppleTriage.Review(
        purpose: .correspondence, outstanding: false, attention: .information, category: "Other"
    ).decision(mail: true)
    #expect(!AppleTriage.Disposition.directRequest.verifying(informational).actionable)
}

@Test func appleChecksEligibleCachedTasksOnceAndKeepsConfirmedWork() async throws {
    for outcome in [AppleTriage.Disposition.directRequest, .urgentProblem, .completed] {
        var db = appleInbox()
        db.items[0].initialGmailImport = true
        let fresh = try #require(db.candidate(db.items[0]))
        let initial = AppleTriage.Review(
            purpose: .automatedNotice, outstanding: true, attention: .urgent, category: "Finance"
        ).decision(mail: true)
        #expect(db.apply(initial, for: fresh) == true)
        let inputs = await db.existingMail(contacts: [], automaticSince: .distantPast)
        let input = try #require(inputs.first)
        #expect(input.evidence.unverifiedAppleDecision == initial)
        #expect(AppleTriage.prompt(input.evidence) == AppleTriage.prompt(fresh.evidence))
        let json = try JSON(data: JSONEncoder().encode(input.evidence))
        #expect(json["unverifiedAppleDecision"].value == nil)
        #expect(db.apply(outcome.verifying(initial), for: input) == true)
        db = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
        let item = db.items[0]
        #expect((item.bucket == .needs) == (outcome != .completed))
        #expect(item.isPriority(at: item.date) == (outcome != .completed))
        #expect(item.decision?.category == .finance && item.inInbox && item.unread)
        if item.bucket == .needs { #expect(item.priority == 4) }
        #expect(!db.isCurrent(input))
        #expect(await db.existingMail(contacts: []).isEmpty)
    }
}

@Test func applePriorityUpgradeProtectsUserChoicesAndOtherEngines() async throws {
    var db = appleInbox()
    let fresh = try #require(db.candidate(db.items[0]))
    let initial = AppleTriage.Review(
        purpose: .automatedNotice, outstanding: true, attention: .action, category: "Task"
    ).decision(mail: true)
    #expect(db.apply(initial, for: fresh) == true)
    let input = try #require(await db.existingMail(contacts: []).first)
    let changes: [(inout Item) -> Void] = [
        { $0.priorityOverride = false }, { $0.pinned = true },
        { $0.draft = "In progress" }, { $0.move(to: .closed) },
        {
            $0.posts[0].mail?.hints = MailHints(
                promoted: false, list: false, automated: true, important: false, starred: true)
        },
    ]
    for change in changes {
        var changed = db
        change(&changed.items[0])
        #expect(await changed.existingMail(contacts: []).isEmpty)
        #expect(changed.apply(AppleTriage.Disposition.optional.verifying(initial), for: input) == false)
    }
    var old = db
    old.items[0].posts[0].date = Date.now.addingTimeInterval(-8 * 86400)
    #expect(await old.existingMail(contacts: []).isEmpty)
    for engine in TriageEngine.allCases where engine != .appleIntelligence {
        var switched = db
        switched.preferences.selectTriage(engine)
        switched.preferences.triageSources = [.gmail]
        #expect(await switched.existingMail(contacts: []).isEmpty)
        #expect(!switched.isCurrent(input))
    }
}

@Test @MainActor func appleRefusalOnlySuppressesAutomaticReviewOfTheSameRevision() async throws {
    var db = appleInbox()
    let original = try #require(db.candidate(db.items[0]))
    let queue = DecisionQueue(
        appleIntelligence: { evidence in
            if evidence.subject == original.evidence.subject { return nil }
            return AppleTriage.Review(
                purpose: .correspondence, outstanding: true, attention: .action, category: "Review"
            ).decision(mail: true)
        },
        credential: { _ in throw DecisionError.noKey })
    var delivered = [DecisionInput]()
    func review(_ input: DecisionInput) throws {
        try queue.submitExistingMail(
            [input], automatic: true, current: db.isCurrent,
            deliver: { input, _ in delivered.append(input) })
    }
    try review(original)
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.wasRefused(original))
    try review(original)
    #expect(queue.count == 0)
    db.items[0].revision = "r2"
    db.items[0].title = "Updated proof"
    let updated = try #require(db.candidate(db.items[0]))
    #expect(!queue.wasRefused(updated))
    try review(updated)
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(delivered == [updated])
    #expect(!queue.wasRefused(original) && queue.existingMail?.refused == 0)
    #expect(queue.issue == nil && queue.skippedCount == 0)
}
