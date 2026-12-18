import Foundation
import Testing

@testable import DaybreakCore

private func cleanupCLI(_ script: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

@Test func cleanupUsesOnlyCodexAndTheDraftIntroduction() async throws {
    let cli = try cleanupCLI(
        #"""
        case "$*" in
          *'private draft'*|*'Keep it casual'*) exit 1 ;;
          exec*--ephemeral*--ignore-user-config*--sandbox*read-only*shell_tool=false*--disable*hooks*--output-schema*' -') ;;
          *) exit 2 ;;
        esac
        grep -q '"text"' schema.json
        payload=$(cat)
        case "$payload" in
          *excluded*|*'Forwarded message'*) exit 3 ;;
          *'Keep it casual'*'private draft'*'$(false)'*) ;;
          *) exit 4 ;;
        esac
        echo '{"text":"Updated draft."}'
        """#)
    defer { try? FileManager.default.removeItem(at: cli) }
    var prefs = Preferences()
    prefs.agent = .claude
    prefs.voice = "excluded voice"
    prefs.learnVoice = true
    prefs.cleanupPrompt = "Keep it casual"
    prefs.setPath(cli.path, for: .codex)
    prefs.setPath("/missing/claude", for: .claude)
    let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
    #expect(saved.cleanupPrompt == "Keep it casual")
    let quote = "\n\n---------- Forwarded message ---------\nFrom: excluded@example.com\nSubject: excluded\n\nexcluded"
    let result = try await DraftCleanup(preferences: saved).clean("private draft\n$(false)" + quote)
    #expect(result == "Updated draft." + quote)
}

@Test func cleanupSupportsOldPreferencesAndBlankPrompt() async throws {
    let cli = try cleanupCLI(
        """
        grep -Fq 'Fix typos, grammar and punctuation.' || exit 1
        echo '{"text":"Fixed."}'
        """)
    defer { try? FileManager.default.removeItem(at: cli) }
    let old = try JSONEncoder().encode(Preferences())
    #expect(!String(decoding: old, as: UTF8.self).contains("cleanupPrompt"))
    var prefs = try JSONDecoder().decode(Preferences.self, from: old)
    prefs.setPath(cli.path, for: .codex)
    for prompt in [nil, "  \n"] {
        prefs.cleanupPrompt = prompt
        let result = try await DraftCleanup(preferences: prefs).clean("fixed")
        #expect(result == "Fixed.")
    }
}

@Test(arguments: ["exit 2", "echo 'unstructured output'", #"echo '{"text":"  "}'"#])
func cleanupRejectsFailuresAndEmptyEdits(_ script: String) async throws {
    let cli = try cleanupCLI(script)
    defer { try? FileManager.default.removeItem(at: cli) }
    var prefs = Preferences()
    prefs.setPath(cli.path, for: .codex)
    let request = DraftCleanup(preferences: prefs)
    await #expect(throws: Problem.self) { try await request.clean("Keep this draft") }
}

@Test func cleanupDoesNotSendAnEmptyForwardToCodex() async throws {
    let cli = try cleanupCLI(#"echo '{"text":"unexpected"}'"#)
    defer { try? FileManager.default.removeItem(at: cli) }
    var prefs = Preferences()
    prefs.setPath(cli.path, for: .codex)
    let request = DraftCleanup(preferences: prefs)
    await #expect(throws: Problem.self) {
        try await request.clean("\n\n---------- Forwarded message ---------\nConfidential original")
    }
}
