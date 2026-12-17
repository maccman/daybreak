import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func snoozeRescheduleUndoAndWake() async throws {
    try await withInbox { model in
        let first = try #require(model.rows.first)
        let second = try #require(model.rows.dropFirst().first)
        let early = Date.now.addingTimeInterval(1800)
        let late = early.addingTimeInterval(3600)
        model.open(first.id)
        let opened = try #require(model.item)
        model.snooze(opened, until: late)
        #expect(model.item == nil && !model.rows.contains { $0.id == first.id })
        model.undo()
        #expect(model.item == opened)

        model.snooze(opened, until: late)
        model.snooze(second, until: early)
        model.showMailboxPage(.later)
        #expect(model.rows.map(\.id) == [second.id, first.id])
        #expect(model.rows.first?.unread == false && model.rows.first?.wake == early)
        model.open(second.id)
        let snoozed = try #require(model.item)
        model.snooze(snoozed, until: late.addingTimeInterval(60))
        #expect(model.rows.map(\.id) == [first.id, second.id])
        #expect(model.item?.id == second.id)
        model.undo()
        #expect(model.rows.first == snoozed)

        model.move(snoozed, to: .needs)
        #expect(model.lookup(second.id)?.inInbox == true && model.lookup(second.id)?.wake == nil)
        #expect(model.message == "Moved to Inbox")
        model.undo()
        model.db.wakeDue(early)
        #expect(model.rows.map(\.id) == [first.id])
        let returned = try #require(model.lookup(second.id))
        #expect(returned.inInbox && returned.unread && returned.wake == nil)
    }
}

@Test @MainActor func snoozeRejectsMissingPastAndStaleChoices() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.customSnooze = item
        model.clearSampleNavigation()
        #expect(model.customSnooze == nil)
        model.snooze(item, until: nil)
        model.snooze(item, until: .now.addingTimeInterval(-60))
        #expect(model.lookup(item.id) == item)
        let later = Date.now.addingTimeInterval(3600)
        model.snooze(item, until: later)
        model.snooze(item, until: later.addingTimeInterval(60))
        #expect(model.lookup(item.id)?.wake == later)
        let previous = try #require(model.lookup(item.id))
        model.edit(item.id) { $0.revision += "-new" }
        model.snooze(previous, until: later.addingTimeInterval(120))
        #expect(model.lookup(item.id)?.wake == later)
        model.db.items.removeAll { $0.id == item.id }
        model.snooze(previous, until: later)
        #expect(model.reversal == nil && model.lookup(item.id) == nil)
    }
}
