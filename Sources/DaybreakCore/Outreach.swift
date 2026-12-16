import Foundation

extension MailRoute {
    // Both sellers and buyers ask about demos. Explicit interest in something
    // the recipient offers is a reason to keep a message visible.
    private static let buyingIntent = pattern(
        #"\b(?:evaluating|trying out|buying|purchasing|(?:demo|trial|quote) (?:of|for)) (?:one of )?your\b"#
    )

    // A different address or a partial sync can obscure an existing relationship.
    private static let existingRelationship = pattern(
        #"\b(?:as (?:an? |our )?(?:existing|current|returning) (?:customer|client|investor|partner)"#
            + #"|(?:thanks|thank you) for (?:backing us|your (?:\w+ ){0,2}(?:investment|order|business|partnership))"#
            + #"|your (?:previous|earlier|past|continued|ongoing) (?:support|investment|order|business|partnership))\b"#
    )

    static func protectFromOutreach(subject: String, message: String) -> Bool {
        let text = (subject + " " + message).singleLine
        return accessCode.matches(text) || buyingIntent.matches(text) || existingRelationship.matches(text)
    }
}

extension Item {
    // The absence of a sent message isn't evidence of a pitch by itself.
    // Attachments and Gmail's predicted importance aren't evidence of a relationship either.
    var canBeColdOutreach: Bool {
        guard source == .gmail, !sample, inInbox, bucket != .active,
            knownCorrespondent != true, !hasMailEdits, !posts.contains(where: \.mine),
            let mail = posts.last?.mail, !mail.from.isEmpty, mail.hints?.starred != true,
            mail.teamReference == nil, mail.record == nil, mail.hasPasscodeHeader != true,
            reason != Triage.moved, !reason.hasPrefix("Your rule for "),
            reason != "Team reply", reason != "Snooze ended", ignoredSuggestion != revision,
            mailSignals?.possibleAnswer != true, requestRouting == nil
        else { return false }
        return true
    }

    mutating func hideAsColdOutreach() {
        bucket = .hidden
        priority = 1
        reason = Triage.coldOutreach
        followUpRevision = nil
    }
}

/// Only for private review on this Mac. No attachment data, envelope fields or prior posts.
package struct OutreachInput: Equatable, Sendable {
    package let id: String
    package let text: String
    let revision: String
    package let account: String
    let engine: TriageEngine

    init?(_ item: Item, inbox: Inbox, protection: MailProtection) {
        let preferences = inbox.preferences
        guard inbox.canReviewOutreach,
            let account = item.mailAccount, let owner = inbox.mailbox(for: account), !inbox.paused(owner.id),
            !owner.importing,
            item.outreachCheckedRevision != item.revision, item.mailSignals?.kind == nil,
            item.source == .gmail, item.inInbox, let post = item.posts.last, let mail = post.mail
        else { return nil }

        // Normal triage covers new eligible messages. Fill gaps for prior
        // predictions and mail that can't go to a cloud provider (e.g. PDFs).
        let reviewed = item.mailSignals != nil || item.decision != nil
        let localOnly =
            mail.attachments.contains(where: { $0.decoration != true }) || mail.hints?.important == true
            || (!mail.references.isEmpty || item.posts.count > 1) && !item.hasAutomationHints
        guard
            (reviewed && (item.bucket == .needs || !item.hasAutomationHints))
                || (!preferences.triage.runsOnMac && localOnly),
            item.canBeColdOutreach, !protection.contains(item),
            !inbox.rules.contains(where: { $0.matches(item) })
        else { return nil }
        func excerpt(_ value: String, bytes: Int) -> String {
            MailRoute.cleaned(String(decoding: value.utf8.prefix(bytes), as: UTF8.self))
        }
        let body = excerpt(post.readableText, bytes: 1600)
        let subject = excerpt(item.title, bytes: 320)
        guard !body.trimmed.isEmpty, !MailRoute.protectFromOutreach(subject: subject, message: body) else {
            return nil
        }
        self.account = account
        id = item.id
        revision = item.revision
        engine = preferences.triage
        text = subject + "\n\n" + body
    }
}

extension Inbox {
    package var canReviewOutreach: Bool {
        canTriageExistingMail && preferences.hideColdOutreach != false
    }

    @concurrent package func outreachCandidates(since: Date, contacts: Set<String>) async -> [OutreachInput] {
        guard canReviewOutreach else { return [] }
        let protection = MailProtection(self, contacts: contacts)
        var result: [(Date, OutreachInput)] = []
        for item in items where item.date >= since {
            if Task.isCancelled { return [] }
            if let input = OutreachInput(item, inbox: self, protection: protection) {
                result.append((item.date, input))
            }
        }
        return result.sorted { $0.0 > $1.0 }.map(\.1)
    }

    package mutating func applyOutreach(
        _ pitch: Bool, for input: OutreachInput, contacts: @autoclosure () -> Set<String>
    ) {
        guard let i = items.firstIndex(where: { $0.id == input.id }),
            items[i].revision == input.revision, items[i].mailAccount == input.account,
            items[i].mailSignals?.kind == nil
        else { return }
        if pitch {
            guard OutreachInput(items[i], inbox: self, protection: MailProtection(self, contacts: contacts())) == input
            else { return }
            items[i].hideAsColdOutreach()
        }
        items[i].outreachCheckedRevision = input.revision
    }
}
