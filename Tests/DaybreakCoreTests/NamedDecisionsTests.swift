import Foundation
import Testing

@testable import DaybreakCore

private let report = """
    {"model":"jev-latest","usage":{"input_tokens":80,"output_tokens":15},"answers":{
      "category":{"type":"choice","choice":"Decision","confidence":0.91,"probabilities":{"Decision":0.98,"Review":0.02}},
      "attention":{"type":"choice","choice":"action","confidence":0.88,"probabilities":{"action":0.97,"urgent":0.03}}
    }}
    """

private let mail = """
    {"model":"jev-latest","usage":{"input_tokens":140,"output_tokens":30},"answers":{
      "request":{"type":"noul","noul":0.02},
      "attention":{"type":"choice","choice":"routine","confidence":0.99,"probabilities":{"routine":1}},
      "response":{"type":"noul","noul":0.03},
      "category":{"type":"choice","choice":"Update","confidence":0.89,"probabilities":{"Update":1}},
      "kind":{"type":"choice","choice":"newsletter","confidence":0.92},
      "automated":{"type":"noul","noul":0.99},
      "important":{"type":"noul","noul":0.01}
    }}
    """

private let geminiMail = """
    {"answers":{
      "priority":{"type":"noul","noul":0.88,"confidence":0.88},
      "request":{"type":"noul","noul":0.997,"confidence":0.997},
      "attention":{"type":"choice","choice":"action","confidence":0.95,"probabilities":{"action":0.95,"urgent":0.05}},
      "response":{"type":"noul","noul":0.004,"confidence":0.996},
      "category":{"type":"choice","choice":"Review","confidence":0.91,"probabilities":{"Review":0.91,"Task":0.09}},
      "kind":{"type":"choice","choice":"other","confidence":0.95},
      "automated":{"type":"noul","noul":0,"confidence":1},
      "important":{"type":"noul","noul":1,"confidence":1}
    },"usage":{"total_input_tokens":230,"total_output_tokens":0}}
    """

private func namedInbox(_ engine: TriageEngine, count: Int = 1) -> Inbox {
    var db = Inbox()
    db.mailboxes = [Mailbox(email: "private-account@example.org", cursor: "test")]
    db.preferences.selectTriage(engine)
    if engine == .geminiOAuth { db.preferences.geminiProject = "daybreak-test" }
    db.preferences.triageSources = [.gmail]
    for i in 0..<count {
        var item = Item(
            id: "private-id-\(i)", source: .gmail, sender: "private-sender", title: "Subject \(i)",
            posts: [Post("private-author", "Message \(i)")],
            destination: .gmail(
                thread: "private-thread", to: "sender\(i)@example.org", messageID: "private-id", subject: ""))
        item.mailAccount = db.mailboxes[0].email
        Triage.sort(&item, rules: [])
        db.items.append(item)
    }
    return db
}

@Test(arguments: [TriageEngine.jev, .gemini, .geminiOAuth])
func namedProviderConsentIsSeparateAcrossSwitchesAndDowngrades(_ engine: TriageEngine) throws {
    var db = namedInbox(engine)
    let old = try #require(db.candidate(db.items[0]))
    let data = try JSONEncoder().encode(db)
    let json = try JSON(data: data)["preferences"]
    #expect(json["decisionEngine"].text == "local")
    #expect(
        json["decisionSources"].value == nil && json["cliSources"].value == nil && json["deviceSources"].value == nil)
    #expect((json["jevSources"].value != nil) == (engine == .jev))
    #expect((json["geminiSources"].value != nil) == (engine == .gemini))
    #expect((json["geminiOAuthSources"].value != nil) == (engine == .geminiOAuth))
    db = try JSONDecoder().decode(Inbox.self, from: data)
    #expect(db.preferences.triage == engine && db.isCurrent(old))
    db.preferences.selectTriage(engine == .gemini ? .jev : .gemini)
    #expect(db.preferences.triageSources?.isEmpty == true)
    db.preferences.triageSources = [.gmail]
    #expect(!db.isCurrent(old))
    db.preferences.selectTriage(.api)
    #expect(db.preferences.triageSources == nil)
    db.preferences.triageSources = [.gmail]
    #expect(!db.isCurrent(old))
    let result = try NamedDecisions.decode(Data(mail.utf8), mail: true)
    #expect(db.apply(result, for: old) == false)
    db.preferences.selectTriage(engine)
    #expect(db.preferences.triageSources?.isEmpty == true && db.candidate(db.items[0]) == nil)
    db.preferences.triageSources = nil
    #expect(db.preferences.triage == engine && db.preferences.decisionSources == nil)
}

