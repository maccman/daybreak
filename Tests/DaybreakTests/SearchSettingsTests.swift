import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".build/all-MiniLM-L6-v2-Q8_0.gguf")

@Test @MainActor func semanticSearchRequiresAnExplicitInstall() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let m = Model(folder: folder)
    #expect(m.semantic == nil && !m.searchInstalled)
    m.save()
    #expect(m.indexJob == nil && m.searchTransfer == nil)
    #expect(
        try await m.localSearch("Parcel", filters: .init(), limit: 10).items.contains { $0.sender == "Parcel Post" })
    m.db.preferences.semanticSearch = true
    m.stop()
    let missing = Model(folder: folder)
    defer { missing.stop() }
    #expect(missing.semantic == nil && !missing.searchInstalled)
    #expect(missing.searchTransfer == nil && missing.indexJob == nil)
    #expect(!FileManager.default.fileExists(atPath: missing.searchFile.url.path))
}

@Test @MainActor func corruptSearchModelDoesNotEnableSearchOrStartAnotherDownload() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let m = Model(folder: folder)
    defer { m.stop() }
    let file = m.searchFile.url
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: m.searchFile.size).write(to: file)
    m.setSemanticSearch(true)
    await m.indexJob?.value
    #expect(m.semantic == nil && m.searchFailure != nil)
    #expect(m.searchTransfer == nil && m.db.preferences.semanticSearch == false)
    await m.removeSearch()
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: fixture.path)), arguments: [true, false])
@MainActor func optionalSearchCanBePausedReopenedAndRemoved(fileMissing: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let m = Model(folder: folder)
    let file = m.searchFile.url
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture, to: file)
    let parcel = try #require(m.db.items.first { $0.sender == "Parcel Post" })
    m.setSemanticSearch(true)
    await m.indexJob?.value
    #expect(m.searchInstalled && m.searchFailure == nil)
    let hits = try await m.localSearch("shipping status", filters: .init(), limit: 12)
    #expect(hits.related[parcel.id] != nil)
    m.stop()
    let cache = try VectorCache(m.store.url)
    #expect(!cache.read(parcel.id).isEmpty)

    let restored = Model(folder: folder)
    #expect(restored.semantic != nil && restored.searchTransfer == nil)
    restored.setSemanticSearch(false)
    #expect(try await restored.localSearch("shipping status", filters: .init(), limit: 12).related.isEmpty)
    restored.stop()
    let paused = Model(folder: folder)
    defer { paused.stop() }
    #expect(paused.semantic == nil && paused.searchInstalled)
    #expect(!cache.read(parcel.id).isEmpty)
    if fileMissing { try FileManager.default.removeItem(at: file) }
    paused.setSemanticSearch(true)
    #expect(paused.searchInstalled == !fileMissing)
    #expect(paused.canRemoveSearch)
    await paused.removeSearch()
    #expect(!paused.canRemoveSearch)
    #expect(!paused.searchInstalled && paused.semantic == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(cache.read(parcel.id).isEmpty)
    #expect(try paused.store.search("Parcel").contains(parcel.id))
    #expect(try paused.writer.load().items.contains { $0.id == parcel.id })
}

@Test func upgradingSettingsPreservesManualSyncAndResetsRetiredChoices() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = InboxWriter(url: folder.appendingPathComponent("inbox.sqlite"))
    var db = Inbox()
    db.preferences.semanticSearch = nil
    db.preferences.refreshSchedule = .minutes(60)
    try writer.save(db)
    let upgraded = try writer.load().preferences
    #expect(upgraded.semanticSearch == false)
    #expect(upgraded.refreshSchedule == .automatic)
    db.preferences.refreshSchedule = .minutes(0)
    try writer.save(db)
    #expect(try writer.load().preferences.refreshSchedule == .minutes(0))
}

@Test @MainActor func failedRemovalDoesNotOfferToReinstallOrDeleteUnrelatedData() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let m = Model(folder: folder)
    defer { m.stop() }
    try FileManager.default.createDirectory(at: m.searchFile.url, withIntermediateDirectories: true)
    let unrelated = m.searchFile.url.appendingPathComponent("keep")
    try Data("keep".utf8).write(to: unrelated)
    await m.removeSearch()
    #expect(m.searchRemovalFailure != nil && m.searchFailure == nil)
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
    m.downloadSearch()
    #expect(m.searchTransfer == nil)
}
