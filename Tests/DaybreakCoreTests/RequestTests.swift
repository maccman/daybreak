import Foundation
import Testing

@testable import DaybreakCore

private let alex = "alex@example.org"
private let cfo = "finance@example.org"
private let cmo = "marketing@example.org"

private func budget(_ double: Bool = false) throws -> MailDraft {
    var draft = MailDraft()
    draft.subject = "Increasing our marketing budget"
    draft.text = "Can we increase spend next month?"
    draft.to = cfo + ", " + cmo
    draft.record.asks = [
        Ask(owner: cfo, title: "Model the runway impact", due: "2027-01-08"),
        Ask(owner: double ? cfo : cmo, title: "Propose an allocation"),
    ]
    return try draft.prepared(people: [], account: alex)
}

// Rebuild Gmail's JSON view from actual RFC mail, changing Gmail IDs and SENT
// labels for each account. No keychain, network, or account identity is used.
private func mailbox(_ letters: [MailDraft], user: String = alex, strip: Set<Int> = [], badAuth: Set<Int> = []) throws
    -> Item
{
    var messages = [[String: Any]]()
    for (i, letter) in letters.enumerated() {
        let data = try #require(Data(urlEncoded: letter.raw()))
        let raw = String(decoding: data, as: UTF8.self)
        let parts = raw.components(separatedBy: "\r\n\r\n")
        var headers = [[String: String]]()
        for line in parts[0].replacingOccurrences(of: "\r\n ", with: " ").components(separatedBy: "\r\n") {
            let pair = line.split(separator: ":", maxSplits: 1)
            let field = String(pair[0])
            if strip.contains(i) && field.hasPrefix("X-Daybreak") { continue }
            headers.append(["name": field, "value": field == "Subject" ? letter.subject : String(pair[1]).trimmed])
        }
        if !badAuth.contains(i) {
            headers.append([
                "name": "Authentication-Results", "value": "mx.google.com; dmarc=pass header.from=example.org",
            ])
        }
        let body = try #require(Data(base64Encoded: parts[1], options: .ignoreUnknownCharacters))
        let payload: [String: Any] = ["mimeType": "text/plain", "headers": headers, "body": ["data": body.base64URL]]
        messages.append([
            "id": (user == alex ? "a" : "b") + String(i), "internalDate": String((1000 + i) * 1000),
            "labelIds": [letter.from == user ? "SENT" : "INBOX"], "payload": payload,
        ])
    }
    return try #require(
        Service.parseThread(JSON(["messages": messages]), id: user == alex ? "one" : "two", account: user))
}

private func reply(_ from: String, _ original: MailDraft, _ text: String) throws -> MailDraft {
    var mail = MailDraft()
    mail.from = from
    mail.to = alex
    mail.subject = "Re: " + original.subject
    mail.text = text
    mail.thread = "local"
    mail.parent = original.messageID
    mail.references = [original.messageID]
    return try mail.prepared(people: [], account: from)
}

private func publish(_ action: RequestAction, _ index: Int, _ item: Item, _ body: String, from: String = alex) throws
    -> MailDraft
{
    let request = try #require(item.requests.dropFirst(index).first)
    var draft = try MailDraft(action: action, request: request, item: item, from: from)
    draft.text = body
    return try draft.prepared(people: [], account: from)
}

