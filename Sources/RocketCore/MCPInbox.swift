import Foundation

package enum MCPAccess: String, Codable, CaseIterable, Sendable {
    case off = "Off"
    case read = "Read only"
    case update = "Read and update"

    /// People is shared across connected mailboxes. Samples never grant access to real contacts.
    package static func forContacts(in accounts: [String: MCPAccess]) -> MCPAccess {
        let grants = accounts.filter { $0.key != Inbox.sampleAccount }.values
        if grants.contains(.update) { return .update }
        return grants.contains(.read) ? .read : .off
    }
}

extension Inbox {
    package static let sampleAccount = "samples"

    package var mcpAccounts: [String: MCPAccess] {
        var result = [String: MCPAccess]()
        for box in activeMailboxes {
            result[box.id.key] = preferences.mcpAccess?[box.id.key]
        }
        if preferences.showSample {
            result[Self.sampleAccount] = preferences.mcpAccess?[Self.sampleAccount]
        }
        return result.filter { $0.value != .off }
    }

    package var mcpEnabled: Bool { !mcpAccounts.isEmpty }

    private func owns(_ item: Item, account: String) -> Bool {
        guard item.usesTimeline, item.historyOnly != true else { return false }
        if item.sample { return account == Self.sampleAccount }
        guard case .gmail(let thread, _, _, _) = item.destination,
            let box = mailbox(for: item.mailAccount)
        else { return false }
        return box.id.key == account && box.threadID(thread) == item.id
    }

    /// Only expose the exchange with the current customer. Never serialize an Item, Envelope,
    /// directory entry, saved draft, Bcc list or linked discussion to the caller.
    private func exchange(_ item: Item, account: String, index: ConversationIndex, team: [Identity]) -> Exchange? {
        guard owns(item, account: account), index.parent[item.id] == nil else { return nil }
        let conversation = Conversation(item: item, linked: index.discussions[item.id] ?? [], team: team)
        guard let target = conversation.latestReply, let customer = conversation.customer(for: target),
            !MailRoute.accessCode.matches(item.title)
        else { return nil }
        let messages = conversation.visible(to: customer).filter {
            $0.mail?.uncertainAudience != true && $0.mail?.hasPasscodeHeader != true
        }
        guard case .customer(let post) = target, messages.contains(where: { $0.id == post }) else { return nil }
        return Exchange(conversation: conversation, messages: messages, target: post)
    }

    package func newMessage(for item: Item, index: ConversationIndex) -> NewMessage? {
        guard item.source == .gmail, !item.sample, item.confirmedArrival == true, item.inInbox,
            let account = mailbox(for: item.mailAccount)?.id.key, let hook = preferences.messageHooks?[account],
            mcpAccounts[account] == .update, let last = item.posts.last, !last.mine, last.id == item.revision,
            let exchange = exchange(item, account: account, index: index, team: team),
            exchange.target == last.id, exchange.messages.last?.id == last.id, exchange.excerpt(last) != nil
        else { return nil }
        return NewMessage(account: account, id: item.id, revision: item.revision, hook: hook)
    }

    /// The server checks this policy even for direct local IPC requests. The app commits any
    /// change with the rest of the live inbox in a single writer checkpoint.
    package func mcpCall(
        _ call: MCPCall, index: @autoclosure () -> ConversationIndex, feed: inout MCPFeed, generation: Int,
        ownerName: (String) -> String?
    ) throws
        -> MCPResult
    {
        let accounts = mcpAccounts
        if call.tool == .listAccounts {
            let rows = accounts.keys.sorted().map { key in
                [
                    "account": key, "access": accounts[key]!.rawValue,
                    "mailbox": mailboxes.first { $0.id.key == key }?.email ?? "Samples",
                ]
            }
            return try MCPResult(["accounts": rows, "contacts_access": MCPAccess.forContacts(in: accounts).rawValue])
        }
        switch call.tool {
        case .listContacts, .searchContacts, .upsertContact, .deleteContact:
            return try contactCall(call, access: .forContacts(in: accounts))
        default: break
        }
        let account = call["account"]
        let unavailable = Problem("Conversation or account unavailable. Check access in Settings → Agents.")
        guard let permission = accounts[account] else { throw unavailable }
        let index = index()
        let members = team
        if call.tool == .list {
            return try feed.page(account: account, generation: generation, cursor: call["cursor"]) {
                items.compactMap { item -> MCPFeed.Row? in
                    guard let exchange = exchange(item, account: account, index: index, team: members) else {
                        return nil
                    }
                    return MCPFeed.Row(exchange)
                }
            }
        }
        guard let item = items.first(where: { $0.id == call["id"] }),
            let exchange = exchange(item, account: account, index: index, team: members)
        else { throw unavailable }
        let fullDraft = replyDraft(for: item) != nil || drafts.contains { $0.intent?.root == item.id }
        let version = try exchange.version(fullDraft: fullDraft)
        if call.tool == .read {
            let canSuggest = exchange.canOffer(fullDraft: fullDraft)
            // Only eligible reads on the temporary new-mail connection get drafting context.
            let style = call.message != nil && canSuggest ? replyStyle(for: exchange.conversation) : nil
            return try exchange.read(
                before: call["before"], version: version, canSuggest: canSuggest, style: style, ownerName: ownerName)
        }
        guard call.tool == .update, permission == .update else { throw Problem("Account is read-only.") }
        return try exchange.apply(call, version: version, fullDraft: fullDraft)
    }
}

