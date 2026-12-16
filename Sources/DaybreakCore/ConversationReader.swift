import Foundation

/// Capture both ends before opening marks the thread read. The divider and history
/// disclosure use the first unread message, while the reader opens on the latest.
package struct UnreadRange {
    package let thread: String
    package let first: String
    package let latest: String

    package init?(item: Item, posts: [Post]) {
        guard item.unread, posts.count > 1 else { return nil }
        let lastRead = item.lastReadPostID.flatMap { id in posts.firstIndex { $0.id == id } }
        let incoming = posts.dropFirst(lastRead.map { $0 + 1 } ?? 0).lazy.filter {
            !$0.mine && $0.mail?.hints?.unread != false
        }
        guard let earliest = incoming.first, let newest = incoming.last else { return nil }
        thread = item.id
        latest = newest.id
        if lastRead != nil || earliest.mail?.hints?.unread == true {
            first = earliest.id
        } else if let initial = item.initialUnreadPostID, incoming.contains(where: { $0.id == initial }) {
            // Older Gmail imports stored just the first unread ID.
            first = initial
        } else {
            first = latest
        }
    }
}

/// Pin the first visible message by ID for the lifetime of an open conversation.
/// New arrivals and syncs must never push a message the user was reading behind the disclosure.
package struct ReaderHistory {
    package static let threshold = 6
    private let first: String?

    package init(posts: [Post], unread: String?, showAll: Bool) {
        guard !showAll, posts.count >= Self.threshold else {
            first = nil
            return
        }
        let recent = posts.count - 3
        let boundary = unread.map { id in posts.firstIndex { $0.id == id } ?? 0 } ?? recent
        first = posts[min(recent, boundary)].id
    }

    package func earlier(in posts: [Post]) -> Int {
        guard let first else { return 0 }
        return posts.firstIndex { $0.id == first } ?? 0
    }
}

/// A reversible display hint. The original post, recipients and file references stay intact.
package struct RepeatedForward: Equatable {
    package let introduction: String
    package let repeatedParts: Set<String>

    init(introduction: String, forwarded: Envelope, original: Envelope) {
        self.introduction = introduction
        var remaining = original.attachments
        var matches = Set<String>()
        for part in forwarded.attachments {
            // Gmail gives every forwarded attachment a fresh ID. Match one-to-one,
            // without downloading files. Always show the full set on disclosure.
            guard
                let index = remaining.firstIndex(where: {
                    $0.name == part.name && $0.contentType == part.contentType && $0.size == part.size
                        && part.size > 0 && $0.bytes == part.bytes && $0.decoration == part.decoration
                })
            else { continue }
            remaining.remove(at: index)
            matches.insert(part.id)
        }
        repeatedParts = matches
    }
}

extension Conversation {
    /// Never collapse a forward when the source isn't visible, or across team and external mail.
    package func repeatedForward(at index: Int, startingAt start: Int) -> RepeatedForward? {
        let post = posts[index]
        guard index > start, let mail = post.mail, !internalPost(post), mail.record == nil,
            let forward = ForwardedEmail(post.messageText)
        else { return nil }
        for earlier in posts[start..<index].reversed() {
            guard let original = earlier.mail, original.from == forward.sender, !internalPost(earlier),
                forward.matches(earlier, threadTitle: item.title)
            else { continue }
            return RepeatedForward(introduction: forward.introduction, forwarded: mail, original: original)
        }
        return nil
    }

    package func audienceChanged(at index: Int) -> Bool {
        guard index > 0, let current = posts[index].mail, let prior = posts[index - 1].mail else { return false }
        return current.participants != prior.participants
            || internalPost(posts[index - 1]) != internalPost(posts[index])
    }
}

private struct ForwardedEmail {
    let introduction: String
    let sender: String
    let subject: String
    let body: String

    init?(_ raw: String) {
        guard raw.contains("Forwarded message") else { return nil }
        let lines = raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard
            let marker = lines.firstIndex(where: {
                $0.trimmingCharacters(in: .whitespaces) == "---------- Forwarded message ---------"
            }), let end = lines[(marker + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return nil }
        var headers: [String: String] = [:]
        for line in lines[(marker + 1)..<end] {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let key = line[..<colon].lowercased()
            guard ["from", "date", "to", "cc", "subject"].contains(key), headers[key] == nil else { return nil }
            headers[key] = String(line[line.index(after: colon)...]).trimmed
        }
        guard let from = headers["from"], let subject = headers["subject"], !subject.isEmpty else { return nil }
        let senders = Address.parse(from, strict: true)
        guard senders.count == 1 else { return nil }
        introduction = lines[..<marker].joined(separator: "\n").trimmed
        sender = senders[0]
        self.subject = Self.baseSubject(subject)
        body = Self.canonical(lines[(end + 1)...].joined(separator: "\n"))
    }

    func matches(_ original: Post, threadTitle: String) -> Bool {
        !body.isEmpty && Self.baseSubject(original.subject ?? threadTitle) == subject
            && Self.canonical(original.messageText) == body
    }

    private static func baseSubject(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: #"^(?:(?:re|fwd|fw):\s*)+"#, with: "", options: .regularExpression)
            .trimmed
    }

    private static func canonical(_ text: String) -> String {
        // Gmail inserts a Maps link next to an existing address. Ignore only that
        // annotation. Comparing the entire text keeps inline edits and postscripts visible.
        text.replacingOccurrences(
            of: #"\s*<https://www\.google\.com/maps/search/[^<>\s]*\?entry=gmail&source=g>"#,
            with: "", options: .regularExpression
        ).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
