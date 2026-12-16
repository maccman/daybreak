import Foundation
import Testing

@testable import DaybreakCore

private let alana = Mention(
    email: "alex@outside.example", name: "Alana Smith", handle: "alana", team: false, agent: false)
private let maya = Mention(email: "maya@studio.example", name: "Maya Chen", handle: "maya", team: true, agent: false)

@Test func mentionCompletionUsesTheCaretAndLeavesSurroundingTextAlone() throws {
    let prefix = "👋🏽 Hi @ma"
    let body = prefix + "xx, and @alana."
    let query = try #require(MentionQuery(body, selection: NSRange(location: prefix.utf16.count, length: 0)))
    #expect(query.query == "ma")
    let result = query.completing(maya)
    #expect(result.text == "👋🏽 Hi @maya, and @alana.")
    #expect(result.text[result.caret...] == ", and @alana.")
    let end = try #require(MentionQuery("@", selection: NSRange(location: 1, length: 0)))
    #expect(end.completing(alana).text == "@alana ")
    for token in ["alex@outside", "https://example.org/@maya", "@@maya", "@ma ", "@ma,"] {
        #expect(MentionQuery(token, selection: NSRange(location: token.utf16.count, length: 0)) == nil)
    }
    #expect(MentionQuery("@ma", selection: NSRange(location: 1, length: 2)) == nil)
    #expect(MentionQuery("@ma", selection: NSRange(location: 10, length: 0)) == nil)
}

@Test func mentionHighlightingMatchesOnlyWholeRecipientHandles() {
    let text = "Hi 👋🏽 @maya, @MAYA. (@alana) @unrelated @mayas name@maya @maya@example.org"
    let people = [Identity(name: alana.name, handle: alana.handle, email: alana.email)]
    let ranges = Mention.ranges(in: text, recipients: [maya.email, alana.email], people: people)
    #expect(ranges.map { (text as NSString).substring(with: $0) } == ["@maya", "@MAYA", "@alana"])
    #expect(Mention.ranges(in: text, recipients: [], people: people).isEmpty)
}

@Test func mentionsRankThreadThenRecentPeopleAndRespectActualAddresses() throws {
    let item = Samples.support()
    let account = try #require(item.mailAccount)
    let recent = [
        PhotoContact(email: alana.email, name: alana.name), PhotoContact(email: maya.email, name: "Duplicate"),
    ]
    func matches(_ query: String) -> [Mention] {
        Mention.matches(
            query, account: account, recipients: [account, maya.email], posts: item.posts,
            recent: recent, people: Samples.members, contacts: [], team: Samples.members)
    }
    let list = matches("")
    #expect(list.prefix(4).map(\.email) == [maya.email, "finance@studio.example", "anna@pine.example", alana.email])
    #expect(list.first == maya)
    #expect(matches("PARK").first?.handle == "anna")
    #expect(matches("Alana").first?.email == alana.email)
    #expect(matches("Alana").first?.team == false)
    #expect(matches("unknown").isEmpty)
}

@Test func newAndFullMessageMentionsDeduplicateAcrossToAndCc() throws {
    var draft = MailDraft()
    draft.from = "me@studio.example"
    draft.to = "@maya"
    try draft.addMention(maya, people: Samples.members)
    #expect(draft.to == "@maya")
    try draft.addMention(alana, people: Samples.members)
    #expect(draft.to == maya.email + ", " + alana.email)
    draft.thread = "thread"
    draft.to = maya.email
    try draft.addMention(alana, people: Samples.members)
    try draft.addMention(alana, people: Samples.members)
    #expect(draft.to == maya.email && draft.cc == alana.email)
}

@Test func teamOnlyMentionBecomesAnExternalConversationAfterSimulatedSend() throws {
    let item = try #require(Samples.make().first { $0.id == "sample-budget" })
    func conversation(_ value: Item) -> Conversation { Conversation(item: value, linked: [], team: []) }
    let original = conversation(item)
    #expect(original.internalOnly && original.defaultAudience == .team)
    let team = try original.mentioning(maya, in: .team, text: "Hey @maya")
    let message = try conversation(team.item).draft(for: .team)
    #expect(message.to == "cfo@example.org, " + maya.email)
    let text = "Hey @maya and @alana"
    let changed = try conversation(team.item).mentioning(alana, in: .team, text: text)
    let external = conversation(changed.item)
    #expect(external.defaultAudience == changed.mode && changed.mode != .team)
    #expect(external.item.text(for: .team).isEmpty)
    let draft = try external.draft(for: changed.mode)
    #expect(draft.to == alana.email && draft.bcc == ["cfo@example.org", maya.email])
    #expect(draft.intent?.teamReference == nil && draft.text == text && draft.thread == "sample")
    let restored = try external.removing(alana.email, from: changed.mode)
    #expect(restored.mode == .team && restored.item.text(for: .team) == text)
    #expect(conversation(restored.item).externalDraft == nil)
    var delivered = changed.item
    try delivered.simulate(draft)
    let sent = conversation(delivered)
    #expect(!sent.internalOnly && sent.customers == [alana.email])
    #expect(sent.visible(to: alana.email).map(\.text) == [text])
    let next = try #require(sent.defaultAudience)
    #expect(next != .team && sent.recipients(for: next)?.to == [alana.email])
}
