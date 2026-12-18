import Foundation

extension Data {
    package var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(urlEncoded value: String) {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        self.init(base64Encoded: text)
    }
}

enum MailError: LocalizedError {
    case missing
    var errorDescription: String? { "This Gmail item is no longer available." }
}

package struct MailBatch: Sendable {
    package var mailbox: Mailbox
    package var items: [Item]
    package var initial: Bool
    package var arrivals: Set<String> = []
    package var historyExpired = false
    // A failed background request must not discard already fetched live mail.
    package var recentError: (any Error)?
}

/// Only the IDs of cached conversations cross into search. Uncached rows are
/// header previews for display, never input to inbox merging or delivery.
package struct GmailSearchPage: Sendable {
    package let ids: [String]
    package let previews: [String: Item]
    package let next: String?
}

private struct MailChanges {
    var cursor: String
    var ids = Set<String>()
    var starred = Set<String>()
    var arrivals = [String: Set<String>]()
    var sent = [String: Set<String>]()
}

extension Service {
    static let google = "https://gmail.googleapis.com/gmail/v1/users/me"

    static let initialInboxSize = 20

    private func recentInbox() async throws -> Set<String> {
        let page = try await request(
            Self.google + "/threads", parameters: ["labelIds": "INBOX", "maxResults": String(Self.initialInboxSize)])
        return try Set(page["threads"].items.prefix(Self.initialInboxSize).map { try $0.required("id") })
    }

    private func list(labels: [String] = [], window: DateInterval? = nil) async throws -> [String] {
        let filters = labels.map { URLQueryItem(name: "labelIds", value: $0) }
        var params = ["maxResults": labels.isEmpty ? "500" : "100"]
        if let window {
            // The recent snapshot can include mail from the same second as
            // the profile cursor. Include that second in Gmail's exclusive bound.
            let end = window.end.timeIntervalSince1970
            let before = labels.isEmpty ? ceil(end) : end
            let dates = "after:\(Int(window.start.timeIntervalSince1970)) before:\(Int(before))"
            params["q"] = labels.isEmpty ? "{in:inbox in:sent} " + dates : dates
        }
        var ids: [String] = []
        repeat {
            try Task.checkCancellation()
            let page = try await request(Self.google + "/threads", parameters: params, additionalQuery: filters)
            for entry in page["threads"].items { ids.append(try entry.required("id")) }
            params["pageToken"] = page["nextPageToken"].text
        } while params["pageToken"] != ""
        return ids
    }

    private func changes(_ cursor: String, known: Set<String>) async throws -> MailChanges {
        var params = ["startHistoryId": cursor, "maxResults": "500"]
        var result = MailChanges(cursor: cursor)
        var addedMessages = Set<String>()
        var labeledMessages: [String: String] = [:]
        repeat {
            try Task.checkCancellation()
            let page = try await request(Self.google + "/history", parameters: params)
            for event in page["history"].items {
                for change in event["messagesAdded"].items {
                    let message = change["message"]
                    let id = try message.required("threadId")
                    let labels = message["labelIds"].items.map(\.text)
                    let messageID = message["id"].text
                    if labels.isEmpty || known.contains(id) || labels.contains("INBOX") || labels.contains("SENT") {
                        result.ids.insert(id)
                    } else if !messageID.isEmpty {
                        addedMessages.insert(messageID)
                    }
                    guard !messageID.isEmpty else { continue }
                    if labels.contains("SENT") {
                        result.sent[id, default: []].insert(messageID)
                    } else if labels.contains("INBOX") {
                        result.arrivals[id, default: []].insert(messageID)
                    }
                }
                // A new message and its Inbox or Sent label can appear on
                // different history pages. Match by message ID, never just thread.
                for change in event["labelsAdded"].items {
                    let message = change["message"]
                    let id = try message.required("threadId")
                    let added = change["labelIds"].items.map(\.text)
                    let labels = message["labelIds"].items.map(\.text) + added
                    if known.contains(id) {
                        result.ids.insert(id)
                    } else if added.contains("STARRED") || (added.contains("INBOX") && labels.contains("STARRED")) {
                        // A star can be the only event for an older conversation.
                        // The full thread determines whether it's still in Inbox.
                        result.starred.insert(id)
                    }
                    if labels.contains("INBOX") || labels.contains("SENT") {
                        labeledMessages[message["id"].text] = id
                    }
                }
                for change in event["labelsRemoved"].items {
                    let id = try change["message"].required("threadId")
                    if known.contains(id) { result.ids.insert(id) }
                }
            }
            result.cursor = try page.required("historyId")
            params["pageToken"] = page["nextPageToken"].text
        } while params["pageToken"] != ""
        result.ids.formUnion(addedMessages.compactMap { labeledMessages[$0] })
        return result
    }

