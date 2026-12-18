import Foundation

/// The inbox index decides which conversations qualify. Only literal matches
/// get text highlighting. Related results target a whole message.
package struct SearchPhrase: Equatable, Sendable {
    package let text: String
    private let words: [Substring]

    package init?(_ query: String) {
        text = query.singleLine
        words = text.split(separator: " ")
        if words.isEmpty { return nil }
    }

    /// Match across line wraps, keeping indices in the original display string.
    package func range(in body: String, from start: String.Index) -> Range<String.Index>? {
        let bounds = start..<body.endIndex
        if words.count == 1 {
            return body.range(of: text, options: .caseInsensitive, range: bounds)
        }
        var cursor = start
        while let head = body.range(of: words[0], options: .caseInsensitive, range: cursor..<body.endIndex) {
            var end = head.upperBound
            var complete = true
            for word in words.dropFirst() {
                guard end < body.endIndex, body[end].isWhitespace else {
                    complete = false
                    break
                }
                repeat { body.formIndex(after: &end) } while end < body.endIndex && body[end].isWhitespace
                guard
                    let next = body.range(of: word, options: [.anchored, .caseInsensitive], range: end..<body.endIndex)
                else {
                    complete = false
                    break
                }
                end = next.upperBound
            }
            if complete { return head.lowerBound..<end }
            cursor = body.index(after: head.lowerBound)
        }
        return nil
    }

    package func excerpt(in body: String) -> String? {
        guard let hit = range(in: body, from: body.startIndex) else { return nil }
        let before = body[..<hit.lowerBound]
        let after = body[hit.upperBound...]
        var left = before.suffix(22)
        if left.startIndex != body.startIndex, let space = left.firstIndex(where: \.isWhitespace) {
            left = left[space...]
        }
        let right = after.prefix(42)
        let prefix = left.startIndex == body.startIndex ? "" : "… "
        let suffix = right.endIndex == body.endIndex ? "" : "…"
        return prefix + String(body[left.startIndex..<right.endIndex]).singleLine + suffix
    }
}

package struct MessageMatch: Identifiable, Sendable {
    package enum ID: Hashable, Sendable {
        case post(String)
        case note(String)
    }

    package enum Audience: Sendable {
        case team, privateNote, customer, email, message
    }

    package let id: ID
    package let post: Post
    package let audience: Audience
    package let author: String
    package let agent: Bool
    package let excerpt: String
}

extension Conversation {
    package func matches(_ phrase: SearchPhrase, related: RelatedMessage? = nil) -> [MessageMatch] {
        var results: [MessageMatch] = []
        // Use the same ordering and authenticated audience checks as the reader.
        let timeline = item.usesTimeline
        let hasDiscussion = timeline && posts.contains(where: internalPost)
        for entry in readerEntries() {
            let post = entry.post
            if entry.kind == .note {
                guard related == nil, let excerpt = phrase.excerpt(in: post.text) else { continue }
                results.append(
                    MessageMatch(
                        id: entry.id, post: post, audience: .privateNote,
                        author: post.author, agent: true, excerpt: excerpt))
                continue
            }
            let excerpt: String
            if let related {
                // Opening a result marks it read. Validate the actual message again
                // while a new search snapshot is being prepared.
                guard post == related.post else { continue }
                excerpt = related.excerpt
            } else if let found = phrase.excerpt(in: post.messageText) {
                excerpt = found
            } else if let file = post.mail?.visibleAttachments.first(where: { phrase.excerpt(in: $0.name) != nil }) {
                excerpt = file.name
            } else {
                continue
            }
            let team = timeline && internalPost(post)
            let person = team ? contact(post) : nil
            let audience: MessageMatch.Audience
            if team {
                audience = .team
            } else if hasDiscussion && !post.mine {
                audience = .customer
            } else {
                audience = item.source == .gmail ? .email : .message
            }
            results.append(
                MessageMatch(
                    id: entry.id, post: post, audience: audience,
                    author: post.mine ? "You" : person?.name ?? post.author,
                    agent: person?.kind == .agent || (item.source.agent && !post.mine), excerpt: excerpt))
        }
        return results
    }
}
