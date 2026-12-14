import Foundation
import Testing

@testable import DaybreakCore

private func mock(_ reply: @escaping @Sendable (URLRequest) throws -> String) -> Service {
    Service(
        token: "test-only",
        transport: Transport { request in
            #expect(request.url?.scheme == "https")
            #expect(
                request.value(forHTTPHeaderField: "Authorization")
                    == (request.url?.host == "api.linear.app" ? "test-only" : "Bearer test-only"))
            return try Data(reply(request).utf8)
        })
}
private func payload(_ request: URLRequest) throws -> JSON {
    #expect(request.httpMethod == "POST")
    return try JSON(data: #require(request.httpBody))
}

@Test func sampleHasNoDestination() async {
    let api = mock { _ in
        Issue.record("Network attempted")
        return "{}"
    }
    for item in Samples.make() {
        await #expect(throws: Problem.self) { try await api.reply(to: item, text: "Hello") }
    }
}

@Test func gmailThreadAndReply() async throws {
    let service = mock { request in
        switch request.url?.lastPathComponent {
        case "threads": return #"{"threads":[{"id":"thread1"}]}"#
        case "thread1":
            return #"""
                {"messages":[{"id":"m1","internalDate":"1780000000000","payload":{
                  "headers":[{"name":"From","value":"Priya Shah <priya@example.org>"},{"name":"Subject","value":"Re: Help"},
                             {"name":"Message-ID","value":"<test@example.org>"}],
                  "parts":[{"mimeType":"text/plain","body":{"data":"SGVsbG8_"}}]}},
                  {"id":"m2","labelIds":["DRAFT"],"snippet":"Ignore me"}]}
                """#
        case "send":
            let body = try payload(request)
            #expect(body["threadId"].text == "thread1")
            var raw = body["raw"].text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while raw.count % 4 != 0 { raw += "=" }
            let content = String(decoding: try #require(Data(base64Encoded: raw)), as: UTF8.self)
            #expect(content.contains("To: priya@example.org\r\n"))
            #expect(content.contains("In-Reply-To: <test@example.org>"))
            #expect(content.contains(Data("Looks good".utf8).base64EncodedString()))
            return #"{"id":"sent1"}"#
        default: throw Problem("Unexpected path")
        }
    }
    let list = try await service.sync(.gmail)
    let item = try #require(list.first)
    #expect(item.sender == "Priya Shah")
    #expect(item.preview == "Hello?")
    #expect(item.posts.count == 1)
    try await service.reply(to: item, text: "Looks good")
}

@Test func mailHeadersAreValidated() {
    #expect(throws: Problem.self) {
        try Service.mail(to: "a@example.org\r\nCc: b@example.org", id: "<x>", subject: "Re", text: "ok")
    }
    #expect(throws: Problem.self) {
        try Service.mail(to: "a@example.org", id: "<x>\r\nBcc: another", subject: "Re", text: "ok")
    }
}

@Test func slackThreadAndReply() async throws {
    let service = mock { request in
        if request.url?.lastPathComponent == "search.messages" {
            return #"""
                {"ok":true,"messages":{"matches":[
                 {"username":"Sam","channel":{"id":"C1","name":"team"},"ts":"102.2","thread_ts":"101.0","text":"Later"},
                 {"username":"Jo","channel":{"id":"C1","name":"team"},"ts":"101.0","text":"First"}]}}
                """#
        }
        let body = try payload(request)
        #expect(body["thread_ts"].text == "101.0")
        #expect(body["channel"].text == "C1")
        #expect(body["text"].text == "ok")
        return #"{"ok":true,"ts":"103.0"}"#
    }
    let items = try await service.sync(.slack)
    #expect(items.count == 1)
    let item = try #require(items.first)
    #expect(item.posts.map(\.text) == ["First", "Later"])
    try await service.reply(to: item, text: "ok")
}

@Test func slackLogicalError() async {
    let service = mock { _ in #"{"ok":false,"error":"missing_scope"}"# }
    await #expect(throws: Problem.self) { try await service.sync(.slack) }
}

@Test func githubReviewAndComment() async throws {
    let service = mock { request in
        switch request.url?.lastPathComponent {
        case "notifications":
            return #"""
                [{"repository":{"full_name":"example/web"},"reason":"review_requested","updated_at":"2026-01-01T00:00:00Z",
                  "subject":{"url":"https://api.github.com/repos/example/web/pulls/22","type":"PullRequest","title":"Review"}}]
                """#
        case "22": return #"{"body":"Ready?","user":{"login":"alex"},"created_at":"2026-01-01T00:00:00Z"}"#
        case "comments":
            #expect(request.url?.path == "/repos/example/web/issues/22/comments")
            let body = try payload(request)
            #expect(body["body"].text == "exact reply")
            return #"{"id":4242}"#
        default: throw Problem("Unknown path")
        }
    }
    let list = try await service.sync(.github)
    let item = try #require(list.first)
    #expect(item.sender == "alex")
    #expect(item.priority == 4)
    try await service.reply(to: item, text: "exact reply")
}

@Test func linearIssuesAndComment() async throws {
    let service = mock { request in
        let body = try payload(request)
        if body["query"].text.contains("mutation") {
            #expect(body["variables"]["id"].text == "abc")
            #expect(body["variables"]["body"].text == "plain text")
            return #"{"data":{"commentCreate":{"success":true}}}"#
        }
        return #"""
            {"data":{"viewer":{"id":"me","assignedIssues":{"nodes":[
              {"id":"abc","identifier":"A-1","title":"Design review","creator":{"name":"Lee"},"state":{"type":"started"}},
              {"id":"other","state":{"type":"completed"}}]}}}}
            """#
    }
    let list = try await service.sync(.linear)
    #expect(list.count == 1)
    let item = try #require(list.first)
    #expect(item.context == "A-1")
    try await service.reply(to: item, text: "plain text")
}

@Test func linearPartialError() async {
    let service = mock { _ in #"{"errors":[{"message":"unauthorized"}],"data":{}}"# }
    await #expect(throws: Problem.self) { try await service.sync(.linear) }
}

@Test func wrongProviderOrBlankRejected() async {
    let service = mock { _ in
        Issue.record("Invalid request escaped")
        return "{}"
    }
    let item = Item(id: "1", source: .github, sender: "Sam", title: "PR", posts: [], destination: .linear(issue: "1"))
    await #expect(throws: Problem.self) { try await service.reply(to: item, text: "Hi") }
    await #expect(throws: Problem.self) { try await service.reply(to: item, text: "  ") }
}

@Test func releaseVersionAndHashVerification() async throws {
    let transport = Transport { _ in
        Data(#"{"tag_name":"v1.10.0","assets":[{"name":"Daybreak-1.10.0-macOS.dmg"},{"name":"SHA256SUMS.txt"}]}"#.utf8)
    }
    let release = try await Release.find(repository: "test/daybreak", current: "1.9.0", transport: transport)
    let found = try #require(release)
    #expect(found.version == "1.10.0")
    let same = try await Release.find(repository: "test/daybreak", current: "1.10.0", transport: transport)
    #expect(same == nil)
    let file = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  Daybreak-1.10.0-macOS.dmg"
    try found.verify(Data("abc".utf8), manifest: file)
    #expect(throws: Problem.self) { try found.verify(Data("other".utf8), manifest: file) }
    #expect(throws: Problem.self) { try found.verify(Data("abc".utf8), manifest: file + ".zip") }
    #expect(Release.parse("1.0.0/other") == nil)
}
