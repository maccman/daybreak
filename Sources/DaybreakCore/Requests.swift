import Foundation

/// An explicit obligation. Address snapshots survive edits to the local directory.
package struct Ask: Codable, Equatable, Identifiable, Sendable {
    package var id: UUID
    package var owner: String
    package var title: String
    package var due: String?
    package init(id: UUID = UUID(), owner: String, title: String, due: String? = nil) {
        self.id = id
        self.owner = owner
        self.title = title
        self.due = due
    }
    package static var day: DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }
    var valid: Bool {
        guard (try? Address.email(owner)) == owner, !title.trimmed.isEmpty, title.utf8.count <= 480,
            title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { return false }
        if let due {
            let format = Self.day
            guard let date = format.date(from: due), format.string(from: date) == due else { return false }
        }
        return true
    }
    var line: String { "\(owner) — \(title)" + (due.map { " · Due \($0)" } ?? "") }
}

package enum RequestAction: String, Codable, Sendable {
    case answer, followUp, resolve, cancel
    package var label: String {
        switch self {
        case .answer: "Answer"
        case .followUp: "Follow-up"
        case .resolve: "Resolved"
        case .cancel: "Cancelled"
        }
    }
}
package struct Update: Codable, Equatable, Sendable {
    package let ask: Ask
    package let action: RequestAction
}

/// A single, versioned, folded MIME header. It mirrors visible text. If a mail
/// client drops it, the plain message is still a complete, understandable email.
package struct RequestRecord: Codable, Equatable, Sendable {
    package var asks: [Ask] = []
    package var update: Update?
    package init() {}
    package var empty: Bool { asks.isEmpty && update == nil }
    package var footer: String {
        if let update { return "\(update.action.label) · \(update.ask.line)" }
        if asks.isEmpty { return "" }
        return (asks.count == 1 ? "Request" : "Requests") + "\n" + asks.map { "• " + $0.line }.joined(separator: "\n")
    }
    func header() throws -> String {
        let value = try JSONEncoder().encode(self).base64URL
        guard value.count <= 12_000 else { throw Problem("Shorten the request list.") }
        var chunks = [String]()
        var remainder = value[...]
        while !remainder.isEmpty {
            chunks.append(String(remainder.prefix(64)))
            remainder = remainder.dropFirst(64)
        }
        return "X-Daybreak-Requests-V1: " + chunks.joined(separator: "\r\n ")
    }
    static func read(_ value: String, body: String, recipients: [String]) -> Self? {
        guard !value.isEmpty, value.utf8.count <= 14_000,
            let data = Data(urlEncoded: value.filter { !$0.isWhitespace }),
            let record = try? JSONDecoder().decode(Self.self, from: data),
            !record.empty, record.asks.count <= 12,
            Set(record.asks.map(\.id)).count == record.asks.count,
            record.asks.allSatisfy({ $0.valid && recipients.contains($0.owner) }),
            record.update.map({ record.asks.isEmpty && $0.ask.valid }) ?? true,
            body.replacingOccurrences(of: "\r\n", with: "\n").trimmed.hasSuffix("\n\n" + record.footer)
        else { return nil }
        return record
    }
}

package struct TrackedRequest: Identifiable, Equatable, Sendable {
    package enum Status: String, Sendable {
        case waiting = "Awaiting response"
        case review = "Ready for review"
        case resolved = "Resolved"
        case cancelled = "Cancelled"
    }
    package let ask: Ask
    package let requester: String
    package let outgoing: Bool
    package let origin: Envelope
    package var privateOnly = false
    package var status: Status = .waiting
    package var response: Post?
    package var outcome: String?
    package var event: Post?
    package var candidates: [Post] = []
    package var id: UUID { ask.id }
    package var open: Bool { status == .waiting || status == .review }
}

extension Post {
    package var messageText: String {
        guard let record = mail?.record, !record.empty else { return text }
        let body = text.replacingOccurrences(of: "\r\n", with: "\n").trimmed
        guard body.hasSuffix("\n\n" + record.footer) else { return text }
        return String(body.dropLast(record.footer.count)).trimmed
    }
}

