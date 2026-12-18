import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private let account = ["--account", "samples"]
private let update = account + ["--version", "v1", "--operation-id", "job-1"]

@Test func inboxCLIMapsCommandsToExistingRequests() throws {
    func call(_ args: [String], text: String = "") throws -> MCPCall {
        try MCPCall(InboxCLI.request(args) { Data(text.utf8) })
    }
    #expect(try call(["accounts", "--json"]).tool == .listAccounts)
    let list = try call(["inbox"] + account + ["--cursor", "c1"])
    #expect(list.tool == .list && list["account"] == "samples" && list["cursor"] == "c1")
    let read = try call(["read"] + account + ["sample-support", "--before", "m1"])
    #expect(read.tool == .read && read["id"] == "sample-support" && read["before"] == "m1")
    let note = try call(["note", "thread", "-"] + update, text: "Private\n$HOME 📨")
    #expect(note.tool == .update && note["note"] == "Private\n$HOME 📨")
    let reply = try call(["suggest", "thread", "Hi!"] + update)
    #expect(reply["suggested_reply"] == "Hi!" && reply["operation_id"] == "job-1" && reply["version"] == "v1")
    #expect(try call(["archive", "thread"] + update).archive)
    let changes = try call(
        ["update", "thread"] + update + ["--note", "-", "--remove-tag", "todo", "--add-tag", "billing", "--archive"],
        text: "Reviewed")
    #expect(changes.archive && changes["note"] == "Reviewed")
    #expect(changes["remove_tag"] == "todo" && changes["add_tag"] == "billing")
}

@Test func inboxCLIRejectsAmbiguousAndUnsafeChanges() {
    let args = ["update", "thread"] + update
    for invalid in [
        ["accounts"] + account, ["inbox"], ["inbox"] + account + account, ["read"] + account,
        ["read", "thread", "--conversation", "C1"] + account, ["send", "thread"] + update,
        ["archive", "thread"] + account, ["archive", "thread"] + account + ["--version", "v1"],
        ["archive", "thread"] + account + ["--operation-id", "op"], ["note", "thread", "", "extra"] + update,
        ["suggest", "thread", "Hello"] + update + ["--to", "someone@example.org"],
        ["note", "thread", "-"] + update, args, args + ["--note", "-", "--suggested-reply", "-"],
        args + ["--note", "one", "--note", "two"], args + ["--add-tag", "bad tag"],
        args + ["--note", String(repeating: "é", count: 2001)], args + ["--suggested-reply", "Hello", "--archive"],
        args + ["--archive", "--archive"], args + ["--note", "--archive"], args + ["--to", "other"],
    ] {
        #expect(throws: Problem.self) { try InboxCLI.request(invalid) { Data([0xff]) } }
    }
}

@Test @MainActor func inboxCLIAndMCPSharePermissionsVersionsAndRetryReceipts() async throws {
    try await withInbox { m in
        var sample = Samples.support()
        sample.replyProposal = nil
        m.db.items = [sample]
        try m.enableMCPSamples()
        m.configureMCP()
        let folder = m.store.url.deletingLastPathComponent()
        @concurrent func invoke(_ args: [String]) async throws -> Data {
            try MCPBridge.request(InboxCLI.request(args) { Data("Private".utf8) }, folder: folder)
        }
        let read = ["read", sample.id] + account
        let first = try await invoke(read)
        let view = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        let version = try #require(view["version"] as? String)
        let change =
            ["update", sample.id] + account + [
                "--version", version, "--operation-id", "invoice-1", "--note", "-", "--suggested-reply", "Hi Anna",
            ]
        await #expect(throws: Problem.self) { try await invoke(change) }
        m.db.preferences.mcpAccess = [Inbox.sampleAccount: .update]
        let response = try await invoke(change)
        #expect(try JSONDecoder().decode([String: String].self, from: response)["status"] == "applied")
        let retry = try m.handleMCP(InboxCLI.request(change) { Data("Private".utf8) })
        #expect(try JSONDecoder().decode([String: String].self, from: retry)["status"] == "already_applied")
        let current = try #require(m.lookup(sample.id))
        #expect(current.notes.count == sample.notes.count + 1 && current.posts == sample.posts)
        #expect(current.replyProposal != nil && m.pendingSend == nil)
        let visible = String(decoding: try await invoke(read), as: UTF8.self)
        #expect(
            !visible.contains("Private") && !visible.contains("Hi Anna") && !visible.contains("writing_preferences"))
        let stale = ["note", sample.id, "Again"] + account + ["--version", version, "--operation-id", "invoice-2"]
        await #expect(throws: Problem.self) { try await invoke(stale) }
        m.db.preferences.mcpAccess = nil
        await #expect(throws: Problem.self) { try await invoke(read) }
    }
}
