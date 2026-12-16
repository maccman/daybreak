import Foundation

extension Item {
    var hasAutomationHints: Bool {
        let hints = posts.last?.mail?.hints
        return hints?.automated == true || hints?.promoted == true || hints?.list == true || hasUnsubscribeLink
    }

    private var keepInPriority: Bool {
        saved || hasConversationDraft || !draft.isEmpty || reason == Triage.moved
            || reason == "Team reply" || reason == "Snooze ended" || reason.hasPrefix("Your rule for ")
            || reason == "Request for you" || reason == "Reply ready for review"
            || posts.last?.mail?.hints?.starred == true
    }

    // Use the full model score for ordering. Explicit choices outrank
    // predictions. Only unscored mail falls back to delivery metadata.
    package func priorityRank(at now: Date) -> Double {
        guard source == .gmail, !sample else { return Double(priority * 2) }
        if keepInPriority { return 11 }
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
    package func isPriority(at now: Date) -> Bool {
        guard inInbox else { return false }
        if isNotification, reportAttention == .fyi, bucket == .seeing { return keepInPriority }
        guard source == .gmail, !sample else { return true }
        if keepInPriority { return true }
        guard posts.last?.mine == false, now.timeIntervalSince(date) <= 7 * 86400 else { return false }
        if bucket == .needs { return true }
        if let signals = mailSignals, signals.priority != nil { return signals.worthSeeing }
        if let decision, decision.confidence >= 0.8, decision.actionProbability == nil {
            return decision.signals?.possibleAnswer == true || (decision.signals?.important ?? 0) >= 0.8
        }
        if posts.contains(where: \.mine) { return true }
        return !hasAutomationHints && mailRoute != .mixed && mailRoute != .bulk
    }
}
