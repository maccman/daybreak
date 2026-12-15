import DaybreakCore
import SwiftUI

extension Source {
    var guidance: String {
        switch self {
        case .gmail:
            "Use a desktop OAuth client with the Gmail API enabled, or paste a temporary OAuth token. Reading requires gmail.readonly. Sending requires gmail.send."
        case .slack:
            "Paste a Slack user OAuth token (xoxp) with search:read. Add chat:write to reply. The search query controls which messages you import."
        case .github:
            "Use a classic personal access token with notifications. Access to private issues and comments requires repo. For public repositories, use public_repo to comment."
        case .linear:
            "Create a personal API key in Linear’s Security & access settings. Allow read access for issues and comment access for replies."
        default: "Install and sign in from Terminal, then check the path in Settings."
        }
    }
    var setup: String {
        switch self {
        case .gmail: "https://console.cloud.google.com/apis/credentials"
        case .slack: "https://api.slack.com/apps"
        case .github: "https://github.com/settings/tokens"
        case .linear: "https://linear.app/settings/account/security"
        case .claude: "https://code.claude.com/docs/en/quickstart"
        case .codex: "https://developers.openai.com/codex/cli/"
        case .local: "https://github.com/maccman/daybreak"
        }
    }
    var scope: String {
        switch self {
        case .gmail: "Inbox and Sent · recent 30 days, then incremental"
        case .github: "Issue and pull request notifications"
        case .slack: "Direct messages or a custom Slack search"
        case .linear: "Open issues assigned to you"
        default: "Local CLI"
        }
    }
}

struct Connections: View {
    @Bindable var m: Model
    @State private var selected: Source?
    @State private var removing: Source?
    var body: some View {
        VStack(spacing: 0) {
            Header(m: m) {
                if !m.syncing.isEmpty { ProgressView().controlSize(.small) }
                Button("Sync Now") { m.refresh(manual: true) }.disabled(m.db.accounts.isEmpty || !m.syncing.isEmpty)
            }
            Color.rule.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    Text("Accounts").font(.title3.weight(.medium))
                    Text(
                        "Choose what reaches your inbox. Credentials stay in macOS Keychain. You review every reply before it leaves Daybreak."
                    )
                    .foregroundStyle(Color.dim).lineSpacing(3)
                    VStack(spacing: 0) {
                        ForEach(Source.services) { source in
                            let linked = m.db.accounts.contains(source)
                            HStack(spacing: 14) {
                                Mark(source: source, size: 23).frame(width: 36, height: 36)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(source.rawValue).font(.system(size: 14, weight: .medium))
                                    if let problem = m.issues[source] {
                                        Text(problem).foregroundStyle(Color.sun).font(.callout)
                                    } else {
                                        Text(
                                            m.db.synced[source.rawValue].map { "Synced \($0.formatted())" }
                                                ?? source.scope
                                        )
                                        .font(.callout).foregroundStyle(Color.faint)
                                    }
                                }
                                Spacer()
                                Button(linked ? "Disconnect" : "Connect") {
                                    if linked { removing = source } else { selected = source }
                                }.disabled(
                                    m.syncing.contains(source)
                                        || (source == .gmail && (m.posting != nil || m.checking != nil))
                                        || m.db.items.contains { $0.source == source && m.sending.contains($0.id) })
                            }.padding(15)
                            if source != .linear { Color.rule.frame(height: 1).padding(.leading, 65) }
                        }
                    }.overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.edge) }
                    HStack {
                        Text("Agents").font(.title3.weight(.medium))
                        Spacer()
                        Button("Configure") { m.navigate(Route(page: .settings)) }
                    }.padding(.top, 8)
                    ForEach(Source.agents) { src in
                        let found = Agent.executable(src, path: m.db.preferences.paths[src.rawValue] ?? "") != nil
                        HStack(spacing: 12) {
                            Mark(source: src, size: 19)
                            Text(src.rawValue)
                            Spacer()
                            if found {
                                Text("CLI detected").foregroundStyle(Color.dim)
                            } else {
                                Link("Install", destination: URL(string: src.setup)!)
                            }
                        }.padding(.horizontal, 8)
                    }
                    Divider()
                    Toggle("Show sample inbox", isOn: $m.db.preferences.showSample).toggleStyle(.switch)
                    Text(
                        "Samples are labeled in each thread. Sample replies stay on your Mac. Asking an agent sends that conversation to the selected CLI."
                    ).font(.callout).foregroundStyle(Color.dim)
                }.frame(maxWidth: 600).padding(.horizontal, 38).padding(.vertical, 27)
            }
        }.sheet(item: $selected) { src in AccountSheet(m: m, source: src) }
            .alert(
                "Disconnect \(removing?.rawValue ?? "account")?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { source in
                Button("Disconnect", role: .destructive) { m.disconnect(source) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "This removes the saved credential, imported threads, rules, private notes and unsent drafts for this account from your Mac. The originals stay with the provider."
                )
            }
    }
}

