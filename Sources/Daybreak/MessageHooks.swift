import DaybreakCore
import Foundation
import Observation

extension MCPInstaller {
    /// Use the signed helper from this app for this run only. Keep user registrations untouched.
    func run(_ hook: MessageHook, executable: String, token: UUID) async throws {
        let args = ["mcp", "--new-message", token.uuidString]
        let server: [String: Any] = ["command": config.command, "args": args]
        let json = try JSONSerialization.data(withJSONObject: ["mcpServers": ["daybreak_incoming": server]])
        var arguments: [String]
        var input = hook.prompt
        var workspace: URL?
        defer { if let workspace { try? FileManager.default.removeItem(at: workspace) } }
        switch hook.agent {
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
        _ = try await process.run(
            executable, arguments, input: input, directory: workspace, timeout: .seconds(180), captureOutput: false)
    }
}

/// Serialize launches across mailboxes. Never resume a backlog after the inbox closes.
@MainActor @Observable final class MessageHooks {
    private(set) var status = [String: String]()
    @ObservationIgnored var installer = MCPInstaller.bundled
    @ObservationIgnored private var pending = [NewMessage]()
    @ObservationIgnored private var active: NewMessage?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var bridge: MCPBridge?

    func enqueue(_ arrivals: [String], in model: Model) {
        guard model.mcpBridge != nil, model.db.preferences.messageHooks?.isEmpty == false else { return }
        for id in arrivals {
            guard let item = model.lookup(id), let message = model.db.newMessage(for: item, index: model.conversations)
            else { continue }
            pending.removeAll { $0.id == id }
            pending.append(message)
        }
        startNext(in: model)
    }

    func checkAccess(in model: Model) {
        guard active != nil || !pending.isEmpty else { return }
        let accounts = model.db.mcpAccounts
        func enabled(_ message: NewMessage) -> Bool {
            accounts[message.account] == .update && model.db.preferences.messageHooks?[message.account] == message.hook
        }
        pending.removeAll { !enabled($0) }
        if let active, !enabled(active) || model.lookup(active.id)?.revision != active.revision {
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

    private func startNext(in model: Model) {
        guard task == nil else { return }
        while !pending.isEmpty {
            let message = pending.removeFirst()
            guard current(message, in: model) else { continue }
            active = message
            task = Task {
                await run(message, in: model)
                bridge = nil
                active = nil
                task = nil
                startNext(in: model)
            }
            return
        }
    }

    private func run(_ message: NewMessage, in model: Model) async {
        guard !Task.isCancelled, current(message, in: model) else { return }
        let account = message.account
        let agent = message.hook.agent
        guard let installer, let executable = agent.executable(in: model.db.preferences) else {
            status[account] = "Check the \(agent.rawValue) installation and executable path."
            return
        }
        let token = UUID()
        status[account] = "\(agent.rawValue) is reviewing a message…"
        var read = false
        do {
            bridge = try MCPBridge(folder: MCPBridge.endpoint(for: token)) { [weak self, weak model] data in
                guard let self, let model, self.bridge != nil, self.active == message,
                    self.current(message, in: model)
                else { throw Problem("This new message is no longer available.") }
                let result = try model.handleMCP(data, message: message)
                read = true
                return result
            }
            try await installer.run(message.hook, executable: executable, token: token)
            guard !Task.isCancelled else { return }
            status[account] =
                read ? "Last message reviewed." : "No message read. Check the CLI login and MCP permissions."
        } catch {
            guard !Task.isCancelled else { return }
            status[account] = "\(agent.rawValue) couldn’t finish. Check the CLI version, login and MCP permissions."
        }
    }
}