@Test func geminiProbeUsesTheDecisionsEndpointWithASyntheticInput() async throws {
    let client = Decisions(
        transport: Transport { request in
            #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/decisions")
            #expect(request.httpMethod == "POST" && request.timeoutInterval == 5)
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "synthetic-gemini")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let data = try #require(request.httpBody)
            let body = try JSON(data: data)
            #expect(!String(decoding: data, as: UTF8.self).contains("synthetic-gemini"))
            #expect(body["model"].text == "gemini-decision-2" && body["state"].value == nil)
            let input = try JSON(data: Data(body["input"].text.utf8))
            #expect(input["source"].text == Decisions.sample.source)
            #expect(input["subject"].text == Decisions.sample.subject)
            #expect(input["message"].text == Decisions.sample.message)
            let questions = try #require(body["questions"].value as? [String: Any])
            #expect(Set(questions.keys) == ["attention", "category"])
            #expect(body["questions"]["attention"]["type"].text == "choice")
            #expect(body["questions"]["category"]["criteria"]["Review"].text == InboxCategory.review.instruction)
            return Data(
                """
                {"answers":{
                  "category":{"type":"choice","choice":"Decision","confidence":0.93},
                  "attention":{"type":"choice","choice":"action","confidence":0.87}
                }}
                """.utf8)
        })
    let result = try await client.test(api: .gemini, credential: .key("synthetic-gemini"))
    #expect(result.category == .decision && result.categoryConfidence == 0.93)
    #expect(result.attention == .action && result.confidence == 0.87 && result.signals == nil)
    await #expect(throws: DecisionError.noKey) { try await client.test(api: .gemini, credential: .key("bad key")) }
}

@Test func geminiMailUsesOnlyTheExcerptAndRoutesWithYesProbabilities() async throws {
    var db = namedInbox(.gemini)
    db.items[0].posts.insert(Post("private-name", "private-history"), at: 0)
    db.items[0].posts[1].text = "Review https://example.org/private-token " + String(repeating: "x", count: 2000)
    db.items[0].title = String(repeating: "x", count: 500)
    let candidate = try #require(db.candidate(db.items[0]))
    let client = Decisions(
        transport: Transport { request in
            let data = try #require(request.httpBody)
            #expect(!String(decoding: data, as: UTF8.self).contains("private-"))
            let body = try JSON(data: data)
            let input = try JSON(data: Data(body["input"].text.utf8))
            let fields = try #require(input.value as? [String: String])
            #expect(Set(fields.keys) == ["subject", "source", "message"])
            #expect(input["source"].text == "Gmail")
            #expect(input["subject"].text.utf8.count == 320)
            #expect(input["message"].text.utf8.count == 1600)
            let questions = try #require(body["questions"].value as? [String: Any])
            #expect(
                Set(questions.keys) == [
                    "attention", "category", "kind", "request", "response", "automated", "important", "priority",
                ])
            #expect(body["questions"]["kind"]["criteria"]["update"].text == MailKind.update.instruction)
            for name in ["request", "response", "automated", "important", "priority"] {
                let question = body["questions"][name]
                #expect(question["type"].text == "noul" && !question["instructions"].text.isEmpty)
                #expect(question["criteria"].value == nil)
            }
            return Data(geminiMail.utf8)
        })
    let result = try await client.classify(candidate, credential: .key("synthetic"))
    #expect(
        result.signals
            == MailSignals(
                request: 0.997, response: 0.004, automated: 0, important: 1, priority: 0.88, kind: .other,
                kindConfidence: 0.95))
    #expect(db.apply(result, for: candidate) == true)
    #expect(db.items[0].bucket == .needs && db.items[0].reason == "Gemini · Action needed")
    #expect(db.items[0].followUpRevision == db.items[0].revision)
    let incomplete = Decisions(transport: Transport { _ in Data(report.utf8) })
    await #expect(throws: DecisionError.invalid) {
        try await incomplete.classify(candidate, credential: .key("synthetic"))
    }
}

