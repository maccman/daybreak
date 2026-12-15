import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

@Test func rewrapProsePreservingListsShortLinesAndParagraphs() {
    let first = "On Thursday we can meet in the afternoon to review our plans"
    let input = "\(first)\r\ntogether.\r\n\r\n\r\n-Name\r\n\r\n- Age\r\n\r\nTaylor\nBlue\n2/3/24"
    #expect(MailTypography.reflow(input) == "\(first) together.\n\n•  Name\n•  Age\n\nTaylor\nBlue\n2/3/24")
    #expect(MailTypography.reflow("    \(first)\n    on two lines") == "    \(first)\n    on two lines")
    #expect(MailTypography.reflow("-123\n-3°C\n- ok") == "-123\n-3°C\n•  ok")
}

@Test func emphasisPreservesUnicodeAndOnlyLiteralWebLinksAreInteractive() {
    let text = MailTypography.styled("🟢 *All set* **today** https://example.com/test. [Open](file:///tmp/test)")
    #expect(String(text.characters) == "🟢 All set today https://example.com/test. [Open](file:///tmp/test)")
    #expect(text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
    #expect(text.runs.compactMap { $0.link?.absoluteString } == ["https://example.com/test"])
    #expect(String(MailTypography.styled("3 * 5 * 2").characters) == "3 * 5 * 2")
}

@Test func summaryLimitsInputToExternalMailAndOmitsUnsentText() throws {
    var item = Samples.support()
    item.write("Confidential draft", for: .team)
    item.notes = [Post("A", "Private note")]
    var linked = item
    linked.posts[0].text = "Private discussion"
    let conversation = Conversation(item: item, linked: [linked], team: [])
    let input = try #require(SummaryInput(conversation)).text
    #expect(input.contains("Pine Studio LLC"))
    #expect(input.contains("for our records"))
    for privateText in [
        "Confidential draft", "Private note", "Private discussion", "The customer profile",
        "corrected copy", "Maya, can you", "@",
    ] {
        #expect(!input.contains(privateText))
    }
}

@Test func gmailEmphasisWithFinalSpaceKeepsWordBoundaries() {
    let copy = MailTypography.styled("Pay *$24 *per year.\n\nYour **next invoice** arrives on Monday.")
    #expect(String(copy.characters) == "Pay $24 per year.\n\nYour next invoice arrives on Monday.")
    #expect(copy.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
}
