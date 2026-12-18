import Foundation

extension Item {
    /// The Gmail importer stores the latest sent message's To addresses as the sender. Resolve
    /// the label at display time so saved threads follow edits to People.
    package func conversationName(contact: (String) -> String?) -> String {
        guard case .gmail = destination, let last = posts.last, let mail = last.mail,
            mail.uncertainAudience != true
        else { return sender }
        if !last.mine {
            guard mail.authenticated == true, sender.lowercased() == mail.from else { return sender }
            return contact(mail.from) ?? sender
        }
        guard !mail.to.isEmpty, sender == mail.to.joined(separator: ", ") else { return sender }
        return mail.to.map { email in
            contact(email) ?? mail.recipientNames?[email] ?? authenticatedName(for: email) ?? email
        }.joined(separator: ", ")
    }

    /// Only the address's own authenticated From name can label a reply.
    package func authenticatedName(for email: String) -> String? {
        for post in posts.reversed() {
            if !post.mine, let mail = post.mail, mail.from == email, mail.authenticated == true,
                mail.uncertainAudience != true,
                let name = Address.contactName(post.author, for: email)
            {
                return name
            }
        }
        return nil
    }
}

/// A snapshot for one From account. Rebuild on mailbox sync, not on every keystroke.
package struct RecipientHistory: Sendable {
    package let connection: Connection?
    let account: String?
    let ranked: [String]
    let received: [String]
    package let names: [String: String]

    package init() {
        connection = nil
        account = nil
        ranked = []
        received = []
        names = [:]
    }

    private struct Activity {
        var score = 0.0
        var latest = Date.distantPast

        mutating func record(_ date: Date, weight: Double) {
            score += weight
            latest = max(latest, date)
        }
    }

    init(mailbox: Mailbox, items: [Item], now: Date) {
        connection = mailbox.id
        account = mailbox.email
        var activity: [String: Activity] = [:]
        var lastReceived: [String: Date] = [:]
        var sentNames: [String: (Date, String)] = [:]
        var authors: [String: (Date, String)] = [:]
        for item in items where item.source == .gmail && !item.sample && item.mailAccount == mailbox.email {
            if Task.isCancelled { break }
            for post in item.posts {
                guard let mail = post.mail, mail.uncertainAudience != true else { continue }
                if !post.mine {
                    // Only the authenticated From address is evidence of a sender.
                    // Keep incoming traffic out of the frequency score for sent mail.
                    guard mail.authenticated == true, mail.from != mailbox.email else { continue }
                    lastReceived[mail.from] = max(lastReceived[mail.from] ?? .distantPast, post.date)
                    if post.date > authors[mail.from]?.0 ?? .distantPast,
                        let name = Address.contactName(post.author, for: mail.from)
                    {
                        authors[mail.from] = (post.date, name)
                    }
                    continue
                }
                // Each send counts once per address. Its weight halves every 30 days.
                let age = max(0, now.timeIntervalSince(post.date))
                let weight = exp2(-age / (30 * 86400))
                for email in Set(mail.to + mail.cc) where email != mailbox.email && email != mail.from {
                    activity[email, default: Activity()].record(post.date, weight: weight)
                    if let name = mail.recipientNames?[email], post.date > sentNames[email]?.0 ?? .distantPast {
                        sentNames[email] = (post.date, name)
                    }
                }
            }
        }
        ranked = activity.filter { (try? Address.email($0.key)) == $0.key }.sorted {
            if $0.value.score != $1.value.score { return $0.value.score > $1.value.score }
            if $0.value.latest != $1.value.latest { return $0.value.latest > $1.value.latest }
            return $0.key < $1.key
        }.map(\.key)
        received = lastReceived.filter { activity[$0.key] == nil && (try? Address.email($0.key)) == $0.key }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map(\.key)
        var labels: [String: String] = [:]
        for email in ranked { labels[email] = sentNames[email]?.1 ?? authors[email]?.1 }
        for email in received { labels[email] = authors[email]?.1 }
        names = labels
    }
}

extension Inbox {
    @concurrent package func recipientHistory(for mailbox: Mailbox, now: Date = .now) async -> RecipientHistory {
        guard self.mailbox(for: mailbox.id)?.email == mailbox.email else { return RecipientHistory() }
        return RecipientHistory(mailbox: mailbox, items: items, now: now)
    }
}
