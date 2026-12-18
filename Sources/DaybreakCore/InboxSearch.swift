import Foundation

/// One ordered snapshot per inbox generation. A query stops at the end of its page.
/// SQLite's prefix index cannot rule out mid-word matches or changes still awaiting a save.
package actor InboxSearch {
    package enum Scope: Sendable {
        case all, people, agents, archive

        func includes(_ item: Item) -> Bool {
            switch self {
            case .all: true
            case .people: !item.source.agent
            case .agents: item.source.agent
            case .archive: item.bucket == .closed
            }
        }
    }

    private struct Row {
        let position: Int
        let date: Date
        let text: FoldedText
        let discussions: [FoldedText]

        func matches(_ terms: [FoldedText]) -> Bool {
            // All terms must occur in the same thread, even when several threads share a row.
            terms.allSatisfy(text.contains) || discussions.contains { terms.allSatisfy($0.contains) }
        }
    }

    #if INBOX_BENCHMARK
        package private(set) var rebuilds = 0
    #endif
    private var generation: Int?
    private var rows: [Row] = []
    package init() {}

    private func rebuild(inbox: Inbox, index: ConversationIndex) throws -> [Row] {
        let links = index.parent.isEmpty ? nil : index
        var snapshot: [Row] = []
        snapshot.reserveCapacity(inbox.items.count)
        for (position, item) in inbox.items.enumerated() {
            try Task.checkCancellation()
            guard inbox.isVisible(item, index: links) else { continue }
            let linked = links?.discussions[item.id] ?? []
            snapshot.append(
                Row(
                    position: position, date: links?.latestDate(in: item) ?? item.date,
                    text: FoldedText(item.searchText), discussions: linked.map { FoldedText($0.searchText) }))
        }
        snapshot.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return inbox.items[lhs.position].id < inbox.items[rhs.position].id
        }
        try Task.checkCancellation()
        return snapshot
    }

    package func find(
        _ query: String, in inbox: Inbox, generation: Int,
        filters: InboxFilters = .init(), index: ConversationIndex, limit: Int = 100, scope: Scope? = nil
    ) throws -> [Item] {
        try Task.checkCancellation()
        let terms = query.split(whereSeparator: \.isWhitespace).map { FoldedText(String($0)) }
        guard !terms.isEmpty || scope != nil, limit > 0 else { return [] }
        if self.generation != generation {
            rows = try rebuild(inbox: inbox, index: index)
            #if INBOX_BENCHMARK
                rebuilds += 1
            #endif
            self.generation = generation
        }

        var result: [Item] = []
        result.reserveCapacity(min(limit, rows.count))
        for row in rows {
            try Task.checkCancellation()
            let item = inbox.items[row.position]
            guard scope?.includes(item) != false, filters.matches(item), row.matches(terms) else { continue }
            result.append(inbox.items[row.position])
            if result.count == limit { break }
        }
        return result
    }
}
