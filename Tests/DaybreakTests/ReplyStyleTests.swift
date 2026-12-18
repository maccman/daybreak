import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private func sent(
    _ box: Mailbox, _ text: String, _ time: TimeInterval, to: String = "anna@pine.example", cc: [String] = [],
    reply: Bool = true
) -> Post {
    var post = Post("You", text, at: Date(timeIntervalSince1970: time), mine: true)
    post.mail = Envelope(
        from: box.email, to: [to], cc: cc, replyTo: [box.email], messageID: "<reply@example.org>",
        references: reply ? ["<question@example.org>"] : [], attachments: [])
    return post
}

@Test func replyStyleChecksEachSentEnvelopeAndLimitsRecentExamples() {
    let box = Mailbox(email: "support@example.org", cursor: "1")
    let other = Mailbox(email: "other@example.org", cursor: "1")
    let current = customer(box)
    var history = customer(box, thread: "previous")
    var team = sent(box, "Internal discussion", 6)
    team.mail?.teamReference = "private"
    var ambiguous = sent(box, "Unverified audience", 7)
    ambiguous.mail?.uncertainAudience = true
    var secret = sent(box, "Access details", 8)
    secret.mail?.hasPasscodeHeader = true
    let long = String(repeating: "x", count: 501)
    history.posts = [
        sent(box, "Oldest", 1), sent(box, "See you then.\n\n> Quoted question", 4), sent(box, "Perfect.", 2),
        sent(box, long, 3), sent(box, "Someone else", 5, to: "sam@example.org"), team, ambiguous, secret,
        sent(box, "Your verification code is 321123", 9), sent(box, "Group mail", 10, cc: ["sam@example.org"]),
        sent(other, "Wrong sender", 11), Post("Anna", "Not mine"),
    ]
    var outbound = customer(box, thread: "new-message")
    outbound.posts = [sent(box, "Standalone email", 15, reply: false)]
    var differentAccount = customer(other, thread: "previous")
    differentAccount.posts = [sent(other, "Other account", 12)]
    var search = customer(box, thread: "search")
    search.historyOnly = true
    search.posts = [sent(box, "Search-only history", 14)]
    var sample = history
    sample.destination = .sample
    sample.posts = [sent(box, "Sample text", 13)]
    var db = Inbox()
    db.mailboxes = [box, other]
    db.items = [current, history, differentAccount, sample, search, outbound]
    db.preferences.voice = "Keep it short."
    let conversation = db.conversation(for: current)
    #expect(db.replyStyle(for: conversation).preferences == "Keep it short.")
    #expect(db.replyStyle(for: conversation).examples.isEmpty)
    db.preferences.learnVoice = true
    #expect(db.replyStyle(for: conversation).examples == ["See you then.", String(long.prefix(500)), "Perfect."])
    #expect(db.replyStyle(for: db.conversation(for: sample)).examples.isEmpty)
}

@Test @MainActor func manualSuggestionUsesWritingPreferencesWithoutEnablingAutomation() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        let current = customer(box)
        var earlier = customer(box, thread: "earlier")
        earlier.posts = [sent(box, "All sorted, Anna.", 1)]
        earlier.notes = [Post("You", "Private note")]
        earlier.draft = "Private draft"
        let folder = model.store.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("assistant")
        let stub = """
            #!/bin/sh
            cat > "$0.prompt"
            echo "I can check that."
            """
        try stub.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.db.items = [current, earlier]
        model.db.preferences.setPath(script.path, for: .claude)
        model.db.preferences.voice = "No sign-off."
        for enabled in [false, true] {
            model.db.preferences.learnVoice = enabled
            model.suggestReply(in: model.db.conversation(for: current))
            let job = try #require(model.jobs[current.id])
            await job.value
            let prompt = try String(contentsOf: script.appendingPathExtension("prompt"), encoding: .utf8)
            #expect(prompt.contains("No sign-off."))
            #expect(prompt.contains("All sorted, Anna.") == enabled)
            #expect(!prompt.contains("Private"))
            #expect(model.lookup(current.id)?.replyProposal?.text == "I can check that.")
            #expect(model.pendingSend == nil && model.db.drafts.isEmpty)
            model.edit(current.id) { $0.replyProposal = nil }
        }

        let reply = sent(box, "I'll check today.", current.date.timeIntervalSince1970 + 1)
        model.edit(current.id) {
            $0.posts.append(reply)
            $0.revision = reply.id
            $0.notes = [Post("You", "Private reminder")]
        }
        let updated = try #require(model.lookup(current.id))
        model.suggestReply(in: model.db.conversation(for: updated))
        let job = try #require(model.jobs[current.id])
        await job.value
        let prompt = try String(contentsOf: script.appendingPathExtension("prompt"), encoding: .utf8)
        #expect(prompt.contains("Draft a follow-up") && prompt.contains(reply.text) && !prompt.contains("Private"))
        #expect(model.lookup(current.id)?.replyProposal?.audience == .customer(postID: current.revision))
        #expect(model.pendingSend == nil && model.db.drafts.isEmpty)
    }
}