@Test(arguments: [TriageEngine.gemini, .geminiOAuth])
func geminiStrongRequestsReachFollowUpsDespiteSplitAttention(_ engine: TriageEngine) throws {
    for (attention, confidence, priority) in [(InboxDecision.Attention.action, 0.49, 3), (.urgent, 0.79, 4)] {
        var db = namedInbox(engine)
        db.items[0].initialGmailImport = true
        let input = try #require(db.candidate(db.items[0]))
        let decision = InboxDecision(
            attention: attention, category: .review, confidence: confidence, categoryConfidence: 0.91,
            signals: MailSignals(request: 0.85, response: 0, priority: 0.2))
        #expect(db.apply(decision, for: input) == true)
        let item = db.items[0]
        #expect(item.bucket == .needs && item.priority == priority)
        #expect(item.awaitingMe && !item.isPriority(at: .now))
        #expect(item.decision == decision)
    }
}

@Test func lowConfidenceRoutingRequiresBothGeminiActionAndAStrongRequest() throws {
    for (engine, attention, request) in [
        (TriageEngine.gemini, InboxDecision.Attention.action, 0.849),
        (.geminiOAuth, .information, 0.99), (.gemini, .routine, 0.99),
        (.jev, .action, 0.99), (.api, .urgent, 0.99),
    ] {
        var db = namedInbox(engine)
        db.items[0].initialGmailImport = true
        let input = try #require(db.candidate(db.items[0]))
        let decision = InboxDecision(
            attention: attention, category: .review, confidence: 0.79, categoryConfidence: 0.91,
            signals: MailSignals(request: request, response: 0))
        #expect(db.apply(decision, for: input) == true)
        let item = db.items[0]
        #expect(item.bucket == .seeing && !item.awaitingMe && !item.isPriority(at: .now))
    }
}

@Test func jevSettingsProbeUsesOnlySyntheticEvidenceAndChoiceConfidence() async throws {
    let client = Decisions(
        transport: Transport { request in
            #expect(request.url?.absoluteString == "https://api.typesafe.ai/v1/systemone")
            #expect(request.httpMethod == "POST" && request.timeoutInterval == 5)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-jev")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let data = try #require(request.httpBody)
            let body = try JSON(data: data)
            #expect(!String(decoding: data, as: UTF8.self).contains("synthetic-jev"))
            #expect(body["model"].text == "jev-latest")
            #expect(body["state"]["source"].text == Decisions.sample.source)
            #expect(body["state"]["message"].text == Decisions.sample.message)
            let questions = try #require(body["questions"].value as? [String: Any])
            #expect(Set(questions.keys) == ["attention", "category"])
            #expect(body["questions"]["attention"]["type"].text == "choice")
            #expect(body["questions"]["category"]["criteria"]["Decision"].text == InboxCategory.decision.instruction)
            return Data(report.utf8)
        })
    let result = try await client.test(api: .jev, credential: .key("synthetic-jev"))
    #expect(result.category == .decision && result.categoryConfidence == 0.91)
    #expect(result.attention == .action && result.confidence == 0.88 && result.signals == nil)
}

