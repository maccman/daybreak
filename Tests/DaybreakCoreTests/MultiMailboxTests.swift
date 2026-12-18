import Foundation
import Testing

@testable import DaybreakCore

private func sharedThread(_ account: String) throws -> Item {
    let json = JSON(
        [
            "messages": [
                [
                    "id": "revision", "labelIds": ["INBOX", "UNREAD"], "snippet": "Please review the edits",
                    "payload": [
                        "headers": [
                            ["name": "From", "value": "sender@example.org"],
                            ["name": "Subject", "value": "Publication"],
                            ["name": "Message-ID", "value": "<original@example.org>"],
                            ["name": "To", "value": account],
                        ]
                    ],
                ]
            ]
        ] as [String: Any])
    return try #require(Service.parseThread(json, id: "shared", account: account))
}

@Test func mailboxIDsAndLocalStateSurviveRelaunchAndRemoval() throws {
    let original = "sam+home@example.org"
    let other = "sam@studio.example"
    var initial = Inbox()
    var box = Mailbox(email: original, cursor: "21")
    box.pending = .init(ids: ["pending"], initial: true, processed: 1, nextBatch: .now)
    _ = try initial.addMailbox(box)
    initial.services.append(.github)
    initial.setPaused(true, for: box.id)
    initial.synced[box.id] = Date(timeIntervalSince1970: 600)
    var old = box.localItem(try sharedThread(original))
    var draft = try MailDraft(reply: old, from: original, all: false)
    draft.text = "Private text"
    old.pinned = true
    old.notes = [Post("Me", "Private note")]
    initial.items = [old]
    initial.keep(draft)
    initial.rules = [Rule(.gmail, sender: old.correspondent, bucket: .hidden, mailAccount: original)]
    var inbox = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(initial))
    let added = try inbox.addMailbox(Mailbox(email: other, cursor: "22"))
    #expect(inbox.mailboxes == [box, added])
    #expect(box.id.key == "Gmail:" + box.connectionID.uuidString)
    #expect(inbox.synced[box.id] == initial.synced[box.id])
    #expect(inbox.activeMailboxes == [added])
    #expect(inbox.threadID(for: draft) == old.id)
    #expect(inbox.replyDraft(for: inbox.items[0]) == draft)
    #expect(
        inbox.items[0].link?.absoluteString
            == "https://mail.google.com/mail/?authuser=sam%2Bhome@example.org#all/shared")
    #expect(inbox.rules[0].mailAccount == original)
    let changed = inbox.merge([try sharedThread(other)])
    #expect(changed == [added.threadID("shared")])
    #expect(inbox.items[0].notes == old.notes && inbox.items[0].pinned == true)
    #expect(inbox.items[1].notes.isEmpty && inbox.items[1].pinned != true)
    #expect(inbox.items[1].bucket != .hidden && inbox.replyDraft(for: inbox.items[1]) == nil)
    inbox.removeConnection(added.id)
    #expect(inbox.mailboxes == [box] && inbox.paused(box.id))
    #expect(inbox.items.map(\.id) == [old.id] && inbox.drafts == [draft])
    #expect(inbox.connections == [box.id, .service(.github)])
    inbox.removeConnection(box.id)
    #expect(inbox.threadID(for: draft) == nil)
    #expect(
        inbox.connections == [.service(.github)] && inbox.mailboxes.isEmpty && inbox.rules.isEmpty
            && inbox.drafts.isEmpty)
}

