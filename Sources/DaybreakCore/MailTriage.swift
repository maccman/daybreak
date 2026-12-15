import Foundation

/// Header values and contact lists stay on the Mac.
struct MailHints: Codable, Equatable, Sendable {
    let promoted: Bool
    let list: Bool
    let automated: Bool
    let important: Bool
    var starred: Bool?
    var unsubscribe: Bool?
}

/// Snapshot of the local fallback for this revision. Only unresolved mail
/// can go to a cloud provider. On-device review also covers local predictions.
enum MailRoute: String, Codable, Sendable {
    case urgent, request, important, correspondence, bulk, question, uncertain, mixed

    var unresolved: Bool { self == .uncertain || self == .question || self == .mixed }

    func apply(to item: inout Item, keepVisible: Bool = false) {
        item.mailRoute = self
        switch self {
        case .urgent: (item.bucket, item.priority, item.reason) = (.needs, 4, "Time-sensitive request")
        case .request, .question: (item.bucket, item.priority, item.reason) = (.needs, 3, "Asks you")
        case .important: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Important notice")
        case .correspondence: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Personal correspondence")
        case .bulk:
            (item.bucket, item.priority, item.reason) =
                keepVisible ? (.seeing, 1, "Routine update") : (.hidden, 1, Triage.automated)
        case .mixed: (item.bucket, item.priority, item.reason) = (.seeing, 2, "Possibly automated")
        case .uncertain: (item.bucket, item.priority, item.reason) = (.seeing, 2, "No direct request detected")
        }
    }

    // A fast fallback while the model runs, or when no provider is enabled.
    // A Gmail importance prediction protects visibility, never implies a request.
    static func classify(_ item: Item, protected: Bool) -> Self {
        guard let post = item.posts.last else { return .uncertain }
        let hints = post.mail?.hints
        let subject = cleaned(String(item.title.prefix(512))).singleLine
        let body = String(decoding: post.readableText.utf8.prefix(24_000), as: UTF8.self)
        let text = cleaned(body).singleLine
        let lead = String(text.prefix(600))
        let sender = post.mail?.from ?? item.correspondent
        let machine = hints?.automated == true || robot.matches(sender)
        let list = hints?.list == true || footer.matches(text) || item.hasUnsubscribeLink
        let platform = campaign.matches(body)
        let promotion = hints?.promoted == true || offer.matches(subject) || offer.matches(lead)
        let bulk = list && (machine || platform || promotion) || promotion && (machine || platform)
        let automated = machine || list || promotion || platform
        let personal = item.posts.contains(where: \.mine) || (protected && !bulk && !machine && !promotion)
        let keep = protected || item.protectMailFromHiding

        if intervention.matches(subject) || failedPayment.matches(lead) { return .urgent }
        if accessCode.matches(subject) || accessCode.matches(String(text.prefix(1600))) { return .important }
        if automated && !personal {
            // Only treat an explicit obligation in the subject as a local task.
            // Ignore sales prompts, questions and deadlines in the body.
            if obligation.matches(subject) {
                return timing.matches(subject) ? .urgent : .request
            }
            if notice.matches(subject) { return .important }
            if !keep && (ask.matches(lead) || ask.matches(subject) || timing.matches(subject)) { return .mixed }
            if bulk || keep || (machine && receipt.matches(subject)) { return .bulk }
            return .mixed
        }

        if bulletin.matches(subject) || bulletin.matches(String(body.prefix(120))) { return .bulk }
        let headline = subject + " " + lead
        let deadline = timing.matches(headline)
        if ask.matches(headline) { return deadline ? .urgent : .request }
        let question = headline.contains("?") || text.hasSuffix("?")
        if question && deadline { return .urgent }
        if question { return keep ? .request : .question }
        if notice.matches(subject) { return .important }
        return keep ? .correspondence : .uncertain
    }

    static func cleaned(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return links.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
    }

