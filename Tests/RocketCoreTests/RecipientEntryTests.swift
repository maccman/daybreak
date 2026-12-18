import Testing

@testable import RocketCore

private let people = [
    Identity(name: "Maya Chen", handle: "maya", email: "maya@example.org"),
    Identity(name: "Sam Lee", handle: "sam", email: "sam@example.org"),
]

@Test func recipientEntryWaitsForASeparatorBeforeAcceptingAnAddress() {
    for separator in [",", ";", " ", "\t"] {
        var entry = RecipientEntry("", people: people)
        for letter in "User+news@example.com" {
            entry = entry.replacingInput(with: entry.input + String(letter), people: people)
            #expect(entry.addresses.isEmpty)
        }
        entry = entry.replacingInput(with: entry.input + separator, people: people)
        #expect(entry.addresses == ["user+news@example.com"])
        #expect(entry.input.isEmpty)
        entry = entry.replacingInput(with: "@maya" + separator, people: people)
        #expect(entry.text == "user+news@example.com, maya@example.org")
    }
}

@Test func recipientEntryKeepsNameSearchSeparateFromCompletedChips() throws {
    let entry = RecipientEntry("@maya", people: people)
    let empty = RecipientSearch(entry.searchText, people: people, contacts: [])
    #expect(empty.query.isEmpty && empty.matches.map(\.email) == ["sam@example.org"])
    let typing = entry.replacingInput(with: "Sam L", people: people)
    #expect(typing.input == "Sam L")
    let search = RecipientSearch(typing.searchText, people: people, contacts: [])
    let accepted = try #require(search.submitting(highlighted: nil))
    let complete = RecipientEntry(accepted, people: people)
    #expect(complete.addresses == ["maya@example.org", "sam@example.org"])
    #expect(complete.input.isEmpty)
}

@Test func recipientEntryPastesListsWithoutDroppingUnresolvedAddresses() throws {
    let entry = RecipientEntry("first@example.org", people: people)
    let pasted = entry.replacingInput(
        with: "@maya; MAYA@example.org\r\nnext@example.org last@example.org", people: people)
    #expect(pasted.addresses == ["first@example.org", "maya@example.org", "next@example.org", "last@example.org"])
    #expect(pasted.input.isEmpty)
    #expect(try Address.resolve(pasted.text, people: people) == pasted.addresses)
    let partial = entry.replacingInput(with: "sam@example.org, unfinished, last@example.org", people: people)
    #expect(partial.addresses == ["first@example.org", "sam@example.org"])
    #expect(partial.input == "unfinished, last@example.org")
    #expect(throws: Problem.self) { try Address.resolve(partial.text, people: people) }
    let restored = RecipientEntry(partial.text, people: people)
    #expect(restored.input == partial.input)
    #expect(restored.addresses == partial.addresses)
}
