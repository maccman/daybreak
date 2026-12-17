import Foundation
import Testing

@testable import DaybreakCore

private func localInbox(_ text: String = "The latest figures are here.") -> Inbox {
    var db = Inbox()
    db.preferences.selectTriage(.onDevice)
    db.preferences.triageSources = [.gmail]
    db.merge([
        Item(
            id: "test", source: .gmail, sender: "Private Author", title: "Estimate",
            posts: [Post("Them", text)],
            destination: .gmail(thread: "private", to: "me@example.org", messageID: "", subject: "Estimate"))
    ])
    return db
}

private func scores(_ question: Decisions.Question) -> [Double] {
    switch question.name {
    case "attention": [0.31, 0.49, 0.1, 0.1]
    case "kind": [0, 0, 1, 0, 0]
    case "category": [1, 0, 0, 0, 0, 0, 0, 0]
    case "request", "priority": [0.01, 0.99]
    case "response": [1, 0]
    default: []
    }
}

@Test func deviceConsentNeverBecomesAPIConsent() throws {
    var db = localInbox()
    let old = try #require(db.candidate(db.items[0]))
    let data = try JSONEncoder().encode(db)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("decisionSources") && !text.contains("cliSources"))
    #expect(text.contains(#""decisionEngine":"local""#))
    db = try JSONDecoder().decode(Inbox.self, from: data)
    #expect(db.preferences.triage == .onDevice && db.isCurrent(old))
    db.preferences.selectTriage(.api)
    #expect(db.preferences.triageSources == nil && !db.isCurrent(old))
    db.preferences.triageSources = [.gmail]
    db.preferences.selectTriage(.onDevice)
    #expect(db.preferences.triageSources?.isEmpty == true)
    #expect(db.candidate(db.items[0]) == nil)
    db.preferences.triageSources = nil
    #expect(db.preferences.triage == .onDevice)
}

@Test @MainActor func nativeQueueRoutesWithoutSendingOrReadingCredentials() async throws {
    var db = localInbox()
    let input = try #require(db.candidate(db.items[0]))
    let queue = DecisionQueue(
        client: Decisions(
            transport: Transport { _ in
                Issue.record("Unexpected external request")
                throw DecisionError.offline
            }),
        onDevice: { evidence in
            #expect(evidence.subject == "Estimate" && evidence.message == "The latest figures are here.")
            return try Decisions.onDevice(evidence, score: scores)
        },
        credential: { _ in
            Issue.record("Unexpected credential lookup")
            throw DecisionError.noKey
        })
    queue.submit(
        [input], current: { db.isCurrent($0) },
        deliver: { item, result in
            #expect(result.confidence < 0.8)
            #expect(result.actionProbability == 0.8)
            #expect(db.apply(result, for: item) == true)
        })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.issue == nil && queue.count == 0)
    #expect(db.items[0].bucket == .needs)
    #expect(db.items[0].reason == "On-device · Action needed")
    #expect(db.items[0].decision?.category == .decision)
    #expect(db.items[0].mailSignals?.possibleRequest == true)
    #expect(db.items[0].mailSignals?.possibleAnswer == false)
    #expect(db.items[0].mailSignals?.lowRisk == false)
}

@Test @MainActor func missingWeightsKeepRulesAndAllowRetry() async throws {
    let db = localInbox()
    let input = try #require(db.candidate(db.items[0]))
    let queue = DecisionQueue(
        onDevice: { _ in throw Problem("Missing d3") },
        credential: { _ in
            Issue.record("Unexpected fallback")
            throw DecisionError.noKey
        })
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Unexpected result") })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.issue == "Missing d3")
    #expect(queue.takeSkipped() == [input])
}

@Test func deviceCannotHideDemoteOrApplyStaleResults() throws {
    for text in ["The latest figures are here.", "Are these final?"] {
        var db = localInbox(text)
        let item = db.items[0]
        let input = try #require(db.candidate(item))
        var routine = InboxDecision(
            attention: .routine, category: .update, confidence: 1, categoryConfidence: 1,
            signals: MailSignals(request: 0, response: 0, automated: 1, important: 0))
        #expect(routine.canHide)
        #expect(db.apply(routine, for: input) == true)
        #expect(db.items[0].bucket == item.bucket && db.items[0].reason == item.reason)
        routine.actionProbability = 0
        #expect(!routine.canHide)
        #expect(db.apply(routine, for: input) == true)
        #expect(item.isPriority(at: item.date))
        #expect(db.items[0].isPriority(at: item.date))
        let low = try Decisions.onDevice(input.evidence) { q in
            q.name == "attention" ? [0, 0.69, 0.3, 0.01] : scores(q)
        }
        #expect(db.apply(low, for: input) == true)
        #expect(db.items[0].bucket == item.bucket)
        db.items[0].draft = "Already handled"
        #expect(db.apply(routine, for: input) == false)
    }
}

@Test func nativeScoreValidationAndNonMailQuestions() throws {
    let evidence = DecisionInput.Evidence(source: "Agent notification", subject: "Build", message: "Done")
    let result = try Decisions.onDevice(evidence) { q in
        #expect(q.type == "choice")
        return scores(q)
    }
    #expect(result.signals == nil)
    for bad: [Double] in [[.nan, 0, 1, 0], [0, 1], [-1, 1, 1, 0], [0.4, 0.5, 0.6, 0.7]] {
        #expect(throws: Problem.self) { try Decisions.onDevice(evidence) { _ in bad } }
    }
}

@Test @MainActor func automaticHistoryStaysOnDeviceAndStopsAcrossIncomingBatches() async throws {
    var db = localInbox()
    let input = try #require(db.candidate(db.items[0]))
    let device = DecisionQueue(
        onDevice: { evidence in try Decisions.onDevice(evidence, score: scores) },
        credential: { _ in
            Issue.record("No cloud credentials for local history")
            throw DecisionError.noKey
        })
    func enqueue(_ input: DecisionInput) throws {
        try device.submitExistingMail(
            [input], automatic: true, current: { _ in true },
            deliver: { _, _ in Issue.record("Stopped pass delivered a result") })
    }
    try enqueue(input)
    db.items[0].id = "different"
    let second = try #require(db.candidate(db.items[0]))
    try enqueue(second)
    #expect(device.existingMail?.remaining == 2)
    device.stopExistingMail()
    try enqueue(second)
    #expect(device.count == 0 && device.existingMail?.stopped == true)
    device.reset()
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    let cloud = try #require(db.candidate(db.items[0]))
    try enqueue(cloud)
    #expect(device.count == 0)
}

@Test func nativeMailKindCanRecognizeNewslettersWithoutDeliveryHints() throws {
    var db = localInbox("This month’s top stories.")
    let input = try #require(db.candidate(db.items[0]))
    let result = try Decisions.onDevice(input.evidence) { question in
        switch question.name {
        case "kind":
            #expect(
                question.choices?.map { $0["value"] } == ["newsletter", "update", "other", "outreach", "promotion"])
            return [1, 0, 0, 0, 0]
        case "attention": return [0, 0, 0, 1]
        case "category": return Array(repeating: 0.125, count: 8)
        default: return [1, 0]
        }
    }
    #expect(db.apply(result, for: input) == true)
    #expect(db.items[0].mailKind == .newsletter && db.items[0].decision == nil)
    #expect(db.items[0].inInbox && !db.items[0].isPriority(at: .now))
}
