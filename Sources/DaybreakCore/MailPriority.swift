import Foundation

extension Item {
    var hasAutomationHints: Bool {
        let hints = posts.last?.mail?.hints
        return hints?.automated == true || hints?.promoted == true || hints?.list == true || hasUnsubscribeLink
    }

    private var userPriority: Bool {
        saved || hasConversationDraft || !draft.isEmpty || reason == Triage.moved
            || reason == "Snooze ended" || hasGmailStar
    }

    fileprivate var keepInPriority: Bool {
        userPriority || reason == "Team reply" || reason.hasPrefix("Your rule for ")
            || reason == "Request for you" || reason == "Reply ready for review"
    }

    // Use the full model score for ordering. Explicit choices outrank
    // predictions. Only unscored mail falls back to delivery metadata.
    package func priorityRank(at now: Date) -> Double {
        if pinned == true { return 12 }
        guard source == .gmail, !sample else { return Double(priority * 2) }
        if priorityOverride == true || keepInPriority { return 11 }
        let freshness = 1 - min(1, max(0, now.timeIntervalSince(date) / (7 * 86400)))
        let exchange = posts.contains(where: \.mine)
        if let score = mailSignals?.priority {
            // Six points for relevance, up to two for urgency and one each
            // for an established exchange and recency.
            return 6 * score + Double(max(0, priority - 2)) + (exchange ? 1 : 0) + freshness
        }
        if bucket == .needs { return Double(priority * 2) + freshness }
        if exchange || mailSignals?.possibleAnswer == true { return 6 + freshness }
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
        let recentIncoming = posts.last?.mine == false && now.timeIntervalSince(date) <= 7 * 86400
        if initialGmailImport == true {
            // Use the same outstanding request as Follow-ups, including its revision
            // and dismissal checks. Relevance or a sender hint alone isn't enough.
            return userPriority || (recentIncoming && date <= now && followUpRevision == revision && awaitingMe)
        }
        if keepInPriority { return true }
        if let mail = posts.last?.mail, mail.authenticated == true,
            team.contains(mail.from), let account = mailAccount, mail.to.contains(account),
            now.timeIntervalSince(date) < 3 * 86400
        {
            return true
        }
        guard recentIncoming else { return false }
        if bucket == .needs { return true }
        if let signals = mailSignals, signals.priority != nil { return signals.worthSeeing }
        if let decision, decision.confidence >= 0.8, decision.actionProbability == nil {
            return decision.signals?.possibleAnswer == true || (decision.signals?.important ?? 0) >= 0.8
        }
        if posts.contains(where: \.mine) { return true }
        return !hasAutomationHints && mailRoute != .mixed && mailRoute != .bulk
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
        guard !learning.isEmpty, item.initialGmailImport != true, !item.keepInPriority, item.bucket == .seeing,
            now.timeIntervalSince(item.date) <= 7 * 86400, let mail = item.posts.last?.mail,
            !team.contains(mail.from)
        else { return original }
        let match = learning.match(item, at: now)
        guard match.score != 0, !item.hasMailWorkInProgress, item.requestRouting == nil else { return original }

        if match.score > 0 {
            let include = original.included || match.score >= 3
            guard include else { return original }
            return Assessment(
                included: true, adjustment: min(1.5, match.score * 0.5),
                reason: "You’ve prioritized similar mail from this sender")
        }

        // A sender preference can lower rank slightly. Only a repeated subject pattern
        // on a reviewed notice can remove it from Priority. Never demote conversations,
        // consequential mail, or a possible request or answer.
        let signals = item.mailSignals
        guard original.included, item.posts.count == 1, mail.references.isEmpty,
            mail.hints?.important != true, item.priority <= 2,
            item.decision?.actionable != true, item.decision?.category != .blocker,
            (signals?.important ?? 0) < 0.3, (signals?.request ?? 0) < 0.3, (signals?.response ?? 0) < 0.3
        else { return original }
        let recurring =
            match.pattern <= -3 && signals?.kind == item.mailKind
            && (signals?.kindConfidence ?? 0) >= 0.7 && [.update, .newsletter].contains(item.mailKind)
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