@Test func jevGmailUsesBoundedStateAndValidatesAllSignals() async throws {
    var db = namedInbox(.jev)
    db.items[0].posts.insert(Post("private-name", "private-history"), at: 0)
    db.items[0].posts[1].text = String(repeating: "x", count: 2000)
    db.items[0].title = String(repeating: "x", count: 500)
    let input = try #require(db.candidate(db.items[0]))
    let client = Decisions(
        transport: Transport { request in
            let data = try #require(request.httpBody)
            let body = try JSON(data: data)
            #expect(!String(decoding: data, as: UTF8.self).contains("private-"))
            #expect(body["state"]["subject"].text.utf8.count == 320)
            #expect(body["state"]["message"].text.utf8.count == 1600)
            #expect(body["state"]["source"].text == "Gmail")
            #expect(body["questions"]["kind"]["criteria"]["update"].text == MailKind.update.instruction)
            for name in ["request", "response", "automated", "important"] {
                let question = body["questions"][name]
                #expect(question["type"].text == "noul" && !question["instructions"].text.isEmpty)
                #expect(question["criteria"].value == nil)
            }
            return Data(mail.utf8)
        })
    let result = try await client.classify(input, credential: .key("synthetic"))
    #expect(
        result.signals
            == MailSignals(
                request: 0.02, response: 0.03, automated: 0.99, important: 0.01, kind: .newsletter, kindConfidence: 0.92
            ))
    #expect(db.apply(result, for: input) == true)
    #expect(db.items[0].bucket == .hidden && db.items[0].reason == "Jev · Routine update")
    #expect(db.items[0].mailKind == .newsletter)
    let protected = mail.replacingOccurrences(of: "0.01", with: "0.98")
    #expect(try !NamedDecisions.decode(Data(protected.utf8), mail: true).canHide)
    for broken in [
        report, "{}", mail.replacingOccurrences(of: "routine", with: "unrecognized"),
        mail.replacingOccurrences(of: "0.02", with: "-0.1"), mail.replacingOccurrences(of: "0.89", with: "1.1"),
        mail.replacingOccurrences(of: "noul", with: "predicate"),
        mail.replacingOccurrences(of: "important", with: "unknown"),
    ] {
        #expect(throws: DecisionError.invalid) { try NamedDecisions.decode(Data(broken.utf8), mail: true) }
    }
}

private actor NamedTraffic {
    private(set) var subjects: [String] = []
    private(set) var peak = 0
    private var active = 0
    func handle(_ request: URLRequest, api: DecisionAPI) async throws -> Data {
        let body = try JSON(data: #require(request.httpBody))
        let input: JSON
        switch api {
        case .geminiOAuth:
            #expect(request.url?.host == "aiplatform.googleapis.com")
            #expect(request.value(forHTTPHeaderField: "X-Goog-User-Project") == "daybreak-test")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer temporary-token")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == nil)
            input = try JSON(data: Data(body["input"].text.utf8))
        case .gemini:
            #expect(request.url?.host == "generativelanguage.googleapis.com")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "Gemini-key")
            input = try JSON(data: Data(body["input"].text.utf8))
        case .jev:
            #expect(request.url?.host == "api.typesafe.ai")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer Jev-key")
            input = body["state"]
        case .openAI: throw DecisionError.invalid
        }
        let subject = input["subject"].text
        #expect(input["message"].text == subject.replacingOccurrences(of: "Subject", with: "Message"))
        subjects.append(subject)
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(15))
        return Data((api == .jev ? mail : geminiMail).utf8)
    }
}

