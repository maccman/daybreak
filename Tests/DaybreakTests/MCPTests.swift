import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private typealias Object = [String: Any]

private func request(_ name: String, _ arguments: Object = [:]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["name": name, "arguments": arguments])
}

private func object(_ data: Data) throws -> Object {
    try #require(JSONSerialization.jsonObject(with: data) as? Object)
}

@MainActor private func call(_ model: Model, _ name: String, _ arguments: Object = [:]) throws -> Object {
    try object(model.handleMCP(request(name, arguments)))
}

func customer(_ mailbox: Mailbox, thread: String = "same", title: String = "Invoice") -> Item {
    var post = Post("Anna", "Please check the invoice.", id: "same-message")
    post.mail = Envelope(
        from: "anna@pine.example", to: [mailbox.email], cc: [], replyTo: ["anna@pine.example"],
        messageID: "<invoice@pine.example>", references: [], attachments: [])
    var item = Item(
        id: mailbox.threadID(thread), source: .gmail, sender: "Anna", title: title, posts: [post],
        destination: .gmail(
            thread: thread, to: "anna@pine.example", messageID: "<invoice@pine.example>", subject: title),
        revision: post.id)
    item.mailAccount = mailbox.email
    return item
}

@Test @MainActor func mcpSocketChecksAccountScopeAndRevocationEveryCall() async throws {
    try await withInbox { m in
        let a = Mailbox(email: "a@example.org", cursor: "1")
        let b = Mailbox(email: "b@example.org", cursor: "2")
        let first = customer(a)
        let second = customer(b, title: "Other mailbox")
        m.db.mailboxes = [a, b]
        m.db.items = [first, second]
        m.configureMCP()
        #expect(m.mcpBridge == nil)
        m.db.preferences.mcpAccess = [a.id.key: .update, b.id.key: .read]
        m.configureMCP()
        let folder = m.store.url.deletingLastPathComponent()
        @concurrent func socket(_ input: Data) async throws -> Data {
            try MCPBridge.request(input, folder: folder)
        }
        let list = try request("list_conversations", ["account": a.id.key])
        let page = try object(await socket(list))
        let rows = try #require(page["conversations"] as? [Object])
        #expect(rows.compactMap { $0["id"] as? String } == [first.id])
        let wrong = try request("read_conversation", ["account": a.id.key, "id": second.id])
        let forged = try request("read_conversation", ["account": a.id.key, "id": "same"])
        for data in [wrong, forged] {
            await #expect(throws: Problem.self) { try await socket(data) }
        }
        for (mailbox, item) in [(a, first), (b, second)] {
            let read = try request("read_conversation", ["account": mailbox.id.key, "id": item.id])
            let version = try #require(object(await socket(read))["version"] as? String)
            let input = try request(
                "update_conversation",
                [
                    "account": mailbox.id.key, "id": item.id,
                    "version": version, "operation_id": "job-1", "note": "Private", "add_tag": "review",
                ])
            if mailbox == a {
                let write = try await socket(input)
                #expect(try object(write)["status"] as? String == "applied")
            } else {
                await #expect(throws: Problem.self) { try await socket(input) }
            }
        }
        #expect(m.lookup(first.id)?.notes.count == 1 && m.lookup(second.id) == second)
        m.db.setPaused(true, for: a.id)
        await #expect(throws: Problem.self) { try await socket(list) }
        m.db.setPaused(false, for: a.id)
        m.db.preferences.mcpAccess?[a.id.key] = nil
        await #expect(throws: Problem.self) { try await socket(list) }
        m.db.preferences.mcpAccess?[a.id.key] = .read
        m.db.removeConnection(a.id)
        #expect(m.db.preferences.mcpAccess?[a.id.key] == nil)
        m.db.preferences.mcpAccess = nil
        m.configureMCP()
        #expect(m.mcpBridge == nil)
        await #expect(throws: Problem.self) { try await socket(list) }
    }
}

