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
        model.chooseScope(.needs)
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

@Test @MainActor func hiddenGmailCanBeFoundRestoredAndUndone() async throws {
    try await withInbox { model in
        model.db.preferences.showSample = false
        let offer = Item(
            id: "gmail:offer", source: .gmail, sender: "Store", title: "Winter sale",
            posts: [Post("Store", "Shop now. Unsubscribe from Winterland")],
            destination: .gmail(thread: "offer", to: "news@example.org", messageID: "one", subject: "Winter sale"),
            revision: "one")
        model.merge([offer])
        #expect(model.rows.isEmpty && model.overview.unread == 0)
        model.startSearch()
        model.route.query = "Winterland"
        await model.runSearch()
        #expect(model.rows.map(\.id) == [offer.id])
        model.navigate(Route(page: .hidden))
        let hidden = try #require(model.rows.first)
        #expect(hidden.id == offer.id && hidden.unread)
        model.move(hidden, to: .seeing)
        #expect(model.rows.isEmpty && model.overview.unread == 1)
        model.navigate(Route(page: .inbox))
        #expect(model.rows.map(\.id) == [offer.id])
        #expect(model.rows.first?.reason == Triage.moved)
        model.undo()
        #expect(model.route.page == .hidden && model.rows.first == hidden)
        #expect(model.overview.unread == 0)
    }
}

@Test @MainActor func composerShortcutsOpenTheSelectedConversationAndRespectTeamMembership() async throws {
    try await withInbox { model in
        let sample = try #require(model.db.items.first { $0.id == "sample-support" })
        model.focusComposer(for: sample, team: false)
        #expect(model.item?.id == sample.id)
        #expect(model.focusCompose?.audience == .customer(postID: sample.posts[3].id))
        model.focusComposer(for: sample, team: true)
        #expect(model.focusCompose?.audience == .team)
        model.focusCompose = nil
        var solo = sample
        solo.destination = .gmail(thread: "solo", to: "", messageID: "", subject: "")
        model.focusComposer(for: solo, team: true)
        #expect(model.focusCompose == nil)
    }
}

@Test @MainActor func priorityOpensWithAShortListAndRemembersAll() async throws {
    try await withInbox { model in
        model.db.items = []
        model.db.accounts = [.gmail]
        model.db.mailbox = Mailbox(email: "me@example.org", cursor: "1")
        let items = (0..<16).map { i in
            let at = model.clock.addingTimeInterval(-Double(i == 15 ? 864000 : i))
            let subject = "Dinner \(i)"
            var item = Item(
                id: "gmail:\(i)", source: .gmail, sender: "Jamie", title: subject,
                posts: [Post("Jamie", "How are things?", at: at)],
                destination: .gmail(
                    thread: "\(i)", to: "jamie@example.org", messageID: "<\(i)@example.org>", subject: subject),
                revision: "r\(i)")
            item.mailAccount = "me@example.org"
            return item
        }
        model.merge(items, importing: [])
        #expect(model.inboxScope == .priority)
        #expect(model.rows.count == 12 && model.priorityRemainder == 3)
        model.selection = try #require(model.rows.last?.id)
        model.step(1)
        #expect(model.rows.count == 15 && model.selection == model.rows[12].id)
        model.chooseScope(.all)
        #expect(model.rows.count == 16)
        model.chooseScope(.needs)
        model.route = Route()
        #expect(model.inboxScope == .all)
        model.chooseScope(.priority)
        #expect(model.db.mailbox?.preferAll == false)
        #expect(model.rows.count == 12)
    }
}

@Test @MainActor func launchShowsLocalGmailBeforeKeychainAndPausesOnAccessChallenge() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let existing = Model(folder: folder)
    existing.db.accounts = [.gmail]
    existing.useBrandLogos = true
    existing.db.mailbox = Mailbox(email: "me@example.org", cursor: "1")
    existing.db.items = [
        Item(
            id: "gmail:cached", source: .gmail, sender: "Jamie", title: "Lunch",
            posts: [Post("Jamie", "Lunch at noon?", at: .now)],
            destination: .gmail(
                thread: "cached", to: "jamie@example.org", messageID: "<lunch@example.org>", subject: "Lunch"),
            revision: "1")
    ]
    existing.stop()

    let model = Model(folder: folder)
    defer { model.stop() }
    #expect(model.restoringGmail && !model.canCleanUpMail)
    #expect(model.useBrandLogos && !model.photos.useBrandLogos)
    #expect(model.rows.map(\.id) == ["gmail:cached"])
    await model.restoreGmail { source, interactive in
        #expect(source == .gmail && !interactive)
        throw Vault.InteractionRequired()
    }
    #expect(!model.restoringGmail && !model.canCleanUpMail)
    #expect(!model.photos.useBrandLogos)
    #expect(model.syncWarning == .gmail)
    #expect(model.syncStatus(.gmail).contains("Keychain"))
    model.refresh(manual: false)
    #expect(model.syncing.isEmpty)
    #expect(model.rows.map(\.id) == ["gmail:cached"])
}
