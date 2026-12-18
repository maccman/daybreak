import Foundation
import Testing

@testable import Rocket
@testable import RocketCore

private let account = "me@studio.example"
private let address = "maya@studio.example"

private func sentThread(to: String = address) throws -> Item {
    let data = Data(
        """
        {"messages":[
          {"id":"in","payload":{"headers":[
            {"name":"From","value":"Maya Chen <\(address)>"},
            {"name":"To","value":"\(account)"},
            {"name":"Authentication-Results","value":"mx.google.com; dmarc=pass header.from=studio.example"}]}},
          {"id":"out","labelIds":["SENT"],"snippet":"Sounds good","payload":{"headers":[
            {"name":"From","value":"\(account)"},{"name":"To","value":"\(to)"},
            {"name":"Cc","value":"copy@example.org"},{"name":"Message-ID","value":"<out@studio.example>"}]}}
        ]}
        """.utf8)
    return try #require(Service.parseThread(JSON(data: data), id: "plan", account: account))
}

@Test @MainActor func sidebarNamesFollowPeopleWithoutChangingTheThreadOrSearchTargets() async throws {
    try await withInbox { m in
        let item = try sentThread()
        let row = ConversationRow(
            avatarsOnly: false, m: m, item: item, last: item.posts.last, layout: .sender, showPreviews: true)
        #expect(row.sender == "Maya Chen")
        #expect(row.preview == "You: Sounds good")
        m.db.directory = [Identity(name: "Maya C", handle: "maya", email: address)]
        #expect(row.sender == "Maya C")
        #expect(item.sender == address && item.avatarEmail == address)
        let subject = ConversationRow(
            avatarsOnly: false, m: m, item: item, last: item.posts.last, layout: .subject, showPreviews: true)
        #expect(subject.subtitle == "Maya C" && subject.preview == "You: Sounds good")
        let preview = ConversationRow(
            avatarsOnly: false, m: m, item: item, last: item.posts.last, layout: .compact, previewOnly: true,
            showPreviews: false)
        #expect(preview.sender == address && preview.preview == nil)
        m.startSearch()
        m.route.query = address
        #expect(row.sender == "Maya Chen" && row.subtitle == address)
    }
}

@Test func sentConversationNamesRespectTheEnvelopeAndAuthenticatedSender() throws {
    var item = try sentThread(to: "Pat Lee <pat@example.org>, \(address), stranger@example.org")
    #expect(item.conversationName { _ in nil } == "Pat Lee, Maya Chen, stranger@example.org")
    item.posts[0].mail?.authenticated = false
    #expect(item.conversationName { _ in nil } == "Pat Lee, \(address), stranger@example.org")
    item.posts[1].mail?.uncertainAudience = true
    #expect(item.conversationName { _ in "Someone" } == item.sender)
    item.posts.removeLast()
    item.sender = address
    #expect(item.conversationName { _ in "Saved" } == address)
    item.posts[0].mail?.authenticated = true
    #expect(item.conversationName { _ in "Saved" } == "Saved")
}

@Test @MainActor func sendingUsesOnlyTheSelectedAccountsSavedNamesAndFreezesThemAtSend() async throws {
    try await withInbox { m in
        let box = Mailbox(email: account, cursor: "1")
        m.db.mailboxes = [box]
        for email in [account, "home@example.org"] {
            let name = email == account ? "Work Name" : "Personal Name"
            m.photos.refresh(
                account: email, credential: Credential(token: "test", scopes: [GoogleAccess.contacts]),
                transport: Transport { _ in
                    Data(
                        """
                        {"connections":[{"emailAddresses":[{"value":"\(address)"}],"names":[{"displayName":"\(name)"}]}]}
                        """.utf8)
                })
        }
        while m.photos.loading { await Task.yield() }
        let item = try sentThread()
        #expect(m.conversationName(for: item) == "Work Name")
        m.db.items = [box.localItem(item)]
        var reply = try MailDraft(reply: item, from: account, all: true)
        reply.text = "Confirmed"
        try m.queueSend(reply, delay: .zero) {
            Service(
                token: "stub",
                transport: Transport { request in
                    if request.httpMethod == "POST" {
                        let body = try JSON(data: #require(request.httpBody))
                        let raw = try #require(Data(urlEncoded: body["raw"].text))
                        let wire = String(decoding: raw, as: UTF8.self)
                        #expect(wire.contains("\r\nTo: Work Name <\(address)>\r\nCc: copy@example.org\r\n"))
                        #expect(body["threadId"].text == "plan")
                        return Data(#"{"id":"result","threadId":"plan"}"#.utf8)
                    }
                    return Data(#"{"messages":[]}"#.utf8)
                })
        }
        let pending = try #require(m.pendingSend)
        #expect(pending.outgoing.recipientTitle == "Work Name · Cc copy@example.org")
        m.photos.forgetGoogle(account: account)
        #expect(m.conversationName(for: item) == "Maya Chen")
        await pending.job.value
        #expect(m.error == nil && m.db.drafts.first?.accepted == "result")
    }
}
