import Foundation
import Synchronization
import Testing

@testable import DaybreakCore

private func query(_ request: URLRequest) throws -> [String: String] {
    let url = try #require(request.url)
    let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

@Test func driveOAuthIsIndependent() throws {
    let auth = try GoogleAccess.authorization(
        clientID: "client", port: 8431, state: "test", challenge: "challenge", purpose: .drive)
    let scopes = try query(URLRequest(url: auth))["scope"]
    #expect(scopes == GoogleAccess.driveRead + " " + GoogleAccess.driveFile)
    #expect(GoogleAccess.Purpose.driveReplies.scopes == GoogleAccess.drive)
    #expect(!GoogleAccess.requestedScopes.contains("drive"))
    try GoogleAccess.Purpose.drive.validate([GoogleAccess.driveRead])
    #expect(throws: Problem.self) { try GoogleAccess.Purpose.drive.validate([GoogleAccess.driveFile]) }
    #expect(throws: Problem.self) { try GoogleAccess.Purpose.driveReplies.validate([GoogleAccess.driveRead]) }
    #expect(throws: Problem.self) { try GoogleAccess.Purpose.drive.validate([GoogleAccess.mail]) }
}

@Test func driveFileLinksAndSearch() async throws {
    for url in [
        "https://docs.google.com/document/d/abc_1-2/edit?tab=0",
        "https://docs.google.com/spreadsheets/u/0/d/abc_1-2/edit#gid=123",
        "https://drive.google.com/drive/u/1/folders/abc_1-2",
        "https://drive.google.com/file/d/abc_1-2/view", "https://drive.google.com/open?id=abc_1-2",
    ] {
        #expect(DriveFile.linkedID(URL(string: url)!) == "abc_1-2")
    }
    for url in [
        "https://docs.google.com.evil.test/document/d/id", "https://evil@docs.google.com/document/d/id",
        "http://drive.google.com/open?id=abc", "https://drive.google.com/open?id=a%2Fb",
        "https://docs.google.com/document/d/../edit", "https://drive.google.com:123/open?id=123",
    ] {
        #expect(DriveFile.linkedID(URL(string: url)!) == nil)
    }
    let service = Service(
        token: "t",
        transport: Transport { request in
            #expect(request.url?.host == "www.googleapis.com")
            #expect(request.url?.path == "/drive/v3/files")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
            let params = try query(request)
            #expect(params["pageToken"] == "p+2")
            #expect(request.url?.absoluteString.contains("p%2B2") == true)
            #expect(params["includeItemsFromAllDrives"] == "true")
            #expect(
                params["q"]
                    == #"trashed = false and starred = true and mimeType = 'application/vnd.google-apps.spreadsheet' and name contains 'Mia\'s \\ file'"#
            )
            return Data(
                """
                {"files":[{"id":"abc","name":"Roadmap","mimeType":"application/vnd.google-apps.spreadsheet",
                "resourceKey":"key_1","starred":true,"webViewLink":"https://evil.test"}],"nextPageToken":"three"}
                """.utf8)
        })
    var filter = DriveQuery()
    filter.scope = .starred
    filter.kind = .sheet
    filter.text = #"Mia's \ file"#
    filter.page = "p+2"
    let page = try await service.driveFiles(filter)
    #expect(page.next == "three")
    let file = try #require(page.files.first)
    #expect(file.starred && file.kind == .sheet)
    #expect(file.url()?.absoluteString == "https://docs.google.com/spreadsheets/d/abc/edit?resourcekey=key_1")
    filter.parent = "../bad"
    #expect(throws: Problem.self) { try filter.filter(sync: false) }
}

private let commentTime = "2026-04-04T09:00:00.000Z"
private let account = DriveAccount(email: "me@test.example", permissionID: "user", canCreate: true, allFiles: false)

