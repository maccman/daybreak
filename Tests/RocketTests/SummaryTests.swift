import Foundation
import RocketCore
import Testing

@testable import Rocket

private func message(
    _ id: String, body: String = "Please review the amended agreement and confirm the new price by Friday."
) -> Item {
    Item(
        id: id, source: .local, sender: "Lee", title: "Agreement",
        posts: [Post("Lee", body, id: id)], destination: .agent, revision: id)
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
    #expect(digest.automatic)
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(digest.text.utf8))
    #expect(payload.latestMessage == ["sender": "Anna Park", "text": "I'll check with finance."])
    #expect(payload.earlierContext == [["sender": "Anna Park", "text": mail.posts[0].text]])
}

@Test func summariesRespectTheLatestAudienceAndSkipEmptyAndShortMessages() throws {
    var mail = Samples.support()
    let digest = try #require(input(mail))
    #expect(digest.automatic)
    mail.posts = Array(mail.posts.prefix(3))
    let mixed = try #require(input(mail))
    mail.posts.removeLast(2)
    #expect(mixed == input(mail))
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
    var item = message("notification")
    item.posts = (0..<14).map { Post("user@example.org", "Body \($0)", at: Date(timeIntervalSince1970: Double($0))) }
    let original = try #require(input(item))
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(original.text.utf8))
    #expect(payload.earlierContext == (4...12).map { ["sender": "Sender", "text": "Body \($0)"] })
    #expect(payload.latestMessage == ["sender": "Sender", "text": "Body 13"])
    #expect(!original.text.contains("@"))
    item.notes = [Post("You", "Private note")]
    item.draft = "Draft"
    item.document = "Work"
    item.pinned = true
    item.unread = false
    #expect(input(item) == original)
    item.posts[13].text = String(repeating: "a", count: 10_000)
    let edited = try #require(input(item))
    #expect(edited != original)
    #expect(edited.text.utf8.count < 2000)
}

@Test func longLatestMessageKeepsTheClosingQuestionAndOmitsQuotedMail() throws {
    var mail = Samples.support()
    mail.posts = [mail.posts[0]]
    let start = "The renewal offer expires tomorrow."
    let end = "Can you confirm the new price?"
    mail.posts[0].text =
        start + String(repeating: "🌏", count: 600) + end
        + "\n\nOn Monday, Lee wrote:\n> Old request"
    let digest = try #require(input(mail))
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(digest.text.utf8))
    let excerpt = try #require(payload.latestMessage["text"])
    #expect(excerpt.hasPrefix(start))
    #expect(excerpt.hasSuffix(end))
    #expect(excerpt.contains("[…]"))
    #expect(!excerpt.contains("�"))
    #expect(excerpt.utf8.count <= 1400)
    mail.posts[0].text = mail.posts[0].text.replacingOccurrences(of: end, with: "Never mind.")
    #expect(input(mail) != digest)
}

@Test func summaryIdentifiesYourReplyWithoutExposingYourAddress() throws {
    var item = message("thread")
    item.posts.append(Post("me@example.org", "I can check tomorrow.", mine: true))
    let digest = try #require(input(item))
    let payload = try JSONDecoder().decode(SummaryPayload.self, from: Data(digest.text.utf8))
    #expect(payload.latestMessage["sender"] == "You")
    #expect(!digest.text.contains("@"))
}

@Test func summaryPointsStayDistinctWhenDisplayedAndCopied() {
    let digest = ThreadDigest([
        "  • Lee asked for\nrenewal pricing. ", "", "- Pat offered 20% off through March 1.",
        "Lee asked for renewal pricing.", "   ",
    ])
    #expect(digest.points == ["Lee asked for renewal pricing.", "Pat offered 20% off through March 1."])
    #expect(digest.copyText == "• Lee asked for renewal pricing.\n• Pat offered 20% off through March 1.")
    #expect(ThreadDigest(["* Got it."]).copyText == "Got it.")
}

private let sampleDigest = ThreadDigest(["Lee confirmed the price.", "You asked for a quote."])

