import Testing

@testable import DaybreakCore

private let people = [
    Identity(name: "Maya Chen", handle: "maya", email: "maya@example.org"),
    Identity(name: "Scheduling", handle: "calendar", email: "help@example.org", kind: .agent),
]
private let contacts = [
    PhotoContact(email: "maya@example.org", name: "Maya"),
    PhotoContact(email: "sam@example.org", name: "Sam García"),
]

@Test func recipientPickerCombinesSavedContactsByAddress() throws {
    let search = RecipientSearch("", people: people, contacts: contacts)
    #expect(search.matches.map(\.email) == ["maya@example.org", "help@example.org", "sam@example.org"])
    #expect(search.matches.first?.handle == "@maya")
    let agent = RecipientSearch("@CAL", people: people, contacts: contacts)
    #expect(agent.matches.map(\.email) == ["help@example.org"])
    #expect(agent.matches.first?.kind == .agent)
    #expect(RecipientSearch("@sam", people: people, contacts: contacts).matches.isEmpty)
    #expect(RecipientSearch("sam gar", people: people, contacts: contacts).matches.first?.name == "Sam García")
}

@Test func completingARecipientPreservesOtherAddressesAndHandles() throws {
    for prefix in ["@maya, ", "MAYA@example.org;", "@maya ", "maya@example.org, @calendar  "] {
        let search = RecipientSearch(prefix + "Sam G", people: people, contacts: contacts)
        let match = try #require(search.matches.first)
        #expect(search.completing(match) == prefix + "sam@example.org")
    }
    let remaining = RecipientSearch("@maya, ", people: people, contacts: contacts)
    #expect(!remaining.matches.contains { $0.email == "maya@example.org" })
    let invalid = RecipientSearch("@unknown, may", people: people, contacts: contacts)
    let match = try #require(invalid.matches.first)
    #expect(throws: Problem.self) { try Address.resolve(invalid.completing(match), people: people) }
}

@Test func returnPreservesExactRecipientsEvenAfterAnInvalidAddress() {
    let field = "@unknown, am@example.org"
    let search = RecipientSearch(field, people: people, contacts: contacts)
    #expect(search.matches.map(\.email) == ["sam@example.org"])
    #expect(search.submitting(highlighted: nil) == field)
    #expect(search.submitting(highlighted: "sam@example.org") == "@unknown, sam@example.org")
    let handle = RecipientSearch("broken, @maya", people: people, contacts: contacts)
    #expect(handle.submitting(highlighted: nil) == "broken, @maya")
}

@Test func returnCompletesOnlyAnUnambiguousSearchOrExplicitSelection() {
    let many = RecipientSearch("a", people: people, contacts: contacts)
    #expect(many.submitting(highlighted: nil) == nil)
    #expect(many.submitting(highlighted: "maya@example.org") == "maya@example.org")
    let one = RecipientSearch("maya@example.org, sam g", people: people, contacts: contacts)
    #expect(one.submitting(highlighted: nil) == "maya@example.org, sam@example.org")
}
