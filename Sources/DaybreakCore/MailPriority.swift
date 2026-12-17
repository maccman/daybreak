import Foundation

extension Item {
    var hasAutomationHints: Bool {
        let hints = posts.last?.mail?.hints
        return hints?.automated == true || hints?.promoted == true || hints?.list == true || hasUnsubscribeLink
    }

    private var userPriority: Bool {
        hasConversationDraft || !draft.isEmpty || reason == Triage.moved
            || reason == "Snooze ended" || hasGmailStar
    }

    fileprivate var keepInPriority: Bool {
        userPriority || reason == "Team reply" || reason.hasPrefix("Your rule for ")
            || reason == "Request for you" || reason == "Reply ready for review"
    }

    private var priorExchange: Bool { posts.contains(where: \.mine) }

    // Use the same evidence for imported and new messages. Sender history
    // stays on the Mac. A task assignment is not a relevance score.
    private func relevant(_ signals: MailSignals, score: Double) -> Bool {
        if (signals.kindConfidence ?? 0) >= 0.7,
            signals.kind == .newsletter || signals.kind == .promotion || signals.kind == .outreach
        {
            return false
        }
        // Apple uses a binary flag for all non-routine mail. Avoid flooding
        // Priority with generic correspondence during a historical import.
        if decision?.categorical == true && initialGmailImport == true {
            return signals.possibleRequest || signals.possibleAnswer
                || (priorExchange && !signals.isAutomatedNotice && score >= 0.5)
        }
        guard signals.isAutomatedNotice else {
            let familiar = priorExchange || knownCorrespondent == true
            return score >= (familiar ? 0.4 : 0.5) || signals.possibleAnswer
        }
        // Automated mail needs a concrete ask or a material consequence.
        // On-device providers don't estimate consequences separately.
        guard let important = signals.important else {
            return signals.worthSeeing
                && (decision?.categorical != true || signals.possibleRequest || signals.possibleAnswer)
        }
        return score >= 0.5
            && (signals.possibleRequest || (important >= 0.7 && (score >= 0.75 || signals.request >= 0.6)))
    }

    package func priorityRank(at now: Date) -> Double {
        if pinned == true { return 12 }
        guard source == .gmail, !sample else { return Double(priority * 2) }
        if priorityOverride == true || keepInPriority { return 11 }
        let freshness = 1 - min(1, max(0, now.timeIntervalSince(date) / (7 * 86400)))
        if let signals = mailSignals, let score = signals.priority {
            let personal = signals.isAutomatedNotice ? 0.0 : 1.0
            // A substantive reply gets more of the thread boost than a courtesy acknowledgment.
            let exchange = priorExchange ? max(signals.request, signals.response, signals.important ?? 0) : 0
            return 6 * score + (signals.important ?? 0) + personal + exchange + freshness
        }
        if priorExchange || mailSignals?.possibleAnswer == true { return 6 + freshness }
        if let signals = mailSignals {
            return 5 * (signals.important ?? 0) + signals.request + freshness
        }
        if hasAutomationHints { return 1 + freshness }
        return (mailRoute == .correspondence ? 4 : 3) + freshness
    }

    /// A view over the inbox, never a move. Explicit FYIs stay in All and Following.
    package func isPriority(at now: Date, team: Set<String> = []) -> Bool {
        guard inInbox else { return false }
        if pinned == true { return true }
        if isNotification, reportAttention == .fyi, bucket == .seeing { return keepInPriority }
        guard source == .gmail, !sample else { return true }
        if let priorityOverride { return priorityOverride }
        if userPriority { return true }
        if initialGmailImport != true {
            if keepInPriority { return true }
            if let mail = posts.last?.mail, mail.authenticated == true,
                team.contains(mail.from), let account = mailAccount, mail.to.contains(account),
                now.timeIntervalSince(date) < 3 * 86400
            {
                return true
            }
        }
        guard posts.last?.mine == false, initialGmailImport != true || date <= now,
            now.timeIntervalSince(date) <= 7 * 86400
        else { return false }
        if let signals = mailSignals {
            if let score = signals.priority { return relevant(signals, score: score) }
            // Older results and providers without a dedicated Priority question.
            if signals.possibleAnswer || (signals.important ?? 0) >= 0.8 { return true }
            if decision?.actionable == true && (decision?.confidence ?? 0) >= 0.8 { return true }
        }
        if priorExchange { return true }
        guard initialGmailImport != true else { return false }
        if let decision, decision.actionProbability == nil, decision.confidence >= 0.8 { return decision.actionable }
        return !hasAutomationHints && mailRoute != .mixed && mailRoute != .bulk
    }
}

extension MailSignals {
    var isAutomatedNotice: Bool {
        (automated ?? 0) >= 0.5 || (kind == .update && (kindConfidence ?? 0) >= 0.7)
    }
}

/// Preferences affect only the small Inbox view, never storage, trust or delivery.
package enum AgentVisibility: String, Codable, CaseIterable, Sendable {
    case decisions = "Decisions and alerts"
    case all = "All agent reports"
    case stream = "Stream only"
}

