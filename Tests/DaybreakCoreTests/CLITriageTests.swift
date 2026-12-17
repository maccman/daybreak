import Foundation
import Testing

@testable import DaybreakCore

private let answer = """
    {"attention":"action","category":"Decision","confidence":0.96,"categoryConfidence":0.97}
    """

private func executable(_ script: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

private func message() -> Item {
    Item(
        id: "private-id", source: .gmail, sender: "excluded-author", title: "Release ready",
        posts: [Post("Me", "excluded-history"), Post("Them", "Awaiting a verdict $(exit 10)")],
        destination: .gmail(thread: "excluded-thread", to: "excluded-email", messageID: "1", subject: ""),
        revision: "excluded-revision")
}

@Test func triageConsentAndMigration() throws {
    var db = Inbox()
    #expect(db.preferences.triage == .local)
    db.merge([message()])
    db.preferences.decisionSources = [.gmail]
    let legacy = try JSONEncoder().encode(db)
    db = try JSONDecoder().decode(Inbox.self, from: legacy)
    #expect(db.preferences.triage == .api)
    #expect(db.preferences.needsGmailConsent && db.candidate(db.items[0]) == nil)
    db.preferences.triageSources = [.gmail]
    let api = try #require(db.candidate(db.items[0]))
    db.preferences.selectTriage(.codex)
    #expect(db.preferences.triageSources == nil)
    db.preferences.triageSources = [.gmail]
    #expect(!db.isCurrent(api))
    let encoded = try JSONEncoder().encode(db)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("decisionSources"))
    db = try JSONDecoder().decode(Inbox.self, from: encoded)
    let cli = try #require(db.candidate(db.items[0]))
    #expect(cli.engine == .codex)
    db.preferences.setPath("/test/claude", for: .claude)
    #expect(db.isCurrent(cli))
    db.preferences.setPath("/test/codex", for: .codex)
    #expect(db.preferences.triageSources == nil)
    db.preferences.triageSources = [.gmail]
    #expect(!db.isCurrent(cli))
    db.preferences.selectTriage(.claude)
    #expect(db.candidate(db.items[0]) == nil)
    db.preferences.selectTriage(.api)
    #expect(db.preferences.triageSources == nil)
}

@Test(arguments: [TriageEngine.claude, .codex]) @MainActor
func triageUsesCLIWithoutAccessingAPI(engine: TriageEngine) async throws {
    let agent = try #require(engine.agent)
    let gmail =
        String(answer.dropLast())
        + #","signals":{"kind":"other","kindConfidence":0.92,"request":0.94,"response":0.01,"automated":0.02,"important":0.98}}"#
    let script = try executable(
        """
        case "$*" in
          "login status") echo "Logged in using ChatGPT" >&2; exit 0 ;;
          *"auth status --json") echo '{"loggedIn":true,"authMethod":"claude.ai"}'; exit 0 ;;
          *"Awaiting a verdict"*) exit 2 ;;
          *--tools*--strict-mcp-config*--no-session-persistence*--safe-mode*--json-schema*)
            result='{"is_error":false,"structured_output":\(gmail)}' ;;
          exec*--ephemeral*--ignore-user-config*--sandbox*read-only*shell_tool=false*--output-schema*)
            test -s schema.json
            grep -q '"signals"' schema.json
            grep -q '"newsletter"' schema.json
            grep -q '"promotion"' schema.json
            result='\(gmail)' ;;
          *) exit 4 ;;
        esac
        payload=$(cat)
        case "$payload" in
          *excluded-*|*private-id*) exit 5 ;;
          *'Awaiting a verdict $(exit 10)'*) echo "$result" ;;
          *) exit 6 ;;
        esac
        """)
    defer { try? FileManager.default.removeItem(at: script) }
    var db = Inbox()
    db.preferences.selectTriage(engine)
    db.preferences.setPath(script.path, for: agent)
    db.preferences.triageSources = [.gmail]
    db.merge([message()])
    db.items[0].draft = "excluded-draft"
    db.items[0].notes = [Post("Note", "excluded-notes")]
    #expect(db.candidate(db.items[0]) == nil)
    let input = try #require(DecisionInput(db.items[0], rules: [], preferences: db.preferences))
    db.items[0].draft = ""
    db.items[0].notes = []
    #expect(db.candidate(db.items[0]) == input)
    let queue = DecisionQueue { _ in
        Issue.record("Tried to read the API key")
        throw DecisionError.noKey
    }
    queue.submit(
        input, current: { true },
        deliver: { result in
            #expect(db.apply(result, for: input) == true)
        })
    for _ in 0..<500 where queue.count > 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(queue.count == 0 && queue.issue == nil)
    #expect(db.items[0].decision?.category == .decision)
    #expect(db.items[0].mailSignals?.possibleRequest == true)
    #expect(db.items[0].mailSignals?.kind == .other)
    #expect(db.items[0].reason == "\(agent.rawValue) · Action needed")
}