@Test @MainActor func mcpProtectsPrivateContextAndPreservesReviewedRecipientsThroughUndo() async throws {
    try await withInbox { m in
        var item = Samples.support()
        item.replyProposal = nil
        item.write("Unsent team message", for: .team)
        item.document = "Private workspace"
        m.db.items = [item]
        m.db.preferences.mcpAccess = [Inbox.sampleAccount: .update]
        m.open(item.id)
        let read: Object = ["account": Inbox.sampleAccount, "id": item.id]
        let before = try call(m, "read_conversation", read)
        let posts = try #require(before["messages"] as? [Object])
        #expect(posts.count == 2)
        let text = String(describing: before)
        for secret in ["Maya", "finance@", "Finance", "Unsent team message", "Private workspace", "revised PDF"] {
            #expect(!text.contains(secret))
        }
        let version = try #require(before["version"] as? String)
        let change: Object = [
            "account": Inbox.sampleAccount, "id": item.id, "version": version,
            "operation_id": "invoice-1", "add_tag": "billing", "note": "Only for the owner",
            "suggested_reply": "Hello Anna",
        ]
        let update = try request("update_conversation", change)
        let response = try m.handleMCP(update)
        #expect(try object(response)["status"] as? String == "applied")
        let current = try #require(m.item)
        let proposal = try #require(m.db.conversation(for: current).suggestion)
        #expect(
            current.posts == item.posts && current.teamTo == item.teamTo && current.notes.count == item.notes.count + 1)
        #expect(current.tags == ["billing"] && current.searchText.contains("billing"))
        #expect(current.text(for: proposal.audience).isEmpty && m.pendingSend == nil && m.db.drafts.isEmpty)
        #expect(proposal.recipients.to == ["anna@pine.example"] && proposal.recipients.bcc.count == 2)
        let after = try call(m, "read_conversation", read)
        #expect(!String(describing: after).contains("Only for the owner"))
        #expect(!String(describing: after).contains("Hello Anna"))
        let loaded = try Persistence(url: m.store.url).load()
        #expect(loaded.items == m.db.items)
        #expect(try Persistence(url: m.store.url).search("billing") == [item.id])
        m.db = loaded
        let retry = try m.handleMCP(update)
        #expect(try object(retry)["status"] as? String == "already_applied")
        #expect(m.item == current)
        var conflicting = change
        conflicting["note"] = "Different text"
        #expect(throws: Problem.self) { try call(m, "update_conversation", conflicting) }
        try m.queueSuggestedReply(proposal)
        let pending = try #require(m.pendingSend)
        #expect(pending.sample && pending.message.text == "Hello Anna")
        #expect(pending.message.to == "anna@pine.example" && pending.message.bcc == proposal.recipients.bcc)
        m.undoSend(pending.id)
        await pending.job.value
        #expect(m.item?.text(for: proposal.audience) == "Hello Anna")
        #expect(m.item?.text(for: .team) == "Unsent team message")
        #expect(m.item?.notes.last?.text == "Only for the owner" && m.item?.replyProposal == nil)
    }
}

@Test @MainActor func mcpRejectsStaleEditsAndNeverRevivesDismissedOffers() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "support@studio.example", cursor: "1")
        let item = customer(box)
        m.db.mailboxes = [box]
        m.db.items = [item]
        m.db.preferences.mcpAccess = [box.id.key: .update]
        let read: Object = ["account": box.id.key, "id": item.id]
        let version = try #require(call(m, "read_conversation", read)["version"] as? String)
        var args: Object = [
            "account": box.id.key, "id": item.id, "version": version, "operation_id": "first",
            "suggested_reply": "Hello", "note": "No partial writes",
        ]
        let mode = Audience.customer(postID: item.revision)
        m.edit(item.id) { $0.write("Typing…", for: mode) }
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        #expect(m.lookup(item.id)?.text(for: mode) == "Typing…" && m.lookup(item.id)?.notes.isEmpty == true)
        m.db.items = [item]
        m.edit(item.id) { $0.teamTo = ["unknown@example.org"] }
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        m.db.items = [item]
        var full = try MailDraft(reply: item, from: box.email, all: true)
        m.composing = full
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        m.composing = nil
        full.text = "A saved reply in progress"
        m.db.keep(full)
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        m.db.outbox = nil
        _ = try call(m, "update_conversation", args)
        m.edit(item.id) { $0.replyProposal = nil }
        let replay = try call(m, "update_conversation", args)
        #expect(replay["status"] as? String == "already_applied")
        args["operation_id"] = "second"
        args["version"] = try call(m, "read_conversation", read)["version"]
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        #expect(m.lookup(item.id)?.notes.count == 1 && m.lookup(item.id)?.replyProposal == nil)
        var more = item
        more.posts[0].id = "new"
        more.revision = "new"
        more.posts[0].date = .now
        _ = m.db.merge([more])
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        #expect(try call(m, "read_conversation", read)["can_suggest"] as? Bool == true)
    }
}

