import DaybreakCore
import Foundation
import Observation

extension MCPInstaller {
    /// Use the signed helper from this app for this run only. Keep user registrations untouched.
    func run(_ batch: MessageBatch, executable: String) async throws {
        let args = ["mcp", "--new-message", batch.token.uuidString]
        let server: [String: Any] = ["command": config.command, "args": args]
        let json = try JSONSerialization.data(withJSONObject: ["mcpServers": ["daybreak_incoming": server]])
        var arguments: [String]
        var input = batch.prompt
        var workspace: URL?
        defer { if let workspace { try? FileManager.default.removeItem(at: workspace) } }
        switch batch.hook.agent {
        case .codex:
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let command = String(decoding: try encoder.encode(config.command), as: UTF8.self)
            let parameters = String(decoding: try encoder.encode(args), as: UTF8.self)
            arguments = [
                "exec", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check", "--sandbox", "read-only",
                "-c", "features.shell_tool=false", "-c", "web_search=\"disabled\"",
                "--disable", "hooks", "--disable", "apps", "--disable", "plugins", "--disable", "multi_agent",
                "--disable", "image_generation",
                "-c", "mcp_servers.daybreak_incoming.command=\(command)",
                "-c", "mcp_servers.daybreak_incoming.args=\(parameters)",
                "-c", "mcp_servers.daybreak_incoming.default_tools_approval_mode=\"approve\"",
            ]
            // Recent Codex builds can read a skill without giving the model a shell.
            if let features = try? await process.run(executable, ["features", "list"]),
                String(decoding: features, as: UTF8.self).split(separator: "\n").contains(where: {
                    $0.hasPrefix("host_skills_read ")
                })
            {
                arguments += ["--enable", "host_skills_read"]
            }
            arguments.append("-")
        case .claude:
            arguments = [
                "-p", "--no-session-persistence", "--setting-sources", "user", "--settings",
                #"{"disableAllHooks":true}"#, "--strict-mcp-config",
                "--mcp-config", String(decoding: json, as: UTF8.self), "--permission-mode", "dontAsk",
                "--tools", "Skill", "--allowedTools",
                "Skill,mcp__daybreak_incoming__read_conversation,mcp__daybreak_incoming__update_conversation",
            ]
        case .antigravity:
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            workspace = folder
            let agents = folder.appendingPathComponent(".agents")
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: false)
            try json.write(to: agents.appendingPathComponent("mcp_config.json"))
            let settings = """
                {"permissions":{"allow":["mcp(daybreak_incoming/read_conversation)","mcp(daybreak_incoming/update_conversation)"],
                "deny":["command(*)","write_file(*)","read_url(*)","execute_url(*)","download_url(*)"]}}
                """
            arguments = [
                "--no-server", "--input-format", "stream-json", "--output-format", "stream-json",
                "--sandbox", "--settings", settings,
            ]
            let event = try JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": input]])
            input = String(decoding: event, as: UTF8.self) + "\n"
        }
        let seconds = 180 + 30 * (batch.messages.count - 1)
        _ = try await process.run(
            executable, arguments, input: input, directory: workspace, timeout: .seconds(seconds), captureOutput: false)
    }
}

/// Serialize launches across mailboxes. Never resume a backlog after the inbox closes.
@MainActor @Observable final class MessageHooks {
    private(set) var status = [String: String]()
    @ObservationIgnored var installer = MCPInstaller.bundled
    // Each entry belongs to one mailbox in one sync. Never fill a partial batch from the next entry.
    @ObservationIgnored private var pending = [ArraySlice<NewMessage>]()
    @ObservationIgnored private var active: MessageBatch?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var bridge: MCPBridge?