struct AgentUpdates: Codable, Equatable, Sendable {
    struct Receipt: Codable, Equatable, Sendable {
        let key: String
        let digest: String
    }
    var receipts = [Receipt]()
    // One offer per customer-visible message, including our own sent replies.
    var offeredFor: String?
}

private struct Exchange {
    let conversation: Conversation
    let messages: [Post]
    let target: String
    var item: Item { conversation.item }
    var linked: [String: String] {
        Dictionary(uniqueKeysWithValues: conversation.linked.map { ($0.id, $0.revision) })
    }

    // Include the actual reply audience (including Sender Only), not just the newest Gmail ID.
    // A private team message can invalidate a proposal even when no customer mail has arrived.
    func version(fullDraft: Bool) throws -> String {
        struct Snapshot: Encodable {
            let id: String
            let revision: String
            let messages: [String]
            let discussions: [String: String]
            let recipients: ConversationRecipients?
            let target: String
            let bucket: Bucket
            let pinned: Bool?
            let unread: Bool
            let wake: Date?
            let tags: [String]?
            let lastUpdate: String?
            let suggestion: ReplyProposal?
            let fullDraft: Bool
            let hasDraft: Bool
            let canSuggest: Bool
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let mode = Audience.customer(postID: target)
        // Gmail message IDs identify immutable messages. Hash only routing and concurrency
        // state, without encoding attachment bytes, note bodies or the user's draft text.
        let snapshot = Snapshot(
            id: item.id, revision: item.revision, messages: messages.map(\.id), discussions: linked,
            recipients: conversation.displayedRecipients(for: mode), target: target, bucket: item.bucket,
            pinned: item.pinned, unread: item.unread, wake: item.wake, tags: item.tags,
            lastUpdate: item.agentUpdates?.receipts.last?.key, suggestion: conversation.suggestion,
            fullDraft: fullDraft,
            hasDraft: item.hasConversationDraft || !item.draft.isEmpty, canSuggest: canOffer(fullDraft: fullDraft))
        return try encoder.encode(snapshot).sha256Hex
    }

    func excerpt(_ post: Post) -> String? {
        let text = String(decoding: post.readableText.utf8.prefix(12_000), as: UTF8.self)
        return MailRoute.accessCode.matches(text) ? nil : text
    }

    func canOffer(fullDraft: Bool) -> Bool {
        guard !fullDraft, item.draft.isEmpty, item.inInbox, conversation.suggestion == nil,
            let last = messages.last, item.agentUpdates?.offeredFor != last.id,
            conversation.replyContext?.posts.last?.id == last.id, excerpt(last) != nil
        else { return false }
        return last.id == target || last.mine
    }

    func read(
        before: String, version: String, canSuggest: Bool, style: ReplyStyle?, ownerName: (String) -> String?
    ) throws -> MCPResult {
        let end: Int
        if before.isEmpty {
            end = messages.count
        } else if let i = messages.firstIndex(where: { $0.id == before }) {
            end = i
        } else {
            throw Problem("Unknown message boundary. Read the latest page again.")
        }
        let start = max(0, end - 10)
        let page: [[String: Any]] = messages[start..<end].map { post in
            let text = excerpt(post)
            return [
                "id": post.id, "from": post.mail?.from ?? "", "mine": post.mine,
                "date": post.date.ISO8601Format(), "text": text ?? "", "withheld": text == nil,
                "truncated": text != nil && text != post.readableText,
            ]
        }
        var result = MCPFeed.Row(self).summary
        result["messages"] = page
        if start > 0 { result["before"] = messages[start].id }
        result["version"] = version
        result["can_suggest"] = canSuggest
        if let style {
            var sender = ["email": conversation.account]
            sender["name"] = ownerName(conversation.account)
            result["reply_as"] = sender
            if !style.preferences.isEmpty { result["writing_preferences"] = style.preferences }
            if !style.examples.isEmpty { result["style_examples"] = style.examples }
        }
        return try MCPResult(result)
    }

    func apply(_ call: MCPCall, version: String, fullDraft: Bool) throws -> MCPResult {
        var updated = item
        var history = item.agentUpdates ?? AgentUpdates()
        let key = Data(call["operation_id"].utf8).sha256Hex
        let digest = try call.digest()
        if let receipt = history.receipts.first(where: { $0.key == key }) {
            guard receipt.digest == digest else { throw Problem("Operation ID already used with different changes.") }
            return try MCPResult(["id": item.id, "status": "already_applied"])
        }
        guard version == call["version"] else { throw Problem("Conversation changed. Read it again before updating.") }
        if call.archive {
            guard !fullDraft, !item.hasConversationDraft, item.draft.isEmpty, conversation.suggestion == nil else {
                throw Problem("Review the existing draft or suggestion before archiving.")
            }
            updated.move(to: .closed)
        }
        var tags = Set(item.tags ?? [])
        if call.has("remove_tag") { tags.remove(call["remove_tag"]) }
        if call.has("add_tag") { tags.insert(call["add_tag"]) }
        guard tags.count <= 12 else { throw Problem("A conversation can have up to 12 tags.") }
        updated.tags = tags.isEmpty ? nil : tags.sorted()
        if call.has("note") {
            let id = "mcp-" + key
            guard !item.notes.contains(where: { $0.id == id }) else { throw Problem("Note ID already used.") }
            updated.notes.append(Post("Local agent", call["note"], id: id))
        }
        if call.has("suggested_reply") {
            guard canOffer(fullDraft: fullDraft),
                let proposal = ReplyProposal(in: conversation, author: "Local agent", text: call["suggested_reply"])
            else { throw Problem("A suggestion is unavailable for this message. Leave it for the user.") }
            updated.replyProposal = proposal
            history.offeredFor = messages.last?.id
        }
        history.receipts = Array(history.receipts.suffix(63)) + [.init(key: key, digest: digest)]
        updated.agentUpdates = history
        return try MCPResult(["id": item.id, "status": "applied"], change: .conversation(updated))
    }
}

package struct MCPResult {
    package enum Change {
        case conversation(Item)
        case people([Identity], teammates: Set<String>?)
    }
    package let json: Data
    package let change: Change?
    init(_ result: [String: Any], change: Change? = nil) throws {
        json = try JSONSerialization.data(withJSONObject: result)
        self.change = change
    }
}

/// A coalescing feed, not an event log. Only the latest row per conversation is retained.
/// Each client keeps its own high-water mark. A relaunch explicitly resets the cursor.
package struct MCPFeed {
    package init() {}
    fileprivate struct Row: Equatable {
        let id: String
        let subject: String
        let date: Date
        let revision: String
        let linked: [String: String]
        let bucket: String
        let tags: [String]
        let target: String
        let suggested: Bool

        init(_ exchange: Exchange) {
            let item = exchange.item
            id = item.id
            // Gmail derives item.title from the final post, which can have a private subject.
            let visibleTitle = item.sample || exchange.messages.last?.id == item.posts.last?.id
            subject =
                visibleTitle ? String(decoding: item.title.utf8.prefix(512), as: UTF8.self) : "Customer conversation"
            date = exchange.messages.last?.date ?? item.date
            revision = item.revision
            linked = exchange.linked
            bucket = item.bucket.label
            tags = item.tags ?? []
            target = exchange.target
            suggested = exchange.conversation.suggestion != nil
        }
        var summary: [String: Any] {
            let parts = [id, revision, target] + linked.keys.sorted().flatMap { [$0, linked[$0] ?? ""] }
            let messageVersion = Data(parts.joined(separator: "\0").utf8).sha256Hex
            return [
                "id": id, "message_version": messageVersion, "subject": subject, "latest": date.ISO8601Format(),
                "bucket": bucket,
                "tags": tags, "has_suggestion": suggested, "reply_to_message": target,
            ]
        }
    }

    private struct Stream {
        let epoch = UUID().uuidString
        var sequence = 0
        var generation: Int?
        var entries = [String: (row: Row, number: Int)]()
    }
    private var streams = [String: Stream]()

    fileprivate mutating func page(account: String, generation: Int, cursor: String, snapshot: () -> [Row]) throws
        -> MCPResult
    {
        var stream = streams.removeValue(forKey: account) ?? Stream()
        if stream.generation != generation {
            let rows = snapshot()
            let ids = Set(rows.map(\.id))
            stream.entries = stream.entries.filter { ids.contains($0.key) }
            for row in rows.filter({ stream.entries[$0.id]?.row != $0 }).sorted(by: { $0.date > $1.date }) {
                stream.sequence += 1
                stream.entries[row.id] = (row, stream.sequence)
            }
            stream.generation = generation
        }
        streams[account] = stream
        let prefix = stream.epoch + ":"
        var after = 0
        if cursor.hasPrefix(prefix) {
            guard let value = Int(cursor.dropFirst(prefix.count)), (0...stream.sequence).contains(value) else {
                throw Problem("Invalid cursor.")
            }
            after = value
        }
        let matches = stream.entries.values.filter { $0.number > after }.sorted { $0.number < $1.number }
        let page = matches.prefix(50)
        return try MCPResult([
            "conversations": page.map { $0.row.summary },
            "cursor": prefix + String(page.last?.number ?? stream.sequence),
            "has_more": matches.count > page.count, "reset": !cursor.isEmpty && !cursor.hasPrefix(prefix),
        ])
    }
}