@Test(arguments: [TriageEngine.jev, .gemini, .geminiOAuth], [false, true]) @MainActor
func namedProvidersKeepGmailMessagesSeparate(_ engine: TriageEngine, _ existing: Bool) async throws {
    let db = namedInbox(engine, count: 8)
    let inputs = await db.existingMail(contacts: [])
    #expect(inputs.count == 8)
    let traffic = NamedTraffic()
    let expected = try #require(engine.decisionAPI)
    let client = Decisions(transport: Transport { try await traffic.handle($0, api: expected) })
    let queue = DecisionQueue(client: client) { api in
        #expect(api == expected)
        if api == .geminiOAuth { return .google(accessToken: "temporary-token", project: "daybreak-test") }
        return .key(api.rawValue + "-key")
    }
    var delivered = 0
    if existing {
        try queue.submitExistingMail(inputs, current: db.isCurrent, deliver: { _, _ in delivered += 1 })
    } else {
        queue.submit(inputs, current: db.isCurrent, deliver: { _, _ in delivered += 1 })
    }
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(delivered == 8 && queue.issue == nil)
    #expect(await traffic.peak == 4)
    #expect(await traffic.subjects.sorted() == db.items.map(\.title))
    if existing { #expect(queue.existingMail?.sorted == 8) }
}

@Test(arguments: [TriageEngine.jev, .gemini, .geminiOAuth]) @MainActor
func namedProviderFailuresStayLocalAndIdentifyTheCorrectProvider(_ engine: TriageEngine) async throws {
    let db = namedInbox(engine)
    let input = try #require(db.candidate(db.items[0]))
    let client = Decisions(transport: Transport { _ in throw DecisionError.http(engine == .jev ? 402 : 429) })
    let queue = DecisionQueue(client: client) { api in
        api == .geminiOAuth ? .google(accessToken: "temporary-token", project: "daybreak-test") : .key("fixture")
    }
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Unexpected result") })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.issue?.contains(engine == .jev ? "TypeSafe" : "Gemini") == true)
    if engine == .geminiOAuth { #expect(queue.issue?.contains("quota") == true) }
    #expect(queue.takeSkipped() == [input])
    let api = try #require(engine.decisionAPI)
    await #expect(throws: DecisionError.noKey) { try await client.test(api: api, credential: .key(" ")) }
    await #expect(throws: DecisionError.invalid) {
        try await client.classifyMail([input, input], credential: .key("fixture"))
    }
}

@Test func geminiOAuthUsesCloudProjectAndNeverFallsBackToAPIKeys() async throws {
    var db = namedInbox(.geminiOAuth)
    let input = try #require(db.candidate(db.items[0]))
    let authorization = DecisionCredential.google(accessToken: "temporary-token", project: "daybreak-test")
    let client = Decisions(
        transport: Transport { request in
            #expect(
                request.url?.absoluteString
                    == "https://aiplatform.googleapis.com/v1beta1/projects/daybreak-test/locations/global/decisions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer temporary-token")
            #expect(request.value(forHTTPHeaderField: "X-Goog-User-Project") == "daybreak-test")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == nil)
            let data = try #require(request.httpBody)
            let body = try JSON(data: data)
            #expect(body["model"].text == "gemini-decision-2")
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("daybreak-test") && !text.contains("temporary-token") && !text.contains("private-"))
            let excerpt = try JSON(data: Data(body["input"].text.utf8))
            #expect(excerpt["message"].text == "Message 0")
            return Data(geminiMail.utf8)
        })
    let result = try await client.classify(input, credential: authorization)
    #expect(result.signals?.request == 0.997)
    await #expect(throws: DecisionError.noKey) { try await client.classify(input, credential: .key("synthetic")) }
    await #expect(throws: DecisionError.noKey) {
        try await client.classify(
            input, credential: .google(accessToken: "temporary-token", project: "different-project"))
    }
    for api in [DecisionAPI.gemini, .openAI, .jev] {
        #expect(throws: DecisionError.noKey) { try api.request(using: authorization) }
    }
    for invalid in [
        "example/../../", "bad id", "id\nsecond", "123456", "wrong-", "UPPERCASE", String(repeating: "a", count: 31),
    ] {
        #expect(throws: DecisionError.noKey) {
            try DecisionAPI.geminiOAuth.request(using: .google(accessToken: "temporary-token", project: invalid))
        }
    }
    db.preferences.geminiProject = "different-project"
    #expect(!db.isCurrent(input))
    db.preferences.selectTriage(.gemini)
    #expect(db.preferences.triageSources?.isEmpty == true)
    db.preferences.triageSources = [.gmail]
    #expect(db.apply(result, for: input) == false)
    db.preferences.selectTriage(.geminiOAuth)
    #expect(db.preferences.triageSources?.isEmpty == true)
}

