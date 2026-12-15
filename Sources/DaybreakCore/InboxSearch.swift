import Darwin
import Foundation

/// Keep the immutable thread snapshot and substring fallback off the UI actor.
/// The database index can lag behind unsaved edits. Check those against current text.
package actor InboxSearch {
    private var generation: Int?
    private var text: [String: Data] = [:]
    private var positions: [String: Int] = [:]
    package init() {}

    package func find(
        _ query: String, in inbox: Inbox, generation: Int, database: URL?,
        filters: InboxFilters = .init(), index: ConversationIndex, limit: Int = 100
    ) throws -> [Item] {
        let words = query.lowercased().precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).map {
            Data($0.utf8)
        }
        guard !words.isEmpty else { return [] }
        if self.generation != generation {
            var values: [String: Data] = [:]
            var ids: [String: Int] = [:]
            for (n, item) in inbox.items.enumerated() {
                try Task.checkCancellation()
                ids[item.id] = n
                values[item.id] = Data(item.searchText.lowercased().precomposedStringWithCanonicalMapping.utf8)
            }
            self.generation = generation
            text = values
            positions = ids
        }
        try Task.checkCancellation()
        let hits = database.flatMap { try? Persistence(url: $0).search(query) } ?? []
        var found = Set<String>()
        // Validate FTS matches against live text, then cover partial tokens and unsaved edits.
        // Compare normalized UTF-8 bytes, including any embedded NULs in message content.
        func check(_ id: String) throws {
            try Task.checkCancellation()
            guard let value = text[id], !value.isEmpty else { return }
            let matches = value.withUnsafeBytes { buffer in
                words.allSatisfy { word in
                    word.withUnsafeBytes { part in
                        memmem(buffer.baseAddress!, buffer.count, part.baseAddress!, part.count) != nil
                    }
                }
            }
            if matches { found.insert(index.parent[id] ?? id) }
        }
        for id in hits { try check(id) }
        for id in text.keys where !hits.contains(id) { try check(id) }
        let matches = found.compactMap { id -> Item? in
            guard let n = positions[id] else { return nil }
            let item = inbox.items[n]
            guard (inbox.preferences.showSample || !item.sample) && filters.matches(item) else { return nil }
            return item
        }
        return Array(
            matches.sorted { a, b in
                let x = index.latest(in: a)?.date ?? a.date
                let y = index.latest(in: b)?.date ?? b.date
                return x == y ? a.id < b.id : x > y
            }.prefix(limit))
    }
}
