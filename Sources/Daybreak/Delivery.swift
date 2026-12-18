import AppKit
import DaybreakCore
import SwiftUI

/// Render the reviewed message without changing the thread used for delivery checks.
struct OutgoingMessage {
    let message: MailDraft
    let post: Post
    let toNames: [String: String]
    let threadID: String?
    let archive: Bool
    let nextDraftID = UUID()
    let replyRecipients: ConversationRecipients?
    var reconciled = false

    func belongs(to item: Item?) -> Bool {
        guard let item, item.source == .gmail, item.mailAccount == message.from
        else { return false }
        // Team mail may use a different Gmail thread, or start a new one.
        if let intent = message.intent { return intent.root == item.id }
        return item.id == threadID
    }

    var recipientTitle: String {
        let names = post.mail?.to.map { toNames[$0] ?? $0 }.joined(separator: ", ")
        return includingCopies(names ?? message.to)
    }

    var recipients: String { includingCopies(message.to) }

    private func includingCopies(_ to: String) -> String {
        var addresses = to
        if !message.cc.isEmpty { addresses += " · Cc " + message.cc }
        if !message.bcc.isEmpty { addresses += " · Bcc " + message.bcc.joined(separator: ", ") }
        return addresses
    }
}

struct PendingSend: Identifiable {
    let id = UUID()
    let outgoing: OutgoingMessage
    var message: MailDraft { outgoing.message }
    let sample: Bool
    let deadline: SuspendingClock.Instant
    let job: Task<Void, Never>
}

extension Model {
    var visibleDrafts: [MailDraft] {
        let next = (pendingSend?.outgoing ?? delivering)?.nextDraftID
        let email = route.filters.mailAccount
        return db.drafts.filter { $0.id != next && (email == nil || $0.from == email) }
    }

    func outgoing(in item: Item) -> OutgoingMessage? {
        guard let outgoing = pendingSend?.outgoing ?? delivering, !outgoing.reconciled, outgoing.belongs(to: item)
        else { return nil }
        return outgoing
    }

    // Keep typing separate from the exact draft revalidated at delivery. Undo, failure or
    // a restart leaves this as an unaddressed draft, never part of the earlier message.
    func nextMessage(after outgoing: OutgoingMessage) -> Binding<String> {
        Binding(
            get: { self.db.drafts.first { $0.id == outgoing.nextDraftID }?.text ?? "" },
            set: { text in
                guard let current = self.pendingSend?.outgoing ?? self.delivering,
                    current.nextDraftID == outgoing.nextDraftID,
                    !current.reconciled || self.firstMessage?.nextDraftID == outgoing.nextDraftID
                else { return }
                var draft = MailDraft()
                draft.id = outgoing.nextDraftID
                draft.from = outgoing.message.from
                draft.text = text
                self.db.keep(draft)
            })
    }

    // Reattach only to a verified audience. A different or occupied draft stays untouched.
    func continueWriting(after outgoing: OutgoingMessage, in id: String) {
        guard let next = db.drafts.first(where: { $0.id == outgoing.nextDraftID }),
            let root = lookup(id), root.mailAccount == outgoing.message.from
        else { return }
        let conversation = db.conversation(for: root)
        guard let mode = outgoing.message.intent?.audience ?? conversation.defaultAudience,
            root.text(for: mode).isEmpty, !conversation.recipientsChanged(for: mode),
            let recipients = outgoing.replyRecipients ?? conversation.displayedRecipients(for: mode),
            recipients.to == outgoing.post.mail?.to, recipients.cc == outgoing.post.mail?.cc,
            recipients.bcc == outgoing.message.bcc
        else { return }
        if let saved = root.draftRecipients?[mode.key], saved != recipients { return }
        edit(id) { $0.write(next.text, for: mode, recipients: recipients) }
        db.outbox?.removeAll { $0.id == next.id }
    }

