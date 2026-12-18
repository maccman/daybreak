import Foundation

/// One download and the work that should survive it. All keys here are remote
/// thread IDs until the downloaded items are matched to local arrival IDs.
struct GmailImport {
    let ids: Set<String>
    let limit: Int
    let known: Set<String>
    private let remaining: [String]
    private let processed: Int
    private let older: Bool
    private let historical: Set<String>
    private let starredOnly: Set<String>
    private let arrivals: [String: Set<String>]
    private let sent: [String: Set<String>]

    init(changes: GmailChanges, listedStars: [String], pending: Mailbox.Pending?, known: Set<String>, limit: Int) {
        // Live changes jump the queue. An overlapping star listing must not
        // turn a previously queued delivery into a conditional star import.
        let queued = pending?.ids ?? []
        let ordered = changes.ids.sorted() + changes.starred.sorted() + queued + listedStars
        var seen = Set<String>()
        let queue = ordered.filter { seen.insert($0).inserted }
        self.limit = limit
        self.known = known
        ids = Set(queue.prefix(limit))
        remaining = Array(queue.dropFirst(limit))
        processed = (pending?.processed ?? 0) + ids.count
        older = pending?.older == true
        historical = older ? Set(queued).subtracting(known) : []
        let newStars = changes.starred.union(listedStars).subtracting(queued)
        starredOnly = (pending?.starredOnly ?? []).union(newStars).subtracting(changes.ids)
        arrivals = (pending?.arrivals ?? [:]).merging(changes.arrivals) { $0.union($1) }
        sent = (pending?.sent ?? [:]).merging(changes.sent) { $0.union($1) }
    }

    func checkpoint(started: Date) -> Mailbox.Pending? {
        guard !remaining.isEmpty else { return nil }
        // Message IDs must travel with queued threads across a restart.
        let incoming = arrivals.filter { !ids.contains($0.key) }
        let outgoing = sent.filter { !ids.contains($0.key) }
        let stars = starredOnly.subtracting(ids)
        return .init(
            ids: remaining, initial: older, arrivals: incoming, sent: outgoing.isEmpty ? nil : outgoing,
            starredOnly: stars.isEmpty ? nil : stars, older: older, processed: processed,
            nextBatch: Self.nextDownload(after: limit, started: started))
    }

    static func nextDownload(after count: Int, started: Date) -> Date {
        let batches = ceil(Double(count) / Double(Service.continuationSize))
        return started.addingTimeInterval(Service.continuationInterval * batches)
    }

    /// A label change or different revision is not a delivery. Confirm the
    /// exact message first, even if it also appeared in a background listing.
    func resolve(_ items: [Item], recent: Set<String>) -> (items: [Item], arrivals: Set<String>) {
        var delivered = Set<String>()
        let resolved = items.compactMap { item -> Item? in
            guard case .gmail(let id, _, _, _) = item.destination else { return item }
            let messages = item.posts.last?.mine == true ? sent[id] : arrivals[id]
            if messages?.contains(item.revision) == true {
                delivered.insert(item.id)
                return item
            }
            var item = item
            if recent.contains(id) {
                if item.posts.contains(where: { $0.mail?.hints?.inbox == true }) {
                    item.initialGmailImport = true
                } else {
                    // The thread may have left both folders since the listing.
                    guard item.posts.contains(where: { $0.mine }) else { return nil }
                    item.historyOnly = true
                }
            } else if starredOnly.contains(id), !known.contains(id) {
                guard item.hasStarInInbox else { return nil }
                item.initialGmailImport = true
            } else if historical.contains(id), !item.hasStarInInbox {
                item.historyOnly = true
            }
            return item
        }
        return (resolved, delivered)
    }
}

extension Mailbox.RecentHistory {
    /// Consume spare download slots in Gmail order. A live fetch can overlap
    /// the listing without confirming delivery, so include those IDs as well.
    mutating func takeBatch(live: Set<String>, known: Set<String>, limit: Int) -> Set<String> {
        guard live.count < limit, let ids else { return [] }
        var result = live.intersection(ids).subtracting(known)
        var available = limit - live.count
        var consumed = 0
        for id in ids {
            consumed += 1
            guard !known.contains(id), !live.contains(id) else { continue }
            result.insert(id)
            available -= 1
            if available == 0 { break }
        }
        self.ids = Array(ids.dropFirst(consumed))
        processed += consumed
        return result
    }
}
