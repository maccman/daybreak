import DaybreakCore
import Foundation

extension Model {
    var canPrepareMail: Bool {
        writable && !restoringGmail && !photos.loading
            && db.activeMailboxes.contains { !keychainRequired.contains($0.id) }
    }

    struct MailReview: Equatable {
        let engine: TriageEngine
        let accounts: Set<String>

        func includes(_ item: Item, in window: ClosedRange<Date>) -> Bool {
            guard let account = item.mailAccount else { return false }
            return accounts.contains(account) && window.contains(item.date)
        }
    }

    // A full scan is needed on launch, enable, resume or recovery, even if Gmail
    // has no changes. Ordinary imports append just their new rows below.
    var mailReview: MailReview? {
        guard canPrepareMail, db.preferences.triage.runsOnMac, db.canTriageExistingMail,
            decisions.retryAfter <= clock
        else { return nil }
        let ready = db.activeMailboxes.filter { !keychainRequired.contains($0.id) }
        return MailReview(engine: db.preferences.triage, accounts: Set(ready.map(\.email)))
    }

    // A batch can arrive between UI clock ticks. Capture the actual end once
    // per scan so newly downloaded threads qualify, but future timestamps don't.
    private var reviewWindow: ClosedRange<Date> {
        let end = Date.now
        return end.addingTimeInterval(-30 * 86400)...end
    }

    func prepareMail() async {
        // Stop must survive a new sync. Starting a manual subset must not
        // change the task identity and enqueue the rest of the inbox.
        guard let review = mailReview, decisions.existingMail?.stopped != true else { return }
        let window = reviewWindow
        let inputs = await db.existingMail(contacts: [], automaticSince: window.lowerBound)
        guard !Task.isCancelled, review == mailReview else { return }
        let eligible = inputs.filter { input in
            guard let item = lookup(input.id) else { return false }
            return review.includes(item, in: window)
        }
        if !eligible.isEmpty { try? triageExistingMail(eligible, automatic: true) }
    }

    func integrate(_ batch: MailBatch) {
        let mailbox = batch.mailbox
        guard db.mailbox(for: mailbox.id)?.email == mailbox.email else { return }
        db.updateMailbox(mailbox)
        mergeMail(batch.items, arrivals: batch.arrivals, initial: batch.initial)
    }

    func mergeMail(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        var archives: [(id: String, draft: MailDraft)] = []
        for draft in db.drafts where draft.attempted != nil {
            if let matched = items.first(where: {
                $0.mailAccount == draft.from && $0.posts.contains(where: draft.matches)
            }) {
                // Sync can find the sent copy while the delivery task is still fetching the thread.
                if delivering?.message.id == draft.id { delivering?.reconciled = true }
                db.outbox?.removeAll { $0.id == draft.id }
                if draft.archiveAfterSend == true {
                    archives.append((draft.intent?.root ?? db.threadID(for: draft) ?? matched.id, draft))
                }
                if let intent = draft.intent {
                    edit(intent.root) { root in
                        if root.text(for: intent.audience) == draft.text { root.write("", for: intent.audience) }
                    }
                    if let delivering, delivering.message.id == draft.id {
                        continueWriting(after: delivering, in: intent.root)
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
        merge(items, arrivals: arrivals, initial: initial)
        // Merging a new revision can reopen a thread. Archive only if the confirmed
        // send is still the last message, including any linked team discussion.
        for (id, draft) in archives {
            guard let root = lookup(id), root.mailAccount == draft.from,
                let latest = conversations.latest(in: root), draft.matches(latest)
            else { continue }
            archiveSent(root)
            if firstMessage?.message.id == draft.id { notify("Sent and archived in Daybreak") }
        }
    }

    func merge(_ items: [Item], arrivals: Set<String>? = nil, initial: Bool = false) {
        let contacts = items.contains { $0.source == .gmail } ? Set(photos.contacts.map(\.email)) : []
        // A reply can be scored before the teammate is added. Confirming its
        // delivery should surface the parent without queuing a second review.
        let listedArrivals = (arrivals ?? []).filter { lookup($0)?.initialGmailImport == true }
        var confirmed = [String]()
        let changed = Set(
            db.merge(items, contacts: contacts, arrivals: arrivals ?? [], initial: initial) {
                confirmed.append($0)
            })
        // A listing may have been classified before Gmail history confirmed its delivery.
        if !confirmed.isEmpty { messageHooks.enqueue(confirmed, in: self) }
        let activity = changed.union(listedArrivals.filter { lookup($0)?.initialGmailImport != true })
        guard !activity.isEmpty else { return }
        let index = conversations
        var parents = [String: Bool]()
        for id in activity {
            guard let parent = index.parent[id], let child = lookup(id), child.historyOnly != true,
                initial || child.initialGmailImport != true, child.posts.last?.mine == false
            else { continue }
            // An imported discussion is part of the initial page. A later team
            // reply brings its parent back even when the parent revision is unchanged.
            parents[parent] = parents[parent] == true || child.initialGmailImport != true
        }
        for (id, hasNewReply) in parents {
            decisions.cancel(id: id)
            edit(id) { $0.receiveTeamReply(isNew: hasNewReply) }
        }
        let roots = changed.filter { index.parent[$0] == nil }
        let delivered = arrivals.map { roots.intersection($0) } ?? roots
        let eligible = roots.filter { index.discussions[$0] == nil }
        classify(eligible.intersection(delivered))
        if let review = mailReview, decisions.existingMail?.stopped != true {
            // The 30-day download mixes imported threads with live arrivals.
            // Only the first page of the connection has batch.initial set.
            let window = reviewWindow
            let history = eligible.subtracting(delivered).compactMap(lookup).filter {
                $0.initialGmailImport == true && review.includes($0, in: window)
            }
            .sorted { $0.date > $1.date }
            let inputs = history.compactMap { db.candidate($0) }
            if !inputs.isEmpty { try? triageExistingMail(inputs, automatic: true) }
        }
    }
}