@Test @MainActor func oldAutoDraftOptInCannotLaunchAnAssistantOrGrantMailboxAccess() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        var old = Inbox()
        old.mailboxes = [box]
        old.preferences.autoDraft = true
        old.preferences.learnVoice = true
        old.preferences.voice = "Keep it short."
        old.rules = [Rule(.gmail, sender: "anna@pine.example", bucket: .needs, mailAccount: box.email)]
        try model.store.save(old)
        model.db = try model.store.load()
        let mail = customer(box)
        model.merge([mail], arrivals: [mail.id])
        #expect(model.lookup(mail.id)?.bucket == .needs)
        #expect(model.jobs.isEmpty && model.messageHooks.status.isEmpty)
        #expect(model.db.preferences.messageHooks == nil && model.db.mcpAccounts.isEmpty)
        #expect(model.db.preferences.autoDraft == false)
        #expect(model.db.preferences.learnVoice && model.db.preferences.voice == "Keep it short.")
    }
}

@Test @MainActor func onlyEligibleHookReadsReceiveTheirOwnStyle() async throws {
    try await withInbox { model in
        let box = Mailbox(email: "support@example.org", cursor: "1")
        let anna = customer(box)
        var sam = customer(box, thread: "sam")
        sam.posts[0].mail = Envelope(
            from: "sam@example.org", to: [box.email], cc: [], replyTo: ["sam@example.org"],
            messageID: "<invoice@sam.example>", references: [], attachments: [])
        var history = customer(box, thread: "previous")
        history.posts = [sent(box, "Hi Anna", 1), sent(box, "Hello Sam", 2, to: "sam@example.org")]
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.db.items = [history]
        model.db.preferences.mcpAccess = [box.id.key: .update]
        model.db.preferences.messageHooks = [box.id.key: MessageHook(agent: .codex)]
        model.db.preferences.voice = "No sign-off."
        model.db.preferences.learnVoice = true
        model.merge([anna, sam], arrivals: [anna.id, sam.id])
        let messages = try [anna, sam].map { item in
            let current = try #require(model.lookup(item.id))
            return try #require(model.db.newMessage(for: current, index: model.conversations))
        }
        let batch = try #require(MessageBatch(messages))
        @MainActor func read(_ args: [String: String], in batch: MessageBatch? = nil) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: ["name": "read_conversation", "arguments": args])
            let result = try model.handleMCP(MCPCall(data, batch: batch))
            return try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        }
        let normal = try read(["account": box.id.key, "id": anna.id])
        #expect(normal["style_examples"] == nil && normal["writing_preferences"] == nil)
        let first = try read(["conversation": "C1"], in: batch)
        let second = try read(["conversation": "C2"], in: batch)
        #expect(first["style_examples"] as? [String] == ["Hi Anna"])
        #expect(second["style_examples"] as? [String] == ["Hello Sam"])
        model.db.preferences.learnVoice = false
        let plain = try read(["conversation": "C1"], in: batch)
        #expect(plain["style_examples"] == nil && plain["writing_preferences"] as? String == "No sign-off.")
        model.db.preferences.learnVoice = true
        model.edit(anna.id) { $0.write("In progress", for: .customer(postID: anna.revision)) }
        let blocked = try read(["conversation": "C1"], in: batch)
        #expect(blocked["can_suggest"] as? Bool == false)
        #expect(blocked["style_examples"] == nil && blocked["writing_preferences"] == nil)
    }
}
