import DaybreakCore
import DaybreakMetal
import Foundation

// Refresh a running query as the index fills without clearing its current selection.
struct SearchRefresh<Request: Equatable>: Equatable {
    let request: Request
    let revision: Int
}

extension Model {
    static func bundledSearch() -> SemanticSearch {
        SemanticSearch {
            guard let file = Bundle.main.url(forResource: MiniLM.fileName, withExtension: nil) else { return nil }
            return MiniLM(file: file)
        }
    }

    func indexMessages() async {
        let generation = dbGeneration
        do {
            try await semantic.update(db, writer: writable ? writer : nil) { [weak self] done, total in
                await self?.indexProgress(done, total, generation: generation)
            }
            guard generation == dbGeneration else { return }
            indexing = nil
            // The preceding pass may have completed its last document just as
            // a read flag changed, invalidating only its progress callback.
            if searchRevision == 0 { searchRevision = 1 }
        } catch is CancellationError {} catch { indexing = nil }
    }

    private func indexProgress(_ done: Int, _ total: Int, generation: Int) {
        guard generation == dbGeneration else { return }
        indexing = done < total ? (done, total) : nil
        searchRevision &+= 1
    }

    struct LocalResults {
        var items: [Item]
        var related: [String: RelatedMessage] = [:]
    }

    /// Append only after all literal results fit. A semantic hit never takes
    /// a sender's place, changes the order of paged results or repeats a thread.
    func localSearch(
        _ query: String, filters: InboxFilters, limit: Int, scope: InboxSearch.Scope? = nil
    ) async throws -> LocalResults {
        let inbox = db
        let index = conversations
        let words = try await finder.find(
            query, in: inbox, generation: dbGeneration, filters: filters, index: index, limit: limit, scope: scope)
        var result = LocalResults(items: words)
        // Model startup must never hold up a literal lookup.
        guard searchRevision > 0, !query.isEmpty, words.count < limit else { return result }
        let additional = try await semantic.related(
            query, in: inbox, index: index, filters: filters, scope: scope ?? .all,
            excluding: Set(words.map(\.id)), limit: limit - words.count)
        for (item, match) in additional {
            result.items.append(item)
            result.related[item.id] = match
        }
        return result
    }
}