@Test func twoIndependentAsksAcrossMailboxes() throws {
    let start = try budget()
    #expect(start.body.contains("finance@example.org — Model the runway impact · Due 2027-01-08"))
    #expect(start.body.contains("marketing@example.org — Propose an allocation"))
    let incoming = try mailbox([start], user: cmo)
    #expect(incoming.directAsk)
    #expect(incoming.requests.count == 2)
    var db = Inbox()
    db.merge([incoming])
    #expect(db.items[0].priority == 4 && db.items[0].bucket == .needs)
    let finance = try reply(cfo, start, "We can cover two months.")
    var letters = [start, finance]
    let first = try mailbox(letters, strip: [1])
    #expect(first.requests.map(\.status) == [.review, .waiting])
    letters.append(try publish(.resolve, 0, first, "Use the two-month estimate."))
    #expect(letters[2].parent == start.messageID)
    #expect(!letters[2].references.contains(finance.messageID))
    #expect(!letters[2].body.contains(finance.text))
    let partial = try mailbox(letters, strip: [1])
    #expect(partial.posts[0].messageText == start.text)
    #expect(partial.posts[2].messageText == "Use the two-month estimate.")
    #expect(partial.requests.map(\.status) == [.resolved, .waiting])
    #expect(partial.requests[0].outcome == "Use the two-month estimate.")
    letters.append(try reply(cmo, start, "I propose 60% on search."))
    let second = try mailbox(letters, strip: [1, 3])
    #expect(second.requests.map(\.status) == [.resolved, .review])
    letters.append(try publish(.resolve, 1, second, "Proceed with the proposed allocation."))
    let sender = try mailbox(letters, strip: [1, 3])
    // The marketing mailbox never saw the private answer from Finance.
    let peer = try mailbox([letters[0], letters[2], letters[3], letters[4]], user: cmo, strip: [2])
    #expect(sender.requests.map(\.status) == [.resolved, .resolved])
    #expect(sender.requests.map(\.id) == peer.requests.map(\.id))
    #expect(sender.requests.map(\.outcome) == peer.requests.map(\.outcome))
    #expect(sender.id != peer.id)
    #expect(peer.requests.allSatisfy { !$0.outgoing })
    #expect(!peer.directAsk)
}

@Test func rejectForgedResolutionAndMalformedMetadata() throws {
    let start = try budget()
    let item = try mailbox([start])
    var close = try publish(.resolve, 0, item, "Decision")
    let unauthenticated = try mailbox([start, close], user: cfo, badAuth: [1])
    #expect(unauthenticated.requests.first?.open == true)
    close.from = cmo
    let forged = try mailbox([start, close])
    #expect(forged.requests.first?.open == true)
    let noHeader = try mailbox([start], user: cmo, strip: [0])
    #expect(noHeader.requests.isEmpty)
    #expect(noHeader.preview.contains("Propose an allocation"))
    let header = try start.record.header().components(separatedBy: ": ")[1]
    #expect(RequestRecord.read(header, body: "Unrelated text", recipients: [cfo, cmo]) == nil)
    #expect(RequestRecord.read("bad record", body: start.body, recipients: [cfo, cmo]) == nil)
    #expect(RequestRecord.read(header, body: start.body, recipients: [cmo]) == nil)
}

@Test func ambiguousResponseRequiresManualMatch() throws {
    let start = try budget(true)
    let answer = try reply(cfo, start, "Here are numbers")
    var item = try mailbox([start, answer])
    #expect(item.requests.map(\.status) == [.waiting, .waiting])
    #expect(item.requests.map { $0.candidates.count } == [1, 1])
    item.linkedResponses = ["a1": start.record.asks[1].id]
    #expect(item.requests.map(\.status) == [.waiting, .review])
    let next = try publish(.followUp, 1, item, "Include January too.")
    let refreshed = try mailbox([start, answer, next])
    #expect(refreshed.requests.map(\.status) == [.waiting, .waiting])
    let cancel = try publish(.cancel, 1, refreshed, "No longer needed.")
    let closed = try mailbox([start, answer, next, cancel])
    #expect(closed.requests.map(\.status) == [.waiting, .cancelled])
}

@Test func assignedAnswerAndOwnersOnly() throws {
    var start = try budget()
    let item = try mailbox([start], user: cfo)
    let answer = try publish(.answer, 0, item, "Ready", from: cfo)
    let result = try mailbox([start, answer])
    #expect(result.requests.map(\.status) == [.review, .waiting])
    #expect(throws: Problem.self) { try publish(.resolve, 0, item, "Unauthorized", from: cfo) }
    start.record.asks[0].owner = "nobody@example.org"
    #expect(throws: Problem.self) { try start.prepared(people: [], account: alex) }
    start.record.asks[0].owner = cfo
    start.record.asks[0].due = "2026-02-30"
    #expect(throws: Problem.self) { try start.prepared(people: [], account: alex) }
}