    private func mailProfile(checking previous: Mailbox?) async throws -> Mailbox {
        let profile = try await request(Self.google + "/profile")
        let email = try Address.email(profile.required("emailAddress"))
        if let previous, previous.email != email {
            throw Problem(
                "Sign in with the Gmail account you’re reconnecting. To use a different address, choose Add Account → Gmail."
            )
        }
        return try Mailbox(
            email: email, cursor: profile.required("historyId"), connectionID: previous?.connectionID ?? UUID())
    }

    /// Verify the account before saving credentials. Listing and downloading mail
    /// can then retry without sending the user through OAuth again.
    package func verifiedMailbox(previous: Mailbox?) async throws -> Mailbox {
        var verified = try await mailProfile(checking: previous)
        if let previous { return previous }
        verified.needsInitialPage = true
        return verified
    }

    // Leave quota for history, read changes and user-initiated sends between batches.
    static let mailBatchSize = 16
    // Gmail charges 120 units per full thread against 6,000 per user/minute.
    // Pace eight at a time after the first page, leaving room for live traffic.
    static let continuationSize = 8
    static let continuationInterval: TimeInterval = 11

    private func nextDownload(after count: Int, started: Date) -> Date {
        let batches = ceil(Double(count) / Double(Self.continuationSize))
        return started.addingTimeInterval(Self.continuationInterval * batches)
    }

    private func importCheckpoint(
        _ ids: [String], processed: Int, batchSize: Int,
        arrivals: [String: Set<String>] = [:], sent: [String: Set<String>]? = nil, older: Bool = false,
        starredOnly: Set<String> = [], started: Date = .now
    ) -> Mailbox.Pending {
        return .init(
            ids: ids, initial: older, arrivals: arrivals, sent: sent,
            starredOnly: starredOnly.isEmpty ? nil : starredOnly, older: older, processed: processed,
            nextBatch: nextDownload(after: batchSize, started: started))
    }

    // A single Gmail query preserves the provider's order across both folders.
    // Fetch only missing threads, using spare slots after live mail and stars.
    private func recentBatch(
        _ history: inout Mailbox.RecentHistory, known: Set<String>, live: Set<String>, limit: Int
    ) async throws -> Set<String> {
        guard live.count < limit else { return [] }
        if history.ids == nil {
            let ids = try await list(window: history.window)
            var seen = known
            history.ids = ids.filter { seen.insert($0).inserted }
        }
        guard let ids = history.ids else { return [] }
        // A label change can also have fetched a listed thread. Keep its
        // import status unless history confirms an actual delivery.
        var result = live.intersection(ids).subtracting(known)
        var available = limit - live.count
        var consumed = 0
        for id in ids {
            consumed += 1
            guard !known.contains(id), !live.contains(id) else { continue }
            result.insert(id)
            available -= 1
            if available == 0 { break }
        }
        history.ids = Array(ids.dropFirst(consumed))
        history.processed += consumed
        return result
    }

