import DaybreakCore
import SwiftUI

/// The envelope and suggestion shown for one audience. Recheck the model
/// before changing recipients or sending, even if SwiftUI hasn't redrawn yet.
@MainActor struct InlineReply {
    let model: Model
    let conversation: Conversation
    let mode: Audience
    let outgoing: OutgoingMessage?
    let recipients: ConversationRecipients?
    let proposal: ReplyProposal?
    let changed: Bool

    init(model: Model, conversation: Conversation, mode: Audience) {
        self.model = model
        self.conversation = conversation
        self.mode = mode
        outgoing = model.outgoing(in: conversation.item).flatMap { $0.message.intent?.audience == mode ? $0 : nil }
        recipients = outgoing?.replyRecipients ?? conversation.displayedRecipients(for: mode)
        proposal = conversation.suggestion.flatMap {
            $0.audience == mode && model.db.replyDraft(for: conversation.item) == nil ? $0 : nil
        }
        changed = conversation.recipientsChanged(for: mode)
    }

    private var item: Item { conversation.item }

    var pending: Bool {
        outgoing == nil
            && model.db.drafts.contains {
                $0.intent?.root == item.id && $0.intent?.audience == mode && $0.attempted != nil
            }
    }

    var needsReview: Bool { changed || (mode == .team && conversation.teamRecipients.isEmpty) }

    private var draftText: String {
        guard let current = model.lookup(item.id) else { return "" }
        // An asynchronous edit can outlive the suggestion it started from.
        if let proposal, current.replyProposal == proposal { return proposal.text }
        return current.text(for: mode)
    }

    var initialText: String {
        if let outgoing { return model.nextMessage(after: outgoing).wrappedValue }
        return draftText
    }

    func text(selection: Binding<ComposerSelection>) -> Binding<String> {
        if let outgoing { return model.nextMessage(after: outgoing) }
        return Binding(
            get: { draftText },
            set: { newValue in
                // AppKit can commit an unchanged field when focus moves between audiences.
                guard model.outgoing(in: item)?.message.intent?.audience != mode,
                    newValue != (proposal?.text ?? model.lookup(item.id)?.text(for: mode))
                else { return }
                selection.wrappedValue.select(mode)
                model.edit(item.id) { $0.write(newValue, for: mode, recipients: recipients) }
            })
    }

    private func editRecipients(
        _ change: (Conversation) throws -> (item: Item, mode: Audience)
    ) throws -> Audience {
        guard let current = model.lookup(item.id), current == item,
            model.outgoing(in: current)?.message.intent?.audience != mode
        else { throw Problem("The conversation changed. Check the recipients and try again.") }
        let result = try change(model.db.conversation(for: current))
        model.edit(current.id) { $0 = result.item }
        return result.mode
    }

    func apply(_ completion: MentionCompletion) throws -> Audience {
        guard completion.original == draftText else { throw Problem("The message changed. Try mentioning again.") }
        return try editRecipients { try $0.mentioning(completion.person, in: mode, text: completion.text) }
    }

    func remove(_ email: String) throws -> Audience {
        try editRecipients { try $0.removing(email, from: mode) }
    }

    enum Submission { case inactive, review, queued }

    func submit(selection: ComposerSelection, archive: Bool) throws -> Submission {
        guard outgoing == nil, !pending, let current = model.item, current.id == item.id else { return .inactive }
        let live = model.db.conversation(for: current)
        guard mode == selection.current(in: live) else { return .inactive }
        if needsReview || live.recipientsChanged(for: mode) || live.displayedRecipients(for: mode) != recipients
            || (mode == .team && live.teamRecipients.isEmpty)
        {
            return .review
        }
        if let proposal {
            try model.queueSuggestedReply(proposal, archive: archive)
        } else {
            try model.queueSend(live.draft(for: mode), archive: archive)
        }
        return .queued
    }
}
