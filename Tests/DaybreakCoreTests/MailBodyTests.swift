import Foundation
import Testing

@testable import DaybreakCore

private func parsedMail(_ body: String, html: Bool = false, files: [[String: Any]] = []) throws -> Item {
    let parts = [["mimeType": html ? "text/html" : "text/plain", "body": ["data": Data(body.utf8).base64URL]]] + files
    let message: [String: Any] = [
        "id": "incoming", "labelIds": ["INBOX"],
        "payload": ["headers": [["name": "From", "value": "Taylor <taylor@example.com>"]], "parts": parts],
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
    #expect(db.items[0].bucket == .seeing)
    let input = try #require(db.candidate(db.items[0]))
    #expect(input.evidence.message == "All set.")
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
    #expect(MailBody.withoutContainers("<div class='gmail_quote'>Unbalanced") == nil)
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
