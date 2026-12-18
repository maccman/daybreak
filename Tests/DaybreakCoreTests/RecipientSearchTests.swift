import Foundation
import Testing

@testable import DaybreakCore

private let people = [
    Identity(name: "Maya Chen", handle: "maya", email: "maya@example.org"),
    Identity(name: "Scheduling", handle: "calendar", email: "help@example.org", kind: .agent),
]
private let contacts = [
    PhotoContact(email: "maya@example.org", name: "Maya"),
    PhotoContact(email: "sam@example.org", name: "Sam García"),
]

@Test func recipientPickerCombinesSavedContactsByAddress() throws {
    let search = RecipientSearch("", people: people, contacts: contacts)
    #expect(search.matches.map(\.email) == ["maya@example.org", "help@example.org", "sam@example.org"])
    #expect(search.matches.first?.handle == "@maya")
    let agent = RecipientSearch("@CAL", people: people, contacts: contacts)
    #expect(agent.matches.map(\.email) == ["help@example.org"])
    #expect(agent.matches.first?.kind == .agent)
    #expect(RecipientSearch("@sam", people: people, contacts: contacts).matches.isEmpty)
    #expect(RecipientSearch("sam gar", people: people, contacts: contacts).matches.first?.name == "Sam García")
}

@Test func completingARecipientPreservesOtherAddressesAndHandles() throws {
    for prefix in ["@maya, ", "MAYA@example.org;", "@maya ", "maya@example.org, @calendar  "] {
        let search = RecipientSearch(prefix + "Sam G", people: people, contacts: contacts)
        let match = try #require(search.matches.first)
        #expect(search.completing(match) == prefix + "sam@example.org")
    }
    let remaining = RecipientSearch("@maya, ", people: people, contacts: contacts)
    #expect(!remaining.matches.contains { $0.email == "maya@example.org" })
    let invalid = RecipientSearch("@unknown, may", people: people, contacts: contacts)
    let match = try #require(invalid.matches.first)
    #expect(throws: Problem.self) { try Address.resolve(invalid.completing(match), people: people) }
}

@Test func returnPreservesExactRecipientsEvenAfterAnInvalidAddress() {
    let field = "@unknown, am@example.org"
    let search = RecipientSearch(field, people: people, contacts: contacts)
    #expect(search.matches.map(\.email) == ["sam@example.org"])
    #expect(search.submitting(highlighted: nil) == field)
    #expect(search.submitting(highlighted: "sam@example.org") == "@unknown, sam@example.org")
    let handle = RecipientSearch("broken, @maya", people: people, contacts: contacts)
    #expect(handle.submitting(highlighted: nil) == "broken, @maya")
}

@Test func returnCompletesOnlyAnUnambiguousSearchOrExplicitSelection() {
    let many = RecipientSearch("a", people: people, contacts: contacts)
    #expect(many.submitting(highlighted: nil) == nil)
    #expect(many.submitting(highlighted: "maya@example.org") == "maya@example.org")
    let one = RecipientSearch("maya@example.org, sam g", people: people, contacts: contacts)
    #expect(one.submitting(highlighted: nil) == "maya@example.org, sam@example.org")
}

private let account = Mailbox(email: "me@example.org", cursor: "1")
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func sent(_ to: [String], cc: [String] = [], daysAgo: Int = 0) -> Post {
    var post = Post("You", "Hello", at: now.addingTimeInterval(-Double(daysAgo * 86400)), mine: true)
    post.mail = Envelope(
        from: account.email, to: to, cc: cc, replyTo: [], messageID: post.id, references: [], attachments: [])
    return post
}

private func thread(_ posts: [Post], owner: Mailbox = account) -> Item {
    let id = UUID().uuidString
    var item = Item(
        id: owner.threadID(id), source: .gmail, sender: "", title: "Project", posts: posts,
        destination: .gmail(thread: id, to: "", messageID: "", subject: "Project"))
    item.mailAccount = owner.email
    return item
}