package struct InboxFocus: Equatable, Sendable {
    private let agents: AgentVisibility
    let team: Set<String>
    let learning: PriorityLearning

    package init(_ inbox: Inbox) {
        learning = PriorityLearning(inbox.priorityCorrections)
        agents = inbox.preferences.agentVisibility ?? .decisions
        team = inbox.preferences.includeRecentTeam == false ? [] : Set(inbox.team.map(\.email))
    }

    package func includes(_ item: Item, at now: Date) -> Bool {
        assess(item, at: now).included
    }

    package struct Assessment {
        package var included: Bool
        var adjustment: Double = 0
        package var reason: String?
    }

    package func assess(_ item: Item, at now: Date) -> Assessment {
        let original = Assessment(included: baseline(item, at: now))
        guard item.canCorrectPriority else { return original }
        if let choice = item.priorityOverride {
            return Assessment(
                included: choice, reason: choice ? "Marked as Priority by you" : "Removed from Priority by you")
        }
        guard !learning.isEmpty, !item.keepInPriority, item.posts.last?.mine == false,
            item.initialGmailImport != true || item.mailSignals != nil,
            item.initialGmailImport != true || item.date <= now, now.timeIntervalSince(item.date) <= 7 * 86400,
            let mail = item.posts.last?.mail,
            !team.contains(mail.from)
        else { return original }
        let match = learning.match(item, at: now)
        guard match.score != 0, !item.hasMailWorkInProgress, item.requestRouting == nil else { return original }

        if match.score > 0 {
            let include = original.included || match.score >= 3
            guard include else { return original }
            return Assessment(
                included: true, adjustment: min(1.5, match.score * 0.5, 10.5 - item.priorityRank(at: now)),
                reason: "You’ve prioritized similar mail from this sender")
        }

        let signals = item.mailSignals
        guard original.included, item.posts.count == 1, mail.references.isEmpty,
            mail.hints?.important != true, item.decision?.attention != .urgent
        else { return original }
        // Repeated corrections can move a noncritical automated request
        // down the list. Never remove a possible request on that basis.
        if match.pattern <= -3, item.priorityKind == .update, let consequence = signals?.important,
            consequence < 0.8, (signals?.request ?? 0) >= 0.6, (signals?.response ?? 0) < 0.3,
            item.decision?.category != .blocker
        {
            return Assessment(included: true, adjustment: -1.5, reason: "You’ve removed similar mail from Priority")
        }
        guard item.priority <= 2,
            item.decision?.actionable != true, item.decision?.category != .blocker,
            (signals?.important ?? 0) < 0.3, (signals?.request ?? 0) < 0.3, (signals?.response ?? 0) < 0.3
        else { return original }
        let recurring =
            match.pattern <= -3 && signals?.kind == item.priorityKind
            && (signals?.kindConfidence ?? 0) >= 0.7 && [.update, .newsletter].contains(item.priorityKind)
        return Assessment(
            included: !recurring, adjustment: max(match.pattern < 0 ? -1.5 : -0.3, match.score * 0.5),
            reason: "You’ve removed similar mail from Priority")
    }

    // Compare membership before the display limit, without counting manual choices as predictions.
    package func impact(in inbox: Inbox, index: ConversationIndex, at now: Date) -> (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        for item in inbox.items
        where item.canCorrectPriority && item.priorityOverride == nil
            && inbox.isVisible(item, index: index)
        {
            let result = assess(item, at: now)
            guard result.reason != nil, result.included != baseline(item, at: now) else { continue }
            if result.included { added += 1 } else { removed += 1 }
        }
        return (added, removed)
    }

    private func baseline(_ item: Item, at now: Date) -> Bool {
        guard item.inInbox else { return false }
        if item.pinned == true { return true }
        if item.isNotification {
            switch agents {
            case .all: return true
            case .stream: return false
            case .decisions: break
            }
        }
        return item.isPriority(at: now, team: team)
    }
}

/// Group related notices only after ranking. The newest notice represents
/// the group in the highest-ranked slot. Each conversation keeps its own ID.
package struct PriorityList {
    package private(set) var rows = [Item]()
    package private(set) var related = [String: [Item]]()

    private struct Key: Hashable {
        let account: String
        let sender: String
        let pattern: String

        init?(_ item: Item) {
            guard item.canCorrectPriority, item.priorityOverride == nil, !item.keepInPriority,
                !item.hasMailWorkInProgress, item.requestRouting == nil,
                item.mailSignals?.isAutomatedNotice == true,
                let account = item.mailAccount, let mail = item.posts.last?.mail, !mail.from.isEmpty,
                mail.authenticated == true, mail.hasPasscodeHeader != true,
                item.posts.allSatisfy({ !$0.mine && $0.mail?.from == mail.from && $0.mail?.teamReference == nil }),
                let pattern = item.subjectPattern
            else { return nil }
            self.account = account
            sender = mail.from.lowercased()
            self.pattern = pattern
        }
    }

    package init(_ ranked: [Item], groupNotices: Bool = true) {
        guard groupNotices else {
            rows = ranked
            return
        }
        var positions = [Key: Int]()
        var groups = [Int: [Item]]()
        for item in ranked {
            if let key = Key(item) {
                if let position = positions[key] {
                    groups[position, default: []].append(item)
                    continue
                }
                positions[key] = rows.count
            }
            rows.append(item)
        }
        for (position, others) in groups {
            let ordered = ([rows[position]] + others).sorted { $0.date > $1.date }
            rows[position] = ordered[0]
            related[ordered[0].id] = Array(ordered.dropFirst())
        }
    }

    package func visible(limit: Int, expanded: Set<String>) -> [Item] {
        let page = rows.prefix(limit)
        guard !expanded.isEmpty else { return limit >= rows.count ? rows : Array(page) }
        return page.flatMap { item in
            expanded.contains(item.id) ? [item] + (related[item.id] ?? []) : [item]
        }
    }
}
