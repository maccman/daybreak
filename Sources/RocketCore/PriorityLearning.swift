import Foundation

/// Only explicit corrections are examples. A pin, read, archive or completed task says nothing
/// about whether the message deserved attention when it arrived.
package struct PriorityCorrection: Codable, Equatable, Sendable {
    let account: String
    let thread: String
    let revision: String
    let date: Date
    package let priority: Bool
    let baseline: Bool
    let personalized: Bool
    let repeated: Bool
    let sender: String?
    let kind: MailKind
    let pattern: String?
    var emphasized = false

    package var canEmphasize: Bool { sender != nil && !emphasized }

    func weight(at now: Date) -> Double {
        let days = now.timeIntervalSince(date) / 86400
        let strength = emphasized ? 2.0 : 1.0
        return (priority ? strength : -strength) * (days < 30 ? 1 : days < 60 ? 0.5 : days < 90 ? 0.25 : 0)
    }
}

extension Item {
    package var canCorrectPriority: Bool {
        source == .gmail && !sample && inInbox && pinned != true && mailAccount != nil && posts.last != nil
    }

    fileprivate var learningSender: String? {
        guard let last = posts.last, !last.mine, let mail = last.mail, mail.teamReference == nil,
            mail.hasPasscodeHeader != true, !mail.from.isEmpty, mail.from != mailAccount
        else { return nil }
        return mail.from.lowercased()
    }

    // A reviewed alert keeps the same feedback history when its task state changes.
    var priorityKind: MailKind {
        if mailSignals?.isAutomatedNotice == true, mailSignals?.kind == .update { return .update }
        return mailKind
    }

    // Match recurring notices across order/build numbers. Keep the differing words in
    // "build failed" and "build passed". Never add raw subjects or bodies to history.
    fileprivate var subjectPattern: String? {
        let subject = posts.last?.subject ?? title
        guard subject != "(No subject)", subject.contains(where: \.isLetter) else { return nil }
        let normalized = subject.lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.contains("@") ? "@" : String($0) }.joined(separator: " ")
            .replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
        return Data(normalized.utf8).sha256Hex
    }
}

struct PriorityLearning: Equatable, Sendable {
    private struct Key: Hashable, Sendable {
        let account: String
        let sender: String
        let kind: MailKind
    }

    struct Match {
        var sender = 0.0
        var pattern = 0.0
        var repeated = false

        // A specific pattern beats a broader preference for the sender.
        var score: Double { repeated ? pattern : sender }
    }

    var isEmpty: Bool { history.isEmpty }
    private var history: [Key: [String: PriorityCorrection]] = [:]

    init(_ corrections: [PriorityCorrection]?) {
        // Each conversation gets at most one vote per sender and kind.
        for example in corrections ?? [] {
            guard let sender = example.sender else { continue }
            let key = Key(account: example.account, sender: sender, kind: example.kind)
            history[key, default: [:]][example.thread] = example
        }
    }

    func match(_ item: Item, at now: Date) -> Match {
        guard !history.isEmpty, let account = item.mailAccount, let sender = item.learningSender,
            let examples = history[Key(account: account, sender: sender, kind: item.priorityKind)]
        else { return Match() }
        let pattern = item.subjectPattern
        var result = Match()
        for example in examples.values where example.thread != item.id {
            let weight = example.weight(at: now)
            guard weight != 0 else { continue }
            result.sender += weight
            if let pattern, example.pattern == pattern {
                result.pattern += weight
                result.repeated = true
            }
        }
        return result
    }
}

extension Inbox {
    /// Capture predictions before learning this label. Flipping a choice replaces the
    /// example for this message and preserves the original, independent comparison.
    @discardableResult
    package mutating func correctPriority(_ item: Item, to priority: Bool, at now: Date) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return false }
        let current = items[i]
        guard current.revision == item.revision, current.mailAccount == item.mailAccount,
            let account = current.mailAccount, current.canCorrectPriority
        else { return false }
        let focus = InboxFocus(self)
        guard focus.includes(current, at: now) != priority else { return false }
        // A manual placement can outlast the example after reset, expiry or eviction.
        var uncorrected = current
        uncorrected.priorityOverride = nil
        var history = priorityCorrections ?? []
        let old = history.last { $0.thread == current.id && $0.account == account && $0.revision == current.revision }
        let sender = current.learningSender
        let example = PriorityCorrection(
            account: account, thread: current.id, revision: current.revision, date: now, priority: priority,
            baseline: old?.baseline ?? uncorrected.isPriority(at: now, team: focus.team),
            personalized: old?.personalized ?? focus.includes(uncorrected, at: now),
            repeated: old?.repeated ?? focus.learning.match(current, at: now).repeated,
            sender: sender, kind: current.priorityKind, pattern: sender == nil ? nil : current.subjectPattern)
        history.removeAll { $0 == old || $0.weight(at: now) == 0 }
        history.append(example)
        priorityCorrections = Array(history.suffix(500))
        items[i].priorityOverride = priority
        return true
    }

    package mutating func emphasizePriority(_ item: Item) {
        guard let index = priorityCorrections?.indices.last, let last = priorityCorrections?.last,
            last.thread == item.id, last.revision == item.revision,
            last.account == item.mailAccount, last.canEmphasize
        else { return }
        priorityCorrections?[index].emphasized = true
    }
}

package struct PriorityMetrics {
    package private(set) var removed = 0
    package private(set) var promoted = 0
    package private(set) var repeated = 0
    package private(set) var missedByLearning = 0
    package private(set) var unwantedByLearning = 0

    package init(_ inbox: Inbox, from start: Date, until end: Date) {
        for event in inbox.priorityCorrections ?? [] where event.date >= start && event.date < end {
            if event.priority { promoted += 1 } else { removed += 1 }
            if event.repeated { repeated += 1 }
            if !event.priority && !event.baseline && event.personalized { unwantedByLearning += 1 }
            if event.priority && event.baseline && !event.personalized { missedByLearning += 1 }
        }
    }
}
