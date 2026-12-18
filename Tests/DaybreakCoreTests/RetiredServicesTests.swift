import Foundation
import Testing

@testable import DaybreakCore

@Test func onlyGmailCanConnect() async {
    #expect(Source.allCases.filter { !$0.agent } == [.gmail])
    let service = Service(
        token: "fixture",
        transport: Transport { _ in
            Issue.record("Unexpected network request")
            return Data()
        })
    for url in [
        "https://slack.com/api/search.messages",
        "https://api.linear.app/graphql",
        "https://api.github.com/notifications",
    ] {
        await #expect(throws: Problem.self) { try await service.request(url) }
    }
}

@Test(arguments: [false, true])
func upgradingMixedInboxRetainsOtherAccountsAndLocalWork(legacySearch: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    let mailbox = Mailbox(email: "me@example.org", cursor: "117")
    var expected = Inbox()
    expected.mailboxes = [mailbox]
    expected.setPaused(true, for: mailbox.id)
    expected.synced = [mailbox.id: Date(timeIntervalSince1970: 42)]
    expected.preferences.selectTriage(.geminiOAuth)
    expected.preferences.triageSources = [.gmail, .local]
    expected.preferences.semanticSearch = legacySearch ? nil : true
    expected.preferences.refreshSchedule = .minutes(legacySearch ? 5 : 0)
    expected.preferences.mcpAccess = [mailbox.id.key: .read]
    expected.rules = [Rule(.gmail, phrase: "GitHub", bucket: .needs, mailAccount: mailbox.email)]
    expected.items = [
        Item(
            id: mailbox.threadID("1"), source: .gmail, sender: "Sam", title: "Slack",
            posts: [Post("Sam", "Keep this email")],
            destination: .gmail(thread: "1", to: "sam@example.org", messageID: "one", subject: "Slack")),
        Item(
            id: "notification:1", source: .local, sender: "Build", title: "GitHub",
            posts: [Post("Build", "Keep this notification")], destination: .agent),
    ]
    expected.items[0].mailAccount = mailbox.email
    expected.items[0].draft = "Local draft"
    try Persistence(url: file).save(expected)

    // Add the connection keys, permissions and thread shapes written by the old app.
    let db = try Database(file)
    let packed = try #require(db.query("SELECT data FROM state").first)
    var state = try #require(JSONSerialization.jsonObject(with: packed) as? [String: Any])
    var prefs = try #require(state["preferences"] as? [String: Any])
    let slack = ["service": ["_0": "Slack"]]
    let github = ["service": ["_0": "GitHub"]]
    let linear = ["service": ["_0": "Linear"]]
    state["services"] = ["Slack", "GitHub", "Linear"]
    var rules = try #require(state["rules"] as? [[String: Any]])
    for name in ["Slack", "GitHub", "Linear"] {
        rules.append(["id": UUID().uuidString, "source": name, "phrase": "test", "sender": "", "bucket": "Hidden"])
    }
    state["rules"] = rules
    state["synced"] = [slack, 33] + (try #require(state["synced"] as? [Any])) + [github, 81, linear, 55]
    prefs["pausedConnections"] = try #require(prefs["pausedConnections"] as? [Any]) + [slack, github]
    prefs["geminiOAuthSources"] = ["Slack", "Gmail", "GitHub", "Linear", "Local"]
    prefs["mcpAccess"] = [mailbox.id.key: "Read only", "Linear": "Read and update", "GitHub": "Read only"]
    prefs["slackSearch"] = "private query"
    state["preferences"] = prefs
    try db.write("UPDATE state SET data=?", blob: JSONSerialization.data(withJSONObject: state))

    let rows = [
        #"{"id":"slack:1","source":"Slack","destination":{"slack":{"channel":"1","timestamp":"2"}},"draft":"Private work"}"#,
        #"{"id":"linear:1","source":"Linear","destination":{"linear":{"issue":"1"}},"notes":[{"text":"Private note"}]}"#,
        #"{"id":"github:example/web #1","source":"GitHub","destination":{"github":{"repo":"example/web","number":1}},"draft":"Private reply","notes":[{"text":"Private note"}]}"#,
        #"{"id":"sample-4","source":"GitHub","destination":{"sample":{}}}"#,
        #"{"id":"sample-2","source":"Slack","destination":{"sample":{}}}"#,
    ]
    for row in rows {
        let data = Data(row.utf8)
        let id = try JSON(data: data).required("id")
        try db.write("INSERT INTO threads VALUES(?,?)", [id], blob: data)
        try db.write("INSERT INTO search VALUES(?,'retiredword')", [id])
        try db.write("INSERT INTO embeddings VALUES(?,?)", [id], blob: Data([1]))
    }
    let keptID = expected.items[0].id
    try db.write("INSERT INTO embeddings VALUES(?,?)", [keptID], blob: Data([2]))

    let store = Persistence(url: file)
    var inbox = try store.load()
    #expect(inbox.items == expected.items && inbox.rules == expected.rules)
    #expect(inbox.connections == expected.connections && inbox.synced == expected.synced)
    #expect(inbox.preferences.pausedConnections == [mailbox.id])
    #expect(inbox.preferences.triage == .geminiOAuth && inbox.preferences.triageSources == [.gmail, .local])
    #expect(inbox.preferences.mcpAccess == expected.preferences.mcpAccess)
    #expect(inbox.preferences.semanticSearch == !legacySearch)
    #expect(inbox.preferences.refreshSchedule == (legacySearch ? .automatic : .minutes(0)))
    #expect(try store.search("retiredword").isEmpty)

    var invalid = inbox
    invalid.items[0].wake = Date(timeIntervalSince1970: .infinity)
    #expect(throws: EncodingError.self) { try store.save(invalid) }
    #expect(try db.query("SELECT id FROM threads").count == expected.items.count + rows.count)
    #expect(try db.query("SELECT id FROM embeddings").count == rows.count + 1)

    // A reset can reuse a retired sample ID. The indexes must belong to the replacement only.
    inbox.items += Samples.make()
    try store.save(inbox)
    let reopened = Persistence(url: file)
    let restored = try reopened.load()
    #expect(restored.items == inbox.items)
    #expect(try reopened.search("retiredword").isEmpty)
    #expect(try reopened.search("GitHub") == [expected.items[1].id])
    #expect(try reopened.search("Slack") == [expected.items[0].id])
    // Pre-opt-in indexes are cleared in full. An opted-in inbox keeps its Gmail vectors.
    let indexed = try db.query("SELECT id FROM embeddings")
    #expect(indexed == (legacySearch ? [] : [Data(keptID.utf8)]))
    let saved = try #require(db.query("SELECT data FROM state").first)
    #expect(try JSON(data: saved)["services"].value as? [String] == [])
    #expect(try JSON(data: saved)["preferences"]["slackSearch"].value as? String == "")
    try reopened.save(restored)
    let archived = try db.query("SELECT data FROM retired_threads")
    #expect(archived.count == rows.count && Set(archived) == Set(rows.map { Data($0.utf8) }))
}

@Test func staleSyncEntryWithoutAnActiveServiceDoesNotBlockLoading() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    try Persistence(url: file).save(Inbox())
    let db = try Database(file)
    let packed = try #require(db.query("SELECT data FROM state").first)
    var state = try #require(JSONSerialization.jsonObject(with: packed) as? [String: Any])
    state["synced"] = [["service": ["_0": "GitHub"]], 42] as [Any]
    try db.write("UPDATE state SET data=?", blob: JSONSerialization.data(withJSONObject: state))
    #expect(try Persistence(url: file).load().synced.isEmpty)

    state["synced"] = [["service": ["_0": "Unknown"]], 42] as [Any]
    try db.write("UPDATE state SET data=?", blob: JSONSerialization.data(withJSONObject: state))
    #expect(throws: DecodingError.self) { try Persistence(url: file).load() }
}

@Test func unknownThreadSourcesStillFailToLoad() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("inbox.sqlite")
    try Persistence(url: file).save(Inbox())
    let db = try Database(file)
    try db.write("INSERT INTO threads VALUES('bad',?)", blob: Data(#"{"id":"bad","source":"Unknown"}"#.utf8))
    #expect(throws: DecodingError.self) { try Persistence(url: file).load() }
}