extension Item {
    /// The mailbox is the log. Rebuilding projections never changes personal state.
    package var requests: [TrackedRequest] {
        guard source == .gmail, privateAsks?.isEmpty == false || posts.contains(where: { $0.mail?.record != nil })
        else { return [] }
        var rows = [TrackedRequest]()
        for post in posts {
            guard let mail = post.mail, !mail.from.isEmpty else { continue }
            if mail.record == nil {
                for ask in privateAsks?[post.id] ?? [] {
                    rows.append(
                        TrackedRequest(
                            ask: ask, requester: mail.from, outgoing: post.mine, origin: mail, privateOnly: true))
                }
            }
            if let record = mail.record {
                for ask in record.asks where !rows.contains(where: { $0.id == ask.id }) && ask.owner != mail.from {
                    rows.append(TrackedRequest(ask: ask, requester: mail.from, outgoing: post.mine, origin: mail))
                }
                guard let change = record.update,
                    let i = rows.firstIndex(where: { $0.ask == change.ask && $0.open && !$0.privateOnly }),
                    mail.references.contains(rows[i].origin.messageID)
                else { continue }
                if change.action == .answer {
                    guard mail.from == rows[i].ask.owner else { continue }
                    rows[i].response = post
                    rows[i].status = .review
                    continue
                }
                // A forged From or display label must never close my outgoing request.
                guard rows[i].requester == mail.from, post.mine == rows[i].outgoing,
                    post.mine || mail.authenticated == true
                else { continue }
                rows[i].candidates = []
                rows[i].event = post
                if change.action == .followUp {
                    rows[i].status = .waiting
                    rows[i].response = nil
                } else {
                    rows[i].status = change.action == .resolve ? .resolved : .cancelled
                    rows[i].outcome = post.messageText
                }
                continue
            }
            let matches = rows.indices.filter { rows[$0].open && rows[$0].ask.owner == mail.from }
            guard !matches.isEmpty else { continue }
            for i in matches {
                if (matches.count == 1 && mail.references.contains(rows[i].origin.messageID))
                    || linkedResponses?[post.id] == rows[i].id
                {
                    rows[i].response = post
                    rows[i].status = .review
                } else if linkedResponses?[post.id] == nil {
                    rows[i].candidates.append(post)
                }
            }
        }
        return rows
    }
    package func localOwners(for post: Post) -> [String] {
        guard source == .gmail, !sample, let account = mailAccount, let mail = post.mail,
            !mail.from.isEmpty, mail.record == nil, post.mine == (mail.from == account)
        else { return [] }
        let targets = post.mine ? mail.to.filter { $0 != account } : [account]
        return targets.filter { target in !(privateAsks?[post.id] ?? []).contains { $0.owner == target } }
    }

    package mutating func track(_ ask: Ask, postID: String) throws {
        guard ask.valid, let post = posts.first(where: { $0.id == postID }),
            localOwners(for: post).contains(ask.owner)
        else {
            throw Problem("Choose a valid owner and give the request a short title.")
        }
        var tracked = privateAsks ?? [:]
        tracked[postID, default: []].append(ask)
        privateAsks = tracked
        if !post.mine && bucket != .later {
            bucket = .needs
            priority = 4
            reason = "Tracking on this Mac"
        }
    }

    package mutating func stopTracking(_ id: UUID) {
        privateAsks = privateAsks?.compactMapValues { values in
            let remaining = values.filter { $0.id != id }
            return remaining.isEmpty ? nil : remaining
        }
        linkedResponses = linkedResponses?.filter { $0.value != id }
        if reason == "Tracking on this Mac" && !directAsk { reason = Triage.moved }
    }

    enum RequestRouting { case assigned, review, following }
    var requestRouting: RequestRouting? {
        guard let account = mailAccount, !account.isEmpty, let last = posts.last else { return nil }
        let rows = requests
        if rows.contains(where: { !$0.outgoing && $0.ask.owner == account && $0.status == .waiting }) {
            return .assigned
        }
        guard !last.mine else { return nil }
        if rows.contains(where: { $0.outgoing && $0.response?.id == last.id }) { return .review }
        guard let mail = last.mail, let record = mail.record, mail.authenticated == true else { return nil }
        if !record.asks.isEmpty && !record.asks.contains(where: { $0.owner == account })
            && rows.contains(where: { $0.origin.messageID == mail.messageID })
        {
            return .following
        }
        if rows.contains(where: { !$0.open && $0.event?.id == last.id }) { return .following }
        return nil
    }
    package var directAsk: Bool { requestRouting == .assigned }
}

extension MailDraft {
    package var record: RequestRecord {
        get { requestRecord ?? RequestRecord() }
        set { requestRecord = newValue }
    }
    package var body: String { record.empty ? text : text.trimmed + "\n\n" + record.footer }
    package mutating func normalizeRequests(_ contacts: [Identity], targets: [String]) throws {
        if record.empty { return }
        guard record.asks.count <= 12, Set(record.asks.map(\.id)).count == record.asks.count else {
            throw Problem("Use up to 12 distinct requests.")
        }
        for i in record.asks.indices {
            var ask = record.asks[i]
            let owners = try Address.resolve(ask.owner, people: contacts)
            guard owners.count == 1, let owner = owners.first, targets.contains(owner), owner != from else {
                throw Problem("Assign each request to one person in To, other than yourself.")
            }
            ask.owner = owner
            ask.title = ask.title.trimmed
            guard ask.valid else {
                throw Problem("Give each request a short, single-line description and a valid due date.")
            }
            record.asks[i] = ask
        }
        if let update = record.update {
            guard thread != nil, record.asks.isEmpty, update.ask.valid else { throw Problem("Invalid request update.") }
        }
        _ = try record.header()
    }

    package init(action: RequestAction, request: TrackedRequest, item: Item, from: String) throws {
        try self.init(reply: item, from: from, all: false)
        guard request.open, !request.privateOnly,
            item.requests.contains(where: { $0.id == request.id && $0.open && !$0.privateOnly }),
            action == .answer ? request.ask.owner == from : request.outgoing && request.requester == from,
            Self.validID(request.origin.messageID)
        else { throw Problem("This account can’t update that request.") }
        text = ""
        cc = ""
        switch action {
        case .answer: to = request.requester
        case .followUp: to = request.ask.owner
        case .resolve, .cancel:
            to = request.origin.to.filter { $0 != from }.joined(separator: ", ")
            cc = request.origin.cc.filter { $0 != from }.joined(separator: ", ")
        }
        // Keep a private intervening reply's Message-ID out of the shared update.
        parent = request.origin.messageID
        references = request.origin.references.filter { Self.validID($0) && $0 != parent }
        references.append(request.origin.messageID)
        record.update = Update(ask: request.ask, action: action)
    }
}
