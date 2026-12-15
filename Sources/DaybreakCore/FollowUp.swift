import Foundation

/// A local view over the existing mail record and optional triage result.
/// Suggestions are disposable, and never change the state of a request.
package struct FollowUp: Identifiable {
    package enum Section: String {
        case yourTurn = "Your turn"
        case waiting = "Waiting on others"
        case suggested = "Suggested by AI"
        case history = "History"
    }

    package let itemID: String
    package let section: Section
    package let request: TrackedRequest?
    package let title: String
    package let detail: String
    package let person: String
    package let date: Date
    package var id: String { itemID + ":" + (request?.id.uuidString ?? "suggestion") }
}

extension Item {
    package var followUps: [FollowUp] {
        let tracked = requests
        let entries = tracked.compactMap { request -> FollowUp? in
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
        guard tracked.isEmpty, bucket == .needs, posts.last?.mine == false,
            ignoredSuggestion != revision, let decision,
            [.urgent, .action].contains(decision.attention), decision.confidence >= 0.85,
            (decision.categoryConfidence >= 0.85 && [.decision, .review].contains(decision.category))
                || mailSignals?.possibleRequest == true
        else { return entries }
        return [
            FollowUp(
                itemID: id, section: .suggested, request: nil, title: title, detail: preview,
                person: sender, date: date)
        ]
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