@Test func sentRecipientsRankBothSearchAndRecentsByDecayedFrequency() {
    let frequent = "frequent@example.org"
    let recent = "recent@example.org"
    let older = "older@example.org"
    let stale = "stale@example.org"
    let items = [
        thread([sent([recent, recent], cc: [recent]), sent([older], daysAgo: 5)]),
        thread([sent([frequent], daysAgo: 10), sent([], cc: [frequent], daysAgo: 12)]),
        thread((0..<8).map { sent([stale], daysAgo: 180 + $0) }),
    ]
    let expected = [frequent, recent, older, stale]
    for batch in [items, Array(items.reversed())] {
        let history = RecipientHistory(mailbox: account, items: batch, now: now)
        let empty = RecipientSearch("", people: people, contacts: contacts, history: history)
        #expect(empty.recent(["sam@example.org", recent]).map(\.email) == expected)
        let typed = RecipientSearch("example", people: people, contacts: contacts, history: history)
        #expect(typed.matches.prefix(4).map(\.email) == expected)
        #expect(typed.submitting(highlighted: nil) == nil)
        #expect(typed.submitting(highlighted: older) == older)
    }
}

@Test func sentRecipientsUseOnlyVisibleConfirmedMailFromTheSelectedAccount() async throws {
    var db = Inbox()
    let other = Mailbox(email: "other@example.org", cursor: "2")
    db.mailboxes = [account, other]
    var archived = thread([sent([account.email, "one@example.org", "two@example.org"], cc: ["cc@example.org"])])
    archived.historyOnly = true
    archived.bucket = .closed
    var sample = thread([sent(["sample@example.org"])])
    sample.destination = .sample
    var uncertain = sent(["uncertain@example.org"])
    uncertain.mail?.uncertainAudience = true
    var incoming = sent(["stranger@example.org"], cc: ["bystander@example.org"])
    incoming.mine = false
    var draft = MailDraft()
    draft.from = account.email
    draft.to = "draft@example.org"
    db.keep(draft)
    db.items = [
        archived, sample, thread([uncertain, incoming, sent(["bad address"])]),
        thread([sent(["private@example.org"])], owner: other),
    ]
    let history = await db.recipientHistory(for: account, now: now)
    #expect(history.ranked == ["cc@example.org", "one@example.org", "two@example.org"])
    #expect(history.connection == account.id)
    #expect(await db.recipientHistory(for: other, now: now).ranked == ["private@example.org"])
    db.removeConnection(account.id)
    #expect(await db.recipientHistory(for: account).ranked.isEmpty)
}

@Test func savedIdentityWinsAtTheSentRankAndHandlesStayExplicit() {
    let history = RecipientHistory(
        mailbox: account,
        items: [
            thread([sent(["sam@example.org", "maya@example.org"]), sent(["sam@example.org"])])
        ], now: now)
    let search = RecipientSearch("", people: people, contacts: contacts, history: history)
    #expect(search.matches.map(\.name) == ["Sam García", "Maya Chen", "Scheduling"])
    #expect(search.matches[1].handle == "@maya")
    #expect(search.recent(["unknown@example.org", "sam@example.org", "help@example.org"]).count == 3)
    #expect(RecipientSearch("@sam", people: people, contacts: contacts, history: history).matches.isEmpty)
    let more = RecipientSearch("@maya, sa", people: people, contacts: contacts, history: history)
    #expect(more.submitting(highlighted: nil) == "@maya, sam@example.org")
    #expect(
        RecipientSearch("sam@example.org, sa", people: people, contacts: contacts, history: history).matches.isEmpty)
}

@Test func selectedRecipientsStayOutOfTheOtherFieldsSuggestions() {
    let history = RecipientHistory(
        mailbox: account, items: [thread([sent(["ana@example.org", "ana.lee@example.org"])])], now: now)
    let other = "ANA@example.org, @maya, sam@example.org, unfinished name"
    for query in ["", "ana", "example"] {
        let search = RecipientSearch(query, people: people, contacts: contacts, history: history, otherField: other)
        #expect(search.recent([]).map(\.email) == ["ana.lee@example.org"])
        #expect(search.matches.allSatisfy { ["ana.lee@example.org", "help@example.org"].contains($0.email) })
    }
    #expect(RecipientSearch("@maya", people: people, contacts: contacts, otherField: other).matches.isEmpty)
    let partial = RecipientSearch(
        "ana@example.org, unfinished, ana", people: people, contacts: contacts, history: history)
    #expect(partial.matches.map(\.email) == ["ana.lee@example.org"])
    #expect(partial.submitting(highlighted: nil) == "ana@example.org, unfinished, ana.lee@example.org")
}

