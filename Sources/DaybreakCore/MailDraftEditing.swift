import Foundation

extension MailDraft {
    /// Updating a reply target preserves authored content and addresses.
    /// A request update must also keep its original parent.
    package mutating func useLatestReply(in item: Item) throws {
        let fresh = try MailDraft(reply: item, from: from, all: false)
        if record.update == nil {
            parent = fresh.parent
            references = fresh.references
        }
        revision = fresh.revision
        subject = fresh.subject
    }

    package mutating func addRequest(selectedText: String, recipients: [String]) {
        let owner =
            recipients.first(where: { candidate in !record.asks.contains { $0.owner == candidate } })
            ?? recipients.first ?? ""
        record.asks.append(Ask(owner: owner, title: selectedText.singleLine))
    }

    package mutating func addRequests(_ proposed: [Ask], from snapshot: RequestSuggestions, people: [Identity]) throws {
        guard snapshot.matches(self, people: people) else {
            throw Problem("The recipients or message changed. Review your draft and try again.")
        }
        for ask in proposed
        where !record.asks.contains(where: {
            $0.owner == ask.owner && $0.title == ask.title && $0.due == ask.due
        }) {
            record.asks.append(ask)
        }
    }
}
