import Foundation

extension Inbox {
    package var drafts: [MailDraft] { outbox ?? [] }

    package func replyDraft(for item: Item) -> MailDraft? {
        guard case .gmail(let thread, _, _, _) = item.destination else { return nil }
        return drafts.first {
            $0.from == item.mailAccount && $0.thread == thread && $0.isRegularReply
        }
    }

    package mutating func keep(_ draft: MailDraft) {
        let index = threadID(for: draft).flatMap { id in
            items.firstIndex { $0.id == id && $0.mailAccount == draft.from }
        }
        let keep = !draft.isEmpty && !draft.isBlankReply(to: index.map { items[$0] })
        // Once the full editor owns the reply, keep only one editable copy.
        // An explicit request update is independent of a regular reply.
        if keep, let index, draft.isRegularReply, items[index].revision == draft.revision {
            items[index].draft = ""
            items[index].draftedBy = nil
        }
        var pending = drafts.filter { $0.id != draft.id }
        if keep { pending.insert(draft, at: 0) }
        outbox = pending
    }

    /// Undo can restore an editable draft, but cannot unlock a submitted
    /// message or displace a new reply to the same thread.
    package mutating func restoreDiscarded(_ draft: MailDraft, at position: Int) -> Bool {
        guard position >= 0, draft.intent == nil, draft.attempted == nil, draft.accepted == nil,
            !drafts.contains(where: { existing in
                existing.id == draft.id
                    || (draft.isRegularReply && existing.isRegularReply
                        && existing.from == draft.from && existing.thread == draft.thread)
            })
        else { return false }
        var restored = drafts
        restored.insert(draft, at: min(position, restored.count))
        outbox = restored
        return true
    }

    /// Resolve handles and recheck the exact reply or request the user reviewed.
    package func preparedForDelivery(_ draft: MailDraft) throws -> MailDraft {
        guard let mailbox = mailbox(for: draft.from) else {
            throw Problem("Save the draft and connect Gmail in Connections to send mail.")
        }
        if draft.intent != nil { return try verifiedConversationDraft(draft) }
        if draft.thread != nil {
            guard let id = threadID(for: draft), let item = items.first(where: { $0.id == id }),
                item.mailAccount == draft.from,
                item.revision == draft.revision
            else {
                throw Problem("This conversation changed. Review the latest messages before composing a new reply.")
            }
            if let change = draft.record.update {
                guard let request = item.requests.first(where: { $0.ask == change.ask && $0.open }) else {
                    throw Problem("This request is no longer open.")
                }
                let expected = try MailDraft(action: change.action, request: request, item: item, from: mailbox.email)
                guard draft.to == expected.to, draft.cc == expected.cc, draft.parent == expected.parent,
                    draft.references == expected.references
                else {
                    throw Problem("Keep the original recipients for this request update.")
                }
            }
        }
        return try draft.prepared(people: people, account: mailbox.email)
    }

    package func canQueue(_ message: MailDraft) -> Bool {
        guard message.attempted == nil, message.accepted == nil else { return false }
        return !drafts.contains { candidate in
            guard candidate.attempted != nil else { return false }
            if let scope = message.intent, let other = candidate.intent {
                return scope.root == other.root && scope.audience == other.audience
            }
            return candidate.id == message.id
        }
    }

    /// Remote IDs are mailbox-local. A sent copy may be in a different
    /// thread from its root when the reply was addressed to the team.
    package func confirmedDeliveries(in incoming: [Item]) -> [(draft: MailDraft, threadID: String)] {
        drafts.compactMap { draft in
            guard draft.attempted != nil,
                let item = incoming.first(where: {
                    $0.mailAccount == draft.from && $0.posts.contains(where: draft.matches)
                })
            else { return nil }
            return (draft, item.id)
        }
    }

    /// Restore the editable copy only after a negative Sent check. Never
    /// overwrite newer text in the inline composer.
    package mutating func reopenForReview(_ draft: MailDraft) throws -> MailDraft {
        guard drafts.contains(draft) else { throw Problem("Delivery changed. Check Sent again.") }
        let editable = try draft.retryCopy()
        if let intent = draft.intent {
            guard let i = items.firstIndex(where: { $0.id == intent.root }),
                !items[i].hasDraft(for: intent.audience) || items[i].matchesReply(draft, for: intent.audience)
            else { throw Problem("This draft has changed. Keep the delivery record and check Gmail.") }
            if let reviewed = intent.reviewedRecipients {
                items[i].setRecipients(reviewed, for: intent.audience)
            }
            items[i].write(draft.text, for: intent.audience, files: draft.files)
            outbox?.removeAll { $0.id == draft.id }
        } else {
            keep(editable)
        }
        return editable
    }
}

extension Item {
    fileprivate func matchesReply(_ draft: MailDraft, for mode: Audience) -> Bool {
        text(for: mode) == draft.text && files(for: mode) == draft.files
    }

    package mutating func clearReply(matching message: MailDraft) {
        if let intent = message.intent {
            if id == intent.root, matchesReply(message, for: intent.audience) {
                write("", for: intent.audience, files: [])
            }
        } else if message.record.update == nil && draft == message.text {
            draft = ""
            draftedBy = nil
        }
    }
}

extension MailDraft {
    fileprivate var isRegularReply: Bool { thread != nil && record.update == nil && intent == nil }

    package func matches(_ post: Post) -> Bool {
        post.mine && (post.id == accepted || post.mail?.deliveryID == id || post.mail?.messageID == messageID)
    }

    package func retryCopy() throws -> Self {
        guard let attempted, let checked = missingFromSentAt, checked >= attempted, accepted == nil else {
            throw Problem("Check Sent before reviewing this message again.")
        }
        var editable = self
        editable.attempted = nil
        editable.archiveAfterSend = nil
        editable.missingFromSentAt = nil
        return editable
    }
}