    private static let links = pattern(#"(?i)\b(?:https?://|www\.)[^\s<>]+"#)
    // Minimal fallback for mail that arrives before a model is available.
    private static let ask = pattern(
        #"\b(?:(?:can|could|would) you|please (?:send|reply|confirm|review|approve|sign)|let me know|review requested)\b"#
    )
    private static let obligation = pattern(
        #"\b(?:approval (?:needed|required)|review requested|(?:please|can you|could you) (?:approve|review|sign|pay))\b"#
    )
    private static let timing = pattern(
        #"\b(?:urgent|asap|deadline|review requested|(?:before|by) (?:noon|today|tomorrow|tonight|\w+day|eod))\b"#)
    private static let intervention = pattern(
        #"\b(?:action (?:required|needed)|payment (?:due|failed|declined)|overdue|(?:deployment|delivery|transfer) failed|failed (?:payment|delivery)|fraud alert|account (?:was )?(?:locked|suspended))\b"#
    )
    // Require a direct statement. Advice like “if your payment failed” is common in bulk mail.
    private static let failedPayment = pattern(
        #"(?:^|[.!?,:] )(?:(?:your|the) (?:last |recent )?)?payment (?:failed|has failed|was declined|declined)\b(?!\?)"#
    )
    static let accessCode = pattern(
        #"\b(?:one[\p{Pd} ]time (?:pass[\p{Pd} ]?code|code|password)|(?:verification|login|sign[\p{Pd} ]?in) code|passcode)\b"#
    )
    private static let notice = pattern(
        #"\b(?:security alert|password reset|outage|flight .{0,40}cancell?ed|assigned to you|mentioned you)\b"#
    )
    private static let robot = pattern(
        #"^(?:no[-_.]?reply|do[-_.]?not[-_.]?reply|notifications?|newsletters?|alerts?|receipts?)@"#)
    static let unsubscribe = pattern(#"\bunsubscribe\b|https?://[^\s<>"]{0,1024}(?:unsubscribe|opt[-_]?out)"#)
    fileprivate static let footer = pattern(
        #"\b(?:unsubscribe|manage (?:your )?(?:email |notification )?preferences|opt out|view (?:this (?:email )?)?in (?:a |your )?browser|receiving this (?:email|message)|stop receiving|view this post on the web)\b"#
    )
    fileprivate static let campaign = pattern(
        #"https?://(?:[\w.-]+\.)?(?:substack\.com/redirect|beehiiv\.com/|klaviyo\.com/|mailchi\.mp/|list-manage\.com/|km[a-z]+-lists\.com/)"#
    )
    static let offer = pattern(#"\b(?:newsletter|shop now|sale ends|\d+% off|view this post on the web)\b"#)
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

    // Legacy imports discarded HTML and some headers. Inspect the plain-text
    // footer as well, without retaining or following personalized links.
    var hasUnsubscribeLink: Bool {
        guard let post = posts.last else { return false }
        if let stored = post.mail?.hints?.unsubscribe { return stored }
        return MailRoute.unsubscribe.matches(String(decoding: post.text.utf8.suffix(4000), as: UTF8.self))
    }

    // Protecting a thread from Hidden is independent of whether it warrants attention.
    var protectMailFromHiding: Bool {
        if hasMailActivity || posts.last?.mail?.hints?.important == true || title.lowercased().hasPrefix("re:") {
            return true
        }
        guard let post = posts.last, post.mail?.references.isEmpty == false else { return false }
        let body = String(decoding: post.text.utf8.prefix(24_000), as: UTF8.self)
        return !(MailRoute.campaign.matches(body) && (post.mail?.hints?.list == true || MailRoute.footer.matches(body)))
    }

    var hasMailActivity: Bool {
        if hasLocalMailWork { return true }
        guard let post = posts.last, let mail = post.mail else { return posts.contains(where: \.mine) }
        return posts.count > 1 || mail.attachments.contains(where: { $0.decoration != true })
            || mail.record != nil || mail.teamReference != nil
    }

    var hasLocalMailWork: Bool {
        lastReadPostID != nil || hasMailEdits
    }

    var hasMailEdits: Bool {
        saved || !draft.isEmpty || hasConversationDraft || !notes.isEmpty
            || privateAsks?.isEmpty == false || teamTo?.isEmpty == false || linkedResponses?.isEmpty == false
            || document != nil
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
            conversations.formUnion(index.parent.keys)
        }
    }

    func hasConversation(_ item: Item) -> Bool { conversations.contains(item.id) }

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

    /// Refresh the fallback for untouched imports. Leave actual conversations,
    /// user decisions and completed provider results alone.
    @concurrent package func mailCleanup(contacts: Set<String> = []) async -> [MailCleanup] {
        let reasons: Set<String> = [
            "Time-sensitive request", "Asks you", "No direct request detected", Triage.automated,
            "Important notice", "Personal correspondence",
        ]
        let protection = MailProtection(self, contacts: contacts)
        var changes = [MailCleanup]()
        for item in items {
            if Task.isCancelled { return [] }
            guard item.source == .gmail, !item.sample, item.historyOnly != true,
                item.bucket == .needs || item.bucket == .seeing
                    || (item.bucket == .hidden && item.reason == Triage.automated && item.mailRoute == nil),
                reasons.contains(item.reason), item.decision == nil, item.mailSignals == nil,
                item.mailRoute == nil || item.hasAutomationHints || item.posts.last?.mail?.hints == nil,
                item.posts.last?.mine == false, !item.hasLocalMailWork, item.requestRouting == nil,
                !item.posts.contains(where: \.mine), !protection.hasConversation(item),
                !rules.contains(where: { $0.matches(item) })
            else { continue }
            let route = MailRoute.classify(item, protected: protection.contains(item))
            guard item.mailRoute != route else { continue }
            if item.mailRoute != nil && route != .mixed && route != .bulk { continue }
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
                !protection.hasConversation(before),
                change.route != .mixed || !protection.contains(before)
            else { continue }
            let keep =
                before.inInbox
                && (before.mailRoute != nil || before.protectMailFromHiding || protection.contains(before))
            change.route.apply(to: &items[i], keepVisible: keep)
        }
    }
}

extension Inbox {
    /// No remote fetch. Cloud and CLI submissions still require the reviewed snapshot.
    private var canTriageExistingMail: Bool {
        accounts.contains(.gmail) && mailbox?.email.isEmpty == false
            && preferences.pausedSources?.contains(.gmail) != true
            && preferences.triage != .local && preferences.triageSources?.contains(.gmail) == true
    }

    private func existingMailCandidate(_ item: Item, protectedBy protection: MailProtection) -> DecisionInput? {
        guard item.source == .gmail, item.mailAccount == mailbox?.email,
            !protection.hasConversation(item)
        else { return nil }
        if preferences.triage == .onDevice {
            // Upgrade older action predictions once. Cloud decisions that left
            // the inbox alone are never submitted again by this pass.
            guard item.mailSignals?.priority == nil,
                (item.decision == nil && item.mailSignals == nil) || item.bucket == .needs
            else { return nil }
        } else {
            guard item.decision == nil, item.mailSignals == nil,
                item.mailRoute?.unresolved == true, !protection.contains(item)
            else { return nil }
        }
        return candidate(item)
    }

    @concurrent package func existingMail(contacts: Set<String>, automaticSince: Date? = nil) async -> [DecisionInput] {
        guard canTriageExistingMail, automaticSince == nil || preferences.triage == .onDevice else { return [] }
        let protection = MailProtection(self, contacts: contacts)
        var results: [(tier: Int, date: Date, input: DecisionInput)] = []
        for item in items {
            if Task.isCancelled { return [] }
            if let automaticSince, item.date < automaticSince { continue }
            if let input = existingMailCandidate(item, protectedBy: protection) {
                // Start the automatic pass with likely conversations. A manual
                // review keeps the newest-first order shown in its preview.
                var tier = 0
                if automaticSince != nil {
                    let personal = !item.hasAutomationHints || item.posts.contains(where: \.mine)
                    if personal { tier = 2 } else if item.bucket == .needs || item.mailRoute == .important { tier = 1 }
                }
                results.append((tier, item.date, input))
            }
        }
        return results.sorted { ($0.tier, $0.date) > ($1.tier, $1.date) }.map(\.input)
    }

    package func canStillTriage(_ input: DecisionInput, protectedBy protection: MailProtection) -> Bool {
        guard canTriageExistingMail, let item = items.first(where: { $0.id == input.id }) else { return false }
        return existingMailCandidate(item, protectedBy: protection) == input
    }
}
