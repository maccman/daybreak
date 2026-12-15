import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private func file(_ id: String, name: String = "Sample.pdf", size: Int = 3) -> MailAttachment {
    MailAttachment(account: "me@example.org", message: "post", part: MailPart(id: id, name: name, size: size))
}

private actor Downloads {
    var count = 0
    func data() async throws -> Data {
        count += 1
        try await Task.sleep(for: .milliseconds(12))
        return Data("PDF".utf8)
    }
}

@Test @MainActor func previewsCoalesceEvictAndSaveIndependentCopies() async throws {
    let server = Downloads()
    let store = AttachmentStore(limit: 5) { _ in try await server.data() }
    defer { store.clear() }
    let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: target) }
    let first = file("one", name: "../../invoice.pdf")
    async let preview = store.url(for: first)
    async let thumbnail = store.url(for: first, automatic: true)
    let (a, b) = try await (preview, thumbnail)
    #expect(a == b && a.lastPathComponent == "invoice.pdf")
    #expect(await server.count == 1)
    try await store.save(first, to: target)
    #expect(await server.count == 1)
    let second = try await store.url(for: file("two", name: "invoice.pdf"))
    #expect(!FileManager.default.fileExists(atPath: a.path))
    #expect(FileManager.default.fileExists(atPath: second.path))
    store.clear()
    #expect(!FileManager.default.fileExists(atPath: second.path))
    #expect(try Data(contentsOf: target) == Data("PDF".utf8))
    #expect(file("bad", name: "..").name == "Attachment")
}

@Test @MainActor func scrollNeverFetchesArchivesOrLargeFilesAndClearCancelsDownloads() async throws {
    let server = Downloads()
    let store = AttachmentStore { _ in try await server.data() }
    defer { store.clear() }
    for blocked in [file("large", size: 8_000_001), file("zip", name: "work.zip")] {
        await #expect(throws: CancellationError.self) { try await store.url(for: blocked, automatic: true) }
    }
    #expect(await server.count == 0)
    let task = Task { try await store.url(for: file("pdf")) }
    while await server.count == 0 { await Task.yield() }
    store.clear()
    await #expect(throws: CancellationError.self) { try await task.value }
}