struct AccountSheet: View {
    @Bindable var m: Model
    var source: Source
    @Environment(\.dismiss) var dismiss
    @State private var secret = ""
    @State private var client = ""
    @State private var oauth = true
    @State private var task: Task<Void, Never>?
    @State private var login: GoogleLogin?
    @State private var issue: String?
    var google: Bool { source == .gmail && oauth }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Mark(source: source, size: 23)
                Text("Connect \(source.rawValue)").font(.title2.weight(.medium))
                Spacer()
                Link("Account setup ↗", destination: URL(string: source.setup)!)
            }
            Text(source.guidance).foregroundStyle(Color.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if source == .gmail {
                Picker("Sign in", selection: $oauth) {
                    Text("Google OAuth").tag(true)
                    Text("Access token").tag(false)
                }.pickerStyle(.segmented).labelsHidden().onChange(of: oauth) { secret = "" }
                if google { TextField("Desktop client ID", text: $client) }
            }
            SecureField(google ? "Desktop client secret" : "Access token or API key", text: $secret)
            if source == .slack { TextField("Search query", text: $m.db.preferences.slackSearch) }
            if let issue { Text(issue).foregroundStyle(Color.sun).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(Color.dim)
                }
                Spacer()
                Button("Cancel") {
                    login?.cancel()
                    task?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(google ? "Sign In with Google" : "Connect") {
                    task = Task {
                        defer { task = nil }
                        do {
                            var credential = Credential(token: secret.trimmed)
                            if google {
                                let auth = GoogleLogin()
                                login = auth
                                credential = try await auth.signIn(id: client.trimmed, secret: secret.trimmed)
                            }
                            try Task.checkCancellation()
                            try await m.connect(source, credential: credential)
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    task != nil || secret.trimmed.isEmpty || (google && client.trimmed.isEmpty))
            }
        }.padding(26).frame(width: 470).interactiveDismissDisabled(task != nil)
    }
}

