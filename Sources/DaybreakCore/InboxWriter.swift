import Foundation

/// Serialize debounced background writes with the checkpoints used by send, import and quit.
package final class InboxWriter: @unchecked Sendable {
    private let io = DispatchQueue(label: "org.daybreak.inbox-writer", qos: .utility)
    private let store: Persistence
    package init(url: URL) {
        store = Persistence(url: url)
    }
    package func load() throws -> Inbox { try io.sync { try store.load() } }
    package func save(_ inbox: Inbox) throws { try io.sync { try store.save(inbox) } }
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
