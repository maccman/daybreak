import Foundation
import Testing

@testable import RocketCore

private func introduction() -> MailDraft {
    var draft = MailDraft()
    draft.to = "sam@example.org, riley@example.org"
    draft.text = "Sam, introducing you to Riley who comes highly recommended by Taylor."
    return draft
}

@Test func subjectSuggestionSurvivesSavingAndReachesTheOutgoingHeader() async throws {
    var draft = introduction()
    let input = try #require(SubjectInput(draft))
    let subject = await input.suggestion(available: true, delay: .zero) { _ in
        " Subject: “Introducing   Sam and Riley” "
    }
    input.apply(try #require(subject), to: &draft)
    let saved = try JSONDecoder().decode(MailDraft.self, from: JSONEncoder().encode(draft))
    #expect(saved.subject.isEmpty && saved.conversationSubject == "Introducing Sam and Riley")
    #expect(SubjectInput(saved) == nil)

    let prepared = try saved.prepared(people: [], account: "me@example.org")
    #expect(prepared.subject == saved.conversationSubject && prepared.suggestedSubject == nil)
    let raw = try #require(Data(urlEncoded: prepared.raw()))
    #expect(String(decoding: raw, as: UTF8.self).contains("Subject: " + MailDraft.encoded(saved.conversationSubject)))
}

@Test func subjectSuggestionsFollowEditsAndRespectManualSubjects() throws {
    var draft = introduction()
    let input = try #require(SubjectInput(draft))
    var other = introduction()
    input.apply("Stale", to: &other)
    #expect(other.suggestedSubject == nil)

    draft.text += "\nCan you meet tomorrow?"
    input.apply("Stale", to: &draft)
    #expect(draft.suggestedSubject == nil)
    let updated = try #require(SubjectInput(draft))
    draft.cc = "taylor@example.org"
    updated.apply("Meeting tomorrow", to: &draft)
    #expect(draft.conversationSubject == "Meeting tomorrow" && draft.cc == "taylor@example.org")
    draft.text = "Please send March’s invoice."
    #expect(draft.suggestedSubject == nil)
    let invoice = try #require(SubjectInput(draft))
    draft.subject = "My own subject"
    invoice.apply("Invoice request", to: &draft)
    draft.text += " Thanks!"
    #expect(draft.conversationSubject == "My own subject" && draft.suggestedSubject == nil)
    #expect(SubjectInput(draft) == nil)
    draft.subject = ""
    #expect(SubjectInput(draft) != nil)
}

@Test func subjectSuggestionsSkipRepliesForwardsAndAttachmentOnlyMessages() {
    var draft = introduction()
    draft.thread = "existing"
    #expect(SubjectInput(draft) == nil)
    draft.thread = nil
    draft.subject = "Fwd: Project"
    #expect(SubjectInput(draft) == nil)
    draft.subject = ""
    draft.text = "  \n"
    draft.files = [MailFile(name: "Proof.pdf", data: Data([1]))]
    #expect(SubjectInput(draft) == nil && draft.conversationSubject == "Proof.pdf")
}

@Test func subjectGenerationQuotesOnlyTheBoundedDraftText() async throws {
    var draft = introduction()
    draft.files = [MailFile(name: "private.pdf", data: Data("secret".utf8))]
    draft.text = "Hi Sam,\n" + String(repeating: "📄", count: 800) + "\nCan you review the proof?"
    let input = try #require(SubjectInput(draft))
    let subject = await input.suggestion(available: true, delay: .zero) { prompt in
        let body = try JSONDecoder().decode(String.self, from: Data(prompt.utf8))
        #expect(body.utf8.count <= 1400 && !body.contains("�"))
        #expect(body.hasPrefix("Hi Sam,") && body.hasSuffix("Can you review the proof?"))
        #expect(!body.contains("@example.org") && !body.contains("private.pdf") && !body.contains("secret"))
        return "Proof review"
    }
    #expect(subject == "Proof review")
}

@Test func subjectFailuresAndCancellationLeaveTheLocalFallback() async throws {
    var draft = introduction()
    let input = try #require(SubjectInput(draft))
    let unexpected: @Sendable (String) async throws -> String = { _ in
        Issue.record("Unexpected model call")
        return "Unexpected"
    }
    #expect(await input.suggestion(available: false, generate: unexpected) == nil)
    let cancelled = Task { await input.suggestion(available: true, generate: unexpected) }
    cancelled.cancel()
    #expect(await cancelled.value == nil)
    let failed = await input.suggestion(available: true, delay: .zero) { _ in throw Problem("Unavailable") }
    #expect(failed == nil && draft.conversationSubject == String(draft.text.prefix(67)) + "…")
    for invalid in ["   ", "Re: Fake", "Topic\r\nBcc: hidden@example.org", "A\0B", String(repeating: "a", count: 69)] {
        #expect(SubjectInput.clean(invalid) == nil)
    }
    draft.text = "Hello Riley,"
    let greeting = try #require(SubjectInput(draft))
    #expect(await greeting.suggestion(available: true, delay: .zero, generate: unexpected) == nil)
}