@Test @MainActor func mcpCanSuggestAfterMyReplyWithoutChangingTheReplyTarget() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        var item = customer(box)
        let incoming = item.revision
        m.db.mailboxes = [box]
        m.db.items = [item]
        m.db.preferences.mcpAccess = [box.id.key: .update]
        m.db.preferences.messageHooks = [box.id.key: MessageHook(agent: .codex)]
        let read: Object = ["account": box.id.key, "id": item.id]
        let before = try call(m, "read_conversation", read)
        var args: Object = [
            "account": box.id.key, "id": item.id, "version": try #require(before["version"] as? String),
            "operation_id": "first", "suggested_reply": "I'll check.",
        ]
        _ = try call(m, "update_conversation", args)
        m.edit(item.id) { $0.replyProposal = nil }
        #expect(try call(m, "read_conversation", read)["can_suggest"] as? Bool == false)

        var draft = try MailDraft(reply: item, from: box.email, all: false)
        draft.text = "I'll send the revised invoice tomorrow."
        let sent = try draft.outgoingPost()
        item.posts.append(sent)
        item.revision = sent.id
        _ = m.db.merge([item], arrivals: [item.id])
        let current = try #require(m.lookup(item.id))
        #expect(m.db.newMessage(for: current, index: m.conversations) == nil)
        let after = try call(m, "read_conversation", read)
        #expect(after["can_suggest"] as? Bool == true)
        #expect(after["reply_to_message"] as? String == incoming)
        let messages = try #require(after["messages"] as? [Object])
        #expect(messages.last?["mine"] as? Bool == true && messages.last?["id"] as? String == sent.id)
        args["operation_id"] = "follow-up"
        args["suggested_reply"] = "Here is the revised invoice."
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        args["version"] = after["version"]
        _ = try call(m, "update_conversation", args)
        let saved = try #require(m.lookup(item.id))
        let conversation = m.db.conversation(for: saved)
        let proposal = try #require(conversation.suggestion)
        #expect(proposal.audience == conversation.defaultAudience && proposal.audience == .customer(postID: incoming))
        #expect(proposal.recipients.to == ["anna@pine.example"] && proposal.text == "Here is the revised invoice.")
        #expect(saved.notes.isEmpty && !saved.hasConversationDraft && m.pendingSend == nil)
        m.edit(item.id) { $0.replyProposal = nil }
        #expect(try call(m, "read_conversation", read)["can_suggest"] as? Bool == false)
    }
}