@Test func gmailNamesSurviveSyncForSentRecipientsAndAuthenticatedSenders() async throws {
    func message(_ id: String, sent: Bool, from: String, to: String, cc: String = "", bcc: String = "") -> [String: Any]
    {
        [
            "id": id, "labelIds": [sent ? "SENT" : "INBOX"], "internalDate": "1700000000000",
            "payload": [
                "headers": [
                    ["name": "From", "value": from], ["name": "To", "value": to], ["name": "Cc", "value": cc],
                    ["name": "Bcc", "value": bcc],
                    ["name": "Authentication-Results", "value": "mx.google.com; dmarc=pass header.from=example.org"],
                ]
            ],
        ]
    }
    let messages = [
        message(
            "1", sent: true, from: account.email, to: #""Chen, Ana" <AC@example.org>, jd@example.org"#,
            cc: "Dev Patel <dp@example.org>"),
        message("2", sent: false, from: "Jane Doe <jd@example.org>", to: account.email),
        message("3", sent: false, from: "Unknown <uk@example.org>", to: account.email),
        message("4", sent: true, from: account.email, to: "Team <group@example.org>", bcc: "blind@example.org"),
    ]
    let item = try #require(Service.parseThread(JSON(["messages": messages]), id: "first", account: account.email))
    var db = Inbox()
    db.mailboxes = [account]
    db.merge([item])
    db.merge([item])
    let restored = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    let history = await restored.recipientHistory(for: account, now: now)
    #expect(
        history.names == [
            "ac@example.org": "Chen, Ana", "jd@example.org": "Jane Doe", "dp@example.org": "Dev Patel",
            "uk@example.org": "Unknown",
        ])
    #expect(history.received == ["uk@example.org"])
    let incoming = RecipientSearch("unknown", people: [], contacts: [], history: history)
    #expect(incoming.matches.map(\.email) == ["uk@example.org"])
    #expect(incoming.submitting(highlighted: nil) == nil)
    #expect(incoming.submitting(highlighted: "uk@example.org") == "uk@example.org")
    #expect(history.ranked == ["ac@example.org", "dp@example.org", "jd@example.org"])
    let result = RecipientSearch("ana", people: [], contacts: [], history: history)
    #expect(result.submitting(highlighted: nil) == "ac@example.org")
    let copy = RecipientSearch("ac@example.org, Jane D", people: [], contacts: [], history: history)
    #expect(copy.submitting(highlighted: nil) == "ac@example.org, jd@example.org")
    let saved = [PhotoContact(email: "jd@example.org", name: "Local name")]
    #expect(RecipientSearch("jane", people: [], contacts: saved, history: history).matches.isEmpty)
    var unverified = item
    unverified.posts[1].mail?.authenticated = false
    let limited = RecipientHistory(mailbox: account, items: [unverified], now: now)
    #expect(limited.names["jd@example.org"] == nil && limited.ranked.contains("jd@example.org"))
}

private func received(_ from: String, name: String? = nil, daysAgo: Int = 0) -> Post {
    var post = Post(name ?? from, "Hello", at: now.addingTimeInterval(-Double(daysAgo * 86400)))
    post.mail = Envelope(
        from: from, to: [account.email, "bystander@example.org"], cc: ["copy@example.org"],
        replyTo: ["redirect@example.org"], messageID: post.id, references: [], attachments: [],
        authenticated: true, uncertainAudience: false)
    return post
}