@Test func privateTrackingSurvivesRefreshWithoutChangingTheWire() throws {
    let start = try budget()
    let first = try mailbox([start], strip: [0])
    var db = Inbox()
    db.merge([first])
    let post = first.posts[0]
    #expect(first.localOwners(for: post) == [cfo, cmo])
    let ask = Ask(owner: cfo, title: "Private projection")
    try db.items[0].track(ask, postID: post.id)
    #expect(db.items[0].localOwners(for: post) == [cmo])
    #expect(throws: Problem.self) { try db.items[0].track(ask, postID: post.id) }
    #expect(throws: Problem.self) {
        try db.items[0].track(Ask(owner: "other@example.org", title: "Unrelated"), postID: post.id)
    }
    let next = try reply(cfo, start, "Here is the model")
    db.merge([try mailbox([start, next], strip: [0, 1])])
    let restored = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let item = restored.items[0]
    #expect(item.requests[0].privateOnly && item.requests[0].status == .review)
    #expect(item.searchText.contains("Private projection"))
    #expect(!item.posts[0].text.contains("Private projection"))
    #expect(throws: Problem.self) { try publish(.resolve, 0, item, "Private update") }
    #expect(throws: Problem.self) { try publish(.followUp, 0, item, "Private update") }
    db.items[0].stopTracking(ask.id)
    #expect(db.items[0].requests.isEmpty)
    #expect(db.items[0].posts == item.posts)
}

@Test func privateIncomingRequestStaysPrivate() throws {
    let start = try budget()
    var item = try mailbox([start], user: cmo, strip: [0])
    #expect(item.localOwners(for: item.posts[0]) == [cmo])
    let ask = Ask(owner: cmo, title: "Plan next month")
    try item.track(ask, postID: item.posts[0].id)
    #expect(item.directAsk)
    #expect(throws: Problem.self) { try publish(.answer, 0, item, "Private", from: cmo) }
    let shared = try mailbox([start], user: cmo)
    #expect(shared.localOwners(for: shared.posts[0]).isEmpty)
    item.stopTracking(ask.id)
    #expect(!item.directAsk && item.requests.isEmpty)
}

@Test func classificationCannotDemoteAnAssignedRequest() throws {
    let start = try budget()
    var db = Inbox()
    db.merge([try mailbox([start], user: cfo)])
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    #expect(db.candidate(db.items[0]) == nil)
    let input = try #require(DecisionInput(db.items[0], rules: [], preferences: db.preferences))
    let result = InboxDecision(
        attention: .routine, category: .update, confidence: 1, categoryConfidence: 1,
        signals: MailSignals(request: 0, response: 1))
    #expect(db.apply(result, for: input) == false)
    #expect(db.items[0].priority == 4 && db.items[0].bucket == .needs)
    #expect(db.items[0].requests.allSatisfy { $0.status == .waiting })
}

@Test func suggestionInputsAndOwnersAreBoundToReviewedDraft() throws {
    var draft = try budget()
    draft.cc = "excluded@example.org"
    draft.record.asks = []
    draft.to = "@cfo, @cmo"
    draft.files = [MailFile(name: "excluded-file", data: Data("excluded-body".utf8))]
    var contacts = [
        Identity(name: "excluded-name", handle: "cfo", email: cfo, kind: .agent),
        Identity(name: "Sarah", handle: "cmo", email: cmo),
    ]
    let plan = try RequestSuggestions(draft: draft, people: contacts, preferences: Preferences())
    let prompt = try plan.prompt()
    #expect(!prompt.contains("excluded") && !prompt.contains(draft.id.uuidString))
    #expect(prompt.contains(cfo) && prompt.contains(cmo) && prompt.contains(draft.text))
    let suggestions = try plan.parse(
        #"[{"ownerIndex":0,"title":"Model impact","due":"2027-01-08"},{"ownerIndex":1,"title":"Propose allocation","due":null}]"#
    )
    #expect(suggestions.map(\.owner) == [cfo, cmo])
    #expect(suggestions.map(\.due) == ["2027-01-08", nil])
    #expect(draft.record.asks.isEmpty && plan.matches(draft, people: contacts))
    contacts[1].email = "different@example.org"
    #expect(!plan.matches(draft, people: contacts))
    contacts[1].email = cmo
    draft.text += " Edited."
    #expect(!plan.matches(draft, people: contacts))
}

