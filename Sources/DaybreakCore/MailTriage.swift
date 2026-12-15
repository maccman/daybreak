import Foundation

/// Header values and contact lists stay on the Mac.
struct MailHints: Codable, Equatable, Sendable {
    let promoted: Bool
    let list: Bool
    let automated: Bool
    let important: Bool
}

/// Snapshot of the local decision for this revision. Only unresolved mail can
/// go to a provider. A question alone is a useful fallback, not proof of a task.
enum MailRoute: String, Codable, Sendable {
    case urgent, request, important, correspondence, bulk, question, uncertain, mixed

    var unresolved: Bool { self == .uncertain || self == .question || self == .mixed }

    func apply(to item: inout Item) {
        item.mailRoute = self
        switch self {
        case .urgent: (item.bucket, item.priority, item.reason) = (.needs, 4, "Time-sensitive request")
        case .request, .question: (item.bucket, item.priority, item.reason) = (.needs, 3, "Asks you")
        case .important: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Important notice")
        case .correspondence: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Personal correspondence")
        case .bulk: (item.bucket, item.priority, item.reason) = (.hidden, 1, Triage.automated)
        case .mixed: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Possibly automated")
        case .uncertain: (item.bucket, item.priority, item.reason) = (.seeing, 2, "No direct request detected")
        }
    }

    static func classify(_ item: Item, protected: Bool) -> Self {
        guard let post = item.posts.last else { return .uncertain }
        let hints = post.mail?.hints
        let subject = String(item.title.prefix(512))
        let body = String(decoding: post.readableText.utf8.prefix(24_000), as: UTF8.self)
        let text = cleaned(subject + "\n" + body).singleLine
        let headline = String(text.prefix(900))
        let direct = ask.matches(text)
        let question = text.contains("?")
        let deadline = timing.matches(headline)
        let problem = intervention.matches(text)
        if problem { return .urgent }
        let important = notice.matches(headline)

        // An unsubscribe link alone also appears on real invitations and support replies.
        let machine = hints?.automated == true || robot.matches(post.mail?.from ?? item.correspondent)
        let list = hints?.list == true || footer.matches(text)
        let platform = campaign.matches(body)
        // Some mailing services thread standalone issues with synthetic References.
        // Keep reply headers protective unless both a list and its delivery platform
        // are evident. Actual conversation history and prior contacts still win.
        let reply =
            subject.lowercased().hasPrefix("re:")
            || (post.mail?.references.isEmpty == false && !(platform && list))
        let keep = protected || item.hasMailActivity || hints?.important == true || reply
        let promotion = hints?.promoted == true || offer.matches(text)
        let digest = bulletin.matches(subject) || bulletin.matches(String(body.prefix(120)))
        let bulk = (list && (machine || platform || promotion)) || (promotion && (machine || platform))
        // A campaign can ask the reader to "please confirm" or manufacture urgency.
        // Keep concrete obligations and actual correspondence out of the model path.
        if !keep, !important, direct || deadline, machine || list || platform || promotion,
            !obligation.matches(headline)
        {
            return .mixed
        }
        if direct { return deadline ? .urgent : .request }
        if important { return .important }
        if !keep {
            if bulk || (machine && receipt.matches(subject)) || (digest && !question) { return .bulk }
            if list || machine || promotion || platform { return .mixed }
        }
        if deadline { return .urgent }
        if keep && question { return .request }
        if hints?.important == true { return .important }
        if keep { return .correspondence }
        return question ? .question : .uncertain
    }

    static func cleaned(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return links.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
    }