@Test func incomingSuggestionsUseOnlyTheAuthenticatedSenderAndStayOutOfRecents() {
    let bare = "jane.doe@example.org"
    let named = "author@example.org"
    var spoofed = received("spoofed@example.org", name: "Jane Doe")
    spoofed.mail?.authenticated = false
    var uncertain = received("hidden@example.org")
    uncertain.mail?.uncertainAudience = true
    var archive = thread([received(bare, daysAgo: 2), received(named, name: "First Name", daysAgo: 4)])
    archive.historyOnly = true
    archive.bucket = .closed
    var sample = thread([received("sample@example.org")])
    sample.destination = .sample
    let history = RecipientHistory(
        mailbox: account,
        items: [
            thread([
                received(named, name: "Latest Name"), received(account.email), received("bad address"),
                spoofed, uncertain,
            ]), archive, sample,
        ], now: now)
    #expect(history.received == [named, bare])
    #expect(history.names == [named: "Latest Name"])
    let empty = RecipientSearch("", people: [], contacts: [], history: history)
    #expect(empty.matches.isEmpty && empty.recent([named, bare]).isEmpty)
    for query in ["Jane", "dOE", "jane  do", "jane.doe@", bare] {
        let search = RecipientSearch(query, people: [], contacts: [], history: history)
        #expect(search.matches.map(\.email) == [bare])
        #expect(search.matches.first?.name == bare)
        #expect(search.matches.first?.otherAccount == nil)
    }
    let copies = RecipientSearch("other@example.org, latest", people: [], contacts: [], history: history)
    #expect(copies.submitting(highlighted: named) == "other@example.org, " + named)
    let addressOnly = [PhotoContact(email: named, name: named)]
    let lookup = RecipientSearch("latest", people: [], contacts: addressOnly, history: history)
    #expect(lookup.matches.map(\.name) == ["Latest Name"])
    #expect(lookup.submitting(highlighted: nil) == nil)
    let saved = [PhotoContact(email: named, name: "My contact")]
    #expect(RecipientSearch("latest", people: [], contacts: saved, history: history).matches.isEmpty)
    #expect(
        RecipientSearch("author", people: [], contacts: saved, history: history).matches.map(\.name) == ["My contact"])
}

@Test func newMessageSearchFindsDistinctAddressesInAnotherMailboxOnlyWhileTyping() async {
    let work = Mailbox(email: "work@example.org", cursor: "2")
    let direct = "rich.hunter@example.org"
    let event = "rich.hunter@event.example.org"
    var db = Inbox()
    db.mailboxes = [account, work]
    db.items = [
        thread([received(direct), sent([direct], daysAgo: 2)]),
        thread([received(event, name: "Rich Hunter")]),
        thread([received(work.email)]),
    ]
    let active = await db.recipientHistory(for: work, now: now)
    let personal = await db.recipientHistory(for: account, now: now)
    func search(_ query: String, cc: String = "") -> RecipientSearch {
        RecipientSearch(query, people: [], contacts: [], history: active, otherField: cc, otherHistories: [personal])
    }
    for query in ["", "r", "@rich", work.email] { #expect(search(query).matches.isEmpty) }
    for query in ["rich", "Rich Hunter", "hunter", "RICH.HU"] {
        let result = search(query)
        #expect(result.matches.map(\.email) == [direct, event])
        #expect(result.matches.allSatisfy { $0.otherAccount == account.email })
        #expect(result.submitting(highlighted: direct) == direct)
    }
    let remaining = search("prior@example.org, rich", cc: event + ", unfinished name")
    #expect(remaining.matches.map(\.email) == [direct])
    #expect(remaining.submitting(highlighted: nil) == nil)
    #expect(remaining.submitting(highlighted: direct) == "prior@example.org, " + direct)
    #expect(search(direct).submitting(highlighted: nil) == direct)
    #expect(search(direct + ", rich").matches.map(\.email) == [event])
    let saved = [PhotoContact(email: direct, name: "Local Name")]
    let duplicate = RecipientSearch("rich", people: [], contacts: saved, history: active, otherHistories: [personal])
    #expect(duplicate.matches.map(\.name) == ["Local Name", "Rich Hunter"])
    #expect(duplicate.matches.first?.otherAccount == nil)
    #expect(RecipientSearch("rich", people: [], contacts: [], history: active).matches.isEmpty)
    db.removeConnection(account.id)
    #expect(await db.recipientHistory(for: account, now: now).received.isEmpty)
}
