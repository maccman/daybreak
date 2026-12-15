import Foundation

/// Serialize debounced background writes with the checkpoints used by send, import and quit.
package final class InboxWriter: @unchecked Sendable {
    private let io = DispatchQueue(label: "org.daybreak.inbox-writer", qos: .utility)
    private let store: Persistence
    package let url: URL
    package init(url: URL) {
        store = Persistence(url: url)
        self.url = store.url
    }
    package func load() throws -> Inbox { try io.sync { try store.load() } }
    package func save(_ inbox: Inbox) throws { try io.sync { try store.save(inbox) } }
    package func enqueue(_ inbox: Inbox, backup: Bool, onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        io.async { [self] in
            do {
                try store.save(inbox)
                if backup { try snapshotIfDue() }
            } catch {
                let text = error.localizedDescription
                Task { @MainActor in onFailure(text) }
            }
        }
    }
    private var folder: URL { url.deletingLastPathComponent().appendingPathComponent("Backups") }
    private let fm = FileManager.default
    private func files() throws -> [URL] {
        guard fm.fileExists(atPath: folder.path) else { return [] }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Problem("Choose a local backup directory.")
        }
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.matches(#"^inbox-[0-9]+-[0-9a-fA-F-]{36}\.sqlite$"#)
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    package func backups() throws -> [URL] { try io.sync { try files() } }
    package static func date(_ file: URL) -> Date {
        Date(
            timeIntervalSince1970: (Double(file.lastPathComponent.split(separator: "-").dropFirst().first ?? "0") ?? 0)
                / 1000)
    }
    private func snapshotIfDue() throws {
        if let newest = try files().first, Self.date(newest).timeIntervalSinceNow > -86400 { return }
        try snapshot()
    }
    private func snapshot() throws {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing = try files()
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let file = folder.appendingPathComponent("inbox-\(stamp)-\(UUID().uuidString).sqlite")
        let stage = folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: stage) }
        // The sole writer has committed and closed SQLite before this copy (rollback journal mode).
        try fm.copyItem(at: url, to: stage)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
        try fm.moveItem(at: stage, to: file)
        for old in existing.dropFirst(6) { try fm.removeItem(at: old) }
    }
    package func backup(_ inbox: Inbox) throws {
        try io.sync {
            try store.save(inbox)
            try snapshot()
        }
    }
    package func clearBackups() throws {
        try io.sync { for file in try files() { try fm.removeItem(at: file) } }
    }
    package func restore(_ file: URL, current: Inbox) throws -> Inbox {
        try io.sync {
            guard try files().contains(file),
                try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
            else {
                throw Problem("Choose a backup created by Daybreak on this Mac.")
            }
            var restored = try Persistence(url: file).load()
            guard restored.mailbox?.email == current.mailbox?.email, Set(restored.accounts) == Set(current.accounts)
            else {
                throw Problem("Connect the same accounts before restoring this backup.")
            }
            // Keep today's consent and never revive editable copies of messages sent since the backup.
            restored.preferences = current.preferences
            restored.preferences.pausedSources = Set(current.accounts)
            restored.preferences.autoDraft = false
            restored.preferences.selectTriage(.local)
            restored.preferences.triageSources = nil
            restored.teammates = (restored.teammates ?? []).intersection(current.teammates ?? [])
            for draft in current.drafts where draft.attempted != nil { restored.keep(draft) }
            for draft in restored.drafts
            where draft.attempted == nil && current.drafts.allSatisfy({ $0.id != draft.id }) {
                var frozen = draft
                frozen.attempted = .now
                restored.keep(frozen)
            }
            try store.save(current)
            try snapshot()
            try store.save(restored)
            return restored
        }
    }
}