    func markMail(_ item: Item, thread: String, read: Bool) {
        guard !item.sample, let connection = db.mailbox(for: item.mailAccount)?.id, !syncing.contains(connection),
            case .gmail(let current, _, _, _) = item.destination, current == thread
        else {
            error = "Wait for Gmail to finish syncing and try again."
            return
        }
        syncing.insert(connection)
        Task {
            defer { syncing.remove(connection) }
            do {
                let credential = try await access.read(connection, true)
                if let scopes = credential.scopes, !scopes.contains(GoogleAccess.mail) {
                    throw Problem("Reconnect Gmail to allow read status changes.")
                }
                let service = Service(token: try await credential.access(), transport: access.transport)
                try await service.setMailRead(read, thread: thread)
                edit(item.id) { $0.unread = !read }
                notify(read ? "Marked read in Gmail" : "Marked unread in Gmail")
            } catch { self.error = error.localizedDescription }
        }
    }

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

    func prepare(_ draft: MailDraft) throws -> MailDraft {
        guard writable, let mailbox = db.mailbox(for: draft.from) else {
            throw Problem("Save the draft and connect Gmail in Connections to send mail.")
        }
        if draft.intent != nil { return try db.verifiedConversationDraft(draft) }
        if draft.thread != nil {
            guard let id = db.threadID(for: draft), let item = lookup(id), item.mailAccount == draft.from,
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
        return try draft.prepared(people: db.people, account: mailbox.email)
    }

    // Only the editable draft survives a restart. Never persist a scheduled send.
    func queueSend(
        _ draft: MailDraft, archive: Bool = false, delay: Duration = .seconds(5),
        service: (@MainActor () async throws -> Service)? = nil
    ) throws {
        guard posting == nil, checking == nil else { throw Problem("Wait for the current delivery to finish.") }
        let sample = draft.intent.flatMap { lookup($0.root) }?.sample == true
        let message = sample ? draft : try prepare(draft)
        try checkDelivery(message)
        let post = try message.outgoingPost()
        let threadID = db.threadID(for: message)
        let thread = threadID.flatMap(lookup)
        // Freeze display names at Send, before the Undo countdown or a contact refresh.
        var toNames = [String: String]()
        for email in post.mail?.to ?? [] {
            toNames[email] = toName(for: email, account: message.from, thread: thread)
        }
        _ = try message.raw(toNames: toNames)
        let outgoing = OutgoingMessage(
            message: message, post: post, toNames: toNames, threadID: threadID, archive: archive,
            replyRecipients: message.intent.flatMap { intent in
                lookup(intent.root).flatMap { db.conversation(for: $0).displayedRecipients(for: intent.audience) }
            })
        var updated = db
        if draft.intent == nil { updated.keep(draft) }
        try writer.save(updated)
        if draft.intent == nil { db = updated }

        let deadline = SuspendingClock.now.advanced(by: delay)
        let job = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .suspending) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pendingSend = nil
            do {
                if sample {
                    guard let index = self.db.items.firstIndex(where: { $0.id == message.intent?.root }) else {
                        throw Problem("Sample no longer available.")
                    }
                    try self.db.items[index].simulate(message)
                    self.continueWriting(after: outgoing, in: self.db.items[index].id)
                    if archive {
                        self.archiveSent(self.db.items[index])
                    } else if !outgoing.belongs(to: self.item) {
                        self.notify("Sample reply saved locally")
                    }
                    self.save()
                    return
                }
                self.delivering = outgoing
                defer { self.delivering = nil }
                try self.validateSend(draft, message: message)
                guard let owner = self.db.mailbox(for: message.from) else { throw Problem("Account disconnected.") }
                let gmail: Service
                if let service {
                    gmail = try await service()
                } else {
                    gmail = try await self.access.service(for: owner.id)
                }
                try self.validateSend(draft, message: message)
                let sender = try await gmail.mailSender(
                    account: message.from, profile: self.photos.google[message.from]?.profile)
                try Task.checkCancellation()
                try self.validateSend(draft, message: message)
                try await self.deliver(outgoing, senderName: sender.name, with: gmail)
            } catch { self.error = "Message not sent. \(error.localizedDescription)" }
        }
        pendingSend = PendingSend(outgoing: outgoing, sample: sample, deadline: deadline, job: job)
    }

    func cancelPendingSend() {
        pendingSend?.job.cancel()
        pendingSend = nil
    }

    func undoSend(_ id: UUID) {
        guard let pending = pendingSend, pending.id == id else { return }
        cancelPendingSend()
        if db.drafts.contains(where: { $0.id == pending.outgoing.nextDraftID }) {
            notify("Next message saved in \(Page.workspace.rawValue)")
        }
        if let intent = pending.message.intent {
            if route.thread != intent.root { open(intent.root) }
            focusCompose = ComposeFocus(thread: intent.root, audience: intent.audience)
        } else if composing == nil {
            composing = db.drafts.first { $0.id == pending.message.id && $0.attempted == nil }
        }
    }

    private func checkDelivery(_ message: MailDraft) throws {
        guard message.attempted == nil, message.accepted == nil,
            !db.drafts.contains(where: { candidate in
                guard candidate.attempted != nil else { return false }
                if let scope = message.intent, let other = candidate.intent {
                    return scope.root == other.root && scope.audience == other.audience
                }
                return candidate.id == message.id
            })
        else { throw Problem("Check the pending delivery in \(Page.workspace.rawValue).") }
    }

    private func validateSend(_ draft: MailDraft, message: MailDraft) throws {
        try checkDelivery(message)
        guard draft.intent != nil || db.drafts.contains(draft), try prepare(draft) == message else {
            throw Problem("The draft or recipients changed. Check the draft before sending again.")
        }
    }

    // Once the attempt is on disk, a failed request might still have reached Gmail.
    private func deliver(_ outgoing: OutgoingMessage, senderName: String?, with service: Service) async throws {
        let message = outgoing.message
        var frozen = message
        frozen.attempted = .now
        frozen.archiveAfterSend = outgoing.archive ? true : nil
        var updated = db
        updated.keep(frozen)
        try writer.save(updated)
        db = updated
        do {
            let sent = try await service.deliver(frozen, senderName: senderName, toNames: outgoing.toNames)
            frozen.accepted = sent.id
            if db.drafts.contains(where: { $0.id == message.id }) { db.keep(frozen) }
            save()
            if let remote = try await service.thread(sent.thread, account: frozen.from),
                let owner = db.mailbox(for: frozen.from)
            {
                let item = owner.localItem(remote)
                mergeMail([item], arrivals: item.posts.last.map(frozen.matches) == true ? [item.id] : [])
                if message.intent == nil, let delivering, item.posts.last.map(frozen.matches) == true {
                    continueWriting(after: delivering, in: item.id)
                }
                if !outgoing.archive, previewSendID == message.id, let sent = visibleItem(item.id) {
                    openFromLookup(sent)
                    focusComposer(for: sent, team: false)
                }
            }
            save()
            if let delivering, db.drafts.contains(where: { $0.id == delivering.nextDraftID }) {
                notify("Next message saved in \(Page.workspace.rawValue)")
            } else if outgoing.archive {
                if delivering?.reconciled != true { notify("Sent with Gmail · Archive pending sync") }
            } else if delivering?.belongs(to: item) != true && item?.posts.contains(where: frozen.matches) != true {
                notify("Sent with Gmail")
            }
        } catch {
            self.error =
                frozen.accepted == nil
                ? "Delivery unconfirmed. Check Sent in \(Page.workspace.rawValue) before retrying.\n\(error.localizedDescription)"
                : "Gmail accepted your message. Sync to see it in Sent."
        }
    }

    func discardDraft(_ draft: MailDraft) {
        guard posting != draft.id, checking != draft.id, let position = db.drafts.firstIndex(of: draft) else { return }
        if let intent = draft.intent {
            edit(intent.root) { root in
                if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
            }
        }
        db.outbox?.remove(at: position)
        save()
        // Submitted delivery records must never be revived as editable drafts.
        guard draft.intent == nil, draft.attempted == nil, draft.accepted == nil else { return }
        let undo = Reversal(route: route, selection: selection) { model in
            var drafts = model.db.drafts
            guard !drafts.contains(where: { $0.id == draft.id }),
                !drafts.contains(where: { other in
                    draft.thread != nil && other.thread == draft.thread && other.from == draft.from
                        && draft.record.update == nil && other.record.update == nil && other.intent == nil
                })
            else {
                model.notify("A draft already exists for this conversation.")
                return false
            }
            drafts.insert(draft, at: min(position, drafts.count))
            model.db.outbox = drafts
            model.save()
            return true
        }
        notify("Draft discarded", undo: undo)
    }

    func reviewAgain(_ draft: MailDraft) {
        guard posting == nil, checking == nil, let connection = db.mailbox(for: draft.from)?.id,
            !syncing.contains(connection),
            db.drafts.contains(draft)
        else {
            error = "Delivery changed. Check Sent again."
            return
        }
        do {
            let editable = try draft.retryCopy()
            var update = db
            if let intent = draft.intent {
                guard let i = update.items.firstIndex(where: { $0.id == intent.root }),
                    [draft.text, ""].contains(update.items[i].text(for: intent.audience))
                else { throw Problem("This draft has changed. Keep the delivery record and check Gmail.") }
                update.items[i].write(draft.text, for: intent.audience)
                update.outbox?.removeAll { $0.id == draft.id }
            } else {
                update.keep(editable)
            }
            try writer.save(update)
            db = update
            if let root = draft.intent?.root { open(root) } else { composing = editable }
        } catch { self.error = error.localizedDescription }
    }

    func checkSent(_ draft: MailDraft) {
        guard checking == nil, posting == nil, draft.attempted != nil, let owner = db.mailbox(for: draft.from),
            db.drafts.contains(draft)
        else { return }
        let connection = owner.id
        guard !syncing.contains(connection) else {
            error = "Wait for Gmail sync to finish, then check Sent."
            return
        }
        checking = draft.id
        syncing.insert(connection)
        Task {
            defer {
                checking = nil
                syncing.remove(connection)
            }
            do {
                let token = try await access.read(connection, true).access()
                let service = Service(token: token, transport: access.transport)
                let result = try await collect(connection, token: token)
                integrate(result.0, batch: result.1)
                if db.drafts.contains(where: { $0.id == draft.id }), let remote = try await service.lookup(draft) {
                    let found = owner.localItem(remote)
                    mergeMail([found], arrivals: found.posts.last.map(draft.matches) == true ? [found.id] : [])
                }
                if db.drafts.contains(where: { $0.id == draft.id }) {
                    guard draft.accepted == nil else {
                        throw Problem("Gmail confirmed sending. Open Sent in Gmail to verify delivery.")
                    }
                    var checked = draft
                    checked.missingFromSentAt = .now
                    db.keep(checked)
                    notify("No match yet. Gmail may still be indexing the message.")
                } else {
                    notify("Found in Sent")
                }
                save()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct OutgoingStatus: View {
    let m: Model
    let outgoing: OutgoingMessage

    var body: some View {
        HStack(spacing: 8) {
            if !outgoing.message.files.isEmpty {
                let names = outgoing.message.files.map(\.name).joined(separator: ", ")
                Label(names, systemImage: "paperclip").lineLimit(1).truncationMode(.middle).help(names)
            }
            if outgoing.message.intent?.audience == .team {
                Image(systemName: "lock.fill").accessibilityLabel("Team only").help(outgoing.recipients)
            }
            if !outgoing.message.bcc.isEmpty {
                Text("Bcc " + outgoing.message.bcc.joined(separator: ", ")).lineLimit(1).help(outgoing.recipients)
            }
            if let pending = m.pendingSend, pending.message.id == outgoing.message.id {
                UndoSendControl(pending: pending) { m.undoSend(pending.id) }
            } else {
                Text("Sending…")
            }
        }
        .font(.callout).foregroundStyle(.secondary).controlSize(.small)
    }
}

struct UndoSendBar: View {
    let pending: PendingSend
    let undo: () -> Void

    var body: some View {
        let recipients = pending.outgoing.recipients
        HStack(spacing: 12) {
            Image(systemName: pending.message.intent?.audience == .team ? "lock.fill" : "paperplane.fill")
                .foregroundStyle(Color.accentColor)
            Text(verbatim: recipients).lineLimit(1).truncationMode(.middle).help(recipients)
            UndoSendControl(pending: pending, undo: undo)
        }
        .padding(.leading, 16).padding(.trailing, 9).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct UndoSendControl: View {
    let pending: PendingSend
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let left = max(1, SuspendingClock.now.duration(to: pending.deadline).components.seconds + 1)
                let verb = pending.sample ? "Simulating" : "Sending"
                Text(pending.outgoing.archive ? "\(verb) & archiving in \(left)s" : "\(verb) in \(left)s")
                    .monospacedDigit().foregroundStyle(.secondary)
            }.help(pending.outgoing.recipients)
            Button("Undo", action: undo).buttonStyle(.borderedProminent)
                .help("Undo send  ⌘Z").accessibilityLabel("Undo send")
        }
        .fixedSize()
    }
}

struct OutboxView: View {
    let m: Model
    @State private var removing: MailDraft?
    @State private var retrying: MailDraft?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(m.visibleDrafts) { draft in
                    HStack {
                        Image(systemName: draft.attempted == nil ? "doc" : "paperplane")
                        VStack(alignment: .leading) {
                            Text(draft.subject.isEmpty ? "New message" : draft.subject).lineLimit(1)
                            if m.db.mailboxes.count > 1 && !draft.from.isEmpty {
                                Text(draft.from).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(
                                draft.attempted == nil
                                    ? draft.to
                                    : draft.accepted == nil
                                        ? (draft.missingFromSentAt == nil
                                            ? "Delivery unconfirmed" : "No match yet · delivery still possible")
                                        : "Gmail accepted · sync pending"
                            )
                            .foregroundStyle(Color.dim).lineLimit(1).font(.caption)
                        }
                        Spacer()
                        if m.posting == draft.id {
                            Text(m.pendingSend == nil ? "Sending…" : "Queued").foregroundStyle(.secondary)
                        } else if draft.attempted == nil {
                            Button("Continue") { m.composing = draft }
                        } else {
                            if draft.missingFromSentAt != nil && draft.accepted == nil {
                                Button("Review Again…") { retrying = draft }.disabled(
                                    m.posting != nil || m.checking != nil)
                            }
                            Button("Check Sent") { m.checkSent(draft) }.disabled(m.posting != nil || m.checking != nil)
                        }
                        Button("Discard…") { removing = draft }.disabled(
                            m.posting == draft.id || m.checking == draft.id)
                    }.padding(.vertical, 8)
                    Divider()
                }
            }
        }.frame(height: min(CGFloat(m.visibleDrafts.count) * 56, 182)).padding(.horizontal, 24)
            .alert(
                "Could this send a duplicate?",
                isPresented: Binding(get: { retrying != nil }, set: { if !$0 { retrying = nil } }), presenting: retrying
            ) { draft in
                Button("Return to Review") { m.reviewAgain(draft) }
                Button("Cancel", role: .cancel) {}
            } message: { draft in
                Text(
                    "Gmail may have delivered “\(draft.subject)” even though it hasn’t appeared in Sent yet. Check Gmail before sending again. Returning to review unlocks the draft without sending it."
                )
            }
            .alert(
                "Discard local draft?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { draft in
                Button("Discard", role: .destructive) {
                    m.discardDraft(draft)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "This removes the local copy and its attachments. Mail already submitted to Gmail cannot be recalled."
                )
            }
    }
}