@Test func newMailboxUsesGmailTriageAndItsOwnSearchFilter() async throws {
    var inbox = Inbox()
    let first = try inbox.addMailbox(Mailbox(email: "home@example.org", cursor: "1"))
    let second = try inbox.addMailbox(Mailbox(email: "work@example.org", cursor: "2"))
    inbox.preferences.selectTriage(.api)
    inbox.preferences.triageSources = [.gmail]
    inbox.merge([try sharedThread(first.email), try sharedThread(second.email)])
    let work = try #require(inbox.items.last)
    #expect(inbox.mcpAccounts.isEmpty)
    #expect(await inbox.existingMail(contacts: []).count == 2)
    let allowed = try #require(inbox.candidate(work))
    inbox.setPaused(true, for: second.id)
    #expect(!inbox.isCurrent(allowed))
    #expect(await inbox.existingMail(contacts: []).map(\.id) == [inbox.items[0].id])
    inbox.setPaused(false, for: second.id)
    inbox.preferences.selectTriage(.onDevice)
    inbox.preferences.triageSources = [.gmail]
    #expect(await inbox.existingMail(contacts: []).count == 2)
    inbox.setPaused(true, for: first.id)
    #expect(await inbox.existingMail(contacts: []).map(\.id) == [work.id])
    var filter = InboxFilters()
    filter.mailAccount = second.email
    let index = ConversationIndex(items: inbox.items, team: [])
    let hits = try await InboxSearch().find("publication", in: inbox, generation: 1, filters: filter, index: index)
    #expect(hits == [work])
    var draft = try MailDraft(reply: work, from: second.email, all: false)
    draft.text = "Work draft"
    inbox.keep(draft)
    let protected = MailProtection(inbox, contacts: [])
    #expect(protected.hasConversation(work) && !protected.hasConversation(inbox.items[0]))
}

@Test(arguments: TriageEngine.allCases.filter { $0 != .local })
func retiringMailboxRestrictionsDoesNotExpandSavedAccess(engine: TriageEngine) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Persistence(url: folder.appendingPathComponent("test.sqlite"))
    var old = Inbox()
    let first = try old.addMailbox(Mailbox(email: "home@example.org", cursor: "1"))
    let second = try old.addMailbox(Mailbox(email: "work@example.org", cursor: "2"))
    old.preferences.selectTriage(engine)
    old.preferences.triageSources = [.gmail, .local]
    old.preferences.reviewSentMail = true
    old.preferences.mcpAccess = [first.id.key: .update, second.id.key: .update]
    old.preferences.messageHooks = [first.id.key: MessageHook(agent: .codex)]
    old.mailboxes[1].localAutomationOnly = true
    try store.save(old)

    var inbox = try store.load()
    #expect(inbox.mcpAccounts == [first.id.key: .update])
    #expect(inbox.preferences.messageHooks == old.preferences.messageHooks)
    #expect(inbox.preferences.triage == engine)
    #expect(inbox.preferences.needsGmailConsent == !engine.runsOnMac)
    #expect(inbox.preferences.triageSources == (engine.runsOnMac ? [.gmail, .local] : [.local]))
    #expect(inbox.preferences.reviewSentMail == engine.runsOnMac)

    // Renewing Gmail access cannot revive the old sent-mail or MCP permissions.
    inbox.preferences.triageSources = [.gmail, .local]
    #expect(inbox.preferences.reviewSentMail == engine.runsOnMac)
    #expect(inbox.mcpAccounts[second.id.key] == nil)
    inbox.preferences.mcpAccess?[second.id.key] = .read
    inbox.preferences.reviewSentMail = true
    try store.save(inbox)
    let reopened = try store.load()
    #expect(reopened.mcpAccounts[second.id.key] == .read)
    #expect(reopened.preferences.triageSources == [.gmail, .local])
    #expect(reopened.preferences.reviewSentMail)
}

@Test func accountPickerIsSpecificToGmailOAuth() throws {
    for purpose in [GoogleAccess.Purpose.gmail, .gemini] {
        let url = try GoogleAccess.authorization(
            clientID: "test", port: 1234, state: "nonce", challenge: "proof", purpose: purpose)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let prompt = try #require(items?.first { $0.name == "prompt" }?.value)
        #expect(prompt.contains("consent"))
        #expect(prompt.contains("select_account") == (purpose == .gmail))
    }
}
