import Foundation
import Testing

@testable import DaybreakCore

private func parsedMail(
    _ body: String, html: Bool = false, alternative: String? = nil, files: [[String: Any]] = []
) throws -> Item {
    var parts: [[String: Any]] = [
        ["mimeType": html ? "text/html" : "text/plain", "body": ["data": Data(body.utf8).base64URL]]
    ]
    if let alternative {
        parts.append(["mimeType": "text/html", "body": ["data": Data(alternative.utf8).base64URL]])
        parts = [["mimeType": "multipart/alternative", "parts": parts]]
    }
    let message: [String: Any] = [
        "id": "incoming", "labelIds": ["INBOX"],
        "payload": ["headers": [["name": "From", "value": "Taylor <taylor@example.com>"]], "parts": parts + files],
    ]
    let json = try JSON(data: JSONSerialization.data(withJSONObject: ["messages": [message]]))
    return try #require(Service.parseThread(json, id: "thread", account: "a@example.com"))
}

@Test func hidesTailQuotesAndSignaturesWithoutLosingSearchOrCopy() throws {
    let text =
        "All set.\r\n\r\nBest,\r\nTaylor\r\n+1 555 123 4567\r\n\r\nOn Monday, January 5,\r\nAlex wrote:\r\n> Payment failed"
    let item = try parsedMail(text)
    #expect(item.preview == "All set.")
    #expect(item.posts[0].text == text)
    #expect(item.searchText.contains("Payment failed"))
    var db = Inbox()
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    db.merge([item])
    #expect(db.items[0].bucket == .inbox)
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.message == "All set.")
}

@Test func gmailSignatureWithLinkedPromotionsFoldsAfterTheLastRealQuestion() throws {
    let body = "Here are the plans ( https://example.org/plans ). Would you like a tour?"
    let text = """
        \(body)

        - Taylor

        --
        Taylor Jones
        Director, Example Studio
        Already a member? Check out the new space
        ( https://example.org/members?from=email ), open every day!
        Sign up for our newsletter ( https://example.org/news ).
        """.replacingOccurrences(of: "\n", with: "\r\n")
    let item = try parsedMail(text)
    let post = try #require(item.posts.first)
    #expect(post.readableText == body)
    #expect(item.preview == body)
    #expect(post.messageText == text)
    #expect(item.searchText.contains("newsletter"))
    let summary = try #require(SummaryInput(Conversation(item: item, linked: [], team: [])))
    #expect(summary.text.contains("Would you like a tour?"))
    #expect(!summary.text.contains("newsletter"))
}

@Test func signatureFoldsMatchingSignOffsAndLinksWithQueryParameters() {
    for signOff in ["-Taylor", "– Taylor Jones", "• Taylor", "* Taylor"] {
        let text = "Done.\n\n\(signOff)\n\n-- \nTaylor Jones\nhttps://example.org/?ref=mail"
        #expect(MailBody.visible(text) == "Done.")
    }
    #expect(MailBody.visible("Thanks!\n\n- Taylor\n\n--\nTaylor Jones") == "Thanks!")
    #expect(MailBody.visible("Done.\n\nBest,\nTaylor\nwww.example.org/?ref=mail") == "Done.")
    let compact = "Done.\n-Taylor\n--\nTaylor Jones\nNew here? Visit our site ( https://example.org )."
    #expect(MailBody.visible(compact) == "Done.")
}

@Test func signaturesPreserveListsQuestionsAndPostscripts() {
    for body in [
        "Invite:\n- Morgan\n- Taylor", "Invite:\n- Morgan\n\n- Taylor", "Invite:\n\n- Taylor",
        "Done.\n\n- Morgan", "Done.\n\n- Taylor can help", "- Taylor",
    ] {
        #expect(MailBody.visible(body + "\n\n--\nTaylor Jones") == body)
    }
    for extra in [
        "Can you send the details?", "Can you review this? https://example.org/plans",
        "New here? Visit our site.", "New here? Visit https://example.org and let me know?",
        "Did you see https://example.org/plans?", "P.S. Please call.", "PS: Please call.",
    ] {
        let text = "Done.\n\n- Taylor\n\n--\nTaylor Jones\ntaylor@example.org\n\n" + extra
        #expect(MailBody.visible(text) == text)
    }
}