    func enqueue(_ arrivals: [String], in model: Model) {
        guard model.mcpBridge != nil, model.db.preferences.messageHooks?.isEmpty == false else { return }
        var seen = Set<String>()
        let messages = arrivals.compactMap { id -> NewMessage? in
            guard seen.insert(id).inserted, let item = model.lookup(id) else { return nil }
            return model.db.newMessage(for: item, index: model.conversations)
        }
        for group in Dictionary(grouping: messages, by: \.account).values {
            pending.append(group[...])
        }
        startNext(in: model)
    }

    func checkAccess(in model: Model) {
        guard active != nil || !pending.isEmpty else { return }
        let accounts = model.db.mcpAccounts
        func enabled(_ account: String, _ hook: MessageHook) -> Bool {
            accounts[account] == .update && model.db.preferences.messageHooks?[account] == hook
        }
        pending.removeAll { group in
            guard let first = group.first else { return true }
            return !enabled(first.account, first.hook)
        }
        guard let active else { return }
        // A newer reply supersedes just its own conversation. The remaining references stay valid.
        if !enabled(active.account, active.hook)
            || !active.messages.values.contains(where: { model.lookup($0.id)?.revision == $0.revision })
        {
            cancel()
        }
    }

    func stop() {
        pending.removeAll()
        cancel()
    }

    private func cancel() {
        bridge = nil
        task?.cancel()
        if let active { status[active.account] = nil }
    }

    private func current(_ message: NewMessage, in model: Model) -> Bool {
        guard model.writable, model.mcpBridge != nil, let item = model.lookup(message.id) else { return false }
        return model.db.newMessage(for: item, index: model.conversations) == message
    }

    private func nextBatch(in model: Model) -> MessageBatch? {
        while !pending.isEmpty {
            var messages = [NewMessage]()
            while messages.count < MessageBatch.limit, let message = pending[0].popFirst() {
                if current(message, in: model) { messages.append(message) }
            }
            if pending[0].isEmpty { pending.removeFirst() }
            if let batch = MessageBatch(messages) { return batch }
        }
        return nil
    }

    private func startNext(in model: Model) {
        guard task == nil, !pending.isEmpty else { return }
        task = Task {
            while !Task.isCancelled, let batch = nextBatch(in: model) {
                active = batch
                await run(batch, in: model)
                bridge = nil
                active = nil
            }
            task = nil
            // Cancelling an active batch can leave another mailbox or a newer delivery waiting.
            startNext(in: model)
        }
    }

    private func run(_ batch: MessageBatch, in model: Model) async {
        let account = batch.account
        let agent = batch.hook.agent
        let count = batch.messages.count
        guard let installer, let executable = agent.executable(in: model.db.preferences) else {
            status[account] = "Check the \(agent.rawValue) installation and executable path."
            return
        }
        status[account] =
            count == 1
            ? "\(agent.rawValue) is reviewing a conversation…"
            : "\(agent.rawValue) is reviewing \(count) conversations…"
        var read = Set<String>()
        do {
            bridge = try MCPBridge(folder: MCPBridge.endpoint(for: batch.token)) { [weak self, weak model] data in
                let call = try MCPCall(data, batch: batch)
                guard let self, let model, self.bridge != nil, self.active?.token == batch.token,
                    let message = call.message,
                    self.current(message, in: model)
                else { throw Problem("This conversation is no longer available. Continue with the others.") }
                guard call.isRead || read.contains(message.id) else {
                    throw Problem("Read this conversation before updating it.")
                }
                let result = try model.handleMCP(call)
                if call.isRead { read.insert(message.id) }
                return result
            }
            try await installer.run(batch, executable: executable)
            guard !Task.isCancelled else { return }
            if read.isEmpty {
                status[account] = "No message read. Check the CLI login and MCP permissions."
            } else {
                status[account] =
                    count == 1 ? "Last message reviewed." : "Reviewed \(read.count) of \(count) conversations."
            }
        } catch {
            guard !Task.isCancelled else { return }
            status[account] = "\(agent.rawValue) couldn’t finish. Check the CLI version, login and MCP permissions."
        }
    }
}
