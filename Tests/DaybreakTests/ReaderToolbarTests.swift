import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func confirmationsLeaveRoomForTheTitleAndReaderActions() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.open(item.id)
        let full = ReaderToolbar(model: model, compact: false)
        let compact = ReaderToolbar(model: model, compact: true)
        // The same detail width has less available space when the window
        // controls share the toolbar with the title in avatar mode.
        #expect(full.fits(268, detailWidth: 830, titleWidth: 209))
        #expect(full.fits(368, detailWidth: 830, titleWidth: 209))
        #expect(compact.fits(268, detailWidth: 830, titleWidth: 209))
        #expect(!compact.fits(368, detailWidth: 830, titleWidth: 209))
        #expect(!full.fits(268, detailWidth: 690, titleWidth: 327))
        #expect(!full.fits(560, detailWidth: 830, titleWidth: 209))
    }
}

@Test @MainActor func noticeHoverPreservesRemainingTimeAndIgnoresOldViews() async throws {
    try await withInbox { model in
        model.notify("Sync complete")
        let first = try #require(model.toolbarNotice)
        let deadline = try #require(model.noticeDeadline)
        model.setNoticePaused(true, id: first.id, now: deadline - .seconds(2))
        #expect(model.noticeDeadline == nil)
        model.setNoticePaused(true, id: first.id, now: deadline)
        model.setNoticePaused(false, id: first.id, now: deadline + .seconds(8))
        #expect(model.noticeDeadline == deadline + .seconds(10))

        model.notify("Sync complete")
        let next = try #require(model.toolbarNotice)
        #expect(next.id != first.id)
        let nextDeadline = try #require(model.noticeDeadline)
        model.setNoticePaused(true, id: first.id)
        #expect(model.noticeDeadline == nextDeadline)
        model.setNoticePaused(true, id: next.id)
        model.setNoticePaused(false, id: first.id)
        #expect(model.noticeDeadline == nil)
        model.dismissNotice()
        model.setNoticePaused(false, id: next.id)
        #expect(model.noticeDeadline == nil && model.toolbarNotice == nil)
    }
}

@Test @MainActor func dismissingAnArchiveConfirmationKeepsKeyboardUndo() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.move(item, to: .closed)
        let archive = try #require(model.toolbarNotice)
        #expect(archive.symbol == "archivebox.fill" && archive.text == "Moved to Archive")
        #expect(archive.undo != nil)
        model.dismissNotice()
        #expect(model.notice == nil && model.noticeDeadline == nil)
        model.undo()
        #expect(model.lookup(item.id) == item)

        model.snooze(item, until: .now.addingTimeInterval(3600))
        #expect(model.toolbarNotice?.symbol == "clock.fill")
        model.clearSampleNavigation()
        #expect(model.toolbarNotice == nil && model.noticeDeadline == nil)
    }
}
