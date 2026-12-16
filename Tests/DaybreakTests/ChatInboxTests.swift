import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func streamIsChronologicalAndPinningDoesNotMoveMail() async throws {
    try await withInbox { model in
        model.db.preferences.inboxLimit = 6
        model.switchTab(.inbox)
        #expect(model.rows.count == 6)
        model.switchTab(.stream)
        let stream = model.rows
        #expect(stream.count > 6)
        #expect(stream.map(\.date) == stream.map(\.date).sorted(by: >))
        let oldest = try #require(stream.last)
        model.togglePin(oldest)
        #expect(model.rows.map(\.id) == stream.map(\.id))
        model.switchTab(.inbox)
        #expect(model.rows.first?.id == oldest.id)
        #expect(model.rows.first?.unread == oldest.unread)
        model.move(try #require(model.rows.first), to: .closed)
        model.switchTab(.archive)
        #expect(model.rows.contains { $0.id == oldest.id && $0.pinned != true })
        model.undo()
        #expect(model.rows.first?.pinned == true)
    }
}

@Test @MainActor func quickLookupUsesLiveSearchWithoutDisturbingDrafts() async throws {
    try await withInbox { m in
        m.compose()
        var draft = try #require(m.newMessage)
        draft.to = "test@example.org"
        draft.text = "Unsent sample"
        m.db.keep(draft)
        let original = m.route
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.query = "invoice"
        await lookup.search(in: m)
        let hit = try #require(lookup.rows(in: m, compact: false).first { $0.conversationID == "sample-support" })
        #expect(m.choices(hit).contains(.team))
        lookup.toggleActions(for: hit)
        lookup.step(1, rows: [hit], actions: m.choices(hit))
        lookup.step(1, rows: [hit], actions: m.choices(hit))
        #expect(lookup.action == .team)
        #expect(m.route == original && m.newMessage != nil)
        m.performLookup(hit, action: .team)
        #expect(m.quickLookup == nil && m.item?.id == "sample-support")
        #expect(m.focusCompose?.audience == .team)
        #expect(m.newMessage == nil && m.draftRow == draft)
        m.compose()
        let fresh = try #require(m.newMessage)
        #expect(fresh.id != draft.id && fresh.isEmpty && m.db.drafts == [draft])
        m.switchTab(.stream)
        #expect(m.newMessage == nil && m.draftRow == draft)
    }
}

@Test @MainActor func quickLookupFiltersBeforeLimitingAndRejectsStaleSelections() async throws {
    try await withInbox { m in
        m.toggleLookup()
        let lookup = try #require(m.quickLookup)
        lookup.scope = .agents
        await lookup.search(in: m)
        let agents = lookup.rows(in: m, compact: true)
        #expect(!agents.isEmpty && agents.allSatisfy { $0.conversationID.flatMap(m.lookup)?.source.agent == true })
        lookup.scope = .archive
        #expect(lookup.rows(in: m, compact: false).isEmpty)
        await lookup.search(in: m)
        let archived = try #require(lookup.rows(in: m, compact: false).first)
        #expect(m.choices(archived).contains(.restore))
        m.db.preferences.showSample = false
        m.performLookup(archived, action: .restore)
        #expect(m.item == nil && m.rows.isEmpty && lookup.rows(in: m, compact: false).isEmpty)
        lookup.scope = .commands
        lookup.query = "compose"
        #expect(lookup.rows(in: m, compact: false).first?.id == .command(.newMessage))
    }
}

@Test @MainActor func draftPreviewAndUndoAreScopedToTheNewSend() async throws {
    try await withInbox { m in
        m.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "0")]
        var draft = MailDraft()
        draft.from = "me@example.org"
        draft.to = "person@example.org"
        draft.text = "A new chat\nAnd a second line"
        draft.subject = draft.conversationSubject
        try m.queueSend(draft, delay: .seconds(60)) {
            Issue.record("Unexpected live service request")
            throw Problem("Offline fixture")
        }
        m.previewSendID = draft.id
        #expect(m.firstMessage?.message.subject == "A new chat")
        #expect(m.draftRow == nil)
        let pending = try #require(m.pendingSend)
        m.open("sample-support")
        #expect(m.firstMessage == nil && m.pendingSend != nil)
        m.undoSend(pending.id)
        await pending.job.value
        #expect(m.newMessage == draft && m.pendingSend == nil)
    }
}

