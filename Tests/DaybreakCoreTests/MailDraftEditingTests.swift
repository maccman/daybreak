import Foundation
import Testing

@testable import DaybreakCore

@Test func fullReplyRefreshKeepsEditsAndOnlyReparentsOrdinaryMail() throws {
    var item = Samples.support()
    let account = try #require(item.mailAccount)
    item.destination = .gmail(
        thread: "abc", to: "anna@pine.example", messageID: "<new@example.org>", subject: "Invoice")
    for update in [false, true] {
        var draft = MailDraft()
        draft.thread = "abc"
        draft.from = account
        draft.to = "reviewed@example.org"
        draft.cc = "copy@example.org"
        draft.parent = "<original@example.org>"
        draft.references = [draft.parent!]
        draft.text = "Please review"
        draft.files = [MailFile(name: "a.txt", data: Data("file".utf8))]
        if update {
            draft.record.update = Update(ask: Ask(owner: draft.to, title: "Check total"), action: .answer)
        }
        var expected = draft
        expected.subject = "Re: Invoice"
        expected.revision = item.revision
        if !update {
            expected.parent = "<new@example.org>"
            expected.references = ["<new@example.org>"]
        }
        try draft.useLatestReply(in: item)
        #expect(draft == expected)
    }
}

@Test func fullReplyMentionChangesTextAndRecipientsTogether() throws {
    let person = Mention(email: "a@example.org", name: "Anna", handle: "anna", team: false, agent: false)
    var draft = MailDraft()
    draft.thread = "abc"
    draft.to = "@maya"
    let prefix = "👋 @an"
    draft.text = prefix + " here"
    let query = try #require(MentionQuery(draft.text, selection: NSRange(location: prefix.utf16.count, length: 0)))
    let edit = query.completing(person)
    draft.cc = "@missing"
    let addresses = DraftAddresses(to: draft.to, cc: draft.cc, people: Samples.members)
    #expect(addresses.all == ["maya@studio.example"] && addresses.cc == nil)
    let before = draft
    #expect(throws: Problem.self) { try draft.apply(edit, people: Samples.members) }
    #expect(draft == before)

    draft.cc = ""
    try draft.apply(edit, people: Samples.members)
    #expect(draft.to == "@maya" && draft.cc == person.email)
    #expect(draft.text == "👋 @anna here" && draft.text[edit.caret...] == " here")
    draft.text += "!"
    #expect(throws: Problem.self) { try draft.apply(edit, people: Samples.members) }
    #expect(draft.text.hasSuffix("!"))
}

@Test func requestsUseSelectedTextAndRejectStaleRecipientSuggestions() throws {
    var draft = MailDraft()
    draft.to = "a@example.org, b@example.org"
    draft.text = "Please review the plan"
    let recipients = try Address.resolve(draft.to, people: [])
    draft.addRequest(selectedText: "review\nthe plan", recipients: recipients)
    let ask = try #require(draft.record.asks.first)
    #expect(ask.title == "review the plan" && ask.owner == recipients.first)
    let snapshot = try RequestSuggestions(draft: draft, people: [], preferences: Preferences())
    let duplicate = Ask(owner: ask.owner, title: ask.title)
    let next = Ask(owner: recipients[1], title: "Confirm")
    var changed = draft
    changed.to = "c@example.org"
    #expect(throws: Problem.self) { try changed.addRequests([next], from: snapshot, people: []) }
    #expect(changed.record.asks == [ask])
    try draft.addRequests([duplicate, next], from: snapshot, people: [])
    #expect(draft.record.asks == [ask, next])
}
