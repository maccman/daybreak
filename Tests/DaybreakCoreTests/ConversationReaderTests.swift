import Foundation
import Testing

@testable import DaybreakCore

@Test func privateNotePrecedesBothThePendingAndSentReply() throws {
    let noteTime = try #require(ISO8601DateFormatter().date(from: "2026-12-18T09:10:00Z"))
    var item = Samples.support(now: noteTime)
    let audience = Audience.customer(postID: item.posts[3].id)
    item.write("Here is the update.", for: audience)
    let conversation = Conversation(item: item, linked: [], team: [])
    let draft = try conversation.draft(for: audience)
    var reply = try draft.outgoingPost()
    reply.date = noteTime.addingTimeInterval(300)
    let pending = conversation.readerEntries(outgoing: reply)
    #expect(pending.suffix(2).map(\.kind) == [.note, .outgoing])
    #expect(conversation.posts == item.posts)

    reply.id = "gmail-sent"
    item.posts.append(reply)
    let sent = Conversation(item: item, linked: [], team: [])
    #expect(sent.readerEntries().suffix(2).map(\.id) == [.note(item.notes[0].id), .post(reply.id)])
    #expect(sent.visible(to: draft.to).last == reply)
    #expect(!sent.visible(to: draft.to).contains(item.notes[0]))
}

@Test func notesInterleaveWithMessagesWithoutChangingTheirIndicesOrSearchTargets() throws {
    var item = Samples.support()
    let customer = item.posts[3]
    let note = Post("Local agent", "Check invoice number", at: customer.date.addingTimeInterval(-60), id: customer.id)
    item.notes.append(note)
    let conversation = Conversation(item: item, linked: [], team: [])
    let pending = Post("You", "Just sent", at: customer.date.addingTimeInterval(60), mine: true)
    let entries = conversation.readerEntries(outgoing: pending)
    #expect(
        entries.map(\.kind) == [
            .message(0), .message(1), .message(2), .note, .message(3), .outgoing, .message(4), .note,
        ])
    let hits = conversation.matches(try #require(SearchPhrase("invoice number")))
    #expect(hits.map(\.id) == [.post(item.posts[2].id), .note(note.id), .post(customer.id), .note(item.notes[0].id)])
}

@Test func outgoingAvatarUsesOnlyASingleToRecipient() throws {
    var draft = MailDraft()
    draft.from = "me@example.org"
    draft.to = "avery@example.org"
    draft.cc = "casey@example.org"
    let post = try draft.outgoingPost()
    #expect(post.avatarEmail == "avery@example.org")

    draft.to += ", jamie@example.org"
    #expect(try draft.outgoingPost().avatarEmail == nil)
}

@Test func openingSkipsReadGmailRepliesAndSentMail() throws {
    let messages: [[String: Any]] = [
        ["id": "one", "labelIds": ["UNREAD"]],
        ["id": "two", "labelIds": ["INBOX"]],
        ["id": "three", "labelIds": ["UNREAD"]],
        ["id": "four", "labelIds": ["INBOX"]],
        ["id": "five", "labelIds": ["SENT", "UNREAD"]],
    ]
    var item = try #require(Service.parseThread(JSON(["messages": messages]), id: "thread"))
    let unread = try #require(UnreadRange(item: item, posts: item.posts))
    #expect(unread.first == "one")
    #expect(unread.latest == "three")
    item.lastReadPostID = "one"
    #expect(UnreadRange(item: item, posts: item.posts)?.first == "three")
    item.lastReadPostID = "three"
    #expect(UnreadRange(item: item, posts: item.posts) == nil)
}

@Test func openingOlderMailKeepsTheFirstUnreadVisibleInHistory() throws {
    var item = Samples.support()
    item.posts = (0..<7).map { Post("A", "Message \($0)") } + [Post("You", "Sent", mine: true)]
    item.initialUnreadPostID = item.posts[1].id
    let unread = try #require(UnreadRange(item: item, posts: item.posts))
    #expect(unread.latest == item.posts[6].id)
    let window = ReaderHistory(posts: item.posts, unread: unread.first, showAll: false)
    #expect(window.earlier(in: item.posts) == 1)
}

@Test func historyProtectsUnreadMessagesAndKeepsTheWindowStable() {
    let posts = (0..<7).map { Post("A", "Message \($0)") }
    let window = ReaderHistory(posts: posts, unread: nil, showAll: false)
    #expect(window.earlier(in: posts) == 4)
    #expect(window.earlier(in: posts + [Post("B", "Arrived")]) == 4)
    #expect(window.earlier(in: [Post("B", "Backfill")] + posts) == 5)
    #expect(window.earlier(in: posts.filter { $0.id != posts[4].id }) == 0)
    #expect(ReaderHistory(posts: posts, unread: posts[1].id, showAll: false).earlier(in: posts) == 1)
    #expect(ReaderHistory(posts: posts, unread: posts[6].id, showAll: false).earlier(in: posts) == 4)
    #expect(ReaderHistory(posts: posts, unread: "unknown", showAll: false).earlier(in: posts) == 0)
    #expect(ReaderHistory(posts: posts, unread: nil, showAll: true).earlier(in: posts) == 0)
    #expect(ReaderHistory(posts: Array(posts.prefix(5)), unread: nil, showAll: false).earlier(in: posts) == 0)
}

