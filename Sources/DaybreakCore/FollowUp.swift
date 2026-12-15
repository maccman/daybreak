import Foundation

/// Explicitly tracked requests have their own owners and lifecycle.
package struct TrackedEntry: Identifiable {
    package enum Section: String {
        case yourTurn = "Your turn"
        case waiting = "Waiting on others"
        case history = "History"
    }

    package let itemID: String
    package let section: Section
    package let request: TrackedRequest
    package let title: String
    package let detail: String
    package let person: String
    package let date: Date
    package var id: String { itemID + ":" + request.id.uuidString }
}

extension Item {
    /// One row per incoming email thread. A reply or newer revision invalidates
    /// the prediction, while simply reading the message leaves it outstanding.
    package var awaitingMe: Bool {
        source == .gmail && !sample && inInbox && bucket == .needs && posts.last?.mine == false
            && followUpRevision == revision && ignoredSuggestion != revision
            && reason != Triage.moved && reason != "Team reply"
    }

    package var trackedEntries: [TrackedEntry] {
        requests.compactMap { request -> TrackedEntry? in
            guard request.outgoing || request.ask.owner == mailAccount || request.status == .resolved else {
                return nil
            }
            let section: TrackedEntry.Section
            if !request.open {
                section = .history
            } else if request.outgoing {
                section = request.status == .review ? .yourTurn : .waiting
            } else {
                section = request.status == .waiting ? .yourTurn : .waiting
            }
            return TrackedEntry(
                itemID: id, section: section, request: request, title: request.ask.title,
                detail: request.outcome ?? request.response?.messageText ?? "",
                person: request.outgoing ? request.ask.owner : request.requester,
                date: request.event?.date ?? request.response?.date ?? date)
        }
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
