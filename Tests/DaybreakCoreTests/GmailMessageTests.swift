import Foundation
import Testing

@testable import DaybreakCore

@Test func gmailThreadMetadataBelongsToTheLastValidPost() throws {
    func message(_ id: String, _ from: String, _ subject: String, _ labels: [String]) -> [String: Any] {
        let headers = [
            ["name": "From", "value": from], ["name": "Subject", "value": subject],
            ["name": "Message-ID", "value": "<\(id)@example.org>"],
        ]
        return ["id": id, "labelIds": labels, "payload": ["headers": headers]]
    }
    let messages = [
        message("first", "a@example.org", "Start", ["UNREAD"]),
        message("last", "Lee <lee@example.org>", "Reviewed", ["INBOX"]),
        message("draft", "b@example.org", "Unfinished", ["DRAFT"]),
        message("", "c@example.org", "Missing ID", ["UNREAD"]),
    ]
    let item = try #require(Service.parseThread(JSON(["messages": messages]), id: "thread"))
    #expect(item.posts.map(\.id) == ["first", "last"])
    #expect(item.initialUnreadPostID == "first")
    #expect(item.sender == "Lee" && item.title == "Reviewed" && item.revision == "last")
    #expect(
        item.destination
            == .gmail(thread: "thread", to: "lee@example.org", messageID: "<last@example.org>", subject: "Reviewed"))
}

@Test func repeatedGmailHeadersKeepTheirFieldSpecificRules() throws {
    let headers = [
        ["name": "From", "value": "me@example.org"],
        ["name": "To", "value": " First <first@example.org> "],
        ["name": "TO", "value": "Second <second@example.org>"],
        ["name": "Authentication-Results", "value": "mx.google.com; dmarc=fail header.from=example.org"],
        ["name": "authentication-results", "value": "mx.google.com; dmarc=pass header.from=example.org"],
        ["name": "BIMI-Selector", "value": "v=BIMI1; s=default;"],
        ["name": "bimi-selector", "value": "v=BIMI1; s=default;"],
        ["name": "oTp-ToKeN", "value": ""], ["name": "OTP-Token", "value": "secret-fixture"],
    ]
    let message: [String: Any] = ["id": "out", "labelIds": ["SENT"], "payload": ["headers": headers]]
    let item = try #require(Service.parseThread(JSON(["messages": [message]]), id: "thread"))
    let mail = try #require(item.posts.first?.mail)
    #expect(mail.to == ["first@example.org", "second@example.org"])
    #expect(mail.recipientNames == ["first@example.org": "First", "second@example.org": "Second"])
    #expect(mail.authenticated == false && mail.allowsDefaultBrand == false)
    #expect(mail.hasPasscodeHeader == true)
    let encoded = try JSONEncoder().encode(item)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("secret-fixture"))
}

@Test func attachedMessagesAreOpaqueEvenWithNestedTextAndASnippet() throws {
    let nested: [String: Any] = ["mimeType": "text/plain", "body": ["data": Data("private".utf8).base64URL]]
    let file: [String: Any] = [
        "mimeType": "message/rfc822", "filename": "folder/note.eml", "body": ["attachmentId": "file"],
        "parts": [nested],
    ]
    let content = GmailContent(payload: JSON(["parts": [file]]), snippet: "private")
    #expect(content.body.isEmpty && content.unquoted == nil)
    #expect(content.files.map(\.name) == ["note.eml"])
    #expect(content.files.first?.id == "file" && content.files.first?.bytes == nil)
}
