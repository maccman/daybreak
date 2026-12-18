import DaybreakCore
import Foundation

extension Model {
    // Delivery can finish while another conversation or a new draft is open.
    func archiveSent(_ sent: Item) {
        if route.thread == sent.id, composing == nil, firstMessage == nil, quickLookup == nil {
            move(sent, to: .closed, advance: true)
        } else {
            decisions.cancel(id: sent.id)
            edit(sent.id) { $0.move(to: .closed) }
        }
    }

    func send(_ item: Item, archive: Bool = false) {
        guard !item.source.agent, !sending.contains(item.id), !item.draft.trimmed.isEmpty else { return }
        guard let current = lookup(item.id),
            current.canSend(reviewed: item)
        else {
            error = "This thread changed. Review the current draft before sending."
            return
        }
        if item.source == .gmail && !item.sample {
            do {
                guard db.replyDraft(for: current) == nil else {
                    throw Problem("Continue the saved reply in \(Page.workspace.rawValue).")
                }
                try queueSend(MailDraft(reply: current, from: current.mailAccount ?? "", all: true), archive: archive)
            } catch { self.error = error.localizedDescription }
            return
        }
        sending.insert(item.id)
        Task {
            defer { sending.remove(item.id) }
            do {
                if !item.sample {
                    guard db.services.contains(item.source) else { throw Problem("Account disconnected.") }
                    let token = try await Vault.get(item.source).access()
                    try await Service(token: token).reply(to: item, text: item.draft)
                }
                edit(item.id) {
                    $0.posts.append(Post("You", item.draft, mine: true))
                    $0.draft = ""
                    $0.draftedBy = nil
                    $0.bucket = .active
                    $0.reason = "You replied last"
                    $0.wake = nil
                }
                if archive, let sent = lookup(item.id), sent.revision == item.revision {
                    archiveSent(sent)
                } else {
                    notify(item.sample ? "Sample reply saved locally" : "Sent via \(item.source.rawValue)")
                }
                save()
            } catch {
                self.error =
                    "Delivery unconfirmed. Check \(item.source.rawValue) before retrying.\n\(error.localizedDescription)"
            }
        }
    }

    func forwardEmail(_ item: Item) {
        guard composing == nil, let current = visibleItem(item.id), current.revision == item.revision,
            db.mailbox(for: current.mailAccount) != nil,
            let draft = Conversation(item: current, linked: [], team: db.team).forwardDraft()
        else {
            notify("Open an external email to forward it.")
            return
        }
        composing = draft
        notify("Forwarding message text only. Attach files separately.")
    }

    func compose(reply: Item? = nil, all: Bool = true, address: String = "") {
        quickLookup = nil
        do {
            var draft = MailDraft()
            draft.from = db.mailbox(for: route.filters.mailAccount)?.email ?? db.mailboxes.first?.email ?? ""
            draft.to = address
            if let reply {
                guard let owner = db.mailbox(for: reply.mailAccount) else { throw Problem("Account disconnected.") }
                draft = try MailDraft(reply: reply, from: owner.email, all: all)
                if let existing = db.replyDraft(for: reply) {
                    guard existing.attempted == nil, existing.id != posting else {
                        throw Problem("Check delivery in \(Page.workspace.rawValue) before replying again.")
                    }
                    // Never widen the audience of an existing draft when reopening it.
                    draft = existing
                }
            }
            composing = draft
        } catch { self.error = error.localizedDescription }
    }

    /// Accept only the text and audience the user just reviewed. Undo returns an editable reply.
    func queueSuggestedReply(_ proposal: ReplyProposal, archive: Bool = false) throws {
        guard let item, db.replyDraft(for: item) == nil, db.conversation(for: item).suggestion == proposal else {
            throw Problem("This suggestion changed. Review the latest message.")
        }
        edit(item.id) { $0.write(proposal.text, for: proposal.audience, recipients: proposal.recipients) }
        guard let updated = lookup(item.id) else { throw Problem("This conversation is no longer available.") }
        try queueSend(db.conversation(for: updated).draft(for: proposal.audience), archive: archive)
    }
}
