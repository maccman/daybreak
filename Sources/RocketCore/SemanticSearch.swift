import Accelerate
import Foundation

/// Created and used only on the index actor. A missing encoder leaves word search intact.
package protocol SearchEncoder: AnyObject {
    var modelID: String { get }
    var dimensions: Int { get }
    func vector(for text: String) -> [Float]?
}

package struct RelatedMessage: Sendable {
    package let post: Post
    package let excerpt: String
}

/// The inbox owns visibility, account boundaries and links. This projection owns
/// only per-message passages. Reuse the same vectors when a discussion is relinked.
package actor SemanticSearch {
    private struct Passage {
        let post: Int
        let excerpt: String
        let key: String
        let vector: [Float]
    }

    private struct Document {
        let title: String
        let posts: [Post]
        let passages: [Passage]

        func matches(_ item: Item) -> Bool { title == item.title && posts == item.posts }
    }

    private let load: @Sendable () -> (any SearchEncoder)?
    private lazy var encoder = load()
    package var available: Bool { encoder != nil }
    private var documents: [String: Document] = [:]

    package init(load: @escaping @Sendable () -> (any SearchEncoder)?) {
        self.load = load
    }

    // Readable bodies skip quoted chains and signatures. Bound work on newsletters
    // and logs, overlap at word boundaries, and keep a real excerpt for the reader.
    static func chunks(_ post: Post, title: String, first: Bool = false) -> [(text: String, excerpt: String)] {
        let subject = String(decoding: (post.subject ?? title).utf8.prefix(160), as: UTF8.self).singleLine
        let body = String(decoding: post.readableText.utf8.prefix(4096), as: UTF8.self).singleLine
        if body.isEmpty { return subject.isEmpty ? [] : [(subject, subject)] }
        var chunks = [(String, String)]()
        var rest = body[...]
        while !rest.isEmpty && chunks.count < 8 {
            var chunk = rest.prefix(480)
            if chunk.endIndex != body.endIndex, let space = chunk.lastIndex(of: " "), chunk[..<space].count >= 320 {
                chunk = chunk[..<space]
            }
            let text = chunks.isEmpty && !subject.isEmpty ? subject + "\n" + chunk : String(chunk)
            chunks.append((text, String(chunk.prefix(160))))
            if chunk.endIndex == body.endIndex { break }
            let overlap = chunk.suffix(64)
            rest = body[(overlap.firstIndex(of: " ") ?? chunk.endIndex)...].drop(while: \.isWhitespace)
        }
        // A short sender/subject pair is often the best description of a
        // receipt or delivery. Keep it separate from the body and its footer.
        if first && !subject.isEmpty {
            let author = String(decoding: post.author.utf8.prefix(120), as: UTF8.self).singleLine
            chunks.append((author + "\n" + subject, String(body.prefix(160))))
        }
        return chunks
    }

    private func normalized(_ vector: [Float]?, dimensions: Int) -> [Float]? {
        guard let vector, vector.count == dimensions else { return nil }
        let length = sqrt(vDSP.dot(vector, vector))
        guard length.isFinite, length > 0 else { return nil }
        return vDSP.divide(vector, length)
    }

    private func restore(_ data: Data?, dimensions: Int) -> [Float]? {
        guard let data, data.count == dimensions * MemoryLayout<Float>.size else { return nil }
        var vector = [Float](repeating: 0, count: dimensions)
        _ = vector.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        guard abs(vDSP.dot(vector, vector) - 1) < 0.001 else { return nil }
        return vector
    }

    /// Yield between forward passes so queries can use an incomplete index.
    package func update(
        _ inbox: Inbox, writer: InboxWriter? = nil,
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async throws {
        try Task.checkCancellation()
        var current = Set<String>()
        var pending: [Int] = []
        var total = 0
        var done = 0
        for (i, item) in inbox.items.enumerated() where !item.sample || inbox.preferences.showSample {
            current.insert(item.id)
            total += item.posts.count
            if documents[item.id]?.matches(item) == true {
                done += item.posts.count
            } else {
                pending.append(i)
            }
        }
        for id in documents.keys where !current.contains(id) { documents[id] = nil }
        pending.sort { inbox.items[$0].date > inbox.items[$1].date }
        guard !pending.isEmpty, let encoder else { return }
        await progress(done, total)
        let cache = writer.flatMap { try? VectorCache($0.url) }
        var batch: [VectorCache.Entry] = []
        defer { if !batch.isEmpty { writer?.cache(batch) } }
        var last = ContinuousClock.now
        for (offset, position) in pending.enumerated() {
            let item = inbox.items[position]
            try Task.checkCancellation()
            let saved = cache?.read(item.id) ?? [:]
            var vectors = [String: [Float]]()
            for passage in documents[item.id]?.passages ?? [] { vectors[passage.key] = passage.vector }
            var passages: [Passage] = []
            var changed = false
            for (i, post) in item.posts.enumerated() {
                for chunk in Self.chunks(post, title: item.title, first: i == 0) {
                    await Task.yield()
                    try Task.checkCancellation()
                    let key = Data((encoder.modelID + "\n" + chunk.text).utf8).sha256Hex
                    let vector: [Float]
                    if let cached = vectors[key] ?? restore(saved[key], dimensions: encoder.dimensions) {
                        vector = cached
                    } else {
                        guard let value = normalized(encoder.vector(for: chunk.text), dimensions: encoder.dimensions)
                        else { continue }
                        vector = value
                        changed = true
                    }
                    vectors[key] = vector
                    passages.append(Passage(post: i, excerpt: chunk.excerpt, key: key, vector: vector))
                }
            }
            documents[item.id] = Document(title: item.title, posts: item.posts, passages: passages)
            if writer != nil, changed || saved.isEmpty {
                var data = [String: Data]()
                for passage in passages { data[passage.key] = passage.vector.withUnsafeBytes { Data($0) } }
                if let blob = try? PropertyListEncoder().encode(data) {
                    batch.append(.init(id: item.id, title: item.title, posts: item.posts, data: blob))
                }
                if batch.count >= 32 {
                    writer?.cache(batch)
                    batch.removeAll()
                }
            }
            done += item.posts.count
            if offset + 1 == pending.count || last.duration(to: .now) >= .seconds(1) {
                await progress(done, total)
                last = .now
            }
        }
    }

    package func related(
        _ query: String, in inbox: Inbox, index: ConversationIndex, filters: InboxFilters = .init(),
        scope: InboxSearch.Scope = .all, excluding: Set<String> = [], limit: Int = 12
    ) throws -> [(item: Item, match: RelatedMessage)] {
        try Task.checkCancellation()
        let text = query.trimmed
        // Preserve address, operator, code and quoted lookups as literal searches.
        guard limit > 0, !documents.isEmpty, text.utf8.count <= 512,
            text.lazy.filter(\.isLetter).prefix(3).count == 3,
            !text.contains(where: { "@:\"".contains($0) }), let encoder,
            let queryVector = normalized(encoder.vector(for: text), dimensions: encoder.dimensions)
        else { return [] }

        var hits: [(item: Item, match: RelatedMessage, score: Float)] = []
        for item in inbox.items {
            try Task.checkCancellation()
            guard inbox.isVisible(item, index: index), scope.includes(item), filters.matches(item),
                !excluding.contains(item.id)
            else { continue }
            var best: RelatedMessage?
            // Nearest neighbors alone always return something, even for nonsense.
            var score: Float = 0.36
            func consider(_ thread: Item) {
                guard let document = documents[thread.id], document.matches(thread) else { return }
                for passage in document.passages {
                    let similarity = vDSP.dot(queryVector, passage.vector)
                    if similarity > score {
                        score = similarity
                        best = RelatedMessage(post: thread.posts[passage.post], excerpt: passage.excerpt)
                    }
                }
            }
            consider(item)
            if let linked = index.discussions[item.id] {
                for thread in linked { consider(thread) }
            }
            if let best { hits.append((item, best, score)) }
        }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.match.post.date != $1.match.post.date { return $0.match.post.date > $1.match.post.date }
            return $0.item.id < $1.item.id
        }
        return hits.prefix(min(12, limit)).map { ($0.item, $0.match) }
    }
}
