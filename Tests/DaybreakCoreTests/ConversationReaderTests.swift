import Foundation
import Testing

@testable import DaybreakCore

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

@Test func valedictionBeforeSignatureFoldsButShortThanksStaysVisible() {
    #expect(MailBody.visible("Done!\n\nWarm Regards,\n\n-- \nPat Smith") == "Done!")
    #expect(MailBody.visible("Thanks!\n\n-- \nPat Smith") == "Thanks!")
    #expect(MailBody.visible("Please send this.\n\nSincerely,\n\nPat\nP.S. Some news.").contains("Some news."))
}