@Test func suggestionsFailClosedForUnknownOwnersAndInvalidAsks() throws {
    var draft = try budget()
    let plan = try RequestSuggestions(draft: draft, people: [], preferences: Preferences())
    #expect(try plan.parse("[]").isEmpty)
    for result in [
        #"{"ownerIndex":0,"title":"Unwrapped"}"#,
        #"[{"ownerIndex":2,"title":"Unknown"}]"#,
        #"[{"ownerIndex":-1,"title":"Invalid"}]"#,
        #"[{"ownerIndex":0,"title":"Oops\ncc: another@example.org"}]"#,
        #"[{"ownerIndex":0,"title":"Test","due":"2027-02-29"}]"#,
        #"[{"ownerIndex":0,"title":"Test"},{"ownerIndex":0,"title":"Test"}]"#,
        #"[{"ownerIndex":0,"title":"   "}]"#,
        #"[{"ownerIndex":0,"title":"Fine"},{"ownerIndex":8,"title":"Unknown"}]"#,
    ] {
        #expect(throws: Problem.self) { try plan.parse(result) }
    }
    draft.attempted = .now
    #expect(throws: Problem.self) { try RequestSuggestions(draft: draft, people: [], preferences: Preferences()) }
}

@Test func teamAudiencesHaveIndependentViews() throws {
    var start = try budget()
    let observer = "support@example.org"
    start.cc = observer
    var observerInbox = Inbox()
    observerInbox.preferences.selectTriage(.api)
    observerInbox.preferences.triageSources = [.gmail]
    observerInbox.merge([try mailbox([start], user: observer)])
    #expect(observerInbox.items[0].bucket == .seeing)
    #expect(observerInbox.items[0].requests.allSatisfy { !$0.outgoing })
    #expect(observerInbox.candidate(observerInbox.items[0]) == nil)
    let input = try #require(DecisionInput(observerInbox.items[0], rules: [], preferences: observerInbox.preferences))
    let urgent = InboxDecision(attention: .urgent, category: .task, confidence: 1, categoryConfidence: 1)
    #expect(observerInbox.apply(urgent, for: input) == false)
    #expect(observerInbox.items[0].bucket == .seeing)
    let finance = try reply(cfo, start, "The estimate is ready.")
    var requester = Inbox()
    requester.merge([try mailbox([start, finance])])
    #expect(requester.items[0].bucket == .needs)
    let decision = try publish(.resolve, 0, requester.items[0], "Proceed with planning.")
    #expect(decision.cc == observer)
    observerInbox.merge([try mailbox([start, decision], user: observer)])
    #expect(observerInbox.items[0].bucket == .seeing)
    #expect(observerInbox.items[0].requests[0].status == .resolved)
    #expect(observerInbox.items[0].posts.count == 2)
    var marketing = Inbox()
    marketing.merge([try mailbox([start, decision], user: cmo)])
    #expect(marketing.items[0].bucket == .needs)
}

@Test func sampleRequestBoardUsesOnlySyntheticMail() throws {
    let example = try #require(Samples.make().first { !$0.requests.isEmpty })
    #expect(example.sample)
    #expect(example.requests.map(\.status) == [.review, .waiting])
    #expect(throws: Problem.self) { try MailDraft(reply: example, from: alex, all: true) }
}

@Test func normalRepliesAndDecisionDraftsStayIndependent() throws {
    let start = try budget()
    let answer = try reply(cfo, start, "The spreadsheet is attached.")
    var db = Inbox()
    _ = try db.addMailbox(Mailbox(email: alex, cursor: "1"))
    db.merge([try mailbox([start, answer])])
    db.items[0].draft = "Private reply in progress"
    let decision = try publish(.resolve, 0, db.items[0], "Publish this.")
    db.keep(decision)
    #expect(db.items[0].draft == "Private reply in progress")
    #expect(db.replyDraft(for: db.items[0]) == nil)
    var full = try MailDraft(reply: db.items[0], from: alex, all: false)
    full.text += " (edited)"
    db.keep(full)
    #expect(db.items[0].draft.isEmpty)
    #expect(db.replyDraft(for: db.items[0]) == full)
    #expect(db.drafts.count == 2)
    let final = try mailbox([start, answer, decision])
    db.merge([final])
    db.merge([try mailbox([start, answer])])
    #expect(db.items[0].requests[0].status == .resolved)
}
