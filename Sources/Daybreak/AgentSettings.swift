import AppKit
import DaybreakCore
import SwiftUI

struct AgentSettings: View {
    @Bindable var m: Model
    private enum Panel: String, Identifiable {
        case apps = "Connected Apps"
        case skills = "Manage Skills"
        case advanced = "Advanced"
        var id: Self { self }
    }
    @State private var panel: Panel?

    var body: some View {
        Form {
            MessageHookSettings(m: m)

            Section {
                Picker("Writing assistant", selection: $m.db.preferences.agent) {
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
                Text("Suggested replies")
            } footer: {
                Text(
                    "Manual suggestions and agents on new mail use these preferences. Style matching shares up to three recent replies to the same person from this account with your provider."
                )
            }

            Section {
                HStack {
                    Button("Connected Apps…") { panel = .apps }
                    Button("Manage Skills…") { panel = .skills }
                    Spacer()
                    Button("Advanced…") { panel = .advanced }
                }
            }
        }
        .sheet(item: $panel) { panel in
            SettingsSheet(title: panel.rawValue) {
                switch panel {
                case .apps: Form { MCPSettings(advanced: false, m: m) }
                case .skills: SkillsView(m: m)
                case .advanced: advanced
                }
            }
        }
    }

    private var advanced: some View {
        Form {
            MCPSettings(advanced: true, m: m)
            ReportDiagnostics(m: m)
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
    let m: Model
    var body: some View {
        Section {
            if m.db.mailboxes.isEmpty {
                Button("Connect Gmail…") { m.settingsSection = .connections }
            }
            ForEach(m.db.mailboxes) { box in
                AgentMailbox(m: m, box: box)
            }
            if m.db.preferences.showSample {
                HStack(spacing: 12) {
                    Text("Samples")
                    Spacer()
                    MailboxAccess(m: m, label: "MCP access for samples", account: Inbox.sampleAccount)
                        .labelsHidden().frame(width: 160)
                    Color.clear.frame(width: 149, height: 1)
                }
            }
        } header: {
            HStack(spacing: 12) {
                Text("Gmail")
                Spacer()
                Text("MCP access").frame(width: 160, alignment: .leading)
                Text("On new mail").frame(width: 119, alignment: .leading)
                Color.clear.frame(width: 18, height: 1)
            }
        } footer: {
            Text(
                "Any app running as you can use enabled mailboxes while the inbox is open. Read and update allows tags, local archive, private notes and suggested replies. A new mail run may share up to 10 conversations with your provider and incur charges. Only you can send."
            )
        }
    }
}

private struct AgentMailbox: View {
    let m: Model
    let box: Mailbox
    @State private var instructions = false

    var body: some View {
        let account = box.id.key
        let hook = m.db.preferences.messageHooks?[account]
        let available = !m.db.paused(box.id) && !box.localAutomationOnly
        let enabled = m.db.mcpAccounts[account] == .update && m.writable && m.messageHooks.installer != nil
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Text(verbatim: box.email).lineLimit(1).truncationMode(.middle).help(box.email)
                Spacer()
                MailboxAccess(m: m, label: "MCP access for \(box.email)", account: account, available: available)
                    .labelsHidden().frame(width: 160)
                Picker(
                    "On new mail for \(box.email)",
                    selection: Binding(
                        get: { m.db.preferences.messageHooks?[account]?.agent },
                        set: { agent in
                            var hooks = m.db.preferences.messageHooks ?? [:]
                            hooks[account] = agent.map {
                                MessageHook(agent: $0, instructions: hooks[account]?.instructions ?? "")
                            }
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
                }.labelsHidden().frame(width: 119).disabled(!enabled && hook == nil)
                Button {
                    instructions = true
                } label: {
                    Image(systemName: "ellipsis.circle").imageScale(.large)
                }
                .buttonStyle(.plain).disabled(hook == nil).frame(width: 18)
                .help("Edit instructions").accessibilityLabel("Edit instructions for \(box.email)")
                .popover(isPresented: $instructions) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Instructions for \(hook?.agent.rawValue ?? "new mail")").font(.headline)
                        Text(verbatim: box.email).foregroundStyle(.secondary)
                        TextField(
                            "Instructions",
                            text: Binding(
                                get: { m.db.preferences.messageHooks?[account]?.instructions ?? "" },
                                set: { m.db.preferences.messageHooks?[account]?.instructions = $0 }
                            ), prompt: Text("Suggest replies to billing questions and skip receipts"), axis: .vertical
                        )
                        .labelsHidden().lineLimit(3...6).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                        HStack {
                            Spacer()
                            Button("Done") { instructions = false }.keyboardShortcut(.defaultAction)
                        }
                    }.padding(18).frame(width: 360)
                }
            }
            if !available {
                HStack {
                    Text(m.db.paused(box.id) ? "Sync paused" : "MCP & cloud triage off").foregroundStyle(.secondary)
                    Button("Connections…") { m.settingsSection = .connections }
                }
            } else if let hook {
                if hook.agent.executable(in: m.db.preferences) == nil {
                    Text("Check the executable path in Advanced.").foregroundStyle(.secondary)
                } else if let status = m.messageHooks.status[account] {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 3)
    }
}

private struct ReportDiagnostics: View {
    let m: Model
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        let delivery = ReportCommand(
            home: LocalPaths.home, command: SkillLibrary.resources.appendingPathComponent("daybreak"))
        Section {
            HStack {
                Button(testing ? "Testing…" : "Test Delivery") {
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            try await m.testDelivery(using: delivery)
                            result = "Test received in \(LocalPaths.folderName)"
                        } catch { result = error.localizedDescription }
                    }
                }.disabled(testing || !m.writable || delivery.status != .installed)
                if m.db.preferences.triageSources?.contains(.local) == true {
                    Button("Send Test Report to Inbox") {
                        do {
                            let report = try AgentNotice.parse([
                                "notify", "Backup completed", "Verification passed. No action needed.", "--agent",
                                "Daybreak Test",
                            ]) { Data() }
                            try report.enqueue(in: LocalPaths.support)
                            if m.importReports() {
                                result = "Test report added to Inbox."
                            } else {
                                result = "Couldn’t import the test report."
                            }
                        } catch { result = error.localizedDescription }
                    }.disabled(testing || !m.writable)
                }
            }
            if let result { Text(result).foregroundStyle(.secondary) }
        } header: {
            Text("Reports")
        } footer: {
            if delivery.status != .installed { Text("Install or relink the CLI in Manage Skills to test delivery.") }
            if m.db.preferences.triageSources?.contains(.local) == true {
                Text("Test reports use the triage provider selected for agent notifications.")
            }
        }
    }
}
