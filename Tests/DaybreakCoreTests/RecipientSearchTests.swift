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
