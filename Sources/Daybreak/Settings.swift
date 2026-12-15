import AppKit
import DaybreakCore
import SwiftUI
import UniformTypeIdentifiers

extension Source {
    var guidance: String {
        switch self {
        case .gmail:
            "Daybreak can read and send Gmail and update read status. It imports 30 days of Inbox and Sent. You review mail before sending. Gmail triage is a separate opt-in."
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
        Form {
            Section {
                ForEach(Source.services) { source in
                    let linked = m.db.accounts.contains(source)
                    HStack(spacing: 12) {
                        Mark(source: source, size: 23).frame(width: 29)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.rawValue).fontWeight(.medium)
                            if m.paused(source) {
                                Text("Sync paused").foregroundStyle(.secondary).font(.callout)
                            } else if let problem = m.issues[source] {
                                if let next = m.retries[source]?.retryAt, m.db.preferences.refreshMinutes > 0 {
                                    Text("Retrying \(next.formatted(.relative(presentation:.named)))").font(.caption)
                                }
                                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                    .font(.callout).textSelection(.enabled)
                            } else if source == .gmail, let mailbox = m.db.mailbox, mailbox.remaining > 0 {
                                Text("Importing mail · \(mailbox.remaining) threads remaining")
                                    .foregroundStyle(.secondary).font(.callout)
                            } else if source == .gmail, linked, m.db.mailbox?.cursor.isEmpty == true {
                                Text("Connected · Preparing inbox…").foregroundStyle(.secondary).font(.callout)
                            } else {
                                Text(m.db.synced[source.rawValue].map { "Synced \($0.formatted())" } ?? source.scope)
                                    .foregroundStyle(.secondary).font(.callout)
                            }
                        }
                        Spacer()
                        if m.syncing.contains(source) { ProgressView().controlSize(.small) }
                        Group {
                            if linked {
                                Menu("Manage") {
                                    Button(m.paused(source) ? "Resume Sync" : "Pause Sync") { m.toggleSync(source) }
                                    Button("Reconnect…") { selected = source }
                                    Button("Disconnect and Remove Data…", role: .destructive) { removing = source }
                                }.fixedSize()
                            } else {
                                Button("Connect…") { selected = source }
                            }
                        }.disabled(
                            m.syncing.contains(source)
                                || (source == .gmail && (m.posting != nil || m.checking != nil))
                                || m.db.items.contains { $0.source == source && m.sending.contains($0.id) }
                        )
                        .accessibilityLabel((linked ? "Manage " : "Connect ") + source.rawValue)
                    }.padding(.vertical, 3)
                }
                if !m.db.accounts.isEmpty {
                    LabeledContent("Connected accounts") {
                        Text("\(m.db.accounts.count)").foregroundStyle(.secondary)
                        Button("Sync Now", systemImage: "arrow.clockwise") { m.refresh(manual: true) }
                            .disabled(!m.syncing.isEmpty)
                    }
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Daybreak stores credentials in Keychain. You review each reply before sending.")
            }

            Section {
                if let email = m.db.mailbox?.email {
                    HStack {
                        ContactAvatar(name: m.photos.profile?.name ?? email, email: email, size: 32)
                        VStack(alignment: .leading) {
                            Text(m.photos.profile?.name ?? email)
                            Text(
                                m.photos.contacts.isEmpty
                                    ? email : "\(m.photos.contacts.count) Google contact addresses"
                            ).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if m.photos.loading { ProgressView().controlSize(.small) }
                        Button("Refresh Photos") {
                            do { m.photos.refresh(account: email, credential: try Vault.get(.gmail)) } catch {
                                m.error = error.localizedDescription
                            }
                        }.disabled(m.photos.loading || m.paused(.gmail))
                    }
                    if let issue = m.photos.issue { Text(issue).foregroundStyle(.secondary) }
                }
                Toggle(
                    "Use photos from Contacts on this Mac",
                    isOn: Binding(
                        get: { m.photos.local },
                        set: { enabled in
                            Task {
                                do {
                                    try await m.photos.setLocal(enabled)
                                    m.db.preferences.useMacPhotos = enabled
                                } catch { m.error = error.localizedDescription }
                            }
                        }))
            } header: {
                Text("Contact photos")
            } footer: {
                Text(
                    "To change Google Contacts access, choose Manage → Reconnect. Custom photos in People take precedence."
                )
            }
            if m.db.accounts.contains(.slack) {
                Section {
                    TextField("Slack search", text: $m.db.preferences.slackSearch, prompt: Text("to:me"))
                        .textFieldStyle(.roundedBorder)
                } footer: {
                    Text("This query controls which Slack messages appear in your inbox.")
                }
            }
            if m.db.preferences.showSample {
                Section {
                    LabeledContent("Sample inbox") {
                        Button("Manage Samples…") { m.settingsSection = .general }
                    }
                } footer: {
                    Text("Connecting an account hides sample conversations. You can show them again in General.")
                }
            }
        }.sheet(item: $selected) { src in AccountSheet(m: m, source: src, slackSearch: m.db.preferences.slackSearch) }
            .alert(
                "Disconnect \(removing?.rawValue ?? "account")?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { source in
                Button("Disconnect", role: .destructive) { m.disconnect(source) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "This removes the saved credential, imported threads, rules, private notes and unsent drafts for this account from your Mac. The originals stay with the provider. Local backups can still contain this account. Manage them in General."
                )
            }
    }
}

struct AccountSheet: View {
    @Bindable var m: Model
    var source: Source
    @Environment(\.dismiss) var dismiss
    @State var slackSearch: String
    @State private var secret = ""
    @State private var client = ""
    @State private var oauth = true
    @State private var task: Task<Void, Never>?
    @State private var login: GoogleLogin?
    @State private var issue: String?
    @State private var advanced = false
    @State private var contacts = false
    private let desktop = Credential.desktopClient
    private var google: Bool { source == .gmail && oauth }
    private var builtIn: Bool { source == .gmail && !advanced && desktop != nil }
    private var credentialLabel: String {
        switch source {
        case .gmail where google: "Client secret"
        case .linear: "API key"
        case .slack: "User token"
        default: "Access token"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Mark(source: source, size: 24)
                Text("Connect \(source.rawValue)").font(.title2.weight(.semibold))
                Spacer()
                if !builtIn { Link("Account Setup", destination: URL(string: source.setup)!) }
            }
            Text(source.guidance).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if source == .gmail {
                if google {
                    Toggle("Use Google Contacts for names and photos", isOn: $contacts).disabled(task != nil)
                    Text(
                        "Google Contacts is read-only. Daybreak matches photos by email address and never adds contacts to your team automatically."
                    ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if desktop != nil {
                    Button(advanced ? "Use Daybreak sign-in" : "Use a custom client or token…") {
                        advanced.toggle()
                        secret = ""
                        oauth = true
                        issue = nil
                    }.buttonStyle(.link).disabled(task != nil)
                }
            }
            if !builtIn {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    if source == .gmail {
                        GridRow {
                            Text("Sign in with")
                            Picker("Sign in with", selection: $oauth) {
                                Text("Google OAuth").tag(true)
                                Text("Access token").tag(false)
                            }.pickerStyle(.segmented).labelsHidden().onChange(of: oauth) {
                                secret = ""
                                issue = nil
                            }
                        }
                        if google {
                            GridRow {
                                Color.clear.frame(width: 1, height: 1)
                                Button("Import Desktop Client…") {
                                    let panel = NSOpenPanel()
                                    panel.allowedContentTypes = [.json]
                                    guard panel.runModal() == .OK, let file = panel.url else { return }
                                    do {
                                        let imported = try DesktopClient.read(Data(contentsOf: file))
                                        client = imported.id
                                        secret = imported.secret
                                        issue = nil
                                    } catch { issue = error.localizedDescription }
                                }
                            }
                            GridRow {
                                Text("Client ID")
                                TextField("Desktop client ID", text: $client).labelsHidden()
                            }
                        }
                    }
                    GridRow {
                        Text(credentialLabel).gridColumnAlignment(.trailing)
                        SecureField(
                            credentialLabel, text: $secret,
                            prompt: Text(google ? "Desktop client secret" : credentialLabel)
                        ).labelsHidden()
                    }
                    if source == .slack {
                        GridRow {
                            Text("Search query")
                            TextField("Search query", text: $slackSearch, prompt: Text("to:me")).labelsHidden()
                        }
                    }
                }.disabled(task != nil).textFieldStyle(.roundedBorder)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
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
                    issue = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            var credential = Credential(token: secret.trimmed)
                            if google {
                                let auth = GoogleLogin()
                                login = auth
                                let selectedClient = builtIn ? desktop : nil
                                credential = try await auth.signIn(
                                    id: selectedClient?.id ?? client.trimmed,
                                    secret: selectedClient?.secret ?? secret.trimmed, contacts: contacts)
                                if !contacts { credential.scopes?.remove(GoogleAccess.contacts) }
                            }
                            try Task.checkCancellation()
                            try await m.connect(
                                source, credential: credential, slackQuery: source == .slack ? slackSearch : nil)
                            if google && contacts && credential.scopes?.contains(GoogleAccess.contacts) != true {
                                m.error =
                                    "Gmail is connected. Google Contacts was declined. Reconnect to allow contact photos."
                            }
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    task != nil || (!builtIn && (secret.trimmed.isEmpty || (google && client.trimmed.isEmpty))))
            }
        }.padding(24).frame(width: 480).interactiveDismissDisabled(task != nil)
    }
}