private actor Generator {
    var requests = [String]()
    var running = 0
    var peak = 0
    func generate(_ text: String) async -> ThreadDigest {
        requests.append(text)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        try? await Task.sleep(for: .milliseconds(10))
        return sampleDigest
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
    let promoted = queue.request(third)
    let last = queue.request(second)
    #expect(queue.request(third) === promoted)
    try await waitFor { last.state == .ready(sampleDigest) }
    #expect(queue.request(first) === job)
    #expect(await generator.requests == [first.text, third.text, second.text])
    #expect(await generator.peak == 1)
}

@Test @MainActor func emptySummaryOffersRetry() async throws {
    let queue = SummaryQueue(available: { true }, generate: { _ in ThreadDigest([" ", "\n", " • "]) })
    let job = queue.request(try #require(input(message("empty-response"))))
    try await waitFor { job.state == .failed }
}

@Test @MainActor func summaryEvictionPreservesTheOpenReader() async throws {
    let queue = SummaryQueue(available: { true }, generate: { _ in sampleDigest })
    defer { queue.clear() }
    let original = try #require(input(message("open")))
    let reader = queue.request(original)
    try await waitFor { reader.state == .ready(sampleDigest) }
    for i in 0..<200 { queue.request(try #require(input(message("arrival-\(i)")))) }
    #expect(reader.state == .ready(sampleDigest))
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
            guard text == old.text else { return sampleDigest }
            started.continuation.finish()
            for await _ in release.stream {}
            return ThreadDigest(["Stale result"])
        })
    let job = queue.request(old)
    for await _ in started.stream {}
    let updated = queue.request(edited)
    release.continuation.finish()
    try await waitFor { updated.state == .ready(sampleDigest) }
    #expect(job.state == .cancelled)
    queue.clear(source: .local)
    #expect(updated.state == .cancelled)

    let failing = SummaryQueue(available: { true }, generate: { _ in throw Problem("Unavailable") })
    let failed = failing.request(old)
    try await waitFor { failed.state == .failed }
    #expect(failing.request(old) === failed)
    #expect(failing.request(old, retry: true) !== failed)
    failing.clear()
}

@MainActor private func sidebarRow(
    _ item: Item, in model: Model, layout: ConversationLayout = .sender, showPreviews: Bool = true
) -> ConversationRow {
    ConversationRow(
        avatarsOnly: false, m: model, item: item, last: model.conversations.latest(in: item),
        layout: layout, showPreviews: showPreviews
    )
}

@Test @MainActor func sidebarShowsTheLatestReplyAndRespectsPreviewSettings() async {
    await withInbox { model in
        var mail = Samples.support()
        let original = sidebarRow(mail, in: model)
        #expect(original.subtitle == mail.title)
        #expect(original.preview == "Team · You: " + mail.posts[4].text)
        mail.posts.removeLast()
        mail.posts[3].text = "I'll check\nwith finance.\n\nOn Monday, Lee wrote:\n> Please send the invoice."
        let reply = sidebarRow(mail, in: model)
        #expect(reply.subtitle == mail.title)
        #expect(reply.preview == "I'll check with finance.")
        let subjectFirst = sidebarRow(mail, in: model, layout: .subject)
        #expect(subjectFirst.subtitle == "Anna Park")
        #expect(subjectFirst.preview == reply.preview)
        for layout in [ConversationLayout.sender, .subject] {
            let hidden = sidebarRow(mail, in: model, layout: layout, showPreviews: false)
            #expect(hidden.subtitle == (layout == .sender ? mail.title : mail.sender))
            #expect(hidden.preview == nil)
        }
        mail.posts.removeLast()
        let compact = sidebarRow(mail, in: model, layout: .compact)
        #expect(compact.subtitle == "Team · Finance: " + mail.posts[2].text)
        #expect(compact.preview == nil)
    }
}

@Test @MainActor func emptyMessagesAndSearchResultsDoNotRepeatTheSubjectAsAPreview() async {
    await withInbox { model in
        let empty = sidebarRow(message("empty", body: ""), in: model)
        #expect(empty.subtitle == "Agreement")
        #expect(empty.preview == nil)
        var mail = Samples.support()
        mail.posts[4].text = ""
        #expect(sidebarRow(mail, in: model).preview == nil)
        model.startSearch()
        let recent = message("search", body: "Friday works.")
        let beforeTyping = sidebarRow(recent, in: model)
        #expect(beforeTyping.subtitle == recent.preview)
        #expect(beforeTyping.preview == nil)
        #expect(sidebarRow(recent, in: model, layout: .subject).subtitle == "Lee · Friday works.")
        #expect(sidebarRow(recent, in: model, showPreviews: false).subtitle == recent.title)
        model.route.query = "Agreement"
        let match = sidebarRow(recent, in: model)
        #expect(match.subtitle == "Agreement")
        #expect(match.preview == nil)
    }
}

@Test @MainActor func arrivalsSkipSummarizationAndReaderResultsNeverReplaceSnippets() async throws {
    let generator = Generator()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var availabilityChecks = 0
    let queue = SummaryQueue(
        available: {
            availabilityChecks += 1
            return true
        }, generate: { await generator.generate($0) })
    let model = Model(folder: folder, summaries: queue)
    defer {
        model.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    let incoming = message("new")
    let backfill = message("historical")
    model.merge([incoming, backfill], arrivals: [incoming.id], initial: true)
    let arrived = try #require(model.lookup(incoming.id))
    #expect(sidebarRow(arrived, in: model).preview == incoming.preview)
    #expect(availabilityChecks == 0)
    let request = try #require(input(incoming))
    let job = queue.request(request)
    try await waitFor { job.state == .ready(sampleDigest) }
    #expect(await generator.requests == [request.text])
    #expect(sidebarRow(arrived, in: model).preview == incoming.preview)
    #expect(model.lookup(incoming.id)?.markdown == incoming.markdown)
    var updated = incoming
    updated.posts.append(Post("Lee", "Friday works.", id: "reply"))
    updated.revision = "reply"
    model.merge([updated])
    let latest = try #require(model.lookup(incoming.id))
    #expect(sidebarRow(latest, in: model).preview == "Friday works.")
    model.automaticSummaries = false
    #expect(job.state == .cancelled)
    #expect(sidebarRow(latest, in: model).preview == "Friday works.")
    model.save()
    let unavailable = SummaryQueue(available: { false }, generate: { await generator.generate($0) })
    let reopened = Model(folder: folder, summaries: unavailable)
    defer { reopened.stop() }
    #expect(!reopened.automaticSummaries)
    reopened.automaticSummaries = true
    let cancelled = unavailable.request(request)
    try await waitFor { cancelled.state == .cancelled }
    #expect(await generator.requests.count == 1)
}

@Test @MainActor func openingAThreadInterruptsUnrelatedPrefetchAndResumesItAfterward() async throws {
    let generator = Generator()
    let first = try #require(input(message("first", body: "Background")))
    let second = try #require(input(message("second", body: "Reader")))
    let third = try #require(input(message("third", body: "Scrolled away")))
    let started = AsyncStream<Void>.makeStream()
    let queue = SummaryQueue(
        available: { true },
        generate: { text in
            let result = await generator.generate(text)
            if await generator.requests.count == 1 {
                started.continuation.finish()
                try await Task.sleep(for: .seconds(5))
            }
            return result
        })
    defer { queue.clear() }
    let background = queue.request(first, prefetch: true)
    for await _ in started.stream {}
    let scrolled = queue.request(third, prefetch: true)
    let visible = queue.request(second, prefetch: true)
    #expect(queue.request(second) === visible)
    queue.cancelPrefetch(id: second.id)
    queue.cancelPrefetch(id: third.id)
    try await waitFor { background.state == .ready(sampleDigest) }
    #expect(scrolled.state == .cancelled)
    #expect(visible.state == .ready(sampleDigest))
    #expect(queue.cached(first) == sampleDigest)
    #expect(await generator.requests == [first.text, second.text, first.text])
    #expect(await generator.peak == 1)
}

@Test @MainActor func openingAPrefetchInProgressSharesTheCallAndProtectsItFromScrollCancellation() async throws {
    let generator = Generator()
    let queue = SummaryQueue(available: { true }, generate: { await generator.generate($0) })
    let original = try #require(input(message("thread")))
    let job = queue.request(original, prefetch: true)
    #expect(queue.request(original) === job)
    queue.cancelPrefetch(id: original.id)
    try await waitFor { job.state == .ready(sampleDigest) }
    let changed = try #require(input(message("thread", body: "Changed")))
    #expect(queue.cached(changed) == nil)
    #expect(queue.request(original) === job)
    #expect(await generator.requests == [original.text])
}

@Test @MainActor func failedPrefetchGetsOneFreshAttemptWhenOpened() async throws {
    let queue = SummaryQueue(available: { true }, generate: { _ in throw Problem("Busy") })
    let request = try #require(input(message("conversation")))
    let background = queue.request(request, prefetch: true)
    try await waitFor { background.state == .failed }
    #expect(queue.request(request, prefetch: true) === background)
    let reader = queue.request(request)
    #expect(reader !== background)
    try await waitFor { reader.state == .failed }
    #expect(queue.request(request) === reader)
}

@Test @MainActor func expandedPriorityKeepsVisibleSummaryTargetsInListOrderAcrossChanges() async {
    await withInbox { model in
        let now = Date.now
        model.db.items = (0..<1000).map { index in
            var item = message("thread-\(index)")
            item.posts[0].date = now.addingTimeInterval(Double(-index))
            return item
        }
        model.route.scope = .priority
        let ids: Set<String> = ["thread-950", "thread-2", "thread-700", "missing"]
        @MainActor func visible() -> [String] { model.visiblePriorityRows(ids).map(\.id) }
        #expect(visible() == ["thread-2"])
        model.route.expandedPriority = true
        #expect(visible() == ["thread-2", "thread-700", "thread-950"])
        #expect(model.visiblePriorityRows(["thread-501"]).map(\.id) == ["thread-501"])
        model.edit("thread-700") { $0.draft = "Updated" }
        #expect(model.visiblePriorityRows(["thread-700"]).first?.draft == "Updated")
        model.edit("thread-950") { $0.pinned = true }
        #expect(visible() == ["thread-950", "thread-2", "thread-700"])
        model.edit("thread-700") { $0.bucket = .closed }
        #expect(visible() == ["thread-950", "thread-2"])
        model.route.scope = .all
        #expect(visible().isEmpty)
    }
}
