import Foundation

/// A conversation suggestion and an assigned request share one list. Only
/// explicit requests have an owner, a due date, or a published outcome.
package struct FollowUp: Identifiable {
    package enum Section: String, Codable, Sendable {
        case yourTurn = "Your turn"
        case waiting = "Waiting on others"
        case history = "History"
    }

    package let itemID: String
    package let section: Section
    package let request: TrackedRequest?
    package let title: String
    package let detail: String
    package let person: String
    package let date: Date
    package var id: String { itemID + ":" + (request?.id.uuidString ?? "conversation") }
}

extension Item {
    package var canSetFollowUp: Bool {
        source == .gmail && !sample && inInbox && posts.last != nil
            && posts.last?.mail?.teamReference == nil
            && !requests.contains { $0.open && ($0.outgoing || $0.ask.owner == mailAccount) }
    }

    /// Suggestions and corrections apply only to the current message. A fresh
    /// Gmail revision replaces them, while explicit requests survive a sync.
    package var conversationFollowUp: FollowUp.Section? {
        guard manualFollowUp != nil || followUpRevision == revision,
            ignoredSuggestion != revision, canSetFollowUp
        else { return nil }
        if let manualFollowUp { return manualFollowUp }
        guard reason != Triage.moved, reason != "Team reply" else { return nil }
        if posts.last?.mine == true { return bucket == .active ? .waiting : nil }
        return bucket == .needs ? .yourTurn : nil
    }

    package var awaitingMe: Bool { conversationFollowUp == .yourTurn }

    package var followUps: [FollowUp] {
        var entries = requests.compactMap { request -> FollowUp? in
            guard request.outgoing || request.ask.owner == mailAccount || request.status == .resolved else {
                return nil
            }
            let section: FollowUp.Section
            if !request.open {
                section = .history
            } else if request.outgoing {
                section = request.status == .review ? .yourTurn : .waiting
            } else {
                section = request.status == .waiting ? .yourTurn : .waiting
            }
            return FollowUp(
                itemID: id, section: section, request: request, title: request.ask.title,
                detail: request.outcome ?? request.response?.messageText ?? "",
                person: request.outgoing ? request.ask.owner : request.requester,
                date: request.event?.date ?? request.response?.date ?? date)
        }
        if let section = conversationFollowUp, let post = posts.last {
            let person =
                post.mine
                ? post.mail?.to.filter { $0 != mailAccount }.joined(separator: ", ")
                : post.mail?.from
            entries.append(
                FollowUp(
                    itemID: id, section: section, request: nil, title: title,
                    detail: String(post.readableText.prefix(320)).singleLine,
                    person: person?.fallback(sender) ?? sender, date: post.date))
        }
        return entries
    }

    package mutating func resolveSample(_ request: TrackedRequest, text: String) throws {
        guard sample, request.outgoing, !text.trimmed.isEmpty, let account = mailAccount,
            requests.contains(where: { $0.id == request.id && $0.open && $0.outgoing })
        else {
            throw Problem("Open a current sample request and enter the outcome.")
        }
        var record = RequestRecord()
        record.update = Update(ask: request.ask, action: .resolve)
        var event = Post("You", text.trimmed + "\n\n" + record.footer, mine: true)
        event.mail = Envelope(
            from: account, to: request.origin.to, cc: request.origin.cc, replyTo: [account],
            messageID: "<\(event.id)@daybreak.local>", references: [request.origin.messageID],
            attachments: [], record: record)
        posts.append(event)
        revision = event.id
    }
}
