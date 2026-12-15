import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

@MainActor private func withInbox(_ run: (Model) async throws -> Void) async rethrows {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = Model(folder: folder)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    try await run(model)
}

@Test @MainActor func navigationTracksReadFlagsAndUndo() async throws {
    try await withInbox { model in
        let unread = model.overview.unread
        let row = try #require(model.rows.first { $0.unread })
        model.open(row.id)
        #expect(model.item?.unread == false)
        #expect(model.overview.unread == unread - 1)
        model.back()
        #expect(model.activeID == row.id && model.item == nil)
        model.forward()
        #expect(model.item?.id == row.id)
        let current = try #require(model.item)
        model.move(current, to: .closed)
        #expect(!model.rows.contains { $0.id == row.id })
        model.undo()
        #expect(model.item == current)
        model.back()
        model.route.filters.unreadOnly = true
        #expect(model.rows.count == unread - 1)
        model.route.needsOnly = true
        #expect(model.rows.allSatisfy { $0.unread && $0.bucket == .needs })
    }
}

@Test @MainActor func editsFollowStableIDsAcrossReorderingAndRemoval() async throws {
    try await withInbox { model in
        let row = try #require(model.rows.first)
        #expect(model.lookup(row.id) == row)
        model.db.items.reverse()
        model.write("Only this draft", for: row.id)
        model.navigate(Route(page: .workspace))
        #expect(model.rows.filter { $0.draft == "Only this draft" }.map(\.id) == [row.id])
        model.db.items.removeAll { $0.id == row.id }
        let remaining = model.db.items
        model.write("Stale editor", for: row.id)
        #expect(model.db.items == remaining)
        #expect(model.lookup(row.id) == nil)
    }
}

@Test @MainActor func searchAndBadgesFollowTheLiveInbox() async throws {
    try await withInbox { model in
        let row = try #require(model.rows.first)
        model.write("Quicksilver", for: row.id)
        model.startSearch()
        model.route.query = "icksilv"
        await model.runSearch()
        #expect(model.rows.map(\.id) == [row.id])
        model.write("Changed", for: row.id)
        #expect(model.searching)
        await model.runSearch()
        #expect(model.rows.isEmpty && !model.searching)
        model.db.preferences.showSample = false
        #expect(model.overview.unread == 0 && model.overview.followUps.isEmpty)
        model.back()
        #expect(model.rows.isEmpty)
    }
}