struct PreferencesView: View {
    @Bindable var m: Model

    var body: some View {
        TabView(selection: $m.settingsSection) {
            Tab("General", systemImage: "gearshape", value: SettingsSection.general) {
                GeneralSettings(m: m)
            }
            Tab("Connections", systemImage: "person.crop.circle", value: SettingsSection.connections) {
                Connections(m: m)
            }
            Tab("Agents", systemImage: "sparkles", value: SettingsSection.agents) {
                AgentSettings(m: m)
            }
            Tab("Triage", systemImage: "tray.2", value: SettingsSection.triage) {
                TriageSettings(m: m)
            }
            Tab("Skills", systemImage: "puzzlepiece.extension", value: SettingsSection.skills) {
                SkillsView(m: m)
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: 560)
    }
}

private struct GeneralSettings: View {
    @Bindable var m: Model
    @State private var reset = false
    @State private var shortcuts = false
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development"
    }

    var body: some View {
        Form {
            Section {
                AppearancePicker(selection: $m.db.preferences.appearance)
                SidebarPicker()
                LabeledContent("Keyboard shortcuts") {
                    Button("View Shortcuts…") { shortcuts = true }
                }
            }
            Section {
                Picker("Check for messages", selection: $m.db.preferences.refreshMinutes) {
                    Text("Manually").tag(0)
                    Text("Every minute").tag(1)
                    ForEach([5, 10, 30, 60], id: \.self) { Text("Every \($0) minutes").tag($0) }
                }
                Toggle("Show sample inbox", isOn: $m.db.preferences.showSample)
                LabeledContent("Sample conversations") {
                    Button("Reset Samples…") { reset = true }
                }
            } header: {
                Text("Inbox")
            } footer: {
                Text(
                    "Sample replies stay on this Mac. Asking an agent shares the conversation with its command-line tool."
                )
            }
            RecoverySettings(m: m)
            if m.updates.configured { UpdateSettings(updates: m.updates) }
            Section {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daybreak").font(.headline)
                        Text("Version \(version)").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let repo = Bundle.main.object(forInfoDictionaryKey: "DaybreakRepository") as? String,
                        !repo.isEmpty, let url = URL(string: "https://github.com/\(repo)/releases/latest")
                    {
                        Link("Latest Release", destination: url)
                    }
                }
                LabeledContent("Local data") {
                    Button("Show in Finder") {
                        m.save()
                        NSWorkspace.shared.open(LocalPaths.support)
                    }.help(LocalPaths.support.path)
                }
            }
        }
        .sheet(isPresented: $shortcuts) { KeysView() }
        .alert("Reset sample threads?", isPresented: $reset) {
            Button("Reset", role: .destructive) {
                m.clearSampleNavigation()
                for item in m.db.items where item.sample { m.jobs[item.id]?.cancel() }
                m.db.items.removeAll { $0.sample }
                m.db.items += Samples.make()
                m.db.preferences.showSample = true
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
                Text("New agent conversation").font(.title2.weight(.medium))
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
        ("Search", "⌘K"), ("Sync", "⌘R"), ("New message", "⌘N"), ("New agent conversation", "⇧⌘N"),
        ("Navigate", "↑ ↓  or  K J"),
        ("Open", "↵"), ("Connections", "⌘4"), ("Follow-ups", "⌘6"),
        ("Clear filters or go back", "Esc"), ("Reply", "R"), ("Review focused reply", "⌘↵"), ("Save thread", "S"),
        ("Later until tomorrow", "L"),
        ("Archive or reopen", "E"), ("Undo last move", "Z"), ("Settings", "⌘,"),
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