    private static let links = pattern(#"(?i)\b(?:https?://|www\.)[^\s<>]+"#)
    private static let ask = pattern(
        #"\b(?:(?:can|could|would|will) you (?:please |kindly )?(?:send|share|help|let|review|approve|confirm|check|provide|sign|join|take|update|advise|reply|respond|tell|explain|look|make)|please (?:send|review|approve|sign|reply|respond|pay|provide|confirm|advise|verify)|let me know|review requested|approval (?:needed|required)|requires your attention|invitation to|invited you to)\b"#
    )
    private static let obligation = pattern(
        #"\b(?:approve|approval|review|sign|pay|verify|invoice|contract|signature|deadline|payment|by (?:today|tomorrow|noon|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b"#
    )
    private static let timing = pattern(
        #"\b(?:urgent|asap|blocked|deadline|by today|review requested|(?:before|by) (?:noon|tomorrow|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|end of day|eod|\d{1,2}(?::\d{2})? ?(?:am|pm)))\b"#
    )
    static let intervention = pattern(
        #"\b(?:action (?:required|needed)|payment (?:due|failed|declined|overdue)|past due|overdue|unauthorized|suspicious (?:activity|login)|account (?:locked|suspended)|(?:build|deployment|delivery|transfer|charge|transaction|renewal) failed|failed (?:payment|delivery|deployment)|fraud alert|deadline to (?:pay|respond|sign))\b"#
    )
    private static let notice = pattern(
        #"\b(?:verification|security|password|sign.in|one.time (?:code|passcode)|fraud|declined|failed|failure|delayed|cancell?ed|rescheduled|suspended|intervention|rejected|refund|confirm your (?:email|identity)|unusual|incident|invitation|invoice due|service interruption|breach|outage|billing (?:issue|problem)|chargeback|support (?:request|ticket)|assigned to you|mentioned you|new (?:message|reply) from|access (?:will end|expires))\b"#
    )
    static let robot = pattern(
        #"^(?:no[-_.]?reply|do[-_.]?not[-_.]?reply|notifications?|updates?|news(?:letters?)?|marketing|alerts?|receipts?|mailers?|digest|bounce|automated)(?:[+._-][^@]*)?@|@(?:[^@]+\.)?substack\.com$"#
    )
    private static let footer = pattern(
        #"\b(?:unsubscribe|manage (?:your )?(?:email |notification )?preferences|opt out|view (?:this (?:email )?)?in (?:a |your )?browser|receiving this (?:email|message)|stop receiving|view this post on the web)\b"#
    )
    private static let campaign = pattern(
        #"https?://(?:[\w.-]+\.)?(?:substack\.com/redirect|beehiiv\.com/|klaviyo\.com/|mailchi\.mp/|list-manage\.com/|km[a-z]+-lists\.com/)"#
    )
    private static let offer = pattern(
        #"\b(?:newsletter|shop (?:now|the)|limited.time offer|discount code|holiday (?:sale|gift)|sponsored by|gift guide|sale ends|order now|free shipping|view this post on the web|don.t miss out)\b|\b(?:save \d+%|\d+% off)"#
    )
    private static let bulletin = pattern(#"^(?:your )?(?:daily|weekly|monthly) digest[.!]?$"#)
    private static let receipt = pattern(
        #"\b(?:package (?:has been )?delivered|your order (?:has been |is )?(?:confirmed|delivered)|shipment delivered|your receipt|delivery confirmation|build passed|successfully deployed)\b"#
    )

    private static func pattern(_ text: String) -> NSRegularExpression {
        // All patterns are fixed at compile time. Compile once per process.
        try! NSRegularExpression(pattern: text, options: .caseInsensitive)
    }
}

extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

extension Item {
    /// A teammate can bring an automatically filtered conversation back.
    /// Manual hides, saved rules and snoozes remain in force.
    package mutating func receiveTeamReply() {
        unread = true
        guard bucket != .later else { return }
        if bucket == .hidden {
            let hiddenByModel = decision?.canHide == true && mailRoute?.unresolved == true && reason != Triage.moved
            guard reason == Triage.automated || hiddenByModel else { return }
        }
        bucket = .needs
        priority = max(priority, 3)
        reason = "Team reply"
        mailRoute = .correspondence
    }

    var hasMailActivity: Bool {
        if saved || !draft.isEmpty || hasConversationDraft || !notes.isEmpty || lastReadPostID != nil
            || privateAsks?.isEmpty == false || teamTo?.isEmpty == false || linkedResponses?.isEmpty == false
            || document != nil
        {
            return true
        }
        guard let post = posts.last, let mail = post.mail else { return posts.contains(where: \.mine) }
        return posts.count > 1 || mail.attachments.contains(where: { $0.decoration != true })
            || mail.record != nil || mail.teamReference != nil
    }
}

/// Build once per Gmail batch, including outbound messages in the same batch.
package struct MailProtection {
    private var senders: Set<String>
    private var conversations: Set<String>

    package init(_ db: Inbox, incoming: [Item] = [], contacts: Set<String>) {
        senders = Set(contacts.map { $0.lowercased() })
        senders.formUnion(db.people.map { $0.email.lowercased() })
        for batch in [db.items, incoming] {
            for item in batch where item.source == .gmail && !item.sample {
                for post in item.posts where post.mine {
                    guard let mail = post.mail else { continue }
                    senders.formUnion(mail.to.map { $0.lowercased() })
                    senders.formUnion(mail.cc.map { $0.lowercased() })
                }
            }
        }
        senders.remove("")
        conversations = Set(
            db.drafts.compactMap { draft in
                draft.intent?.root ?? draft.thread.map { "gmail:" + $0 }
            })
        if !db.team.isEmpty {
            let index = ConversationIndex(items: db.items, team: db.team)
            conversations.formUnion(index.discussions.keys)
        }
    }

    func contains(_ item: Item) -> Bool {
        conversations.contains(item.id) || senders.contains(item.correspondent.lowercased())
            || senders.contains(item.posts.last?.mail?.from.lowercased() ?? "")
    }
}

extension Inbox {
    package struct MailCleanup: Sendable {
        let before: Item
        let route: MailRoute
    }

    /// Revisit untouched legacy results and conflicting automated requests locally.
    /// Never enqueue a provider request or modify Gmail during migration.
    @concurrent package func mailCleanup(contacts: Set<String> = []) async -> [MailCleanup] {
        let reasons: Set<String> = [
            "Time-sensitive request", "Asks you", "No direct request detected", Triage.automated,
        ]
        let protection = MailProtection(self, contacts: contacts)
        var changes = [MailCleanup]()
        for item in items {
            if Task.isCancelled { return [] }
            let revisit =
                item.mailRoute == .urgent || item.mailRoute == .request || item.mailRoute == .uncertain
                || item.mailRoute == .question
            guard item.source == .gmail, !item.sample, item.historyOnly != true,
                item.mailRoute == nil || (revisit && (item.hasAutomationHints || item.posts.last?.mail?.hints == nil)),
                item.bucket == .needs || item.bucket == .seeing
                    || (item.bucket == .hidden && item.reason == Triage.automated),
                reasons.contains(item.reason), item.decision == nil, item.mailSignals == nil,
                item.posts.last?.mine == false, !item.hasMailActivity, item.requestRouting == nil,
                !rules.contains(where: { $0.matches(item) })
            else { continue }
            let route = MailRoute.classify(item, protected: protection.contains(item))
            if revisit && route != .mixed { continue }
            // Keep older automatic hides unless there is new positive evidence of
            // a request or risk. Old imports did not store Gmail's list headers.
            let restore = route == .urgent || route == .request || route == .important
            changes.append(MailCleanup(before: item, route: item.bucket == .hidden && !restore ? .bulk : route))
        }
        return changes
    }

    package mutating func applyMailCleanup(_ changes: [MailCleanup], contacts: Set<String> = []) {
        let positions = itemPositions
        let protection = MailProtection(self, contacts: contacts)
        for change in changes {
            let before = change.before
            guard let i = positions[before.id], items[i] == before,
                !rules.contains(where: { $0.matches(before) }),
                (change.route != .bulk && change.route != .mixed) || before.bucket == .hidden
                    || !protection.contains(before)
            else { continue }
            change.route.apply(to: &items[i])
        }
    }
}

extension Inbox {
    /// A separate, explicit opt-in covers only the eligible revisions shown in the preview.
    /// Never fetch older mail, revisit a completed decision or include another account.
    private var canTriageExistingMail: Bool {
        accounts.contains(.gmail) && mailbox?.email.isEmpty == false
            && preferences.pausedSources?.contains(.gmail) != true
            && preferences.triage != .local && preferences.triageSources?.contains(.gmail) == true
    }

    private func existingMailCandidate(_ item: Item, protectedBy protection: MailProtection) -> DecisionInput? {
        guard item.source == .gmail, item.mailAccount == mailbox?.email, item.mailRoute?.unresolved == true,
            item.decision == nil, item.mailSignals == nil, !protection.contains(item)
        else { return nil }
        return candidate(item)
    }

    @concurrent package func existingMail(contacts: Set<String>) async -> [DecisionInput] {
        guard canTriageExistingMail else { return [] }
        let protection = MailProtection(self, contacts: contacts)
        var results: [(Date, DecisionInput)] = []
        for item in items {
            if Task.isCancelled { return [] }
            if let input = existingMailCandidate(item, protectedBy: protection) {
                results.append((item.date, input))
            }
        }
        return results.sorted { $0.0 > $1.0 }.map(\.1)
    }

    package func canStillTriage(_ input: DecisionInput, protectedBy protection: MailProtection) -> Bool {
        guard canTriageExistingMail, let item = items.first(where: { $0.id == input.id }) else { return false }
        return existingMailCandidate(item, protectedBy: protection) == input
    }
}