@Test func collapsedHistoryKeepsTheSameFirstEmailWhenNotesAreInterleaved() {
    var item = Samples.support()
    item.posts.append(Post("You", "Sent", at: item.notes[0].date.addingTimeInterval(300), mine: true))
    item.notes.append(Post("Agent", "Earlier note", at: item.posts[1].date))
    let window = ReaderHistory(posts: item.posts, unread: nil, showAll: false)
    let entries = Conversation(item: item, linked: [], team: []).readerEntries()
    #expect(window.earlier(in: item.posts) == 3)
    #expect(window.earlier(in: entries) == 4)
    #expect(
        entries.dropFirst(window.earlier(in: entries)).map(\.kind) == [.message(3), .message(4), .note, .message(5)])
}

private func forwarded(
    _ body: String, from: String = "sender@example.com", subject: String = "Details",
    files: [MailPart] = []
) -> Conversation {
    var item = Samples.support()
    item.title = "Re: Details"
    var original = Post("Sender", "See the attached file.\n\n-- \nA. Sender\nMain Street, Town")
    let doc = MailPart(id: "first", name: "file.pdf", size: 512, contentType: "application/pdf")
    original.mail = Envelope(
        from: "sender@example.com", to: ["b@example.com"], cc: ["c@example.com"],
        replyTo: [], messageID: "m1", references: [], attachments: [doc])
    var fwd = Post(
        "B",
        """
        Please check this.
        ---------- Forwarded message ---------
        From: Sender <\(from)>
        Date: Monday
        Subject: \(subject)
        To: b@example.com
        Cc: c@example.com

        \(body)
        """.replacingOccurrences(of: "\n", with: "\r\n"), at: original.date.addingTimeInterval(1))
    fwd.mail = Envelope(
        from: "b@example.com", to: ["c@example.com"], cc: [], replyTo: [],
        messageID: "m2", references: [], attachments: files)
    item.posts = [original, fwd]
    return Conversation(item: item, linked: [], team: [])
}

private let copyBody = """
    See the attached
    file.

    --
    A. Sender
    Main Street
    <https://www.google.com/maps/search/Main+Street?entry=gmail&source=g>, Town
    """

@Test func duplicateForwardKeepsCommentaryAndDistinctFiles() throws {
    let doc = MailPart(id: "new", name: "file.pdf", size: 512, contentType: "application/pdf")
    let changed = MailPart(id: "changed", name: "file.pdf", size: 513, contentType: "application/pdf")
    let other = MailPart(id: "other", name: "file.pdf", size: 512, contentType: "application/pdf")
    let c = forwarded(copyBody, files: [doc, changed, other])
    let match = try #require(c.forwardDisclosure(at: 1, startingAt: 0))
    #expect(match.introduction == "Please check this.")
    #expect(match.repeatedParts == ["new"])
    #expect(c.posts[1].mail?.attachments.count == 3)
    #expect(c.audienceChanged(at: 1))
    let standalone = try #require(c.forwardDisclosure(at: 1, startingAt: 1))
    #expect(standalone.introduction == "Please check this.")
    #expect(standalone.repeatedParts.isEmpty)
    #expect(c.posts[1].readableText(includingForward: true) == c.posts[1].text)
}

@Test func changedForwardStaysVisible() {
    for c in [
        forwarded(copyBody + "\nAn important follow-up."),
        forwarded(copyBody.replacingOccurrences(of: "attached", with: "new")),
    ] {
        #expect(c.forwardDisclosure(at: 1, startingAt: 0) == nil)
        #expect(c.posts[1].readableText(includingForward: true) == c.posts[1].text)
    }
}

@Test func unrelatedForwardsNeverGroupAttachments() throws {
    let doc = MailPart(id: "new", name: "file.pdf", size: 512, contentType: "application/pdf")
    for c in [
        forwarded(copyBody, from: "unrelated@example.com", files: [doc]),
        forwarded(copyBody, subject: "Different thread", files: [doc]),
    ] {
        let disclosure = try #require(c.forwardDisclosure(at: 1, startingAt: 0))
        #expect(disclosure.repeatedParts.isEmpty)
    }
}

