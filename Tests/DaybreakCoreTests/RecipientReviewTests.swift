import Testing

@testable import DaybreakCore

@Test func senderOnlyReviewDoesNotCommitTeamEditsAndSurvivesAnEmptyDraft() throws {
    var item = Samples.support()
    let conversation = Conversation(item: item, linked: [], team: [])
    let mode = try #require(conversation.latestReply)
    var review = ReplyRecipientReview(in: conversation, for: mode)
    #expect(review.selected == Set(conversation.teamRecipients))
    review.include("maya@studio.example", false)
    review.senderOnly = true
    let proposed = try #require(review.preview(in: conversation).proposed)
    review.apply(proposed, to: &item)
    #expect(item.teamTo == conversation.item.teamTo)
    #expect(item.draftRecipients?[mode.key] == proposed)
    #expect(proposed.to == ["anna@pine.example"] && proposed.cc.isEmpty && proposed.bcc.isEmpty)

    review.senderOnly = false
    let all = try #require(review.preview(in: conversation).proposed)
    review.apply(all, to: &item)
    #expect(item.teamTo == ["finance@studio.example"])
    #expect(item.draftRecipients == nil)
}

@Test func reviewingOneAudienceKeepsOtherDraftsPinnedToTheirReviewedRecipients() throws {
    var item = Samples.support()
    let initial = Conversation(item: item, linked: [], team: [])
    let mode = try #require(initial.latestReply)
    item.write("Internal", for: .team, recipients: initial.recipients(for: .team))
    item.write("Customer", for: mode, recipients: initial.recipients(for: mode))
    let saved = item.draftRecipients?[mode.key]
    let conversation = Conversation(item: item, linked: [], team: [])
    var review = ReplyRecipientReview(in: conversation, for: .team)
    review.include("finance@studio.example", false)
    let proposed = try #require(review.preview(in: conversation).proposed)
    #expect(item == conversation.item)
    review.apply(proposed, to: &item)
    let changed = Conversation(item: item, linked: [], team: [])
    #expect(try changed.draft(for: .team).to == "maya@studio.example")
    #expect(changed.recipientsChanged(for: mode) && changed.displayedRecipients(for: mode) == saved)
    #expect(throws: Problem.self) { try changed.draft(for: mode) }
    let customer = ReplyRecipientReview(in: changed, for: mode)
    let updated = try #require(customer.preview(in: changed).proposed)
    customer.apply(updated, to: &item)
    let draft = try Conversation(item: item, linked: [], team: []).draft(for: mode)
    #expect(draft.text == "Customer" && draft.to == "anna@pine.example")
    #expect(draft.bcc == ["maya@studio.example"] && draft.cc.isEmpty)
    #expect(item.text(for: .team) == "Internal")
}