struct PreferencesView: View {
    @Bindable var m: Model
    @State private var reset = false
    var body: some View {
        VStack(spacing: 0) {
            Header(m: m) {
                Picker("Settings section", selection: $m.route.section) {
                    Text("General").tag(SettingsSection.general)
                    Text("Triage").tag(SettingsSection.triage)
                    Text("Skills").tag(SettingsSection.skills)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 246)
                Button("Shortcuts") { m.showKeys = true }.padding(.leading, 8)
            }
            Color.rule.frame(height: 1)
            if m.route.section == .skills {
                SkillsView(m: m)
            } else if m.route.section == .triage {
                TriageSettings(m: m)
            } else {
                Form {
                    Section("General") {
                        Picker("Appearance", selection: $m.db.preferences.appearance) {
                            ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                        }
                        Picker("Check for messages", selection: $m.db.preferences.refreshMinutes) {
                            Text("Manually").tag(0)
                            Text("Every minute").tag(1)
                            ForEach([5, 10, 30, 60], id: \.self) { Text("Every \($0) minutes").tag($0) }
                        }
                        TextField("Slack search", text: $m.db.preferences.slackSearch).textFieldStyle(.roundedBorder)
                    }
                    Section {
                        Picker("Writing assistant", selection: $m.db.preferences.agent) {
                            ForEach(Source.agents) { src in Text(src.rawValue).tag(src) }
                        }
                        ForEach(Source.agents) { src in
                            HStack {
                                Mark(source: src)
                                Text(src.rawValue).frame(width: 60, alignment: .leading)
                                TextField(
                                    Agent.executable(src) ?? "Absolute CLI path",
                                    text: Binding(
                                        get: { m.db.preferences.paths[src.rawValue] ?? "" },
                                        set: { m.db.preferences.paths[src.rawValue] = $0 })
                                ).textFieldStyle(.roundedBorder)
                                Link("Setup", destination: URL(string: src.setup)!)
                            }
                        }
                        TextField(
                            "Writing preferences", text: $m.db.preferences.voice,
                            prompt: Text("e.g. Keep it brief and skip the sign-off"), axis: .vertical
                        )
                        .lineLimit(2...5).textFieldStyle(.roundedBorder)
                        Toggle(
                            "Use my recent replies to the same person as style examples",
                            isOn: $m.db.preferences.learnVoice
                        )
                        Toggle("Automatically draft priority replies on sync", isOn: $m.db.preferences.autoDraft)
                    } header: {
                        Text("Agents")
                    } footer: {
                        Text(
                            "When you ask for help, Daybreak passes the thread, draft, private chat and writing preferences to your local CLI. It may use a cloud service and your plan’s quota. Auto-drafting does this for up to three new priority threads per service per sync. Sending always requires approval."
                        )
                    }
                    Section("Sorting rules") {
                        if m.db.rules.isEmpty {
                            Text("Use the ••• menu in a thread to teach Daybreak how to sort similar messages.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(m.db.rules) { rule in
                            HStack {
                                Mark(source: rule.source)
                                Text(rule.subject)
                                Spacer()
                                Text(rule.bucket.rawValue).foregroundStyle(.secondary)
                                Button("Remove") { m.db.rules.removeAll { $0.id == rule.id } }
                            }
                        }
                    }
                    if m.updates.configured { UpdateSettings(updates: m.updates) }
                    Section("Local data") {
                        LabeledContent("Sample threads") { Button("Reset Samples…") { reset = true } }
                        LabeledContent(
                            "Daybreak "
                                + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development")
                        ) {
                            if let repo = Bundle.main.object(forInfoDictionaryKey: "DaybreakRepository") as? String,
                                !repo.isEmpty, let url = URL(string: "https://github.com/\(repo)/releases/latest")
                            {
                                Link("Latest Release ↗", destination: url)
                            }
                            Button("Reveal Data") {
                                m.save()
                                NSWorkspace.shared.open(LocalPaths.support)
                            }
                        }
                    }
                }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }.alert("Reset sample threads?", isPresented: $reset) {
            Button("Reset", role: .destructive) {
                for item in m.db.items where item.sample { m.jobs[item.id]?.cancel() }
                m.db.items.removeAll { $0.sample }
                m.db.items += Samples.make()
                m.db.preferences.showSample = true
                m.navigate(Route())
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Changes to sample threads will be lost. Connected accounts are unaffected.")
        }
    }
}

struct NewChat: View {
    var m: Model
    @Environment(\.dismiss) var dismiss
    @State private var text = ""
    @State private var agent = Source.claude
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("New chat").font(.title2.weight(.medium))
                Spacer()
                Picker("", selection: $agent) { ForEach(Source.agents) { Text($0.rawValue).tag($0) } }.frame(width: 140)
            }
            TextField("What can \(agent.rawValue) help with?", text: $text, axis: .vertical)
                .lineLimit(5...12).textFieldStyle(.plain).padding(12).background(
                    Color.shell, in: .rect(cornerRadius: 10))
            Text(
                "Your prompt goes to your local \(agent.rawValue) CLI and its configured model. Agents return text for review."
            ).foregroundStyle(Color.dim).font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send  ⌘↵") {
                    dismiss()
                    m.chat(agent, text: text.trimmed)
                }
                .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(
                    text.trimmed.isEmpty)
            }
        }.padding(24).frame(width: 500).onAppear { agent = m.db.preferences.agent }
    }
}

struct KeysView: View {
    @Environment(\.dismiss) var dismiss
    let keys = [
        ("Search", "⌘K"), ("Sync", "⌘R"), ("New message", "⌘N"), ("New chat", "⇧⌘N"), ("Navigate", "↑ ↓  or  K J"),
        ("Open", "↵"),
        ("Back", "Esc"), ("Reply", "R"), ("Review and send", "⌘↵"), ("Save thread", "S"), ("Later until tomorrow", "L"),
        ("Done or reopen", "E"), ("Undo last move", "Z"), ("Settings", "⌘,"),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keyboard shortcuts").font(.title2.weight(.medium)).padding(.bottom, 6)
            ForEach(keys, id: \.0) { title, shortcut in
                HStack {
                    Text(title)
                    Spacer()
                    Key(shortcut)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 320).padding(26)
    }
}
