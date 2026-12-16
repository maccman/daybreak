import Foundation
import Synchronization
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func driveAccountAndDeliveryStaySeparateFromGmail() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let saved = Mutex<[String: Credential]>([:])
    let posted = Mutex<[String]>([])
    let access = AccountAccess(
        read: { connection, _ in
            guard let credential = saved.withLock({ $0[connection.key] }) else { throw SyncFailure.signIn }
            return credential
        },
        save: { key, credential in saved.withLock { $0[key] = credential } },
        remove: { key in saved.withLock { $0[key] = nil } },
        transport: Transport { request in
            let token = request.value(forHTTPHeaderField: "Authorization")
            let path = try #require(request.url?.path)
            switch path {
            case "/drive/v3/about":
                let user = token == "Bearer wrong" ? "different" : "verified"
                return Data(#"{"user":{"permissionId":"\#(user)","emailAddress":"\#(user)@example.org"}}"#.utf8)
            case "/drive/v3/files":
                return Data(
                    """
                    {"files":[{"id":"file","name":"Budget","mimeType":"application/vnd.google-apps.spreadsheet",
                    "capabilities":{"canComment":true}}]}
                    """.utf8)
            case "/drive/v3/files/file":
                return Data(
                    #"{"id":"file","name":"Budget","mimeType":"application/vnd.google-apps.spreadsheet","capabilities":{"canComment":true}}"#
                        .utf8)
            case "/drive/v3/files/file/comments":
                return Data(
                    """
                    {"comments":[{"id":"c","content":"OK?","author":{"displayName":"Lee"},
                    "modifiedTime":"2026-06-08T00:00:00Z","createdTime":"2026-06-08T00:00:00Z"}]}
                    """.utf8)
            case "/drive/v3/files/file/comments/c":
                if posted.withLock({ !$0.isEmpty }) {
                    return Data(
                        """
                        {"id":"c","content":"OK?","author":{"displayName":"Lee"},
                        "modifiedTime":"2026-06-08T00:05:00Z","createdTime":"2026-06-08T00:00:00Z",
                        "replies":[{"id":"reply","author":{"me":true},"content":"Looks good","createdTime":"2026-06-08T00:05:00Z"}]}
                        """.utf8)
                }
                return Data(#"{"id":"c","modifiedTime":"2026-06-08T00:00:00Z"}"#.utf8)
            case "/drive/v3/files/file/comments/c/replies":
                #expect(token == "Bearer full")
                let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
                posted.withLock { $0.append(body["content"] ?? "") }
                return Data(#"{"id":"reply"}"#.utf8)
            default: throw Problem("Unexpected Drive request.")
            }
        })
    let m = Model(folder: folder, access: access)
    defer {
        m.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    m.db = Inbox()
    let read = Credential(token: "limited", scopes: [GoogleAccess.driveRead, GoogleAccess.driveFile])
    try await m.connect(.drive, credential: read, slackQuery: nil)
    let connection = Connection.service(.drive)
    #expect(m.db.connections == [connection] && m.db.mailboxes.isEmpty)
    #expect(m.db.driveAccount?.email == "verified@example.org")
    let first = try #require(m.db.items.first)
    #expect(!m.canReply(first))
    #expect(m.db.candidate(first) == nil)
    m.write("Looks good", for: first.id)
    let wrong = Credential(token: "wrong", scopes: [GoogleAccess.drive])
    await #expect(throws: Problem.self) {
        try await m.connect(.drive, credential: wrong, slackQuery: nil, reconnecting: connection)
    }
    #expect(saved.withLock { $0[connection.key]?.token } == "limited")
    let full = Credential(token: "full", scopes: [GoogleAccess.drive])
    try await m.connect(.drive, credential: full, slackQuery: nil, reconnecting: connection)
    let reviewed = try #require(m.lookup(first.id))
    #expect(m.canReply(reviewed) && reviewed.draft == "Looks good")
    m.send(reviewed)
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !m.sending.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(posted.withLock { $0 } == ["Looks good"])
    #expect(m.lookup(reviewed.id)?.posts.last?.mine == true)
    #expect(m.lookup(reviewed.id)?.posts.map(\.id) == ["c", "reply"])
    #expect(m.lookup(reviewed.id)?.revision == "2026-06-08T00:05:00Z")
    #expect(m.lookup(reviewed.id)?.draft == "")
    #expect(m.error == nil)
    m.disconnect(connection)
    #expect(m.db.driveAccount == nil && m.db.items.isEmpty && m.db.connections.isEmpty)
    #expect(saved.withLock { $0.isEmpty })
}

@Test func driveMessagesOfferOnlyRecognizedLinks() throws {
    let url = try #require(URL(string: "https://docs.google.com/document/d/123/edit"))
    let message = """
        See \(url.absoluteString) or \(url.absoluteString)?tab=1
        https://docs.google.com.example.org/document/d/456/edit
        https://drive.google.com/file/d/xyz/view
        """
    #expect(MailTypography.driveLinks(message).compactMap(DriveFile.linkedID) == ["123", "xyz"])
    #expect("".appendingDriveLink(url) == url.absoluteString)
    #expect("Review\n".appendingDriveLink(url) == "Review\n" + url.absoluteString)
}
