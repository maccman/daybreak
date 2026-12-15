import Foundation

package enum Source: String, Codable, Sendable, CaseIterable, Identifiable {
    case gmail = "Gmail"
    case slack = "Slack"
    case github = "GitHub"
    case linear = "Linear"
    case claude = "Claude"
    case codex = "Codex"
    case local = "Local"

    package var id: String { rawValue }
    package var agent: Bool { self == .claude || self == .codex || self == .local }
    package static var services: [Self] { allCases.filter { !$0.agent } }
    package static let agents: [Self] = [.claude, .codex]
}

package enum Bucket: String, Codable, CaseIterable, Sendable {
    case needs = "Needs you"
    case active = "In progress"
    case closed = "Closed"
    case seeing = "Worth seeing"
    case hidden = "Hidden"
    case later = "Later"
    package var label: String { self == .seeing ? "Following" : (self == .closed ? "Archive" : rawValue) }
}

package struct Post: Identifiable, Codable, Sendable, Equatable {
    package var id: String
    package var author: String
    package var text: String
    package var date: Date
    package var mine: Bool
    package var subject: String?
    package var mail: Envelope?
    package init(
        _ author: String, _ text: String, at date: Date = .now, mine: Bool = false, id: String = UUID().uuidString
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.date = date
        self.mine = mine
    }
}

/// Destination metadata is supplied by the connector, never parsed from a model response.
package enum Destination: Codable, Equatable, Sendable {
    case gmail(thread: String, to: String, messageID: String, subject: String)
    case slack(channel: String, timestamp: String)
    case github(repo: String, number: Int)
    case linear(issue: String)
    case sample, agent
}