@Test func standaloneGmailForwardKeepsOnlyTheNoteInPreviewsAndSummaries() throws {
    let note = "Could we move this form into the app?\nI’d like to have it ready for January."
    let text = """
        \(note)

        ---------- Forwarded message ---------
        From: <sender@example.org>
        Date: Wed, Dec 16, 2026 at 2:47 PM
        Subject: Re: Feedback on the form To: <taylor@example.com>

        Here are my notes.

        1. Why do I need to fill this in?
        2. Can I save my progress?

        On Tuesday, Taylor wrote:
        > Try the new form.
        """.replacingOccurrences(of: "\n", with: "\r\n")
    let item = try parsedMail(text)
    let conversation = Conversation(item: item, linked: [], team: [])
    let disclosure = try #require(conversation.forwardDisclosure(at: 0, startingAt: 0))
    #expect(disclosure.introduction == note)
    #expect(disclosure.quotedText.hasPrefix("---------- Forwarded message"))
    #expect(disclosure.quotedText.hasSuffix("> Try the new form."))
    #expect(disclosure.repeatedParts.isEmpty)
    #expect(item.posts[0].readableText == note)
    #expect(item.posts[0].readableText(includingForward: true) == text)
    #expect(item.preview == note.singleLine)
    #expect(item.posts[0].text == text)
    #expect(item.searchText.contains("save my progress"))
    let summary = try #require(SummaryInput(conversation))
    #expect(summary.text.contains("move this form"))
    #expect(!summary.text.contains("save my progress"))
}

@Test func htmlForwardDisclosureRestoresTheQuoteAndProtectsBottomReplies() throws {
    let html = """
        <div>Please check this.</div><div class="gmail_quote">---------- Forwarded message ---------<br>\
        From: Casey &lt;casey@example.org&gt;<br>Subject: A question<br><br>Earlier message.</div>
        """
    let item = try parsedMail(html, html: true)
    let conversation = Conversation(item: item, linked: [], team: [])
    let disclosure = try #require(conversation.forwardDisclosure(at: 0, startingAt: 0))
    #expect(disclosure.introduction == "Please check this.")
    #expect(disclosure.quotedText.contains("Earlier message."))

    let reply = try parsedMail(html + "<div>And call me.</div>", html: true)
    #expect(reply.preview == "Please check this. And call me.")
    #expect(Conversation(item: reply, linked: [], team: []).forwardDisclosure(at: 0, startingAt: 0) == nil)
}

@Test func forwardedHeadersCanWrapAndVaryByMailClient() {
    for divider in ["  ----- FORWARDED MESSAGE ----- ", "Begin forwarded message:"] {
        let text = """
            Please take a look.

            \(divider)

            From: Casey <casey@example.org>
            Subject: A long subject that wraps
            onto another line
            Date: Friday
            To: Taylor <taylor@example.com>

            Earlier message.
            """
        #expect(MailBody.visible(text) == "Please take a look.")
    }
}

@Test func forwardWithoutANoteOrRecognizableHeadersStaysReadable() {
    let divider = "---------- Forwarded message ---------"
    for text in [
        "\(divider)\nFrom: sam@example.org\nDate: Friday\nSubject: Plans\n\nOnly message",
        "I used this divider:\n\(divider)\nKeep this paragraph.",
        "Intro\n\(divider)\nFrom: Pat\n\nKeep this paragraph.",
        "Is this a forwarded message?\nFrom: sam@example.org\nSubject: Plans\n\nKeep this paragraph.",
    ] {
        #expect(MailBody.visible(text) == text)
    }
}

@Test func preservesAnswersBetweenAndAfterQuotes() {
    let original = "On Monday Taylor wrote:\n> First?\nYes.\n> And the second?\nNo.\n\nSent from my iPhone"
    #expect(MailBody.visible(original) == "Yes.\nNo.")
    #expect(MailBody.visible("> repeated\n> quotes") == "> repeated\n> quotes")
    #expect(MailBody.visible("Got it.\n\n-- \nJo Jones\nAcme | Client support") == "Got it.")
    #expect(
        MailBody.visible("The answer is > 5.\nThank you for checking.") == "The answer is > 5.\nThank you for checking."
    )
    #expect(MailBody.visible("Thanks.\n\nFrom: Me\nSent: Friday\nTo: You\nSubject: Previous\nOlder text") == "Thanks.")
    #expect(MailBody.visible("Approved.\nConfidentiality notice: private") == "Approved.")
    #expect(MailBody.visible("Yes\n\nThanks,\nTerry\n\nP.S. Please call.").contains("Please call."))
    let local = Post("Local", original)
    #expect(local.readableText == original)
}

@Test func htmlContainersCollapseWithoutRemovingTheNextReply() throws {
    let html = """
        <div>First</div><div class="gmail_quote"><div>earlier</div><blockquote>old</blockquote></div>
        <div>Second</div><div class="gmail_signature">Signature</div>
        """
    let item = try parsedMail(html, html: true)
    #expect(item.preview == "First Second")
    #expect(item.posts[0].text.contains("Signature"))
    #expect(item.searchText.contains("earlier"))
    #expect(try parsedMail("<blockquote>Only quote</blockquote>", html: true).preview == "Only quote")
    #expect(MailBody.htmlParts("<div class='gmail_quote'>Unbalanced") == nil)
}