private func groupThenDirect(
    domain: String = "studio.example", senderDomain: String? = nil,
    group: [String: String] = [:], note: [String: String] = [:]
) throws -> Conversation {
    let account = "me@" + domain
    let sender = "maya@" + (senderDomain ?? domain)
    func message(_ id: String, from: String, to: String, extra: [String: String]) -> [String: Any] {
        var fields = [
            "From": from, "To": to, "Subject": "Details", "Message-ID": "<\(id)@studio.example>",
            "Authentication-Results": "mx.google.com; dmarc=pass header.from=\(from.split(separator: "@").last!)",
        ]
        fields.merge(extra) { _, new in new }
        return [
            "id": id, "internalDate": id, "snippet": "Note \(id)",
            "payload": ["headers": fields.map { ["name": $0.key, "value": $0.value] }],
        ]
    }
    let messages = [
        message("1", from: "sender@" + domain, to: "\(sender), \(account)", extra: group),
        message("2", from: sender, to: account, extra: note),
    ]
    var item = try #require(Service.parseThread(JSON(["messages": messages]), id: "thread", account: account))
    item.posts[1].text = """
        Can we discuss this?
        ---------- Forwarded message ---------
        From: sender@\(domain)
        Subject: Details

        Note 1
        """
    return Conversation(item: item, linked: [], team: [])
}

@Test func directWorkForwardUsesDiscussionStylingWithoutChangingTheReply() throws {
    let c = try groupThenDirect()
    #expect(c.directWorkNoteIDs == ["2"])
    #expect(c.forwardDisclosure(at: 1, startingAt: 0)?.introduction == "Can we discuss this?")
    #expect(!c.internalPost(c.posts[1]))
    #expect(c.teamRecipients.isEmpty)
    #expect(c.defaultAudience == .customer(postID: "2"))
    let reply = try #require(c.recipients(for: .customer(postID: "2")))
    #expect(reply.to == ["maya@studio.example"] && reply.cc.isEmpty && reply.bcc.isEmpty)
    #expect(c.visible(to: "sender@studio.example") == [c.posts[0]])
    #expect(SummaryInput(c)?.text.contains("Can we discuss this?") == true)

    let approved = Conversation(item: c.item, linked: [], team: Samples.members)
    #expect(approved.directWorkNoteIDs.isEmpty)
    #expect(approved.internalPost(approved.posts[1]))
    #expect(approved.defaultAudience == .team)
    #expect(SummaryInput(approved)?.text.contains("Can we discuss this?") == false)
}

@Test func directWorkStylingRequiresAnAuthenticatedChangeFromGroupToIndividual() throws {
    let cc = try groupThenDirect(group: ["To": "me@studio.example", "Cc": "maya@studio.example"])
    var item = cc.item
    item.posts[1].text = "Can we discuss this?"
    #expect(Conversation(item: item, linked: [], team: []).directWorkNoteIDs == ["2"])
    item.posts[0].date = item.posts[1].date.addingTimeInterval(60)
    #expect(Conversation(item: item, linked: [], team: []).directWorkNoteIDs.isEmpty)

    for domain in ["gmail.com", "googlemail.com"] {
        #expect(try groupThenDirect(domain: domain).directWorkNoteIDs.isEmpty)
    }
    for domain in ["other.example", "sub.studio.example", "notstudio.example"] {
        #expect(try groupThenDirect(senderDomain: domain).directWorkNoteIDs.isEmpty)
    }
    #expect(try groupThenDirect(group: ["To": "me@studio.example"]).directWorkNoteIDs.isEmpty)
    #expect(try groupThenDirect(group: ["To": "me@studio.example, other@studio.example"]).directWorkNoteIDs.isEmpty)
    #expect(try groupThenDirect(group: ["Authentication-Results": ""]).directWorkNoteIDs.isEmpty)
    for headers in [
        ["Authentication-Results": ""], ["To": "me@studio.example, other@studio.example"],
        ["Cc": "other@studio.example"], ["Cc": "malformed"], ["Bcc": "hidden@studio.example"],
        ["Reply-To": "other@studio.example"], ["List-ID": "list"], ["Auto-Submitted": "auto-generated"],
        ["X-Daybreak-Team-V1": "unverified"],
    ] {
        #expect(try groupThenDirect(note: headers).directWorkNoteIDs.isEmpty)
    }
}

@Test func valedictionBeforeSignatureFoldsButShortThanksStaysVisible() {
    #expect(MailBody.visible("Done!\n\nWarm Regards,\n\n-- \nPat Smith") == "Done!")
    #expect(MailBody.visible("Thanks!\n\n-- \nPat Smith") == "Thanks!")
    #expect(MailBody.visible("Please send this.\n\nSincerely,\n\nPat\nP.S. Some news.").contains("Some news."))
}
