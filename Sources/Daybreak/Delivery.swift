import AppKit
import DaybreakCore
import SwiftUI

extension Model {
    func markMail(_ item: Item, thread: String, read: Bool) {
        guard let email = db.mailbox?.email, item.mailAccount == email, !syncing.contains(.gmail) else {
            error = "Wait for Gmail to finish syncing and try again."
            return
        }
        syncing.insert(.gmail)
        Task {
            defer { syncing.remove(.gmail) }
            do {
                let credential = try Vault.get(.gmail)
                if let scopes = credential.scopes, !scopes.contains(GoogleAccess.mail) {
                    throw Problem("Reconnect Gmail to allow read status changes.")
                }
                let service = Service(token: try await credential.access())
                try await service.setMailRead(read, thread: thread)
                edit(item.id) { $0.unread = !read }
                notify(read ? "Marked read in Gmail" : "Marked unread in Gmail")
            } catch { self.error = error.localizedDescription }
        }
    }
    func collect(_ source: Source, token: String, slackQuery: String? = nil) async throws -> ([Item], MailBatch?) {
        let service = Service(token: token)
        guard source == .gmail else {
            return (try await service.sync(source, slackQuery: slackQuery ?? db.preferences.slackSearch), nil)
        }
        let ids = Set(
            db.items.compactMap { item -> String? in
                if case .gmail(let thread, _, _, _) = item.destination { return thread }
                return nil
            })
        let batch = try await service.syncMail(previous: db.mailbox, known: ids)
        return (batch.items, batch)
    }

    func integrate(_ incoming: [Item], batch: MailBatch?) {
        if let batch {
            db.mailbox = batch.mailbox
            reconcile(incoming)
        }
        merge(incoming, automate: batch?.initial != true)
    }

    private func reconcile(_ items: [Item]) {
        for draft in db.drafts where draft.attempted != nil {
            if let matched = items.first(where: { $0.posts.contains(where: draft.matches) }) {
                db.outbox?.removeAll { $0.id == draft.id }
                if let intent = draft.intent {
                    edit(intent.root) { root in
                        if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
                    }
                    continue
                }
                edit(matched.id) {
                    if draft.record.update == nil && $0.draft == draft.text {
                        $0.draft = ""
                        $0.draftedBy = nil
                    }
                }
            }
        }
    }

    func compose(reply: Item? = nil, all: Bool = false, address: String = "") {
        do {
            var draft = MailDraft()
            draft.from = db.mailbox?.email ?? ""
            draft.to = address
            if let reply {
                draft = try MailDraft(reply: reply, from: draft.from, all: all)
                if let existing = db.replyDraft(for: reply) {
                    guard existing.attempted == nil else {
                        throw Problem("Check delivery in Drafts & saved before replying again.")
                    }
                    if !all || existing.revision != reply.revision {
                        draft = existing
                    } else {
                        draft.text = existing.text
                        draft.id = existing.id
                        draft.files = existing.files
                        draft.requestRecord = existing.requestRecord
                    }
                }
            }
            composing = draft
        } catch { self.error = error.localizedDescription }
    }

    func prepare(_ draft: MailDraft) throws -> MailDraft {
        guard writable, let mailbox = db.mailbox, db.accounts.contains(.gmail) else {
            throw Problem("Save the draft and connect Gmail in Connections to send mail.")
        }
        if draft.intent != nil { return try db.verifiedConversationDraft(draft) }
        if let thread = draft.thread {
            guard let item = db.items.first(where: { $0.id == "gmail:" + thread }), item.revision == draft.revision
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

    // Persist an immutable, reviewed copy before handing it to the network.
    func post(_ draft: MailDraft, reviewed: MailDraft) throws {
        guard posting == nil, checking == nil, try prepare(draft) == reviewed, reviewed.attempted == nil,
            !db.drafts.contains(where: { candidate in
                guard candidate.attempted != nil else { return false }
                if let scope = reviewed.intent, let other = candidate.intent {
                    return scope.root == other.root && scope.audience == other.audience
                }
                return candidate.id == draft.id
            })
        else { throw Problem("Review this message again before sending.") }
        _ = try reviewed.raw()
        var frozen = reviewed
        frozen.attempted = .now
        var updated = db
        updated.keep(frozen)
        try writer.save(updated)
        db = updated
        posting = draft.id
        Task {
            defer { posting = nil }
            do {
                let service = Service(token: try await Vault.get(.gmail).access())
                guard try prepare(draft) == reviewed else { throw Problem("The message changed before delivery.") }
                let sent = try await service.deliver(frozen)
                frozen.accepted = sent.id
                if db.drafts.contains(where: { $0.id == draft.id }) { db.keep(frozen) }
                save()
                if let item = try await service.thread(sent.thread, account: frozen.from) {
                    reconcile([item])
                    merge([item])
                }
                save()
                notify("Sent with Gmail")
            } catch {
                self.error =
                    frozen.accepted == nil
                    ? "Delivery unconfirmed. Check Sent in Drafts & saved before retrying.\n\(error.localizedDescription)"
                    : "Gmail accepted your message. Sync to see it in Sent."
            }
        }
    }

    func reviewAgain(_ draft: MailDraft) {
        guard posting == nil, checking == nil, !syncing.contains(.gmail), draft.from == db.mailbox?.email,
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
        guard checking == nil, posting == nil, draft.attempted != nil, draft.from == db.mailbox?.email,
            db.drafts.contains(draft)
        else { return }
        guard !syncing.contains(.gmail) else {
            error = "Wait for Gmail sync to finish, then check Sent."
            return
        }
        checking = draft.id
        syncing.insert(.gmail)
        Task {
            defer {
                checking = nil
                syncing.remove(.gmail)
            }
            do {
                let access = try await Vault.get(.gmail).access()
                let service = Service(token: access)
                let result = try await collect(.gmail, token: access)
                integrate(result.0, batch: result.1)
                if db.drafts.contains(where: { $0.id == draft.id }), let found = try await service.lookup(draft) {
                    reconcile([found])
                    merge([found])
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

struct MailDetails: View {
    let m: Model
    let mail: Envelope
    let post: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(([mail.from] + mail.to + mail.cc).joined(separator: "  ·  "))
                .font(.caption).foregroundStyle(Color.dim).textSelection(.enabled)
            ForEach(mail.attachments) { file in
                Button {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = (file.name as NSString).lastPathComponent
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    Task {
                        do {
                            let api = Service(token: try await Vault.get(.gmail).access())
                            let bytes = try await api.download(file, post: post)
                            try bytes.write(to: url, options: .atomic)
                        } catch { m.error = error.localizedDescription }
                    }
                } label: {
                    Label(
                        file.name + " · "
                            + ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file),
                        systemImage: "arrow.down.doc")
                }
            }
        }
    }
}

struct OutboxView: View {
    let m: Model
    @State private var removing: MailDraft?
    @State private var retrying: MailDraft?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(m.db.drafts) { draft in
                    HStack {
                        Image(systemName: draft.attempted == nil ? "doc" : "paperplane")
                        VStack(alignment: .leading) {
                            Text(draft.subject.isEmpty ? "New message" : draft.subject).lineLimit(1)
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
                        if draft.attempted == nil {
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
        }.frame(height: min(CGFloat(m.db.drafts.count) * 56, 182)).padding(.horizontal, 24)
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
                    if let intent = draft.intent {
                        m.edit(intent.root) { root in
                            if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
                        }
                    }
                    m.db.outbox?.removeAll { $0.id == draft.id }
                    m.save()
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "This removes the local copy and its attachments. Mail already submitted to Gmail cannot be recalled."
                )
            }
    }
}
