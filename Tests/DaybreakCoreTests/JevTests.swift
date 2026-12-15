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
      "automated":{"type":"noul","noul":0.99},
      "important":{"type":"noul","noul":0.01}
    }}
    """

private func jevInbox(count: Int = 1) -> Inbox {
    var db = Inbox()
    db.accounts = [.gmail]
    db.mailbox = Mailbox(email: "private-account@example.org", cursor: "test")
    db.preferences.selectTriage(.jev)
    db.preferences.triageSources = [.gmail]
    for i in 0..<count {
        var item = Item(
            id: "private-id-\(i)", source: .gmail, sender: "private-sender", title: "Subject \(i)",
            posts: [Post("private-author", "Message \(i)")],
            destination: .gmail(
                thread: "private-thread", to: "sender\(i)@example.org", messageID: "private-id", subject: ""))
        item.mailAccount = db.mailbox?.email
        MailRoute.uncertain.apply(to: &item)
        db.items.append(item)
    }
    return db
}

@Test func jevConsentIsSeparateAcrossSwitchesAndDowngrades() throws {
    var db = jevInbox()
    let old = try #require(db.candidate(db.items[0]))
    let data = try JSONEncoder().encode(db)
    let json = try JSON(data: data)["preferences"]
    #expect(json["decisionEngine"].text == "local")
    #expect(
        json["decisionSources"].value == nil && json["cliSources"].value == nil && json["deviceSources"].value == nil)
    db = try JSONDecoder().decode(Inbox.self, from: data)
    #expect(db.preferences.triage == .jev && db.isCurrent(old))
    db.preferences.selectTriage(.api)
    #expect(db.preferences.triageSources == nil)
    db.preferences.triageSources = [.gmail]
    #expect(!db.isCurrent(old))
    let result = try JevRequest.decode(Data(mail.utf8), mail: true)
    #expect(db.apply(result, for: old) == false)
    db.preferences.selectTriage(.jev)
    #expect(db.preferences.triageSources?.isEmpty == true && db.candidate(db.items[0]) == nil)
    db.preferences.triageSources = nil
    #expect(db.preferences.triage == .jev && db.preferences.decisionSources == nil)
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
    let result = try await client.test(api: .jev, key: "synthetic-jev")
    #expect(result.category == .decision && result.categoryConfidence == 0.91)
    #expect(result.attention == .action && result.confidence == 0.88 && result.signals == nil)
}

@Test func jevGmailUsesBoundedStateAndValidatesAllSignals() async throws {
    var db = jevInbox()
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
            for name in ["request", "response", "automated", "important"] {
                let question = body["questions"][name]
                #expect(question["type"].text == "noul" && !question["instructions"].text.isEmpty)
                #expect(question["criteria"].value == nil)
            }
            return Data(mail.utf8)
        })
    let result = try await client.classify(input, key: "synthetic")
    #expect(result.signals == MailSignals(request: 0.02, response: 0.03, automated: 0.99, important: 0.01))
    #expect(db.apply(result, for: input) == true)
    #expect(db.items[0].bucket == .hidden && db.items[0].reason == "Jev · Routine update")
    let protected = mail.replacingOccurrences(of: "0.01", with: "0.98")
    #expect(try !JevRequest.decode(Data(protected.utf8), mail: true).canHide)
    for broken in [
        report, "{}", mail.replacingOccurrences(of: "routine", with: "unrecognized"),
        mail.replacingOccurrences(of: "0.02", with: "-0.1"), mail.replacingOccurrences(of: "0.89", with: "1.1"),
        mail.replacingOccurrences(of: "noul", with: "predicate"),
        mail.replacingOccurrences(of: "important", with: "unknown"),
    ] {
        #expect(throws: DecisionError.invalid) { try JevRequest.decode(Data(broken.utf8), mail: true) }
    }
}

private actor JevTraffic {
    private(set) var subjects: [String] = []
    private(set) var peak = 0
    private var active = 0
    func handle(_ request: URLRequest) async throws -> Data {
        #expect(request.url?.host == "api.typesafe.ai")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer jev-key")
        let body = try JSON(data: #require(request.httpBody))
        let subject = body["state"]["subject"].text
        #expect(body["state"]["message"].text == subject.replacingOccurrences(of: "Subject", with: "Message"))
        subjects.append(subject)
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(15))
        return Data(mail.utf8)
    }
}

@Test(arguments: [false, true]) @MainActor func jevKeepsGmailMessagesSeparate(_ existing: Bool) async throws {
    let db = jevInbox(count: 8)
    let inputs = await db.existingMail(contacts: [])
    #expect(inputs.count == 8)
    let traffic = JevTraffic()
    let queue = DecisionQueue(client: Decisions(transport: Transport { try await traffic.handle($0) })) { api in
        #expect(api == .jev)
        return "jev-key"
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

@Test @MainActor func jevFailuresStayLocalAndIdentifyTheCorrectProvider() async throws {
    let db = jevInbox()
    let input = try #require(db.candidate(db.items[0]))
    let client = Decisions(transport: Transport { _ in throw DecisionError.http(402) })
    let queue = DecisionQueue(client: client) { _ in "fixture" }
    queue.submit(input, current: { true }, deliver: { _ in Issue.record("Unexpected result") })
    for _ in 0..<200 where queue.count > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(queue.issue?.contains("TypeSafe") == true)
    #expect(queue.takeSkipped() == [input])
    await #expect(throws: DecisionError.noKey) { try await client.test(api: .jev, key: " ") }
    await #expect(throws: DecisionError.invalid) { try await client.classifyMail([input, input], key: "fixture") }
}
