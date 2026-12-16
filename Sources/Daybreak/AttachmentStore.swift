import CoreServices
import DaybreakCore
import Foundation
import UniformTypeIdentifiers

struct MailAttachment: Identifiable, Sendable {
    let account: String
    let message: String
    let part: MailPart
    var connection: Connection?

    var id: String { Data([account, message, part.id, part.name].joined(separator: "\0").utf8).sha256Hex }
    var name: String {
        let leaf = (part.name as NSString).lastPathComponent
            .components(separatedBy: CharacterSet.controlCharacters.union(.init(charactersIn: ":/\\"))).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty, !leaf.hasPrefix("."), leaf.utf8.count <= 240 else { return "Attachment" }
        return leaf
    }
    var type: UTType {
        UTType(filenameExtension: (name as NSString).pathExtension)
            ?? part.contentType.flatMap { UTType(mimeType: $0) } ?? .data
    }
    var photo: Bool { type.conforms(to: .image) && !type.conforms(to: .svg) }
    var automatic: Bool { (photo || type == .pdf) && (1...8_000_000).contains(part.size) && part.decoration != true }
    var size: String { ByteCountFormatter.string(fromByteCount: Int64(part.size), countStyle: .file) }
}

/// Private, session-only LRU. A thumbnail, a preview and a drag share one download.
@MainActor final class AttachmentStore {
    typealias Loader = @Sendable (MailAttachment) async throws -> Data
    private let limit: Int
    private let load: Loader
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Daybreak-" + UUID().uuidString)
    private var pending = [String: Task<URL, Error>]()
    private var entries: [(id: String, url: URL, size: Int)] = []
    private(set) var generation = 0
    private var thumbnails = 0

    convenience init(access: AccountAccess) {
        self.init { attachment in
            if let bytes = attachment.part.bytes { return bytes }
            guard let connection = attachment.connection else { throw Problem("Account disconnected.") }
            let api = try await access.service(for: connection)
            return try await api.download(attachment.part, post: attachment.message)
        }
    }

    init(limit: Int = 100_000_000, load: @escaping Loader) {
        self.limit = limit
        self.load = load
    }

    func clear() {
        generation += 1
        for task in pending.values { task.cancel() }
        pending.removeAll()
        entries.removeAll()
        try? FileManager.default.removeItem(at: root)
    }

    func url(for file: MailAttachment, automatic: Bool = false) async throws -> URL {
        let key = file.id
        let version = generation
        if automatic {
            guard file.automatic else { throw CancellationError() }
            while thumbnails >= 3 { try await Task.sleep(for: .milliseconds(80)) }
        }
        try Task.checkCancellation()
        guard version == generation else { throw CancellationError() }
        if let i = entries.firstIndex(where: { $0.id == key }) {
            let entry = entries.remove(at: i)
            if FileManager.default.fileExists(atPath: entry.url.path) {
                entries.append(entry)
                return entry.url
            }
        }
        if let task = pending[key] { return try await task.value }
        guard file.part.size <= limit else {
            throw Problem("This attachment is too large to preview. Use Save As instead.")
        }
        if automatic { thumbnails += 1 }
        let folder = root.appendingPathComponent(UUID().uuidString)
        let task = Task {
            let bytes = try await load(file)
            try Task.checkCancellation()
            guard bytes.count <= limit else { throw Problem("This file is too large to preview.") }
            let url = folder.appendingPathComponent(file.name)
            do {
                try await Self.write(bytes, to: url, temporary: true)
                try Task.checkCancellation()
                while entries.reduce(bytes.count, { $0 + $1.size }) > limit, !entries.isEmpty {
                    try? FileManager.default.removeItem(at: entries.removeFirst().url.deletingLastPathComponent())
                }
                entries.append((key, url, bytes.count))
                return url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        pending[key] = task
        defer {
            if generation == version { pending[key] = nil }
            if automatic { thumbnails -= 1 }
        }
        return try await task.value
    }

    func save(_ file: MailAttachment, to destination: URL) async throws {
        let version = generation
        let data: Data
        if file.part.size > limit {
            data = try await load(file)
        } else {
            let url = try await url(for: file)
            data = try await Self.read(url)
        }
        guard version == generation else { throw CancellationError() }
        try await Self.write(data, to: destination, temporary: false)
    }

    @concurrent private static func read(_ url: URL) async throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }

    @concurrent private static func write(_ bytes: Data, to url: URL, temporary: Bool) async throws {
        try Task.checkCancellation()
        if temporary {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try (url as NSURL).setResourceValue(
            [
                kLSQuarantineAgentNameKey as String: "Daybreak",
                kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment,
            ],
            forKey: .quarantinePropertiesKey)
    }
}
