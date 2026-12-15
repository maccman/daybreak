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

    // Give real exchanges and requests precedence over standalone notifications.
    package func priorityRank(at now: Date) -> Int {
        guard source == .gmail, !sample else { return priority * 2 }
        if keepInPriority { return 10 }
        let recent = now.timeIntervalSince(date) < 2 * 86400
        let exchange = posts.contains(where: \.mine)
        let automated =
            !exchange
            && (hasAutomationHints
                || (mailSignals?.priority == nil
                    && MailRoute.offer.matches(
                        String(title.prefix(250)) + " "
                            + String(decoding: (posts.last?.text ?? "").utf8.prefix(420), as: UTF8.self))))
        let bonus = recent ? 1 : 0
        if bucket == .needs {
            if !automated { return (exchange || priority == 4 ? 8 : 7) + bonus }
            return (priority == 4 ? 6 : 4) + bonus
        }
        if exchange || mailSignals?.possibleAnswer == true { return 6 + bonus }
        if (mailSignals?.priority ?? 0) >= 0.8 { return 5 + bonus }
        if automated { return 1 + bonus }
        return (mailRoute == .correspondence ? 4 : 3) + bonus
    }

    /// A view over the inbox, never a move. Explicit FYIs stay in All and Following.
    package func isPriority(at now: Date) -> Bool {
        guard inInbox else { return false }
        if isNotification, reportAttention == .fyi, bucket == .seeing { return keepInPriority }
        guard source == .gmail, !sample else { return true }
        if keepInPriority { return true }
        guard posts.last?.mine == false, now.timeIntervalSince(date) <= 7 * 86400 else { return false }
        if bucket == .needs { return true }
        if let score = mailSignals?.priority {
            let automated = hasAutomationHints && !posts.contains(where: \.mine)
            return score >= (automated ? 0.85 : 0.5) || (!automated && mailSignals?.possibleAnswer == true)
        }
        if let decision, decision.confidence >= 0.8, decision.actionProbability == nil {
            return decision.signals?.possibleAnswer == true
        }
        if mailRoute == .mixed || mailRoute == .bulk { return false }
        if posts.contains(where: \.mine) || mailRoute == .correspondence { return true }
        if mailRoute == .important { return true }
        return !hasAutomationHints
    }
}
