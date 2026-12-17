import Foundation

/// Serialize debounced background writes with the checkpoints used by send, import and quit.
package final class InboxWriter: @unchecked Sendable {
    private let io = DispatchQueue(label: "org.daybreak.inbox-writer", qos: .utility)
    private let store: Persistence
    let url: URL
    package init(url: URL) {
        self.url = url
        store = Persistence(url: url)
    }
    package func load() throws -> Inbox { try io.sync { try store.load() } }
    package func save(_ inbox: Inbox) throws { try io.sync { try store.save(inbox) } }
    // Cache misses are recoverable. They must never stop inbox saves or literal search.
    func cache(_ batch: [VectorCache.Entry]) {
        io.async { [self] in try? store.cache(batch) }
    }

    package func clearEmbeddings() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            io.async { [self] in continuation.resume(with: Result { try store.clearEmbeddings() }) }
        }
    }

    package func enqueue(_ inbox: Inbox, onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        io.async { [self] in
            do {
                try store.save(inbox)
            } catch {
                let text = error.localizedDescription
                Task { @MainActor in onFailure(text) }
            }
        }
    }
}
