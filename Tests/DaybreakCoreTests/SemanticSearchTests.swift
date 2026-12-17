import Foundation
import Synchronization
import Testing

@testable import DaybreakCore

final class TestEncoder: SearchEncoder, Sendable {
    let dimensions = 2
    let modelID: String
    let inputs = Mutex<[String]>([])

    init(_ id: String = "test") { modelID = id }

    func vector(for text: String) -> [Float]? {
        inputs.withLock { $0.append(text) }
        if text.contains("invalid") { return [.nan, 0] }
        if text.contains("refund") || text == "money back" { return [3, 0] }
        if text.contains("return") { return [3, 4] }
        return [0, 1]
    }
}

private func thread(_ id: String, _ text: String, account: String = "a@example.org") -> Item {
    var item = Item(
        id: id, source: .gmail, sender: "Store", title: "Order",
        posts: [Post("Store", text, at: .distantPast)],
        destination: .gmail(thread: id, to: account, messageID: id, subject: "Order"))
    item.mailAccount = account
    return item
}

@Test func semanticRankingUsesLiveFiltersAndBestMessagePerThread() async throws {
    var inbox = Inbox()
    var first = thread("a", "return")
    first.posts.append(Post("Store", "refund"))
    first.posts.append(Post("Store", "something else"))
    first.bucket = .closed
    first.unread = false
    first.historyOnly = true
    inbox.items = [
        thread("b", "return"), thread("c", "refund", account: "b@example.org"), first,
        thread("d", "invalid"), thread("e", "unrelated"),
    ]
    let index = ConversationIndex(items: inbox.items, team: [])
    let semantic = SemanticSearch { TestEncoder() }
    try await semantic.update(inbox)
    var filters = InboxFilters()
    filters.mailAccount = first.mailAccount
    let hits = try await semantic.related("money back", in: inbox, index: index, filters: filters)
    #expect(hits.map(\.item.id) == ["a", "b"])
    #expect(hits.first?.match.post.id == first.posts[1].id)
    #expect(try await semantic.related("money back", in: inbox, index: index, scope: .agents).isEmpty)
    #expect(try await semantic.related("money back", in: inbox, index: index, scope: .archive).map(\.item.id) == ["a"])
    filters.unreadOnly = true
    let unread = try await semantic.related("money back", in: inbox, index: index, filters: filters, limit: 1)
    #expect(unread.map(\.item.id) == ["b"])
    let excluded = try await semantic.related("money back", in: inbox, index: index, excluding: ["a", "c"])
    #expect(excluded.map(\.item.id) == ["b"])
    inbox.items = [first]
    inbox.items[0].posts.removeAll()
    #expect(try await semantic.related("money back", in: inbox, index: index).isEmpty)
}

@Test func semanticIndexIsBoundedAndSkipsPrivateFieldsAndStructuredQueries() async throws {
    var inbox = Inbox()
    var item = thread(
        "mail", String(repeating: "hello ", count: 95) + "refund " + String(repeating: "more ", count: 2000))
    item.draft = "draft-secret"
    item.notes = [Post("Daybreak", "note-secret")]
    item.document = "doc-secret"
    item.conversationDrafts = ["a": "team-secret"]
    item.tags = ["tag-secret"]
    inbox.items = [item, Samples.support()]
    inbox.preferences.showSample = false
    let index = ConversationIndex(items: inbox.items, team: [])
    let encoder = TestEncoder()
    let semantic = SemanticSearch { encoder }
    try await semantic.update(inbox)
    for query in ["", "ab", "123456", "from:me", "you@example.org", "\"refund\"", String(repeating: "q", count: 600)] {
        #expect(try await semantic.related(query, in: inbox, index: index).isEmpty)
    }
    let inputs = encoder.inputs.withLock { $0 }
    #expect(SemanticSearch.chunks(item.posts[0], title: item.title).count == 8)
    #expect(inputs.count == 4)  // Repeated passages share a vector.
    #expect(inputs.allSatisfy { !$0.contains("secret") && $0.count <= 490 })
    let results = try await semantic.related("money back", in: inbox, index: index)
    #expect(results.first?.match.excerpt.contains("refund") == true)
    let unavailable = SemanticSearch { nil }
    try await unavailable.update(inbox)
    #expect(try await unavailable.related("money back", in: inbox, index: index).isEmpty)
}

