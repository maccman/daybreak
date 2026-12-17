import Foundation
import Testing

@testable import DaybreakCore
@testable import DaybreakMetal

// scripts/search-model.sh prepares the pinned bytes during packaging and in CI.
// Running swift test alone remains offline.
private let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".build/" + MiniLM.fileName)

@Test(.enabled(if: FileManager.default.fileExists(atPath: file.path)))
func nativeSemanticSearchFindsParaphrasesOffline() async throws {
    var inbox = Inbox()
    let mail = [
        "delivery": "The parcel was delivered this afternoon.",
        "login": "I forgot my login details. How can I get into my account?",
        "contract": "Please review the attached agreement with our lawyers.",
        "flight": "Your flight to San Francisco has been delayed until tomorrow morning.",
        "distractor": "Thanks, Alex!",
    ]
    for (id, text) in mail {
        inbox.items.append(
            Item(id: id, source: .local, sender: "Example", title: "", posts: [Post("Sam", text)], destination: .agent))
    }
    let semantic = SemanticSearch { MiniLM(file: file) }
    let index = ConversationIndex(items: inbox.items, team: [])
    try await semantic.update(inbox)
    for (query, expected) in [
        ("where is my package", "delivery"), ("password reset", "login"),
        ("contract review", "contract"), ("airline delays", "flight"),
    ] {
        let results = try await semantic.related(query, in: inbox, index: index)
        #expect(results.first?.item.id == expected)
        #expect(results.first?.match.excerpt == mail[expected])
    }
    #expect(try await semantic.related("xyzzyqwerty", in: inbox, index: index).isEmpty)
    let sample = try #require(Samples.make().first { $0.sender == "Parcel Post" })
    inbox.items = Samples.make()
    try await semantic.update(inbox)
    let sampleIndex = ConversationIndex(items: inbox.items, team: [])
    for query in ["shipping status", "where is my parcel", "delivery tracking"] {
        let matches = try await semantic.related(query, in: inbox, index: sampleIndex)
        #expect(matches.first?.item.id == sample.id)
    }
    let native = try #require(MiniLM(file: file))
    let dense = String(repeating: "Hello! ", count: 256)
    #expect(native.vector(for: dense)?.count == 384)
}

@Test func unverifiedModelIsRejectedBeforeLoading() {
    #expect(MiniLM(file: URL(fileURLWithPath: #filePath)) == nil)
}
