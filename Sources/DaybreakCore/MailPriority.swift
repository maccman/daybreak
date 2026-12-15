import Foundation

extension Item {
    var hasAutomationHints: Bool {
        guard let hints = posts.last?.mail?.hints else { return false }
        return hints.automated || hints.promoted || hints.list
    }

    private var keepInPriority: Bool {
        saved || hasConversationDraft || !draft.isEmpty || reason == Triage.moved
            || reason == "Team reply" || reason == "Snooze ended" || reason.hasPrefix("Your rule for ")
            || reason == "Request for you" || reason == "Reply ready for review"
    }

    // In Priority, rank human exchanges above automated calls to action. Old
    // imports can lack Gmail category headers, so also check the sender and footer.
    package func priorityRank(at now: Date) -> Int {
        guard source == .gmail, !sample else { return priority * 2 }
        if keepInPriority { return 9 }
        let recent = now.timeIntervalSince(date) < 2 * 86400
        if MailRoute.intervention.matches(String(title.prefix(250))) { return recent ? 9 : 6 }
        if decision?.confidence ?? 0 >= 0.8, bucket == .needs { return 8 }
        if posts.contains(where: \.mine) || mailRoute == .correspondence { return 8 }
        let sender = posts.last?.mail?.from ?? correspondent
        let message = posts.last?.text ?? ""
        let lead = String(decoding: message.utf8.prefix(420), as: UTF8.self)
        let footer = String(decoding: message.utf8.suffix(1600), as: UTF8.self)
        let automated =
            hasAutomationHints || MailRoute.offer.matches(String(title.prefix(250)) + " " + lead)
            || MailRoute.robot.matches(sender)
            || footer.localizedCaseInsensitiveContains("unsubscribe")
        let bonus = recent ? 1 : 0
        if automated { return (mailRoute == .urgent ? 4 : 1) + bonus }
        if bucket == .needs { return (priority >= 4 ? 6 : 5) + bonus }
        return (posts.count > 1 ? 5 : 3) + bonus
    }

    /// A view over the inbox, never a move. Explicit FYIs stay in All and Following.
    package func isPriority(at now: Date) -> Bool {
        guard inInbox else { return false }
        if isNotification, reportAttention == .fyi, bucket == .seeing { return keepInPriority }
        guard source == .gmail, !sample else { return true }
        if keepInPriority { return true }
        guard posts.last?.mine == false else { return false }
        guard now.timeIntervalSince(date) <= 7 * 86400 else { return false }
        if let decision, decision.confidence >= 0.8 {
            if decision.attention == .action || decision.attention == .urgent
                || decision.signals?.possibleAnswer == true
            {
                return true
            }
            // A negative on-device score must not remove mail from the local Priority view.
            if decision.actionProbability == nil { return false }
        }
        if mailSignals != nil && bucket == .needs { return true }
        if mailRoute == .mixed { return false }
        if bucket == .needs && (priority >= 4 || mailRoute == .request) { return true }
        if mailRoute == .correspondence || posts.last?.mail?.hints?.important == true { return true }
        if mailRoute == .important { return true }
        return !hasAutomationHints
    }
}
