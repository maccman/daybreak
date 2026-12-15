import Foundation

/// An addressed draft never silently follows a changed team list or a new message.
package struct ConversationRecipients: Codable, Sendable, Equatable {
    package let to: [String]
    package let cc: [String]
    package let bcc: [String]
    package let senderOnly: Bool
}

extension Item {
    package mutating func setRecipients(_ recipients: ConversationRecipients?, for mode: Audience) {
        var saved = draftRecipients ?? [:]
        saved[mode.key] = recipients
        draftRecipients = saved.isEmpty ? nil : saved
    }
}

extension Conversation {
    /// Use the newest incoming external message, even if we replied or discussed it
    /// since. Never skip over an ambiguous sender to address a different person.
    package var latestReply: Audience? {
        guard
            let origin = item.posts.reversed().lazy.filter({ !$0.mine && !internalPost($0) }).max(by: {
                $0.date < $1.date
            })
        else { return nil }
        let mode = Audience.customer(postID: origin.id)
        return customer(for: mode) == nil ? nil : mode
    }

    package var defaultAudience: Audience? {
        if !members.isEmpty, let last = posts.last, internalPost(last) { return .team }
        return latestReply ?? (members.isEmpty ? nil : .team)
    }

    package func recipients(for mode: Audience, senderOnly: Bool = false) -> ConversationRecipients? {
        switch mode {
        case .team:
            return ConversationRecipients(to: teamRecipients, cc: [], bcc: [], senderOnly: false)
        case .customer(let id):
            guard let sender = customer(for: mode),
                let mail = item.posts.first(where: { $0.id == id })?.mail,
                mail.replyTo == [sender], mail.uncertainAudience != true, MailDraft.validID(mail.messageID)
            else { return nil }
            if senderOnly {
                return ConversationRecipients(to: [sender], cc: [], bcc: [], senderOnly: true)
            }
            guard let copies = copies(for: mode) else { return nil }
            return ConversationRecipients(to: [sender], cc: copies.cc, bcc: copies.bcc, senderOnly: false)
        }
    }

    package func displayedRecipients(for mode: Audience) -> ConversationRecipients? {
        item.draftRecipients?[mode.key] ?? recipients(for: mode)
    }

    package func recipientsChanged(for mode: Audience) -> Bool {
        guard let saved = item.draftRecipients?[mode.key] else { return false }
        return saved != recipients(for: mode, senderOnly: saved.senderOnly)
    }
}

/// One selection per open conversation. Remember an explicitly targeted email
/// across visits to Team, without moving text between message IDs.
package struct ComposerSelection {
    private var choice: Audience?
    private var previousReply: Audience?

    package init() {}

    package func current(in conversation: Conversation) -> Audience? {
        choice ?? conversation.defaultAudience
    }

    package func reply(in conversation: Conversation) -> Audience? {
        previousReply ?? conversation.latestReply
    }

    package mutating func select(_ mode: Audience) {
        choice = mode
        if case .customer = mode { previousReply = mode }
    }
}

extension Inbox {
    /// A reply saved before Reply All shipped must never gain outside recipients on upgrade.
    package mutating func protectExistingReplyDrafts() {
        let pending = items.indices.filter {
            items[$0].hasConversationDraft && !items[$0].sample && items[$0].usesTimeline
        }
        guard !pending.isEmpty else { return }
        let members = team
        let index = ConversationIndex(items: items, team: members)
        let teammates = Set(members.map(\.email))
        for i in pending {
            let root = items[i]
            let c = Conversation(item: root, linked: index.discussions[root.id] ?? [], team: members)
            for post in root.posts {
                let mode = Audience.customer(postID: post.id)
                guard root.draftRecipients?[mode.key] == nil, !root.text(for: mode).isEmpty,
                    let list = c.recipients(for: mode)
                else { continue }
                let existing = Set(list.cc).isSubset(of: teammates) ? list : c.recipients(for: mode, senderOnly: true)
                items[i].setRecipients(existing, for: mode)
            }
            if root.draftRecipients?[Audience.team.key] == nil, !root.text(for: .team).isEmpty {
                items[i].setRecipients(c.recipients(for: .team), for: .team)
            }
        }
    }
}
