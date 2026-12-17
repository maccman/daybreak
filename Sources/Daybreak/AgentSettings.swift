import AppKit
import DaybreakCore
import SwiftUI

struct AgentSettings: View {
    @Bindable var m: Model

    var body: some View {
        Form {
            MCPSettings(m: m)
            MessageHookSettings(m: m)

            Section {
                Picker("Assistant for manual drafts", selection: $m.db.preferences.agent) {
                    ForEach(Source.agents) { src in Text(src.rawValue).tag(src) }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("Writing preferences")
                    TextField(
                        "Writing preferences", text: $m.db.preferences.voice,
                        prompt: Text("Keep replies brief and skip the sign-off"), axis: .vertical
                    )
                    .labelsHidden().lineLimit(2...5).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                }.padding(.vertical, 3)
                Toggle("Match my writing style", isOn: $m.db.preferences.learnVoice)
                    .help("Use up to three recent replies to the same person as examples.")
            } header: {
                Text("Drafting")
            } footer: {
                Text(
                    "Your writing preferences apply to both manual and automatic suggestions. Style matching shares up to three recent replies to the same person from the same account. Your agent may use a cloud service."
                )
            }

            Section {
                ForEach(MessageHook.Harness.allCases, id: \.self) { agent in
                    AgentExecutable(
                        agent: agent,
                        path: Binding(
                            get: { m.db.preferences.paths[agent.pathKey] ?? "" },
                            set: {
                                if let source = agent.source, m.db.preferences.triage.agent == source {
                                    m.decisions.reset()
                                }
                                m.db.preferences.setHookPath($0, for: agent)
                            }
                        ))
                }
            } header: {
                Text("Command-line tools")
            } footer: {
                Text(
                    "Install and sign in from Terminal. Changing a path turns off triage and new message runs that use that tool."
                )
            }
        }
    }
}

private struct AgentExecutable: View {
    let agent: MessageHook.Harness
    @Binding var path: String
    @State private var expanded = false

    var body: some View {
        let detected = agent.executable(path: path)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Executable path", text: $path, prompt: Text(agent.executable() ?? "Absolute path"))
                        .textFieldStyle(.roundedBorder).labelsHidden().font(.system(.callout, design: .monospaced))
                    Button("Choose…") { choose() }
                }
                HStack {
                    Link(
                        "Setup Guide",
                        destination: URL(
                            string: agent.source?.setup ?? "https://antigravity.google/docs/cli/getting-started/")!)
                    Spacer()
                    if !path.isEmpty {
                        Button("Use Automatic Detection") { path = "" }
                    }
                }
            }.padding(.vertical, 5)
        } label: {
            HStack(spacing: 10) {
                if let source = agent.source {
                    Mark(source: source, size: 18)
                } else {
                    Image(systemName: "terminal").frame(width: 18)
                }
                Text(agent.rawValue)
                Spacer()
                if detected != nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Detected").foregroundStyle(.secondary)
                } else {
                    Text(path.isEmpty ? "Not found" : "Check path").foregroundStyle(.secondary)
                }
            }.help(detected ?? "Check installation or specify an executable path")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the \(agent.rawValue) executable."
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

private struct MessageHookSettings: View {
    var m: Model

    var body: some View {
        Section {
            if m.db.mailboxes.isEmpty {
                Text("Connect Gmail to run an agent when a new message arrives.").foregroundStyle(.secondary)
            }
            ForEach(m.db.mailboxes) { box in
                mailbox(box)
            }
        } header: {
            Text("Run an agent on new mail")
        } footer: {
            if !m.db.mailboxes.isEmpty {
                Text(
                    "For automatic suggestions, grant Read and update access above. The agent can use skills, leave private notes and draft replies. Each run may share up to 10 conversations from one mailbox with the provider and incur charges. Only you can send."
                ).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func mailbox(_ box: Mailbox) -> some View {
        let account = box.id.key
        let hook = m.db.preferences.messageHooks?[account]
        let enabled = m.db.mcpAccounts[account] == .update && m.writable && m.messageHooks.installer != nil
        VStack(alignment: .leading, spacing: 6) {
            Picker(
                box.email,
                selection: Binding(
                    get: { m.db.preferences.messageHooks?[account]?.agent },
                    set: { agent in
                        var hooks = m.db.preferences.messageHooks ?? [:]
                        hooks[account] = agent.map { MessageHook(agent: $0, instructions: hook?.instructions ?? "") }
                        m.db.preferences.messageHooks = hooks.isEmpty ? nil : hooks
                        m.save()
                    }
                )
            ) {
                Text("Off").tag(nil as MessageHook.Harness?)
                ForEach(MessageHook.Harness.allCases, id: \.self) { agent in
                    let installed = agent.executable(in: m.db.preferences) != nil
                    Text(installed ? agent.rawValue : "\(agent.rawValue) · Not found")
                        .tag(Optional(agent)).disabled(!enabled || !installed)
                }
            }.disabled(!enabled && hook == nil)
            if let hook {
                TextField(
                    "Instructions for \(box.email)",
                    text: Binding(
                        get: { m.db.preferences.messageHooks?[account]?.instructions ?? "" },
                        set: { m.db.preferences.messageHooks?[account]?.instructions = $0 }
                    ), prompt: Text("Suggest replies to billing questions and skip receipts"),
                    axis: .vertical
                )
                .labelsHidden().lineLimit(2...5).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                if m.db.paused(box.id) {
                    Text("Paused with this mailbox.").foregroundStyle(.secondary)
                } else if hook.agent.executable(in: m.db.preferences) == nil {
                    Text("Check the executable path below.").foregroundStyle(.secondary)
                } else if let status = m.messageHooks.status[account] {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 3)
    }
}