@Test @MainActor func mcpPaginationAndLocalArchiveAreStableAcrossRuns() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        m.db.mailboxes = [box]
        m.db.preferences.mcpAccess = [box.id.key: .update]
        m.db.items = (0..<52).map { customer(box, thread: String($0)) }
        let first = try call(m, "list_conversations", ["account": box.id.key])
        let rows = try #require(first["conversations"] as? [Object])
        #expect(rows.count == 50 && first["has_more"] as? Bool == true)
        let id = try #require(rows[0]["id"] as? String)
        let read: Object = ["account": box.id.key, "id": id]
        let version = try #require(call(m, "read_conversation", read)["version"] as? String)
        _ = try call(
            m, "update_conversation",
            [
                "account": box.id.key, "id": id, "archive": true,
                "add_tag": "resolved", "operation_id": "archive", "version": version,
            ])
        let item = try #require(m.lookup(id))
        #expect(item.bucket == .closed && !item.unread && item.reason == Triage.moved && item.tags == ["resolved"])
        m.showMailboxPage(.archive)
        #expect(m.rows.map(\.id) == [id])
        let cursor = try #require(first["cursor"] as? String)
        let next = try call(m, "list_conversations", ["account": box.id.key, "cursor": cursor])
        let changed = try #require(next["conversations"] as? [Object])
        #expect(changed.count == 3 && changed.last?["id"] as? String == id)
        let last = try #require(next["cursor"] as? String)
        let poll: Object = ["account": box.id.key, "cursor": last]
        let empty = try call(m, "list_conversations", poll)
        #expect((empty["conversations"] as? [Object])?.isEmpty == true)
        m.mcpFeed = MCPFeed()
        let reset = try call(m, "list_conversations", poll)
        #expect(reset["reset"] as? Bool == true)
        var incoming = customer(box, thread: id.components(separatedBy: ":").last!)
        incoming.revision = "2"
        _ = m.db.merge([incoming])
        #expect(m.lookup(id)?.tags == ["resolved"])
    }
}

@Test @MainActor func mcpLinkedDiscussionChangesInvalidateTheSnapshotAndOffer() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "support@studio.example", cursor: "1")
        let root = customer(box)
        var team = customer(box, thread: "private", title: "Confidential")
        var post = Samples.support().posts[1]
        post.mail?.teamReference = Envelope.reference("<invoice@pine.example>")
        post.text = "Restricted information"
        post.date = .now
        team.posts = [post]
        team.revision = post.id
        m.db.mailboxes = [box]
        m.db.items = [root, team]
        m.db.directory = Samples.members
        m.db.teammates = ["maya@studio.example", "finance@studio.example"]
        try #require(m.conversations.parent[team.id] == root.id)
        m.db.preferences.mcpAccess = [box.id.key: .update]
        let read: Object = ["account": box.id.key, "id": root.id]
        let first = try call(m, "read_conversation", read)
        let page = try call(m, "list_conversations", ["account": box.id.key])
        let rows = try #require(page["conversations"] as? [Object])
        #expect(rows.count == 1)
        #expect(!String(describing: first).contains("Restricted") && !String(describing: page).contains("Confidential"))
        #expect(throws: Problem.self) {
            try call(m, "read_conversation", ["account": box.id.key, "id": team.id])
        }
        var update: Object = [
            "account": box.id.key, "id": root.id, "version": try #require(first["version"] as? String),
            "operation_id": "offer", "suggested_reply": "Hi Anna",
        ]
        m.edit(team.id) { $0.revision = "new-team-mail" }
        #expect(throws: Problem.self) { try call(m, "update_conversation", update) }
        let cursor = try #require(page["cursor"] as? String)
        let changed = try call(m, "list_conversations", ["account": box.id.key, "cursor": cursor])
        let delta = try #require(changed["conversations"] as? [Object])
        #expect(
            delta.count == 1 && delta.first?["message_version"] as? String != rows.first?["message_version"] as? String)
        update["version"] = try call(m, "read_conversation", read)["version"]
        _ = try call(m, "update_conversation", update)
        let saved = try #require(m.lookup(root.id))
        let offer = try #require(m.db.conversation(for: saved).suggestion)
        #expect(offer.recipients.bcc == ["finance@studio.example", "maya@studio.example"])
        m.edit(team.id) { $0.revision = "another-team-message" }
        try #require(m.db.conversation(for: saved).suggestion == nil)
        m.open(root.id)
        #expect(throws: Problem.self) { try m.queueSuggestedReply(offer) }
        #expect(m.pendingSend == nil)
    }
}