@Test func freshInstallOffersGeminiSignInWithoutSharingAnySource() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let store = Persistence(url: home.appendingPathComponent("inbox.sqlite"))
    var db = try store.load()
    #expect(db.preferences.triage == .geminiOAuth)
    #expect(db.preferences.triageSources?.isEmpty == true)
    let json = try JSON(data: JSONEncoder().encode(db.preferences))
    #expect(json["decisionEngine"].text == "local" && json["decisionSources"].value == nil)
    #expect(json["geminiSources"].value == nil && json["deviceSources"].value == nil)
    db.preferences.selectTriage(.onDevice)
    db.preferences.triageSources = [.gmail]
    try store.save(db)
    let existing = try store.load()
    #expect(existing.preferences.triage == .onDevice && existing.preferences.triageSources == [.gmail])
    db.preferences.selectTriage(.geminiOAuth)
    #expect(db.preferences.triageSources?.isEmpty == true)
    let client = try DesktopClient.read(
        Data(
            #"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"sample","project_id":"test-cloud"}}"#
                .utf8))
    #expect(client.projectID == "test-cloud")
}

@Test func geminiOnlyAsksForPriorityOnIncomingMailAndRequiresAValidScore() throws {
    var evidence = DecisionInput.Evidence(source: "Gmail", subject: "Review", message: "Here is the draft.")
    evidence.sent = true
    let body = try JSON(data: JSONEncoder().encode(NamedDecisions.Gemini(evidence)))
    #expect(body["questions"]["priority"].value == nil)
    #expect(body["questions"]["request"]["instructions"].text == MailSignals.sentRequestQuestion)
    let negative = geminiMail.replacingOccurrences(of: "\"noul\":0.88", with: "\"noul\":0.12")
    let decoded = try NamedDecisions.decode(Data(negative.utf8), mail: true, expectsPriority: true)
    #expect(decoded.signals?.priority == 0.12)
    for invalid in [
        mail, geminiMail.replacingOccurrences(of: "\"noul\":0.88", with: "\"noul\":1.1"),
        geminiMail.replacingOccurrences(of: "\"noul\":0.88", with: "\"choice\":\"yes\""),
    ] {
        #expect(throws: DecisionError.invalid) {
            try NamedDecisions.decode(Data(invalid.utf8), mail: true, expectsPriority: true)
        }
    }
}

@Test(arguments: [TriageEngine.gemini, .geminiOAuth])
func priorityCanLeadWithAnImportedReplyWithoutAnOpenTask(_ engine: TriageEngine) throws {
    var db = namedInbox(engine, count: 2)
    db.items[0].initialGmailImport = true
    db.items[0].posts.insert(Post("You", "Could you send the details?", mine: true), at: 0)
    let reply = try #require(db.candidate(db.items[0]))
    let signature = try #require(db.candidate(db.items[1]))
    let answer = InboxDecision(
        attention: .information, category: .other, confidence: 0.47, categoryConfidence: 0.35,
        signals: MailSignals(request: 0.04, response: 0.97, automated: 0.02, important: 0.86, priority: 0.87))
    let automated = InboxDecision(
        attention: .action, category: .decision, confidence: 0.94, categoryConfidence: 0.91,
        signals: MailSignals(request: 0.95, response: 0, automated: 0.94, important: 0.89, priority: 0.93))
    #expect(db.apply(answer, for: reply) == true)
    #expect(db.apply(automated, for: signature) == true)
    let now = Date.now
    #expect(db.items[0].decision == nil && !db.items[0].awaitingMe)
    #expect(db.items[1].awaitingMe)
    #expect(db.filtered(priorityAt: now).map(\.id) == [reply.id, signature.id])
    let score = db.items[0].priorityRank(at: now)
    db.items[0].followUpRevision = db.items[0].revision
    db.items[0].bucket = .needs
    db.items[0].priority = 4
    #expect(db.items[0].priorityRank(at: now) == score)
    #expect(db.filtered(priorityAt: now).map(\.id) == [reply.id, signature.id])
    #expect(db.correctPriority(db.items[0], to: false, at: now) == true)
    #expect(db.filtered(priorityAt: now).map(\.id) == [signature.id])
    #expect(db.filtered().count == 2)
}