private func driveThread(resolved: Bool = false) async throws -> Item {
    let service = Service(
        token: "t",
        transport: Transport { request in
            switch request.url?.path {
            case "/drive/v3/files":
                #expect(try query(request)["pageSize"] == "20")
                return Data(
                    """
                    {"files":[{"id":"gone","name":"Lost","mimeType":"text/plain"},
                    {"id":"doc123","name":"Annual plan","mimeType":"application/vnd.google-apps.document",
                    "capabilities":{"canComment":true}}]}
                    """.utf8)
            case "/drive/v3/files/gone/comments": throw DriveError.unavailable
            case "/drive/v3/files/doc123/comments":
                let params = try query(request)
                #expect(params["fields"]?.contains("replies(") == true)
                #expect(params["startModifiedTime"] != nil)
                return Data(
                    """
                    {"comments":[{"id":"comment456","content":"Review?","author":{"displayName":"Kaya"},
                    "createdTime":"2026-04-03T09:00:00Z","modifiedTime":"\(resolved ? "2026-04-05T00:00:00Z" : commentTime)",
                    "quotedFileContent":{"value":"Design"},"resolved":\(resolved),
                    "replies":[{"deleted":true,"id":"deleted","content":"ignore"},
                    {"id":"mine","author":{"me":true},"content":"Looking"},
                    {"id":"new","author":{"displayName":"Eli"},"content":"See page 2","mentionedEmailAddresses":["Me@test.example"]}]},
                    {"id":"removed","deleted":true},{"id":"bad/path","content":"ignore","modifiedTime":"\(commentTime)"}]}
                    """.utf8)
            default: throw Problem("Unexpected request.")
            }
        })
    let items = try await service.driveThreads(account: account)
    try #require(items.count == 1)
    return items[0]
}

@Test func driveCommentSyncAndReconciliation() async throws {
    let item = try await driveThread()
    #expect(item.id == "drive:doc123:comment456")
    #expect(item.revision == commentTime)
    #expect(item.link?.absoluteString == "https://docs.google.com/document/d/doc123/edit?disco=comment456")
    #expect(item.posts.map(\.author) == ["Kaya", "You", "Eli"])
    #expect(item.posts.first?.text == "“Design”\n\nReview?")
    #expect(item.posts[1].mine && item.unread && item.priority == 4)
    #expect(item.searchText.contains("Kaya"))
    #expect(!account.canReply(to: item))
    let resolved = try await driveThread(resolved: true)
    var db = Inbox()
    db.services = [.drive]
    db.driveAccount = account
    #expect(db.merge([resolved]).isEmpty)
    #expect(db.merge([item]) == [item.id])
    #expect(db.items.first?.bucket == .needs)
    db.items[0].draft = "Local only"
    db.items[0].saved = true
    db.items[0].unread = false
    #expect(db.merge([item]).isEmpty)
    #expect(db.merge([resolved]) == [item.id])
    #expect(db.items[0].bucket == .closed && !db.items[0].unread)
    #expect(db.items[0].draft == "Local only" && db.items[0].saved)
    #expect(db.merge([item]).isEmpty)
    let decoded = try JSONDecoder().decode(Inbox.self, from: JSONEncoder().encode(db))
    #expect(decoded.items == db.items && decoded.driveAccount == account)
    db.removeConnection(.service(.drive))
    #expect(db.items.isEmpty && db.driveAccount == nil && db.services.isEmpty)
}

@Test func driveReplyChecksTheReviewedThreadBeforePosting() async throws {
    let item = try await driveThread()
    let calls = Mutex<[String]>([])
    let service = Service(
        token: "t",
        transport: Transport { request in
            let url = try #require(request.url)
            calls.withLock { $0.append(url.path) }
            #expect(url.host == "www.googleapis.com")
            switch request.httpMethod {
            case "GET":
                return Data(#"{"id":"comment456","modifiedTime":"\#(commentTime)","resolved":false}"#.utf8)
            case "POST":
                let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
                #expect(body == ["content": "Done"])
                #expect(try query(request)["fields"] == "id")
                return Data(#"{"id":"reply123"}"#.utf8)
            default: throw Problem("Unexpected request.")
            }
        })
    try await service.reply(to: item, text: "Done")
    let endpoint = "/drive/v3/files/doc123/comments/comment456"
    #expect(calls.withLock { $0 } == [endpoint, endpoint + "/replies"])
    var stale = item
    stale.revision = "earlier"
    await #expect(throws: DriveError.self) { try await service.reply(to: stale, text: "Done") }
    guard case .drive(let file, _, _) = item.destination else { return }
    stale.destination = .drive(file: file, comment: "../other", resolved: false)
    await #expect(throws: Problem.self) { try await service.reply(to: stale, text: "Done") }
    #expect(calls.withLock { $0 } == [endpoint, endpoint + "/replies", endpoint])
}
