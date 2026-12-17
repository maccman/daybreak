import Foundation
import Testing

@testable import Daybreak
@testable import DaybreakCore

private final class HookFixture {
    let folder: URL
    let cli: URL
    let box = Mailbox(email: "support@example.org", cursor: "1")

    @MainActor init(_ model: Model, agent: MessageHook.Harness, script: String) throws {
        folder = model.store.url.deletingLastPathComponent()
        cli = folder.appendingPathComponent("test harness")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let binary = Bundle(for: HookFixture.self).bundleURL.deletingLastPathComponent().appendingPathComponent(
            "Daybreak")
        model.messageHooks.installer = MCPInstaller(config: .init(command: binary.path), process: .init(home: folder))
        model.db = Inbox()
        model.db.mailboxes = [box]
        model.db.preferences.mcpAccess = [box.id.key: .update]
        model.db.preferences.setHookPath(cli.path, for: agent)
        model.db.preferences.messageHooks = [
            box.id.key: MessageHook(agent: agent, instructions: "Use my billing skill.")
        ]
        model.configureMCP()
    }

    @MainActor func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Problem("Fixture timed out.") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

// Stand in for the model provider but use the real Daybreak stdio helper, socket and writer.
private let harness = #"""
    #!/usr/bin/python3
    import json, os, pathlib, subprocess, sys
    home = pathlib.Path(os.environ["HOME"])
    args = sys.argv[1:]
    prompt = sys.stdin.read()
    if args == ["features", "list"]:
        print("host_skills_read   under development  false")
        sys.exit(0)
    if args[0] == "exec":
        assert "host_skills_read" in args
        assert "--ignore-user-config" in args and "read-only" in args and args[-1] == "-"
        def config(key):
            prefix = "mcp_servers.daybreak_incoming." + key + "="
            return json.loads(next(a[len(prefix):] for a in args if a.startswith(prefix)))
        server = {"command": config("command"), "args": config("args")}
    elif args[0] == "-p":
        assert "--strict-mcp-config" in args and "dontAsk" in args
        assert "Skill" in args and args[args.index("--setting-sources")+1] == "user"
        server = json.loads(args[args.index("--mcp-config")+1])["mcpServers"]["daybreak_incoming"]
    else:
        assert "--sandbox" in args and "--input-format" in args
        prompt = json.loads(prompt)["message"]["content"]
        server = json.load(open(".agents/mcp_config.json"))["mcpServers"]["daybreak_incoming"]
    assert "Use my billing skill." in prompt and "read_conversation" in prompt
    assert not any(s in prompt + repr(args) for s in ["Invoice", "Anna", "example.org", "same-message", "check the invoice"])
    assert server["args"][:2] == ["mcp", "--new-message"]
    with (home / "invocations").open("a") as log:
        print(server["args"][2], file=log)
    proc = subprocess.Popen([server["command"], "--daybreak-cli", *server["args"]],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def rpc(method, params):
        request = {"jsonrpc":"2.0", "id":1, "method":method, "params":params}
        if method.startswith("notifications/"):
            del request["id"]
        print(json.dumps(request), file=proc.stdin, flush=True)
        if "id" in request:
            return json.loads(proc.stdout.readline())["result"]
    rpc("initialize", {"protocolVersion":"2025-11-25"})
    rpc("notifications/initialized", {})
    tools = {t["name"]: t["inputSchema"] for t in rpc("tools/list", {})["tools"]}
    assert set(tools) == {"read_conversation", "update_conversation"}
    assert set(tools["update_conversation"]["properties"]) == {"version","note","suggested_reply"}
    def call(name, **arguments):
        return rpc("tools/call", {"name":name,"arguments":arguments})
    assert call("read_conversation", id="same")["isError"]
    row = call("read_conversation")["structuredContent"]
    assert row["can_suggest"] and row["messages"][-1]["text"] == "Please check the invoice."
    for forbidden in [{"archive":True}, {"add_tag":"bad"}, {"account":"samples"}, {"operation_id":"evil"}]:
        assert call("update_conversation", version=row["version"], note="bad", **forbidden)["isError"]
    assert call("update_conversation", version="stale", note="bad")["isError"]
    for expected in ["applied", "already_applied"]:
        result = call("update_conversation", version=row["version"], note="Check billing", suggested_reply="Thanks, Anna.")
        assert result["structuredContent"]["status"] == expected
    proc.stdin.close()
    assert proc.wait(timeout=5) == 0
    (home / "done").touch()
    """#

@Test @MainActor func newMessageHookRunsOnceViaScopedMCP() async throws {
    for agent in MessageHook.Harness.allCases {
        try await withInbox { m in
            let fixture = try HookFixture(m, agent: agent, script: harness)
            let box = fixture.box
            let other = Mailbox(email: "private@example.org", cursor: "1")
            m.db.mailboxes.append(other)
            m.db.preferences.mcpAccess?[other.id.key] = .update
            let mail = customer(box)
            m.merge([mail], arrivals: [], initial: true)
            m.merge([mail], arrivals: [])
            #expect(m.messageHooks.status.isEmpty)
            m.edit(mail.id) {
                $0.decision = InboxDecision(
                    attention: .information, category: .other, confidence: 1, categoryConfidence: 1)
            }
            m.merge([mail, customer(other)], arrivals: [mail.id, customer(other).id])
            m.merge([mail], arrivals: [mail.id])
            try await fixture.waitFor {
                guard let status = m.messageHooks.status[box.id.key] else { return false }
                return !status.contains("reviewing")
            }
            try #require(m.messageHooks.status[box.id.key] == "Last message reviewed.", "\(agent)")
            #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("done").path))
            let stored = try Persistence(url: m.store.url).load()
            let thread = try #require(stored.items.first { $0.id == mail.id })
            #expect(thread.notes.map(\.text) == ["Check billing"])
            #expect(stored.conversation(for: thread).suggestion?.text == "Thanks, Anna.")
            #expect(thread.draft.isEmpty && m.pendingSend == nil && stored.drafts.isEmpty)
            #expect(m.lookup(customer(other).id)?.notes.isEmpty == true)
            m.db = stored
            m.merge([mail], arrivals: [mail.id])
            let runs = try String(contentsOf: fixture.folder.appendingPathComponent("invocations"), encoding: .utf8)
                .split(separator: "\n")
            #expect(runs.count == 1)
            let token = try #require(runs.first.flatMap { UUID(uuidString: String($0)) })
            #expect(throws: Problem.self) {
                try MCPBridge.request(Data("{}".utf8), folder: MCPBridge.endpoint(for: token))
            }
        }
    }
}

@Test @MainActor func newMessageHookRejectsUnconfirmedSentPrivateOrSensitiveMail() async throws {
    try await withInbox { m in
        let fixture = try HookFixture(m, agent: .codex, script: "#!/bin/sh\nexit 1")
        let box = fixture.box
        var sent = customer(box, thread: "sent")
        sent.posts[0].mine = true
        var otp = customer(box, thread: "otp")
        otp.posts[0].mail?.hasPasscodeHeader = true
        var unclear = customer(box, thread: "unclear")
        unclear.posts[0].mail?.uncertainAudience = true
        var team = customer(box, thread: "team")
        team.posts[0].mail?.teamReference = "internal"
        var code = customer(box, thread: "code")
        code.posts[0].text = "Your verification code is 123456."
        let incoming = [sent, otp, unclear, team, code]
        m.merge(incoming, arrivals: Set(incoming.map(\.id)))
        let listed = customer(box, thread: "history")
        m.merge([listed], arrivals: [], initial: true)
        m.merge([listed])
        for item in m.db.items {
            #expect(m.db.newMessage(for: item, index: m.conversations) == nil, "\(item.id)")
        }
        m.db.preferences.messageHooks = nil
        let mail = customer(box)
        m.merge([mail], arrivals: [mail.id])
        let current = try #require(m.lookup(mail.id))
        #expect(m.db.newMessage(for: current, index: m.conversations) == nil)
        let config = [box.id.key: MessageHook(agent: .codex)]
        m.db.preferences.messageHooks = config
        #expect(m.db.newMessage(for: current, index: m.conversations) != nil)
        m.db.setPaused(true, for: box.id)
        #expect(m.db.newMessage(for: current, index: m.conversations) == nil)
        m.db.setPaused(false, for: box.id)
        m.db.preferences.mcpAccess?[box.id.key] = .read
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
        m.db.preferences.mcpAccess?[box.id.key] = .update
        m.db.preferences.messageHooks = config
        m.db.preferences.setPath("/changed", for: .codex)
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
        m.db.preferences.messageHooks = config
        m.db.setLocalAutomationOnly(true, for: box.id)
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
        m.db.preferences.messageHooks = config
        m.db.removeConnection(box.id)
        #expect(m.db.preferences.messageHooks?[box.id.key] == nil)
    }
}

@Test @MainActor func newMessageHookCancelsSupersededAndRevokedRuns() async throws {
    try await withInbox { m in
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" >> "$HOME/args"
            exec /bin/sleep 60
            """
        let fixture = try HookFixture(m, agent: .claude, script: script)
        let box = fixture.box
        m.db.preferences.autoDraft = true
        m.db.rules = [Rule(.gmail, sender: "anna@pine.example", bucket: .needs, mailAccount: box.email)]
        let first = customer(box)
        m.merge([first], arrivals: [first.id])
        #expect(m.jobs.isEmpty)
        func tokens() -> [UUID] {
            let args = try? String(contentsOf: fixture.folder.appendingPathComponent("args"), encoding: .utf8)
            return (args ?? "").split(separator: "\n").compactMap { line in
                guard let servers = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    let configs = servers["mcpServers"] as? [String: [String: Any]],
                    let argv = configs["daybreak_incoming"]?["args"] as? [String], let last = argv.last
                else { return nil }
                return UUID(uuidString: last)
            }
        }
        @concurrent func read(_ token: UUID) async throws -> String {
            let data = try MCPBridge.request(
                Data(#"{"name":"read_conversation","arguments":{}}"#.utf8), folder: MCPBridge.endpoint(for: token))
            return String(decoding: data, as: UTF8.self)
        }
        try await fixture.waitFor { tokens().count == 1 }
        let token = try #require(tokens().first)
        #expect(try await read(token).contains("same-message"))
        var reply = first
        reply.posts[0].id = "another-message"
        reply.revision = "another-message"
        m.merge([reply], arrivals: [reply.id])
        await #expect(throws: Problem.self) { try await read(token) }
        try await fixture.waitFor { tokens().count == 2 }
        let second = try #require(tokens().last)
        #expect(try await read(second).contains("another-message"))
        let queued = customer(box, thread: "waiting")
        m.merge([queued], arrivals: [queued.id])
        m.db.preferences.mcpAccess = nil
        await #expect(throws: Problem.self) { try await read(second) }
        #expect(m.messageHooks.status.isEmpty)
        #expect(m.pendingSend == nil && m.jobs.isEmpty && tokens().count == 2)
    }
}

@Test @MainActor func newMessageHookDiscardsFailedOutputAndContinuesQueue() async throws {
    try await withInbox { m in
        let script = """
            #!/bin/sh
            echo 'private diagnostic' >&2
            echo 'private response'
            if test ! -f "$HOME/first"; then touch "$HOME/first"; exit 1; fi
            touch "$HOME/second"
            """
        let fixture = try HookFixture(m, agent: .claude, script: script)
        let first = customer(fixture.box)
        let second = customer(fixture.box, thread: "second")
        m.merge([first, second], arrivals: [first.id, second.id])
        try await fixture.waitFor { m.messageHooks.status[fixture.box.id.key]?.hasPrefix("No message read") == true }
        #expect(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("second").path))
        #expect(!m.messageHooks.status.values.contains(where: { $0.contains("private") }))
        #expect(m.db.items.allSatisfy { $0.notes.isEmpty && $0.replyProposal == nil })
        #expect(m.pendingSend == nil)
    }
}