    /// Most polls end at the verified profile. Only build the local thread
    /// index and read history when the mailbox changed or has unfinished work.
    package func pollMail(_ previous: Mailbox, in inbox: Inbox) async throws -> MailBatch? {
        let profile = try await mailProfile(checking: previous)
        if profile.cursor == previous.cursor, !previous.importing, previous.starredInboxListed == true,
            previous.recentHistory != nil
        {
            return nil
        }
        return try await syncMail(
            profile: profile, previous: previous, known: inbox.gmailThreadIDs(for: previous), older: false)
    }

    package func syncMail(previous: Mailbox?, known: Set<String>, older: Bool = false) async throws -> MailBatch {
        let profile = try await mailProfile(checking: previous)
        return try await syncMail(profile: profile, previous: previous, known: known, older: older)
    }

    private func syncMail(profile: Mailbox, previous: Mailbox?, known: Set<String>, older: Bool) async throws
        -> MailBatch
    {
        let previous = previous?.withoutAutomaticHistory(known: known)
        var mailbox = profile
        mailbox.starredInboxListed = previous?.starredInboxListed
        mailbox.recentHistory = previous?.recentHistory
        mailbox.recoveryStart = previous?.recoveryStart
        mailbox.historyStart = previous?.earliest ?? mailbox.syncedAt
        if older {
            guard let previous, !previous.importing else {
                throw Problem("Wait for the current Gmail import to finish.")
            }
            let window = previous.earlierWindow
            async let incoming = list(labels: ["INBOX"], window: window)
            async let outgoing = list(labels: ["SENT"], window: window)
            var seen = previous.recoveryStart == nil ? known : Set<String>()
            if let start = previous.recoveryStart, window.start <= start { mailbox.recoveryStart = nil }
            let ids = try await (incoming + outgoing).filter { seen.insert($0).inserted }
            // Leave the live cursor untouched until we have actually consumed its changes.
            mailbox.cursor = previous.cursor
            mailbox.syncedAt = previous.syncedAt
            mailbox.historyStart = window.start
            if ids.count > Self.mailBatchSize {
                mailbox.pending = importCheckpoint(
                    Array(ids.dropFirst(Self.mailBatchSize)), processed: Self.mailBatchSize,
                    batchSize: Self.mailBatchSize, older: true)
            }
            var items = try await fetchThreads(ids: Set(ids.prefix(Self.mailBatchSize)), mailbox: mailbox)
            for i in items.indices {
                if case .gmail(let id, _, _, _) = items[i].destination, !known.contains(id), !items[i].hasStarInInbox {
                    items[i].historyOnly = true
                }
            }
            return MailBatch(mailbox: mailbox, items: items, initial: true)
        }
        let connecting = previous?.preparing ?? true
        let pending = previous?.pending
        var arrivals = pending?.arrivals ?? [:]
        var sent = pending?.sent ?? [:]
        var delta = MailChanges(cursor: mailbox.cursor)
        var historyExpired = false
        if let previous, !connecting {
            do {
                delta = try await changes(previous.cursor, known: known)
                mailbox.cursor = delta.cursor
                arrivals.merge(delta.arrivals) { $0.union($1) }
                sent.merge(delta.sent) { $0.union($1) }
            } catch MailError.missing {
                // Refresh the star list after a gap. Other missed history still
                // requires an explicit Load Earlier Mail request.
                historyExpired = true
                mailbox.recoveryStart = previous.recoveryStart ?? previous.syncedAt
                mailbox.historyStart = mailbox.syncedAt
            }
        } else {
            // Replay deliveries during sign-in from the original profile cursor.
            if let previous, !previous.cursor.isEmpty {
                mailbox.cursor = previous.cursor
                mailbox.syncedAt = previous.syncedAt
            } else {
                mailbox.historyStart = mailbox.syncedAt
            }
            delta.ids = try await recentInbox()
        }

        // Live changes take precedence over any queued imports. Preserve why
        // a thread was queued so an unstar or archive while waiting is safe.
        let queued = pending?.ids ?? []
        var queue = delta.ids.sorted() + delta.starred.sorted() + queued
        if connecting || mailbox.starredInboxListed != true || historyExpired {
            let listed = try await list(labels: ["INBOX", "STARRED"])
            queue += listed
            delta.starred.formUnion(listed)
            mailbox.starredInboxListed = true
        }
        var starredOnly = pending?.starredOnly ?? []
        starredOnly.formUnion(delta.starred.subtracting(queued))
        starredOnly.subtract(delta.ids)
        var seen = Set<String>()
        queue = queue.filter { seen.insert($0).inserted }

        // Keep the newest 20 intact and include a small first batch of older stars.
        let limit: Int
        if connecting {
            limit = Self.initialInboxSize + Self.continuationSize
        } else {
            limit = pending == nil && !mailbox.loadingRecent ? Self.mailBatchSize : Self.continuationSize
        }
        let batch = Set(queue.prefix(limit))
        let started = Date.now
        var items = try await fetchThreads(ids: batch, mailbox: mailbox)
        var recent = Set<String>()
        var recentError: (any Error)?
        if mailbox.loadingRecent, var history = mailbox.recentHistory {
            do {
                // Commit the replacement cursor before another request can
                // fail, even when no starred threads needed refreshing.
                if !historyExpired {
                    recent = try await recentBatch(&history, known: known, live: batch, limit: limit)
                }
                let downloads = recent.subtracting(batch)
                if !downloads.isEmpty {
                    items += try await fetchThreads(ids: downloads, mailbox: mailbox)
                }
                if history.ids != nil, mailbox.recoveryStart == nil {
                    mailbox.historyStart = min(mailbox.earliest, history.window.start)
                }
                history.nextBatch = nextDownload(after: batch.count + downloads.count, started: started)
                mailbox.recentHistory = history
            } catch {
                guard !batch.isEmpty else { throw error }
                try Task.checkCancellation()
                recentError = error
            }
        }
        // Require the exact new INBOX or SENT message even after initial import. Label
        // changes and fetching a different revision of a thread are not deliveries.
        let fresh = items.filter { item in
            guard case .gmail(let thread, _, _, _) = item.destination else { return false }
            let messages = item.posts.last?.mine == true ? sent[thread] : arrivals[thread]
            return messages?.contains(item.revision) == true
        }
        let loadingOlder = previous?.loadingOlder == true
        let delivered = Set(fresh.map(\.id))
        let historical = loadingOlder ? Set(queued).subtracting(known) : []
        items = items.compactMap { item in
            guard case .gmail(let id, _, _, _) = item.destination, !delivered.contains(item.id) else { return item }
            var item = item
            if recent.contains(id) {
                if item.posts.contains(where: { $0.mail?.hints?.inbox == true }) {
                    item.initialGmailImport = true
                } else {
                    // The thread may have left both folders since the listing.
                    guard item.posts.contains(where: { $0.mine }) else { return nil }
                    item.historyOnly = true
                }
            } else if starredOnly.contains(id), !known.contains(id) {
                guard item.hasStarInInbox else { return nil }
                item.initialGmailImport = true
            } else if historical.contains(id), !item.hasStarInInbox {
                item.historyOnly = true
            }
            return item
        }
        // Save pending arrivals alongside their thread IDs and cursor so they
        // survive a quit without treating the rest of the import as new.
        if queue.count > batch.count {
            for thread in batch {
                arrivals[thread] = nil
                sent[thread] = nil
            }
            let prior = pending?.processed ?? 0
            mailbox.pending = importCheckpoint(
                Array(queue.dropFirst(batch.count)), processed: prior + batch.count, batchSize: limit,
                arrivals: arrivals, sent: sent.isEmpty ? nil : sent, older: loadingOlder,
                starredOnly: starredOnly.subtracting(batch), started: started)
        }
        // First make the recent Inbox and stars usable. Older installations
        // schedule this same one-time pass on their next successful refresh.
        if mailbox.recentHistory == nil, !loadingOlder {
            let end = mailbox.syncedAt
            mailbox.recentHistory = .init(
                window: DateInterval(start: end.addingTimeInterval(-30 * 86400), end: end),
                nextBatch: nextDownload(after: batch.count, started: started))
        }
        return MailBatch(
            mailbox: mailbox, items: items, initial: connecting || loadingOlder, arrivals: delivered,
            historyExpired: historyExpired, recentError: recentError)
    }