@Test @MainActor func mcpDoesNotPublishOnFailedSave() async throws {
    try await withInbox { m in
        let item = Samples.support()
        m.db.items = [item]
        m.db.preferences.mcpAccess = [Inbox.sampleAccount: .update]
        let read: Object = ["account": Inbox.sampleAccount, "id": item.id]
        let version = try #require(call(m, "read_conversation", read)["version"] as? String)
        let args: Object = [
            "account": Inbox.sampleAccount, "id": item.id, "operation_id": "save",
            "version": version, "note": "Persist once",
        ]
        let fm = FileManager.default
        try fm.createDirectory(at: m.store.url, withIntermediateDirectories: true)
        #expect(throws: Problem.self) { try call(m, "update_conversation", args) }
        #expect(m.lookup(item.id) == item)
        try fm.removeItem(at: m.store.url)
        _ = try call(m, "update_conversation", args)
        #expect(m.lookup(item.id)?.notes.count == item.notes.count + 1)
    }
}

@Test func mcpSessionEnforcesLifecycleAndStrictToolInputs() throws {
    var session = MCPSession()
    func rpc(_ line: String) throws -> Object {
        let response = try session.respond(Data(line.utf8)) { _ in
            Issue.record("Unexpected app request")
            return Data()
        }
        return try object(#require(response))
    }
    let list = #"{"jsonrpc":"2.0","method":"tools/list","id":"list"}"#
    let early = try rpc(list)
    #expect((early["error"] as? Object)?["code"] as? Int == -32002)
    let invalid = try rpc("{")
    #expect((invalid["error"] as? Object)?["code"] as? Int == -32700)
    let hello = try rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
    #expect((hello["result"] as? Object)?["protocolVersion"] as? String == "2025-06-18")
    let ready = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
    let notification = try session.respond(ready) { _ in Data() }
    #expect(notification == nil)
    let listed = try rpc(list)
    let tools = try #require((listed["result"] as? Object)?["tools"] as? [Object])
    #expect(listed["id"] as? String == "list" && tools.count == 4)
    let send = try rpc(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"send"}}"#)
    #expect((send["error"] as? Object)?["code"] as? Int == -32602)
    let args: Object = ["account": "samples", "id": "x", "version": "v", "operation_id": "y", "note": "ok"]
    let bad: [Object] = [
        ["to": "other@domain.test"], ["bcc": []], ["send": true], ["audience": "team"],
        ["add_tag": "../x"], ["add_tag": "ok\n"], ["archive": 1], ["archive": false],
        ["archive": true, "suggested_reply": "Don't archive"], ["note": "  "],
        ["note": String(repeating: "a", count: 4001)],
    ]
    for fields in bad {
        let input = try request("update_conversation", args.merging(fields) { _, new in new })
        #expect(throws: Problem.self) { try MCPCall(input) }
    }
}

@Test @MainActor func mcpFiltersUnclearAndSensitiveMailAndBoundsLongThreads() async throws {
    try await withInbox { m in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        var root = customer(box)
        let post = root.posts[0]
        root.posts = (0..<12).map { n in
            var value = post
            value.id = String(n)
            value.date = post.date.addingTimeInterval(Double(n))
            return value
        }
        root.posts[8].text = String(repeating: "✉️", count: 5000)
        root.posts[10].mail?.hasPasscodeHeader = true
        root.posts[11].text = "Sign-in code 123456"
        root.revision = "11"
        m.db.items = [root]
        m.db.mailboxes = [box]
        m.db.preferences.mcpAccess = [box.id.key: .read]
        var read: Object = ["account": box.id.key, "id": root.id]
        let latest = try call(m, "read_conversation", read)
        let messages = try #require(latest["messages"] as? [Object])
        #expect(messages.count == 10 && messages.last?["withheld"] as? Bool == true)
        #expect(!String(describing: messages).contains("123456") && latest["can_suggest"] as? Bool == false)
        #expect(messages.contains { $0["truncated"] as? Bool == true })
        #expect(!messages.contains { $0["id"] as? String == "10" })
        read["before"] = latest["before"]
        let previous = try call(m, "read_conversation", read)
        #expect((previous["messages"] as? [Object])?.count == 1 && previous["before"] == nil)
        m.edit(root.id) { $0.posts[11].mail?.uncertainAudience = true }
        #expect(throws: Problem.self) { try call(m, "read_conversation", read) }
        m.db.items = []
        let empty = try call(m, "list_conversations", ["account": box.id.key])
        #expect((empty["conversations"] as? [Object])?.isEmpty == true)
    }
}
