import Foundation

/// The reader and the inbox share a result only for the same filtered message text.
/// Never retain the full item (including attachments or local drafts) in the queue.
package struct SummaryInput: Equatable, Sendable {
    package let id: String
    package let source: Source
    private let account: String
    private let latest: String
    package let text: String
    package let automatic: Bool

    private struct Excerpt: Encodable {
        let sender: String
        let text: String
    }

    private struct Payload: Encodable {
        let earlierContext: [Excerpt]
        let latestMessage: Excerpt
    }

    package init?(_ conversation: Conversation) {
        let item = conversation.item
        // Older Gmail imports without audience metadata can't safely distinguish team mail.
        if item.source == .gmail {
            guard item.usesTimeline, !item.posts.contains(where: { $0.mail?.teamReference != nil }) else { return nil }
        }
        var remaining = 6000
        var excerpts = [Excerpt]()
        var newest: String?
        var longMessage = false
        // Use the same newest-first order as the inbox, including posts with identical timestamps.
        for post in item.posts.reversed() {
            if item.source == .gmail && (post.mail == nil || conversation.internalPost(post)) { continue }
            let body = post.readableText.trimmed
            guard !body.isEmpty else { continue }
            if newest == nil {
                newest = post.id
                longMessage = !body.dropFirst(60).isEmpty
            }
            let sender = post.mine ? "Me" : post.author.contains("@") ? "Sender" : String(post.author.prefix(60))
            let text = String(decoding: body.utf8.prefix(min(1400, remaining)), as: UTF8.self)
            excerpts.append(Excerpt(sender: sender, text: text))
            remaining -= text.utf8.count
            if remaining < 100 || excerpts.count == 10 { break }
        }
        guard let newest, let latestMessage = excerpts.first else { return nil }
        // Give even a one-word reply its own field so the model doesn't have to infer the target from order.
        let payload = Payload(earlierContext: excerpts.dropFirst().reversed(), latestMessage: latestMessage)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        id = item.id
        source = item.source
        account = conversation.account
        latest = newest
        text = String(decoding: data, as: UTF8.self)
        // A short standalone message is already a better preview than a paraphrase.
        automatic = excerpts.count > 1 || longMessage
    }

    /// Leave a newer team update, sent reply or attachment-only message visible in the list.
    package func canPreview(_ last: Post?) -> Bool {
        automatic && last?.id == latest && last?.mine == false
    }
}
