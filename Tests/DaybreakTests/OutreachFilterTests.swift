import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

@Test @MainActor func localReviewLeavesUnavailableMailVisibleAndRespectsManualRecovery() async throws {
    try await withInbox { model in
        let account = "me@example.org"
        model.db.mailboxes = [Mailbox(email: account, cursor: "1")]
        model.db.preferences.selectTriage(.api)
        model.db.preferences.triageSources = [.local]
        var post = Post("Chris", "We are raising a seed round. Interested in a demo?")
        post.mail = Envelope(
            from: "chris@example.org", to: [account], cc: [], replyTo: [], messageID: "", references: [],
            attachments: [MailPart(id: "pdf", name: "deck.pdf", size: 8)])
        var mail = Item(
            id: model.db.mailboxes[0].threadID("pitch"), source: .gmail, sender: "Chris", title: "Introduction",
            posts: [post],
            destination: .gmail(thread: "pitch", to: "chris@example.org", messageID: "", subject: "Introduction"),
            revision: post.id)
        mail.mailAccount = account
        mail.mailSignals = MailSignals(request: 0.9, response: 0)
        model.db.merge([mail])
        #expect(model.outreachScan == nil)
        model.db.preferences.triageSources = [.local, .gmail]
        #expect(model.outreachScan != nil)
        await model.reviewOutreach(available: false) { _ in
            Issue.record("Model unavailable")
            return true
        }
        await model.reviewOutreach(available: true) { _ in throw Problem("Could not classify") }
        #expect(model.lookup(mail.id)?.inInbox == true)
        await model.reviewOutreach(available: true) { text in
            #expect(text == "Introduction\n\nWe are raising a seed round. Interested in a demo?")
            return true
        }
        let pitch = try #require(model.lookup(mail.id))
        #expect(pitch.bucket == .promotions)
        model.showMailboxPage(.hidden)
        #expect(!model.rows.contains { $0.id == mail.id })
        model.showMailboxPage(.promotions)
        #expect(model.rows.contains { $0.id == mail.id })
        model.chooseScope(.all)
        #expect(!model.rows.contains { $0.id == mail.id })
        model.move(pitch, to: .seeing)
        await model.reviewOutreach(available: true) { _ in
            Issue.record("Already restored")
            return true
        }
        #expect(model.rows.contains { $0.id == mail.id })
    }
}