    package func searchGmail(
        _ query: String, mailbox: Mailbox, known: Set<String>, pageToken: String? = nil
    ) async throws -> GmailSearchPage {
        guard !query.trimmed.isEmpty else { throw Problem("Enter a Gmail search.") }
        try Task.checkCancellation()
        // Check the credential belongs to this mailbox before disclosing the query.
        _ = try await mailProfile(checking: mailbox)
        try Task.checkCancellation()
        let limit = Self.continuationSize
        var params = ["q": query.trimmed, "maxResults": String(limit), "fields": "threads(id),nextPageToken"]
        params["pageToken"] = pageToken
        let page = try await request(Self.google + "/threads", parameters: params)
        var seen = Set<String>()
        let ids = try page["threads"].items.prefix(limit).map { try $0.required("id") }
            .filter { seen.insert($0).inserted }
        let previews = try await fetchThreads(ids: seen.subtracting(known), mailbox: mailbox, headersOnly: true)
        let next = page["nextPageToken"].text
        return GmailSearchPage(
            ids: ids.map(mailbox.threadID), previews: Dictionary(uniqueKeysWithValues: previews.map { ($0.id, $0) }),
            next: next.isEmpty || next == pageToken ? nil : next)
    }

    private func fetchThreads(ids: Set<String>, mailbox: Mailbox, headersOnly: Bool = false) async throws -> [Item] {
        try await withThrowingTaskGroup(of: Item?.self) { group in
            var items = [Item]()
            for (i, id) in ids.enumerated() {
                try Task.checkCancellation()
                if i >= 4, let next = try await group.next(), let item = next { items.append(item) }
                group.addTask {
                    do {
                        guard var item = try await thread(id, account: mailbox.email, headersOnly: headersOnly) else {
                            return nil
                        }
                        if headersOnly { item.historyOnly = true }
                        return mailbox.localItem(item)
                    } catch MailError.missing { return nil }
                }
            }
            for try await item in group { if let item { items.append(item) } }
            return items
        }
    }

