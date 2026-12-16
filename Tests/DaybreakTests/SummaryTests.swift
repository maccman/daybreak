import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

private func message(
    _ id: String, body: String = "Please review the amended agreement and confirm the new price by Friday."
) -> Item {
    Item(
        id: id, source: .slack, sender: "Lee", title: "Agreement",
        posts: [Post("Lee", body, id: id)], destination: .slack(channel: "D1", timestamp: id), revision: id)
}

private func input(_ item: Item) -> SummaryInput? {
    SummaryInput(Conversation(item: item, linked: [], team: []))
}

private struct SummaryPayload: Decodable {
    let earlierContext: [[String: String]]
    let latestMessage: [String: String]
}

@Test func shortReplyIsTheSummaryTargetEvenAfterALongerRequest() throws {
    var mail = Samples.support()
    mail.posts.removeLast()
    mail.posts[3].text = "I'll check with finance.\n\nOn Monday, Lee wrote:\n> Please send the invoice."
    let digest = try #require(input(mail))
    #expect(digest.canPreview(mail.posts.last))
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(digest.text.utf8))
    #expect(payload.latestMessage == ["sender": "Anna Park", "text": "I'll check with finance."])
    #expect(payload.earlierContext == [["sender": "Anna Park", "text": mail.posts[0].text]])
}

@Test func summariesRespectTheLatestAudienceAndSkipEmptyAndShortMessages() throws {
    var mail = Samples.support()
    let digest = try #require(input(mail))
    #expect(digest.automatic)
    #expect(!digest.canPreview(mail.posts.last))
    // The latest sample post was sent by me. The preceding teammate post must also keep its own preview.
    mail.posts = Array(mail.posts.prefix(3))
    let mixed = try #require(input(mail))
    #expect(!mixed.canPreview(mail.posts.last))
    mail.posts.removeLast(2)
    #expect(mixed == input(mail))
    #expect(mixed.canPreview(mail.posts.last))
    mail.posts[0].mail?.teamReference = "unlinked"
    #expect(input(mail) == nil)
    mail.posts[0].mail = nil
    #expect(input(mail) == nil)
    #expect(input(message("empty", body: " \n ")) == nil)
    #expect(input(message("short", body: "See you Friday."))?.automatic == false)
    let family = "👨‍👩‍👧‍👦"
    #expect(input(message("short", body: String(repeating: family, count: 60)))?.automatic == false)
    #expect(input(message("long", body: String(repeating: family, count: 61)))?.automatic == true)
    let team = try #require(Samples.make().first { $0.id == "sample-budget" })
    #expect(input(team) == nil)
}

@Test func summariesBoundInputAndIgnoreEditsOutsideMessages() throws {
    var item = message("slack")
    item.posts = (0..<14).map { Post("user@example.org", "Body \($0)", at: Date(timeIntervalSince1970: Double($0))) }
    let original = try #require(input(item))
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(original.text.utf8))
    #expect(payload.earlierContext == (4...12).map { ["sender": "Sender", "text": "Body \($0)"] })
    #expect(payload.latestMessage == ["sender": "Sender", "text": "Body 13"])
    #expect(!original.text.contains("@"))
    item.notes = [Post("You", "Private note")]
    item.draft = "Draft"
    item.document = "Work"
    item.saved = true
    item.unread = false
    #expect(input(item) == original)
    item.posts[13].text = String(repeating: "a", count: 10_000)
    let edited = try #require(input(item))
    #expect(edited != original)
    #expect(edited.text.utf8.count < 2000)
}

private actor Generator {
    var requests = [String]()
    var running = 0
    var peak = 0
    func generate(_ text: String) async -> String {
        requests.append(text)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        try? await Task.sleep(for: .milliseconds(10))
        return "Summary"
    }
}

@MainActor private func waitFor(_ condition: () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("Summary queue did not reach the expected state")
}

@Test @MainActor func summariesAreSerialSharedAndPrioritizeTheOpenThread() async throws {
    let generator = Generator()
    let queue = SummaryQueue(available: { true }, generate: { await generator.generate($0) })
    let first = try #require(input(message("1", body: "First")))
    let second = try #require(input(message("2", body: "Second")))
    let third = try #require(input(message("3", body: "Third")))
    let job = queue.request(first)
    let last = queue.request(second)
    let promoted = queue.request(third)
    #expect(queue.request(third, reader: true) === promoted)
    try await waitFor { last.state == .ready("Summary") }
    #expect(queue.request(first, reader: true) === job)
    #expect(await generator.requests == [first.text, third.text, second.text])
    #expect(await generator.peak == 1)
}

@Test @MainActor func summaryEvictionPreservesTheOpenReader() async throws {
    let queue = SummaryQueue(available: { true }, generate: { _ in "Summary" })
    defer { queue.clear() }
    let original = try #require(input(message("open")))
    let reader = queue.request(original, reader: true)
    try await waitFor { reader.state == .ready("Summary") }
    for i in 0..<200 { queue.request(try #require(input(message("arrival-\(i)")))) }
    #expect(reader.state == .ready("Summary"))
    #expect(queue.request(original) !== reader)
}

@Test @MainActor func changedMessagesCancelStaleWorkAndRetryIsExplicit() async throws {
    let old = try #require(input(message("one")))
    let edited = try #require(input(message("one", body: "Revised")))
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let queue = SummaryQueue(
        available: { true },
        generate: { text in
            guard text == old.text else { return "Summary" }
            started.continuation.finish()
            for await _ in release.stream {}
            return "Stale result"
        })
    let job = queue.request(old)
    for await _ in started.stream {}
    let updated = queue.request(edited)
    release.continuation.finish()
    try await waitFor { updated.state == .ready("Summary") }
    #expect(job.state == .cancelled)
    queue.clear(source: .slack)
    #expect(updated.state == .cancelled)

    let failing = SummaryQueue(available: { true }, generate: { _ in throw Problem("Unavailable") })
    let failed = failing.request(old)
    try await waitFor { failed.state == .failed }
    #expect(failing.request(old) === failed)
    #expect(failing.request(old, reader: true, retry: true) !== failed)
    failing.clear()
}

@Test @MainActor func arrivalsUseOnlyLocalPreviewsAndRespectAvailabilityAndSettings() async throws {
    let generator = Generator()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let queue = SummaryQueue(available: { true }, generate: { await generator.generate($0) })
    let model = Model(folder: folder, summaries: queue)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    let incoming = message("new")
    let backfill = message("historical")
    model.merge([incoming, backfill], arrivals: [incoming.id], initial: true)
    try await waitFor { await generator.requests.count == 1 }
    let request = try #require(model.previewInput(for: incoming, last: incoming.posts.last))
    let job = queue.request(request)
    try await waitFor { job.state == .ready("Summary") }
    #expect(await generator.requests == [request.text])
    #expect(model.lookup(incoming.id)?.preview == incoming.preview)
    #expect(model.lookup(incoming.id)?.markdown == incoming.markdown)
    model.automaticSummaries = false
    #expect(job.state == .cancelled)
    #expect(model.previewInput(for: incoming, last: incoming.posts.last) == nil)
    model.merge([message("disabled")])
    model.save()
    let unavailable = SummaryQueue(available: { false }, generate: { await generator.generate($0) })
    let reopened = Model(folder: folder, summaries: unavailable)
    defer { reopened.stop() }
    #expect(!reopened.automaticSummaries)
    reopened.automaticSummaries = true
    reopened.merge([message("unavailable")])
    #expect(reopened.previewInput(for: incoming, last: incoming.posts.last) == nil)
    #expect(await generator.requests.count == 1)
}