package struct Item: Identifiable, Codable, Sendable, Equatable {
    package var id: String
    package var source: Source
    package var sender: String
    package var title: String
    package var context: String
    package var posts: [Post]
    package var destination: Destination
    package var link: URL?
    package var revision: String
    package var bucket: Bucket = .needs
    package var reason: String = ""
    package var priority: Int = 3
    package var reportStatus: RunStatus?
    package var changesOnly: Bool?
    package var decision: InboxDecision?
    package var ignoredSuggestion: String?
    package var mailAccount: String?
    package var mailSignals: MailSignals?
    package var privateAsks: [String: [Ask]]?
    package var conversationDrafts: [String: String]?
    package var teamTo: [String]?
    package var linkedResponses: [String: UUID]?
    package var unread = true
    package var lastReadPostID: String?
    package var initialUnreadPostID: String?

    package func firstUnread(in timeline: [Post]) -> String? {
        guard unread, timeline.count > 1 else { return nil }
        if let lastReadPostID, let last = timeline.firstIndex(where: { $0.id == lastReadPostID }) {
            return timeline.dropFirst(last + 1).first(where: { !$0.mine })?.id
        }
        return initialUnreadPostID ?? timeline.last(where: { !$0.mine })?.id
    }
    package var wake: Date?
    package var draft: String = ""
    package var draftedBy: String?
    package var document: String?
    package var notes: [Post] = []
    package var saved = false
    package var inInbox: Bool { [.needs, .active, .seeing].contains(bucket) }
    package var isNotification: Bool { id.hasPrefix("report:") || id.hasPrefix("notification:") }
    package var sample: Bool { destination == .sample }
    package var searchText: String {
        let names =
            [sender, source.rawValue, title, context, draft, document ?? "", decision?.category.rawValue ?? ""]
            + posts.compactMap { $0.mail?.from }
        let drafts = (conversationDrafts ?? [:]).values.sorted()
        let tracked = privateAsks?.values.flatMap { $0.map(\.line) }.sorted() ?? []
        return (names + drafts + tracked + posts.flatMap { [$0.subject ?? "", $0.text] } + notes.map(\.text)).joined(
            separator: " ")
    }
    package var preview: String {
        (posts.last?.text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    package var date: Date { posts.last?.date ?? .distantPast }
    package var avatarEmail: String? {
        guard let last = posts.last, let mail = last.mail else { return nil }
        if last.mine { return mail.to.count == 1 ? mail.to.first : nil }
        return mail.from.isEmpty ? nil : mail.from
    }
    package var correspondent: String {
        if case .gmail(_, let email, _, _) = destination { return email }
        return sender
    }
    package var destinationName: String {
        switch destination {
        case .gmail(_, let email, _, _): return email
        case .slack: return context
        case .github(let repo, let number): return "\(repo) #\(number)"
        case .linear: return context
        case .agent, .sample: return sender
        }
    }
    package func canSend(reviewed: Item) -> Bool {
        !source.agent && !draft.trimmed.isEmpty && id == reviewed.id && source == reviewed.source
            && revision == reviewed.revision && destination == reviewed.destination && draft == reviewed.draft
    }
    package var markdown: String {
        var lines = [
            "# \(title)",
            [source.rawValue, context, link?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }.joined(
                separator: " · "),
        ]
        for post in posts {
            if let subject = post.subject, posts.count > 1 { lines.append("## \(subject)") }
            lines.append("**\(post.author)** · \(post.date.formatted())\n\n\(post.text)")
        }
        if !draft.isEmpty { lines.append("## Draft\n\n\(draft)") }
        return lines.joined(separator: "\n\n")
    }

    package init(
        id: String, source: Source, sender: String, title: String, context: String = "",
        posts: [Post], destination: Destination, link: URL? = nil, revision: String = ""
    ) {
        self.id = id
        self.source = source
        self.sender = sender
        self.title = title
        self.context = context
        self.posts = posts
        self.destination = destination
        self.link = link
        self.revision = revision
    }
}

package struct Rule: Codable, Sendable, Identifiable, Equatable {
    package var id: UUID = UUID()
    package var source: Source
    package var sender: String
    package var phrase: String
    package var bucket: Bucket
    package init(_ source: Source, sender: String = "", phrase: String = "", bucket: Bucket) {
        self.source = source
        self.sender = sender
        self.phrase = phrase
        self.bucket = bucket
    }
    package func matches(_ item: Item) -> Bool {
        source == item.source && (!phrase.isEmpty || !sender.isEmpty)
            && (sender.isEmpty || item.correspondent.caseInsensitiveCompare(sender) == .orderedSame)
            && (phrase.isEmpty || (item.title + " " + item.preview).localizedCaseInsensitiveContains(phrase))
    }
    package var subject: String { phrase.isEmpty ? sender : "“\(phrase)”" }
}

package enum Triage {
    package static let moved = "Moved by you"
    static let automated = "Looks like an automated update"
    package static func sort(_ item: inout Item, rules: [Rule]) {
        let routing = item.requestRouting
        if routing == .assigned {
            item.bucket = .needs
            item.reason = "Request for you"
            item.priority = 4
            return
        }
        let text = (item.title + " " + item.preview).lowercased()
        if let rule = rules.last(where: { $0.matches(item) }) {
            item.bucket = rule.bucket
            item.reason = "Your rule for \(rule.subject)"
            item.priority = rule.bucket == .needs ? 4 : 1
        } else if routing == .following {
            item.bucket = .seeing
            item.priority = 2
            item.reason = "Following a team request"
        } else if routing == .review {
            item.bucket = .needs
            item.priority = 3
            item.reason = "Reply ready for review"
        } else if item.posts.last?.mine == true {
            item.bucket = .active
            item.priority = 2
            item.reason = "You replied last"
        } else if ["urgent", "asap", "by today", "blocked", "deadline", "today?", "before ", "review requested"]
            .contains(where: text.contains)
        {
            item.bucket = .needs
            item.priority = 4
            item.reason = "Time-sensitive request"
        } else if [
            "receipt for", "unsubscribe", "newsletter", "weekly digest", "build passed", "successfully deployed",
        ].contains(where: text.contains) {
            item.bucket = .hidden
            item.priority = 1
            item.reason = automated
        } else if text.contains("?") || text.contains("please ") || item.source.agent || item.source == .linear
            || item.source == .slack || item.priority == 4
        {
            item.bucket = .needs
            item.priority = max(3, item.priority)
            item.reason =
                item.source == .linear ? "Assigned to you" : (item.source.agent ? "Waiting for you" : "Asks you")
        } else {
            item.bucket = .seeing
            item.reason = "No direct request detected"
            item.priority = 2
        }
    }
}

package struct Preferences: Codable, Sendable {
    package var agent: Source = .claude
    package var paths: [String: String] = [:]
    package var useMacPhotos: Bool?
    package var automaticBackups: Bool?
    package var pausedSources: Set<Source>?
    package var voice = ""
    package var autoDraft = false
    package var learnVoice = false
    package var refreshMinutes = 10
    package var showSample = true
    package var slackSearch = "to:me"
    package var appearance = "System"
    // Optional for inboxes written before 0.4. Local represents all notification producers.
    package var decisionSources: Set<Source>?
    private var decisionEngine: TriageEngine?
    private var cliSources: Set<Source>?

    // Keep CLI consent out of the legacy field. Older builds interpret it as API consent.
    package var triageSources: Set<Source>? {
        get { triage.agent == nil ? decisionSources : cliSources }
        set {
            if triage.agent != nil { cliSources = newValue } else { decisionSources = newValue }
        }
    }

    package var triage: TriageEngine {
        // The only engine available to older inboxes with enabled sources was Decisions.
        decisionEngine ?? (decisionSources?.isEmpty == false ? .api : .local)
    }

    package mutating func selectTriage(_ engine: TriageEngine) {
        guard engine != triage else { return }
        decisionEngine = engine
        cliSources = nil
        decisionSources = nil
    }

    package mutating func setPath(_ path: String, for source: Source) {
        let value = path.trimmed.isEmpty ? nil : path
        guard value != paths[source.rawValue] else { return }
        if triage.agent == source { cliSources = nil }
        paths[source.rawValue] = value
    }
}

package struct InboxFilters: Equatable, Sendable {
    package var source: Source?
    package var category: InboxCategory?
    package var unreadOnly = false
    package var reportsOnly = false

    package init(source: Source? = nil) {
        self.source = source
    }

    func matches(_ item: Item) -> Bool {
        (!unreadOnly || item.unread) && (!reportsOnly || item.isNotification)
            && (source == nil || source == item.source)
            && (category == nil || category == item.decision?.category)
    }
}

package struct Inbox: Codable, Sendable {
    package var items: [Item] = []
    package var rules: [Rule] = []
    package var preferences = Preferences()
    package var accounts: [Source] = []
    package var synced: [String: Date] = [:]
    package var mailbox: Mailbox?
    package var teammates: Set<String>?
    package var directory: [Identity]?
    package var outbox: [MailDraft]?
    package var people: [Identity] { directory ?? [] }
    package var drafts: [MailDraft] { outbox ?? [] }
    package func replyDraft(for item: Item) -> MailDraft? {
        guard case .gmail(let thread, _, _, _) = item.destination else { return nil }
        return drafts.first { $0.thread == thread && $0.record.update == nil && $0.intent == nil }
    }
    package mutating func keep(_ draft: MailDraft) {
        // Once the full editor owns the reply, keep only one editable copy.
        // An explicit request update is independent of a regular reply.
        if let thread = draft.thread, draft.record.update == nil, draft.intent == nil,
            let index = items.firstIndex(where: { $0.id == "gmail:" + thread }),
            items[index].revision == draft.revision, !draft.isEmpty
        {
            items[index].draft = ""
            items[index].draftedBy = nil
        }
        var pending = drafts.filter { $0.id != draft.id }
        if !draft.isEmpty { pending.insert(draft, at: 0) }
        outbox = pending
    }
    package init() {}

    /// Local triage survives polling. Only a new provider revision can reopen an item.
    @discardableResult
    package mutating func merge(_ incoming: [Item]) -> [String] {
        var changed: [String] = []
        guard !incoming.isEmpty else { return [] }
        var positions = [String: Int]()
        for i in items.indices { positions[items[i].id] = i }
        for var item in incoming {
            let previous = positions[item.id]
            if let previous {
                item.linkedResponses = items[previous].linkedResponses
                item.privateAsks = items[previous].privateAsks
                item.conversationDrafts = items[previous].conversationDrafts
                item.teamTo = items[previous].teamTo
            }
            Triage.sort(&item, rules: rules)
            if let i = previous {
                let old = items[i]
                if item.source == .gmail, old.revision == item.revision, old.posts.last?.mail == nil,
                    item.posts.last?.mail != nil
                {
                    // Backfill the complete thread without undoing the user's local state.
                    items[i].posts = item.posts
                    items[i].destination = item.destination
                    items[i].mailAccount = item.mailAccount
                    continue
                }
                guard old.revision != item.revision,
                    item.date >= old.date || (old.posts.last?.mine == true && old.posts.last?.mail == nil)
                else {
                    continue
                }
                item.lastReadPostID = old.lastReadPostID
                item.document = old.document
                item.draft = old.draft
                item.draftedBy = old.draftedBy
                item.notes = old.notes
                item.saved = old.saved
                if let last = old.posts.last, last.mine, item.posts.last?.mail == nil,
                    item.posts.last?.text == last.text
                {
                    item.posts[item.posts.count - 1].mine = true
                    item.posts[item.posts.count - 1].author = "You"
                    item.bucket = old.bucket
                    item.unread = false
                    item.reason = old.reason
                }
                if old.bucket == .later {
                    item.bucket = .later
                    item.wake = old.wake
                }
                items[i] = item
            } else {
                positions[item.id] = items.count
                items.append(item)
            }
            changed.append(item.id)
        }
        return changed
    }

    package mutating func wakeDue(_ now: Date) {
        for i in items.indices where items[i].bucket == .later && (items[i].wake ?? .distantFuture) <= now {
            items[i].wake = nil
            items[i].bucket = .needs
            items[i].reason = "Snooze ended"
            items[i].unread = true
        }
    }

    package mutating func remove(_ source: Source) {
        if source == .gmail {
            mailbox = nil
            outbox = nil
        }
        accounts.removeAll { $0 == source }
        items.removeAll { $0.source == source && !$0.sample }
        rules.removeAll { $0.source == source }
        synced.removeValue(forKey: source.rawValue)
    }

    package func filtered(
        bucket: Bucket? = nil, filters: InboxFilters = .init(), search: String = "", newest: Bool = false
    )
        -> [Item]
    {
        let words = search.split(whereSeparator: \.isWhitespace)
        return items.filter { item in
            guard preferences.showSample || !item.sample, bucket == nil || bucket == item.bucket,
                filters.matches(item)
            else { return false }
            if words.isEmpty { return true }
            let text = item.searchText
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }.sorted {
            if !newest && $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.date > $1.date
        }
    }
}
