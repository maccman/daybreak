import SwiftUI
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func cleanupChangesOnlyTheBodyAndUndoRestoresItExactly() async {
    await withInbox { m in
        var draft = MailDraft()
        draft.to = "sam@example.com"
        draft.cc = "maya@example.com"
        draft.subject = "Slides"
        draft.text = "hey sam\n\nill send teh deck by noon  "
        draft.files = [MailFile(name: "deck.txt", data: Data("file".utf8))]
        draft.record.asks = [Ask(owner: draft.to, title: "Review slides")]
        m.composing = draft
        let text = Binding(get: { m.composing?.text ?? "" }, set: { m.composing?.text = $0 })
        let cleanup = ComposerCleanup()
        let result = "Hey Sam, I’ll send the deck by noon."
        cleanup.perform(on: text) { _ in result }
        #expect(cleanup.running)
        await cleanup.job?.value
        cleanup.textChanged(text.wrappedValue)
        #expect(cleanup.state == .undo(original: draft.text, result: result))
        var expected = draft
        expected.text = result
        #expect(m.composing == expected)
        cleanup.perform(on: text) { _ in
            Issue.record("Undo called the CLI")
            return ""
        }
        #expect(m.composing == draft && cleanup.state == .idle && m.pendingSend == nil)
    }
}

@Test @MainActor func cleanupDropsCancelledAndStaleResults() async throws {
    try await withInbox { m in
        var draft = MailDraft()
        draft.text = "original"
        m.composing = draft
        let text = Binding(get: { m.composing?.text ?? "" }, set: { m.composing?.text = $0 })
        let cleanup = ComposerCleanup()
        cleanup.perform(on: text) { _ in "late result" }
        text.wrappedValue = "still typing"
        await cleanup.job?.value
        #expect(text.wrappedValue == "still typing" && cleanup.state == .idle)

        cleanup.perform(on: text) { _ in "cancelled result" }
        let first = try #require(cleanup.job)
        cleanup.perform(on: text) { _ in "cancel" }
        #expect(first.isCancelled && cleanup.state == .idle)
        cleanup.perform(on: text) { _ in "new result" }
        await first.value
        await cleanup.job?.value
        #expect(text.wrappedValue == "new result")
        text.wrappedValue = "edited again"
        cleanup.textChanged(text.wrappedValue)
        #expect(cleanup.state == .idle)

        cleanup.perform(on: text) { _ in throw Problem("CLI unavailable") }
        await cleanup.job?.value
        #expect(cleanup.state == .failed("CLI unavailable") && text.wrappedValue == "edited again")
        cleanup.perform(on: text) { $0 }
        await cleanup.job?.value
        #expect(cleanup.state == .unchanged && !cleanup.running)
    }
}

@Test @MainActor func cleanupOfNextMessageCannotChangePendingDelivery() async throws {
    try await withInbox { m in
        var item = Samples.support()
        item.write("Ready to send", for: .team)
        m.db.items = [item]
        m.open(item.id)
        let draft = try m.db.conversation(for: item).draft(for: .team)
        try m.queueSend(draft)
        let pending = try #require(m.pendingSend)
        defer { m.undoSend(pending.id) }
        let next = m.nextMessage(after: pending.outgoing)
        next.wrappedValue = "second message"
        let cleanup = ComposerCleanup()
        cleanup.perform(on: next) { _ in "Second message." }
        await cleanup.job?.value
        #expect(next.wrappedValue == "Second message.")
        #expect(m.pendingSend?.message.text == "Ready to send")
        #expect(m.item?.text(for: .team) == "Ready to send")
    }
}