@Test func newConversationTopicAndRecentsKeepAddressBoundaries() throws {
    var draft = MailDraft()
    draft.text = "\n  First line 🐻\r\nBcc: example@example.org\n"
    #expect(draft.conversationSubject == "First line 🐻")
    draft.text = String(repeating: "a", count: 100)
    #expect(draft.conversationSubject.count == 68)
    draft.subject = "My topic"
    #expect(draft.conversationSubject == "My topic")
    draft.subject = ""
    draft.thread = "existing"
    #expect(draft.conversationSubject.isEmpty)
    let picker = RecipientSearch("", people: Samples.members, contacts: [])
    let recent = picker.recent(["stranger@example.org", "maya@studio.example", "maya@studio.example"])
    #expect(recent.map(\.email) == ["maya@studio.example"])
}

@Test func agentReportVisibilityDoesNotChangeDelivery() {
    var db = Inbox()
    var report = Item(
        id: "report:example", source: .local, sender: "Local", title: "Completed", posts: [], destination: .agent)
    report.bucket = .seeing
    report.reportAttention = .fyi
    #expect(!InboxFocus(db).includes(report, at: .now))
    db.preferences.agentVisibility = .all
    #expect(InboxFocus(db).includes(report, at: .now))
    db.preferences.agentVisibility = .stream
    #expect(!InboxFocus(db).includes(report, at: .now) && report.inInbox)
    report.pinned = true
    #expect(InboxFocus(db).includes(report, at: .now))
    report.bucket = .closed
    #expect(!InboxFocus(db).includes(report, at: .now))
}

@Test @MainActor func suggestedReplyRequiresReviewAndUndoRestoresOnlyTheCustomerText() async throws {
    try await withInbox { model in
        var item = Samples.support()
        item.write("Private team draft", for: .team)
        model.db.items = [item]
        model.open(item.id)
        let suggestion = try #require(model.db.conversation(for: item).suggestion)
        #expect(model.pendingSend == nil && item.text(for: suggestion.audience).isEmpty)
        model.edit(item.id) { $0.teamTo = [] }
        #expect(throws: Problem.self) { try model.queueSuggestedReply(suggestion) }
        #expect(model.pendingSend == nil && model.item?.text(for: suggestion.audience) == "")
        model.edit(item.id) { $0.teamTo = item.teamTo }
        try model.queueSuggestedReply(suggestion)
        let pending = try #require(model.pendingSend)
        #expect(pending.sample && pending.message.text == suggestion.text)
        #expect(pending.message.to == "anna@pine.example" && pending.message.bcc == suggestion.recipients.bcc)
        model.undoSend(pending.id)
        await pending.job.value
        #expect(model.item?.replyProposal == nil && model.item?.text(for: suggestion.audience) == suggestion.text)
        #expect(model.item?.text(for: .team) == "Private team draft")
        #expect(model.item?.posts == item.posts)
    }
}

@Test @MainActor func newMessageAlwaysStartsFreshAndPreservesUnsentMail() async throws {
    try await withInbox { model in
        model.open("sample-support")
        model.compose(address: "first@example.org")
        var previous = try #require(model.newMessage)
        previous.subject = "Saved subject"
        previous.text = "Still editing"
        model.composing = previous
        model.db.keep(previous)

        model.compose()
        let next = try #require(model.newMessage)
        #expect(next.isEmpty && next.id != previous.id)
        #expect(model.db.drafts == [previous])
        model.toggleLookup()
        let lookup = try #require(model.quickLookup)
        lookup.scope = .commands
        let command = try #require(lookup.rows(in: model, compact: true).first { $0.id == .command(.newMessage) })
        model.performLookup(command)
        let fromLookup = try #require(model.newMessage)
        #expect(model.quickLookup == nil && fromLookup.isEmpty && fromLookup.id != next.id)
        model.leaveNewMessage()
        #expect(model.draftRow == previous && model.item?.id == "sample-support")
    }
}
