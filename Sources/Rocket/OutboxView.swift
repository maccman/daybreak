import RocketCore
import SwiftUI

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

    private func detail(for draft: MailDraft) -> String {
        guard draft.attempted != nil else { return draft.to }
        if draft.accepted != nil { return "Gmail accepted · sync pending" }
        return draft.missingFromSentAt == nil ? "Delivery unconfirmed" : "No match yet · delivery still possible"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(m.visibleDrafts) { draft in
                    HStack {
                        Image(systemName: draft.attempted == nil ? "doc" : "paperplane")
                        VStack(alignment: .leading) {
                            Text(draft.conversationSubject.fallback("New message")).lineLimit(1)
                            if !draft.files.isEmpty {
                                Label(draft.files.map(\.name).joined(separator: ", "), systemImage: "paperclip")
                                    .lineLimit(1).truncationMode(.middle).font(.caption)
                            }
                            if m.db.mailboxes.count > 1 && !draft.from.isEmpty {
                                Text(draft.from).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(detail(for: draft))
                                .foregroundStyle(Color.dim).lineLimit(1).font(.caption)
                        }
                        Spacer()
                        if m.posting == draft.id {
                            Text(m.pendingSend == nil ? "Sending…" : "Queued").foregroundStyle(.secondary)
                        } else if draft.attempted == nil {
                            Button("Continue") { m.composing = draft }
                        } else {
                            if draft.missingFromSentAt != nil && draft.accepted == nil {
                                Button("Review Again…") { retrying = draft }.disabled(m.delivery != nil)
                            }
                            Button("Check Sent") { m.checkSent(draft) }.disabled(m.delivery != nil)
                        }
                        Button("Discard…") { removing = draft }.disabled(m.delivery?.draftID == draft.id)
                    }.padding(.vertical, 8)
                    Divider()
                }
            }
        }.frame(height: min(CGFloat(m.visibleDrafts.count) * 76, 182)).padding(.horizontal, 24)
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
