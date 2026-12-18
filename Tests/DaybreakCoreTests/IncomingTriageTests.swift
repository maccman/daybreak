import Foundation
import Testing

@testable import DaybreakCore

private let me = "alex@example.org"
private let kim = "kim@example.org"

private func sentInbox(_ engine: TriageEngine) -> Inbox {
    var db = Inbox()
    let box = Mailbox(email: me, cursor: "1")
    db.mailboxes = [box]
    db.preferences.selectTriage(engine)
    db.preferences.triageSources = [.gmail]
    var post = Post("You", "Can you send the signed agreement by Friday?", mine: true, id: "sent")
    post.mail = Envelope(
        from: me, to: [kim], cc: [], replyTo: [], messageID: "<sent@example.org>", references: [],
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

@Test(arguments: TriageEngine.allCases.filter { $0 != .local })
func triageSkipsSentMailAndResumesOnTheNextIncomingMessage(_ engine: TriageEngine) async throws {
    var db = sentInbox(engine)
    let sent = db.items[0]
    #expect(db.canTriageExistingMail)
    #expect(sent.inInbox && sent.bucket == .active && !sent.unread)
    #expect(db.candidate(sent) == nil)
    #expect(await db.existingMail(contacts: []).isEmpty)
    #expect(await db.existingMail(contacts: [], automaticSince: .distantPast).isEmpty)
    for bucket in [Bucket.needs, .inbox] {
        db.items[0].bucket = bucket
        #expect(db.candidate(db.items[0]) == nil)
    }

    var reply = sent
    var post = Post("Kim", "Here it is. Can you countersign?", id: "reply")
    post.mail = Envelope(
        from: kim, to: [me], cc: [], replyTo: [kim], messageID: "<reply@example.org>",
        references: ["<sent@example.org>"], attachments: [])
    reply.posts.append(post)
    reply.revision = post.id
    db.merge([reply])
    let next = try #require(db.candidate(db.items[0]))
    #expect(next.evidence.message == post.text)
    #expect(await db.existingMail(contacts: []) == [next])
}

@Test func existingInboxKeepsMailRulesAndPersonalNotesWithoutTracking() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    var original = sentInbox(.gemini)
    original.rules = [Rule(.gmail, sender: kim, bucket: .inbox, mailAccount: me)]
    original.items[0].bucket = .inbox
    original.items[0].draft = "Private draft"
    original.items[0].notes = [Post("You", "Keep this as well")]
    try Persistence(url: file).save(original)

    let db = try Database(file)
    let packed = try #require(db.query("SELECT data FROM state").first)
    var state = try #require(JSONSerialization.jsonObject(with: packed) as? [String: Any])
    var preferences = try #require(state["preferences"] as? [String: Any])
    preferences["sentMailConsent"] = "gemini"
    state["preferences"] = preferences
    try db.write("UPDATE state SET data=?", blob: JSONSerialization.data(withJSONObject: state))
    let data = try #require(db.query("SELECT data FROM threads").first)
    var row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    row["bucket"] = "Worth seeing"
    row["manualFollowUp"] = "Waiting on others"
    row["followUpRevision"] = "sent"
    row["sentReviewRevision"] = "sent"
    row["ignoredSuggestion"] = "sent"
    let id = UUID().uuidString
    row["privateAsks"] = ["sent": [["id": id, "owner": kim, "title": "Countersignature", "due": "2027-01-02"]]]
    row["linkedResponses"] = ["response": id]
    try db.write("UPDATE threads SET data=?", blob: JSONSerialization.data(withJSONObject: row))

    let store = Persistence(url: file)
    let restored = try store.load()
    let item = try #require(restored.items.first)
    #expect(item.posts == original.items[0].posts && item.draft == "Private draft" && !item.unread)
    #expect(item.inInbox && item.bucket.label == "Inbox" && restored.rules == original.rules)
    #expect(item.requests.isEmpty && item.linkedResponses?.isEmpty == true)
    #expect(item.notes.map(\.text) == ["Keep this as well", "kim@example.org — Countersignature · Due 2027-01-02"])
    #expect(restored.candidate(item) == nil)
    var invalid = restored
    invalid.items[0].wake = Date(timeIntervalSince1970: .infinity)
    #expect(throws: EncodingError.self) { try store.save(invalid) }
    #expect(try Persistence(url: file).load().items == restored.items)
    try store.save(restored)
    #expect(try store.load().items == restored.items)
    #expect(try store.search("Countersignature") == [item.id])
    let saved = try #require(db.query("SELECT data FROM threads").first)
    let cleaned = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
    for key in ["manualFollowUp", "followUpRevision", "sentReviewRevision", "ignoredSuggestion", "privateAsks"] {
        #expect(cleaned[key] == nil)
    }
    let settings = try #require(db.query("SELECT data FROM state").first)
    #expect(!String(decoding: settings, as: UTF8.self).contains("sentMailConsent"))
}