@Test func htmlSignatureFoldsInPlainMailWithoutReplacingTheBody() throws {
    let body = "Please review the notes <https://example.org/notes>.\r\n\r\nCan you join?"
    let text =
        body
        + "\r\n\r\n- Taylor\r\n\r\n-- \r\nTaylor Jones\r\nDesign & Research\r\nCurious? Our latest work\r\n<https://example.org/work?a=1&b=2>"
    let html = """
        <div>Please review the <a href="https://example.org/notes">notes</a>.</div><div>Can you join?</div>
        <div>- Taylor</div><div>-- </div>
        <div class="extra gmail_signature" data-smartmail="gmail_signature">
          <div>Taylor&nbsp;Jones</div>Design &amp; Research<br>Curious? <a href="https://example.org/work?a=1&amp;b=2">Our latest work</a>
        </div>
        """
    let item = try parsedMail(text, alternative: html)
    let post = try #require(item.posts.first)
    #expect(post.readableText == body)
    #expect(item.preview == body.singleLine)
    #expect(post.messageText == text)
    #expect(item.searchText.contains("latest work"))
    let summary = try #require(SummaryInput(Conversation(item: item, linked: [], team: [])))
    #expect(summary.text.contains("Can you join?"))
    #expect(!summary.text.contains("latest work"))
    var db = Inbox()
    db.preferences.selectTriage(.api)
    db.preferences.triageSources = [.gmail]
    db.merge([item])
    let input = try #require(db.candidate(db.items[0]))
    #expect(!input.evidence.message.contains("latest work"))
}

@Test func multipartSignatureKeepsPlainOnlyPostscriptsAndBottomReplies() throws {
    let html = """
        <div>Ready.</div><div class="gmail_signature">Taylor<br>Example Studio</div>
        <blockquote>Previous question?</blockquote>
        """
    let text = "Ready.\n\nTaylor\nExample Studio\n\nP.S. Send it today.\n\n> Previous question?\nYes."
    let post = try parsedMail(text, alternative: html).posts[0]
    #expect(post.readableText == "Ready.\n\nP.S. Send it today.\n\nYes.")
    #expect(post.text == text)
}

@Test func onlyMatchingLinkDestinationsCanFoldWithSignatureText() throws {
    let html = """
        <div>Keep this.</div>
        <div class="gmail_signature">Taylor<br>See <a href="https://example.org/work">the work</a> and
        <a href="https://example.org/bio">my bio</a>.</div>
        """
    let text = "Keep this.\n\nTaylor\nSee the work ( https://example.org/work ) and my bio <https://example.org/bio>."
    let changed = text.replacingOccurrences(of: "/work", with: "/details")
    #expect(try parsedMail(text, alternative: html).preview == "Keep this.")
    #expect(try parsedMail(changed, alternative: html).posts[0].readableText == changed)
}

@Test func multipartSignaturesRequireUnambiguousCompleteLines() throws {
    let text = "Here are the details.\n\nTaylor\nExample Studio"
    for marker in [
        "class='moz-signature'", "class=protonmail_signature", "data-smartmail='gmail_signature'",
        "id='AppleMailSignature'", "id='Signature'",
    ] {
        let html = "<div>Here are the details.</div><div \(marker)>Taylor<br>Example Studio</div>"
        #expect(try parsedMail(text, alternative: html).preview == "Here are the details.")
    }
    let marked = "<div class='gmail_signature'>Taylor<br>Example Studio</div>"
    for (plain, html) in [
        (text, "<blockquote>\(marked)</blockquote>"),
        (text, "<div class='gmail_quote'>\(marked)</div>"),
        (text, "<!-- \(marked) -->"),
        (text, "<script>let demo = \"\(marked)\"</script>"),
        (text, marked + marked),
        (text, "<div class='gmail_signature'>Taylor<br>Example Studio"),
        (text, "<div title='gmail_signature'>Taylor<br>Example Studio</div>"),
        (text, "<div class='not-gmail_signature'>Taylor<br>Example Studio</div>"),
        (text, "<div class='signature'>Taylor<br>Example Studio</div>"),
        (text, "<div class='gmail_signature'>Different footer</div>"),
        (text, "<div class='gmail_signature'><img src='cid:logo'></div>"),
        (text + " is hiring.", marked),
        (text + "\nTaylor\nExample Studio", marked),
        ("Taylor\nExample Studio", marked),
        ("Done.\nTaylor\nPS: Tomorrow.", "<div class='gmail_signature'>Taylor<br>PS: Tomorrow.</div>"),
    ] {
        #expect(try parsedMail(plain, alternative: html).posts[0].readableText == plain)
    }
}

