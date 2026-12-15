import Foundation

extension Persistence {
    /// Import text only. Never pass a report to a CLI as a command or auto-draft it.
    package func reports() throws -> [URL: Item] {
        let folder = url.deletingLastPathComponent().appendingPathComponent("Reports")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Problem("Daybreak can’t read a linked Reports folder.")
        }
        let files = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey],
            options: .skipsHiddenFiles)
        var found = [URL: Item]()
        for file in files {
            let name = file.lastPathComponent
            let notice = name.matches(#"^notice-[0-9a-fA-F-]{36}\.json$"#)
            guard notice || name.matches(#"^(claude|codex)-[0-9a-fA-F-]{36}\.txt$"#),
                let values = try? file.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey,
                ]),
                values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= 1_000_000,
                let content = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            if notice {
                if let envelope = try? JSONDecoder().decode(AgentNotice.self, from: Data(content.utf8)) {
                    found[file] = try? envelope.item()
                }
                continue
            }
            let parts = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !String(parts[0]).trimmed.isEmpty, !String(parts[1]).trimmed.isEmpty else {
                continue
            }
            let source: Source = name.hasPrefix("claude-") ? .claude : .codex
            let post = Post(source.rawValue, String(parts[1]).trimmed, at: values.creationDate ?? .now, id: name)
            var item = Item(
                id: "report:\(name)", source: source, sender: source.rawValue, title: String(parts[0].prefix(180)),
                context: "Report", posts: [post], destination: .agent)
            item.reason = "Local report for review"
            item.priority = 4
            found[file] = item
        }
        return found
    }
}