@Test(arguments: Source.agents) func rejectsAPIKeyLoginsBeforeProvidingAnyMessage(_ source: Source) async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let path = try executable(
        """
        if read -r message; then touch '\(marker.path)'; fi
        case "$*" in
          "login status") echo "Logged in using an API key" >&2 ;;
          *"auth status --json") echo '{"loggedIn":true,"authMethod":"api_key"}' ;;
          *) touch '\(marker.path)' ;;
        esac
        """)
    defer {
        try? FileManager.default.removeItem(at: path)
        try? FileManager.default.removeItem(at: marker)
    }
    let cli = CLITriage(agent: source, path: path.path)
    await #expect(throws: Problem.self) { try await cli.test() }
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test(arguments: [TriageEngine.codex, .claude]) @MainActor
func passcodeDiscoveredDuringLoginNeverReachesCLI(engine: TriageEngine) async throws {
    let agent = try #require(engine.agent)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = try executable(
        """
        cd '\(folder.path)' || exit 1
        case "$*" in
          "login status"|*"auth status --json")
            touch waiting
            while [ ! -e proceed ]; do sleep 0.01; done
            echo 'Logged in using ChatGPT' >&2
            echo '{"loggedIn":true,"authMethod":"claude.ai"}'
            ;;
          *) cat > leaked; exit 1 ;;
        esac
        """)
    defer { try? FileManager.default.removeItem(at: script) }
    var db = Inbox()
    db.preferences.selectTriage(engine)
    db.preferences.setPath(script.path, for: agent)
    db.preferences.triageSources = [.gmail]
    var mail = message()
    mail.posts[1].mail = Envelope(
        from: "sender@example.org", to: ["me@example.org"], cc: [], replyTo: [], messageID: "",
        references: [], attachments: [])
    db.merge([mail])
    let input = try #require(db.candidate(db.items[0]))
    let queue = DecisionQueue { _ in throw DecisionError.noKey }
    defer { queue.cancel() }
    queue.submit(input, current: { db.isCurrent(input) }, deliver: { _ in Issue.record("Stale decision") })
    let waiting = folder.appendingPathComponent("waiting")
    for _ in 0..<300 where !FileManager.default.fileExists(atPath: waiting.path) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(FileManager.default.fileExists(atPath: waiting.path))
    mail.posts[1].mail?.hasPasscodeHeader = true
    #expect(db.merge([mail]).isEmpty)
    try Data().write(to: folder.appendingPathComponent("proceed"))
    for _ in 0..<300 where queue.count > 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(queue.count == 0 && queue.issue == nil && queue.skippedCount == 0)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("leaked").path))
}

@Test func validatesStructuredCLIResponses() throws {
    let codex = CLITriage(agent: .codex, path: "")
    let claude = CLITriage(agent: .claude, path: "")
    #expect(try codex.decode(answer, mail: false).category == .decision)
    #expect(throws: Problem.self) { try codex.decode(answer, mail: true) }
    #expect(throws: Problem.self) { try claude.decode(answer, mail: false) }
    #expect(throws: Problem.self) {
        try claude.decode("{\"is_error\":true,\"structured_output\":\(answer)}", mail: false)
    }
    for bad in [
        "{}", "secret error", answer.replacingOccurrences(of: "0.96", with: "1.5"),
        answer.replacingOccurrences(of: "Decision", with: "delete"),
    ] {
        #expect(throws: Problem.self) { try codex.decode(bad, mail: false) }
    }
    let mail = String(answer.dropLast()) + #","signals":{"request":-1,"response":0.01}}"#
    #expect(throws: Problem.self) { try codex.decode(mail, mail: true) }
}