@Test func multipartSignatureBeforeAForwardKeepsTheForwardAvailable() throws {
    let forward = "---------- Forwarded message ---------\nFrom: Jo <jo@example.org>\nSubject: Details\n\nEarlier text"
    let text = "Take a look.\n\nTaylor\nExample Studio\n\n" + forward
    let html = """
        <div>Take a look.</div><div class="gmail_signature">Taylor<br>Example Studio</div>
        <div class="gmail_quote"><div class="gmail_signature">Jo</div></div>
        """
    let item = try parsedMail(text, alternative: html)
    let conversation = Conversation(item: item, linked: [], team: [])
    let disclosure = try #require(conversation.forwardDisclosure(at: 0, startingAt: 0))
    #expect(disclosure.introduction == "Take a look.")
    #expect(disclosure.quotedText == forward)
    #expect(item.posts[0].readableText == "Take a look.")
    #expect(item.posts[0].text == text)
}

@Test func htmlHintsRespectValedictionsAndKeepTheOnlyReply() throws {
    let html = "<div class='gmail_signature'>Taylor Jones<br>Example Studio</div>"
    let footer = "\n\n-- \nTaylor Jones\nExample Studio"
    for (body, expected) in [("Done.\n\nBest,", "Done."), ("Thanks!", "Thanks!")] {
        #expect(try parsedMail(body + footer, alternative: html).preview == expected)
    }
}

@Test func refetchAddsSignatureHintsToEarlierMessagesOnlyForMatchingBodies() throws {
    let text = "Done.\n\nTaylor Jones\nExample Studio"
    let html = "<div>Done.</div><div class='gmail_signature'>Taylor Jones<br>Example Studio</div>"
    var old = try parsedMail(text)
    var refreshed = try parsedMail(text, alternative: html)
    let last = Post("You", "Great!", mine: true, id: "second")
    old.posts.append(last)
    refreshed.posts.append(last)
    var edited = old
    edited.posts[0].text += "\nKeep this."
    edited.refreshMailMetadata(from: refreshed)
    #expect(edited.posts[0].readableText == edited.posts[0].text)
    old.refreshMailMetadata(from: refreshed)
    #expect(old.posts[0].readableText == "Done.")
    #expect(old.posts[0].text == text)
}

@Test func gmailFilesAreLazyAndDecorationsRequireInlineEvidence() async throws {
    let files: [[String: Any]] = [
        [
            "filename": "logo.png", "mimeType": "image/png", "body": ["size": 5000, "attachmentId": "logo"],
            "headers": [["name": "Content-ID", "value": "<logo>"]],
        ],
        ["filename": "logo.png", "mimeType": "image/png", "body": ["size": 5000, "attachmentId": "actual"]],
        ["filename": "proof.pdf", "mimeType": "application/pdf", "body": ["size": 300, "attachmentId": "doc"]],
        ["filename": "small.txt", "mimeType": "text/plain", "body": ["size": 2, "data": Data("ok".utf8).base64URL]],
    ]
    let item = try parsedMail("Hello", files: files)
    let parts = try #require(item.posts.first?.mail?.attachments)
    #expect(parts.count == 4)
    #expect(parts[0].decoration == true && parts[1].decoration == false)
    #expect(parts[2].contentType == "application/pdf" && parts[2].bytes == nil)
    let service = Service(
        token: "fake",
        transport: Transport { request in
            #expect(request.url?.path.hasSuffix("/messages/incoming/attachments/doc") == true)
            return Data(#"{"data":"b2s="}"#.utf8)
        })
    #expect(try await service.download(parts[2], post: "incoming") == Data("ok".utf8))
    #expect(try await service.download(parts[3], post: "incoming") == Data("ok".utf8))
}

@Test func ordinaryRequestsAfterThanksAndPlainTextWithoutMailArePreserved() {
    let instructions = "This works.\nThanks,\nPlease call me tomorrow"
    #expect(MailBody.visible(instructions) == instructions)
    #expect(MailBody.visible("Great.\n-- \nSam Jones\nDesign Director") == "Great.")
}

@Test func imageUsedOnlyInASignatureRemainsAvailableInDetails() throws {
    let html = """
        <div>Draft <img src="cid:art"></div>
        <div class="gmail_signature">Sam <img src="cid:signature-image"></div>
        """
    let files: [[String: Any]] = ["art", "signature-image"].map { cid in
        [
            "filename": "image001.png", "body": ["attachmentId": cid, "size": 4000], "mimeType": "image/png",
            "headers": [["name": "Content-ID", "value": "<\(cid)>"]],
        ]
    }
    let post = try parsedMail(html, html: true, files: files).posts[0]
    #expect(post.mail?.attachments.map(\.decoration) == [false, true])
    #expect(post.readableText == "Draft")
    #expect(post.text.contains("Sam"))
}