    package func thread(_ id: String, account: String, headersOnly: Bool = false) async throws -> Item? {
        guard id.matches(#"^[a-zA-Z0-9_-]+$"#) else { throw Problem("Invalid thread ID.") }
        try Task.checkCancellation()
        let headers = headersOnly ? ["From", "To", "Subject"] : []
        let data = try await request(
            Self.google + "/threads/" + id, parameters: headersOnly ? ["format": "metadata"] : [:],
            additionalQuery: headers.map { URLQueryItem(name: "metadataHeaders", value: $0) })
        guard data["id"].text.isEmpty || data["id"].text == id else { throw MailError.missing }
        return Self.parseThread(data, id: id, account: account)
    }

    // Daybreak sends from the connected primary address, even when another alias is the Gmail default.
    package func mailSender(account: String?, profile: PhotoContact? = nil) async throws -> (
        email: String, name: String?
    ) {
        let settings = try? await request(
            Self.google + "/settings/sendAs", parameters: ["fields": "sendAs(sendAsEmail,isPrimary,displayName)"])
        try Task.checkCancellation()
        let primary = settings?["sendAs"].items.first(where: { $0["isPrimary"].bool })
        // Missing settings shouldn't block a draft from an already verified mailbox.
        let email = try Address.email(primary?["sendAsEmail"].text ?? account ?? "")
        if let account, !account.isEmpty, account != email {
            throw Problem("This draft belongs to another account.")
        }
        if let name = MailDraft.displayName(primary?["displayName"].text, for: email) {
            return (email, name)
        }
        // The primary displayName can be blank. Use only the account owner's profile.
        if let profile, profile.email == email, let name = MailDraft.displayName(profile.name, for: email) {
            return (email, name)
        }
        guard primary != nil else { return (email, nil) }
        let owner = try? await ownProfile(account: email)
        try Task.checkCancellation()
        return (email, MailDraft.displayName(owner?.name, for: email))
    }

    package func deliver(_ draft: MailDraft, senderName: String?, toNames: [String: String] = [:]) async throws
        -> (id: String, thread: String)
    {
        var body = ["raw": try draft.raw(senderName: senderName, toNames: toNames)]
        if let thread = draft.thread { body["threadId"] = thread }
        let response = try await request(Self.google + "/messages/send", body: body)
        return (try response.required("id"), try response.required("threadId"))
    }

    package func lookup(_ draft: MailDraft) async throws -> Item? {
        let result = try await request(
            Self.google + "/messages", parameters: ["q": "in:sent rfc822msgid:\(draft.messageID)"])
        for entry in result["messages"].items {
            if let item = try await thread(entry.required("threadId"), account: draft.from),
                item.posts.contains(where: { draft.matches($0) })
            {
                return item
            }
        }
        return nil
    }

    package func download(_ attachment: MailPart, post: String) async throws -> Data {
        if let bytes = attachment.bytes { return bytes }
        guard [post, attachment.id].allSatisfy({ $0.matches(#"^[a-zA-Z0-9_-]+$"#) }) else {
            throw Problem("Invalid attachment.")
        }
        let response = try await request(Self.google + "/messages/\(post)/attachments/\(attachment.id)")
        guard let bytes = Data(urlEncoded: try response.required("data")) else { throw Problem("Invalid file data.") }
        return bytes
    }

    static func parseThread(_ thread: JSON, id: String, account: String = "") -> Item? {
        var posts = [Post]()
        var firstUnread: String?
        var subject = ""
        var sender = ""
        for message in thread["messages"].items {
            let labels = message["labelIds"].items.map(\.text)
            guard !labels.contains(where: { ["DRAFT", "SPAM", "TRASH"].contains($0) }) else { continue }
            let payload = message["payload"]
            func header(_ field: String) -> String {
                payload["headers"].items.filter { $0["name"].text.lowercased() == field }
                    .map { $0["value"].text.trimmed }.joined(separator: ", ")
            }
            let from = header("from")
            let addresses = Address.parse(from, strict: true)
            let email = addresses.count == 1 ? addresses[0] : ""
            let mine = labels.contains("SENT")
            let unread = labels.contains("UNREAD")
            let name = from.components(separatedBy: "<").first?.replacingOccurrences(of: "\"", with: "").trimmed ?? ""
            var recipientNames: [String: String] = [:]
            func recipients(_ field: String) -> [String] {
                guard mine else { return Address.parse(header(field)) }
                return Address.parse(header(field)) { recipientNames[$0] = $1 }
            }
            let to = recipients("to")
            let cc = recipients("cc")
            let reply = Address.parse(header("reply-to").fallback(from), strict: true)
            sender = mine ? to.joined(separator: ", ") : name.fallback(email)
            subject = header("subject")
            let refs = (header("references") + " " + header("in-reply-to")).split(whereSeparator: \.isWhitespace).map(
                String.init)
            var files = [MailPart]()
            var inlineIDs = [Int: String]()
            var plain = [String]()
            var html = [String]()
            func read(_ p: JSON) {
                let body = p["body"]
                let type = p["mimeType"].text.lowercased()
                let remote = body["attachmentId"].text
                let attachment = p["headers"].items.contains {
                    $0["name"].text.lowercased() == "content-disposition"
                        && $0["value"].text.components(separatedBy: ";").first?.trimmed.lowercased() == "attachment"
                }
                if attachment || !p["filename"].text.isEmpty || (!remote.isEmpty && type.hasPrefix("image/")) {
                    let filename = (p["filename"].text as NSString).lastPathComponent.fallback(
                        type.hasPrefix("image/") ? "Image" : "Attachment")
                    if type.hasPrefix("image/"),
                        let header = p["headers"].items.first(where: { $0["name"].text.lowercased() == "content-id" })
                    {
                        let cid = header["value"].text.trimmed.trimmingCharacters(in: .init(charactersIn: "<>"))
                        if !cid.isEmpty { inlineIDs[files.count] = "cid:" + cid }
                    }
                    let inline = p["headers"].items.contains { header in
                        header["name"].text.lowercased() == "content-id"
                            || (header["name"].text.lowercased() == "content-disposition"
                                && header["value"].text.lowercased().hasPrefix("inline"))
                    }
                    let decoration =
                        !attachment && type.hasPrefix("image/") && inline
                        && (filename.lowercased().matches(
                            #"(^|[-_. ])(?:logo|pixel|spacer|tracking|signature|beacon)[\d._ -]"#)
                            || (body["size"].int > 0 && body["size"].int <= 160))
                    files.append(
                        MailPart(
                            id: remote.fallback("part-\(files.count)"), name: filename, size: body["size"].int,
                            bytes: remote.isEmpty ? Data(urlEncoded: body["data"].text) : nil,
                            contentType: type, decoration: decoration))
                    return
                }
                if type == "text/plain" || type == "text/html", let data = Data(urlEncoded: body["data"].text),
                    !data.isEmpty
                {
                    let text = String(decoding: data, as: UTF8.self).trimmed
                    if type == "text/plain" { plain.append(text) } else { html.append(text) }
                }
                for part in p["parts"].items { read(part) }
            }
            read(payload)
            // A Gmail snippet can echo text from an attachment-only message.
            let body = plain.joined(separator: "\n").fallback(Self.htmlText(html.first ?? "")).fallback(
                files.isEmpty ? message["snippet"].text : "")
            let parts = html.first.flatMap { markup in
                plain.isEmpty || !inlineIDs.isEmpty || markup.localizedCaseInsensitiveContains("signature")
                    ? MailBody.htmlParts(markup) : nil
            }
            if let parts, let markup = html.first {
                for (index, reference) in inlineIDs
                where markup.contains(reference) && !parts.unquoted.contains(reference) {
                    files[index].decoration = true
                }
            }
            let mid = message["id"].text
            guard !mid.isEmpty else { continue }
            var post = Post(
                mine ? "You" : sender.fallback("Unknown sender"), body,
                at: Date(timeIntervalSince1970: (Double(message["internalDate"].text) ?? 0) / 1000), mine: mine, id: mid
            )
            post.mail = Envelope(
                from: email, to: to, cc: cc, replyTo: reply, messageID: header("message-id"),
                references: refs, attachments: files, deliveryID: UUID(uuidString: header("x-daybreak-delivery")))
            // Treat even malformed or repeated fields as a reason to withhold
            // the excerpt. Never parse the token or trust the claimed origin.
            if payload["headers"].items.contains(where: {
                let name = $0["name"].text.lowercased()
                return name == "otp-token" || name == "one-time-code"
            }) {
                post.mail?.hasPasscodeHeader = true
            }
            if plain.isEmpty, let parts {
                let cleaned = Self.htmlText(parts.unquoted)
                if !cleaned.isEmpty && cleaned != body { post.mail?.unquotedHTMLText = cleaned }
            } else if plain.count == 1, html.count == 1, let signature = parts?.signature {
                post.mail?.unquotedHTMLText = MailBody.removingHTMLSignature(signature, from: body)
            }
            let automatic = header("auto-submitted").lowercased()
            post.mail?.hints = MailHints(
                promoted: labels.contains("CATEGORY_PROMOTIONS"),
                list: !header("list-unsubscribe").isEmpty || !header("list-id").isEmpty
                    || ["bulk", "list"].contains(header("precedence").lowercased()),
                automated: ["auto-generated", "auto-replied"].contains(automatic)
                    || labels.contains("CATEGORY_UPDATES") || labels.contains("CATEGORY_SOCIAL"),
                important: labels.contains("STARRED") || labels.contains("IMPORTANT"),
                starred: labels.contains("STARRED"),
                inbox: labels.contains("INBOX"),
                unread: unread,
                unsubscribe: MailRoute.unsubscribe.matches(body) || html.contains(where: MailRoute.unsubscribe.matches))
            let tag = header("x-daybreak-team-v1")
            if !tag.isEmpty { post.mail?.teamReference = tag }
            post.mail?.uncertainAudience = ["from", "to", "cc", "bcc", "reply-to"].contains { name in
                let field = header(name)
                return !field.isEmpty && (name == "bcc" || Address.parse(field, strict: true).isEmpty)
            }
            if post.mail?.uncertainAudience == false && !recipientNames.isEmpty {
                post.mail?.recipientNames = recipientNames
            }
            post.mail?.record = RequestRecord.read(header("x-daybreak-requests-v1"), body: body, recipients: to)
            let auth =
                payload["headers"].items.first { $0["name"].text.lowercased() == "authentication-results" }?["value"]
                .text.lowercased() ?? ""
            let domain = NSRegularExpression.escapedPattern(for: String(email.split(separator: "@").last ?? ""))
            post.mail?.authenticated =
                auth.hasPrefix("mx.google.com;")
                && auth.matches(#"(?s)\bdmarc=pass\b[^;]*\bheader\.from="# + domain + #"(?=[;\s]|$)"#)
            let selectors = payload["headers"].items.filter { $0["name"].text.lowercased() == "bimi-selector" }
            post.mail?.allowsDefaultBrand =
                selectors.isEmpty
                || (selectors.count == 1
                    && selectors[0]["value"].text.trimmed.matches(#"(?i)^v=BIMI1;\s*s=default\s*;?$"#))
            if firstUnread == nil && !mine && unread { firstUnread = mid }
            posts.append(post)
        }
        guard let last = posts.last, let mail = last.mail else { return nil }
        let recipient = (last.mine ? mail.to : mail.replyTo).first ?? ""
        var item = Item(
            id: "gmail:\(id)", source: .gmail, sender: sender.fallback("Unknown sender"),
            title: subject.fallback("(No subject)"),
            posts: posts, destination: .gmail(thread: id, to: recipient, messageID: mail.messageID, subject: subject),
            link: gmailLink(thread: id, account: account), revision: last.id)
        item.mailAccount = account
        item.initialUnreadPostID = firstUnread
        item.unread = firstUnread != nil
        return item
    }

    static func gmailLink(thread: String, account: String) -> URL? {
        guard thread.matches(#"^[a-zA-Z0-9_-]+$"#) else { return nil }
        var url = URLComponents(string: "https://mail.google.com/mail/")
        if !account.isEmpty {
            url?.queryItems = [URLQueryItem(name: "authuser", value: account)]
            if let query = url?.percentEncodedQuery {
                url?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        url?.fragment = "all/" + thread
        return url?.url
    }

    static func htmlText(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var result = html.replacingOccurrences(
            of: #"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)<(?:br\b[^>]*|/p|/div|/li)>"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (key, value) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"),
        ] {
            result = result.replacingOccurrences(of: key, with: value)
        }
        return result.trimmed
    }

    static func mail(to: String, id: String, subject: String, text: String) throws -> MailDraft {
        guard MailDraft.validID(id), !subject.contains(where: \.isNewline) else {
            throw Problem("Invalid reply reference.")
        }
        var draft = MailDraft()
        draft.to = try Address.email(to)
        draft.subject = subject.lowercased().hasPrefix("re:") ? subject : "Re: " + subject
        draft.parent = id
        draft.references = [id]
        draft.text = text
        return draft
    }
}

extension MailDraft {
    package func matches(_ post: Post) -> Bool {
        post.mine && (post.id == accepted || post.mail?.deliveryID == id || post.mail?.messageID == messageID)
    }
}