@Test func semanticCacheSurvivesRelaunchAndRejectsObsoleteWrites() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = InboxWriter(url: folder.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    inbox.items = [thread("a", "refund")]
    try writer.save(inbox)
    let initial = TestEncoder()
    let semantic = SemanticSearch { initial }
    try await semantic.update(inbox, writer: writer)
    inbox.items[0].unread = false
    inbox.items[0].draft = "local edit"
    try writer.save(inbox)
    try await semantic.update(inbox, writer: writer)
    #expect(initial.inputs.withLock { $0.count } == 2)
    let cache = try VectorCache(writer.url)
    #expect(cache.read("a").count == 2)
    let restored = TestEncoder()
    let next = SemanticSearch { restored }
    try await next.update(writer.load(), writer: writer)
    #expect(restored.inputs.withLock { $0.isEmpty })
    let index = ConversationIndex(items: inbox.items, team: [])
    #expect(try await next.related("money back", in: inbox, index: index).first?.item.id == "a")
    let upgrade = TestEncoder("new model")
    try await SemanticSearch { upgrade }.update(inbox, writer: writer)
    #expect(upgrade.inputs.withLock { $0.count } == 2)
    inbox.items[0].posts.append(Post("Store", "updated"))
    try writer.save(inbox)
    #expect(cache.read("a").isEmpty)
    try await semantic.update(inbox, writer: writer)
    #expect(initial.inputs.withLock { $0.last } == "Order\nupdated")
    #expect(initial.inputs.withLock { $0.count } == 3)
    try writer.save(inbox)
    #expect(cache.read("a").count == 3)
    let old = inbox
    inbox.items = []
    try writer.save(inbox)
    try await SemanticSearch { TestEncoder() }.update(old, writer: writer)
    try writer.save(inbox)
    #expect(cache.read("a").isEmpty)
}

@Test func legacyAutomaticEmbeddingsAreClearedWithoutAffectingWordSearch() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = InboxWriter(url: folder.appendingPathComponent("inbox.sqlite"))
    var inbox = Inbox()
    inbox.preferences.semanticSearch = nil
    inbox.items = [thread("a", "refund")]
    try writer.save(inbox)
    try await SemanticSearch { TestEncoder() }.update(inbox, writer: writer)
    try writer.save(inbox)
    let cache = try VectorCache(writer.url)
    #expect(!cache.read("a").isEmpty)
    let upgraded = try writer.load()
    #expect(upgraded.preferences.semanticSearch == false)
    #expect(Persistence(url: writer.url).hasEmbeddings)
    try writer.save(upgraded)
    #expect(!Persistence(url: writer.url).hasEmbeddings)
    #expect(cache.read("a").isEmpty)
    #expect(try Persistence(url: writer.url).search("refund").contains("a"))
}

@Test func indexingProgressIncludesCachedMessagesAndCountsIndividualPosts() async throws {
    let index = SemanticSearch { TestEncoder() }
    var inbox = Inbox()
    inbox.items = [thread("a", "refund")]
    try await index.update(inbox)
    var more = thread("b", "flight")
    more.posts.append(Post("Airline", "Delayed"))
    inbox.items.append(more)
    let progress = Mutex<[[Int]]>([])
    try await index.update(inbox) { done, total in
        progress.withLock { $0.append([done, total]) }
    }
    #expect(progress.withLock { $0.first } == [1, 3])
    #expect(progress.withLock { $0.last } == [3, 3])
}
