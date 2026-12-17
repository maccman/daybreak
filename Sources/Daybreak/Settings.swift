import AppKit
import DaybreakCore
import SwiftUI
import UniformTypeIdentifiers

extension Source {
    var guidance: String {
        switch self {
        case .gmail:
            "Daybreak starts with the 20 newest Inbox conversations and all starred Inbox conversations. It syncs the last 30 days of Inbox and Sent in the background. For more history, choose Load Earlier Mail in Search. AI triage is optional."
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
        case .gmail: "30 days of Inbox and Sent, plus starred Inbox mail"
        case .github: "Issue and pull request notifications"
        case .slack: "Direct messages or a custom Slack search"
        case .linear: "Open issues assigned to you"
        default: "Local CLI"
        }
    }
}

struct Connections: View {
    @Bindable var m: Model
    private struct Setup: Identifiable {
        let id = UUID()
        var source: Source
        var reconnecting: Connection?
    }
    @State private var selected: Setup?
    @State private var removing: Connection?
    @State private var openingInbox = false
    @State private var accountInfo = false
    private let accessWidth: CGFloat = 130
    @Environment(\.dismiss) private var dismiss

    func externalAutomation(for connection: Connection) -> Binding<Bool> {
        Binding(
            get: { m.db.mailbox(for: connection)?.localAutomationOnly == false },
            set: { enabled in
                guard let box = m.db.mailbox(for: connection) else { return }
                m.db.setLocalAutomationOnly(!enabled, for: connection)
                if !enabled { m.decisions.cancel(source: .gmail, account: box.email, externalOnly: true) }
            })
    }

    private func row(_ connection: Connection) -> some View {
        let source = connection.source
        let mailbox = m.db.mailbox(for: connection)
        let account = mailbox?.email
        let book = account.flatMap { m.photos.google[$0] }
        return HStack(spacing: 12) {
            if let account {
                ContactAvatar(name: book?.profile?.name ?? account, email: account, size: 29)
            } else {
                Mark(source: source, size: 23).frame(width: 29)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: account ?? source.rawValue).fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle).help(account ?? source.rawValue)
                if m.paused(connection) {
                    Text("Sync paused").foregroundStyle(.secondary).font(.callout)
                } else if let problem = m.issues[connection] {
                    if let next = m.retries[connection]?.retryAt, m.db.preferences.refreshMinutes > 0 {
                        Text("Retrying \(next.formatted(.relative(presentation:.named)))").font(.caption)
                    }
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        .font(.callout).textSelection(.enabled)
                } else if let mailbox, mailbox.importing {
                    Text(mailbox.importDescription).foregroundStyle(.secondary).font(.callout)
                } else {
                    Text(
                        (account == nil ? "" : "Gmail · ")
                            + (m.lastSync(connection).map { "Synced \($0.formatted())" } ?? source.scope)
                    )
                    .foregroundStyle(.secondary).font(.callout)
                }
                if let issue = book?.issue {
                    Text(issue).foregroundStyle(.secondary).font(.callout)
                }
            }
            Spacer()
            if m.syncing.contains(connection) || book?.loading == true {
                ProgressView().controlSize(.small)
            }
            if let account {
                Toggle("MCP access and cloud triage for \(account)", isOn: externalAutomation(for: connection))
                    .labelsHidden().frame(width: accessWidth)
                    .help("Use the permissions set in Agents and the cloud provider selected in Triage.")
            }
            Menu("Manage") {
                if !m.paused(connection) {
                    Button(m.keychainRequired.contains(connection) ? "Allow Access…" : "Sync Now") {
                        m.refresh(manual: true, only: connection)
                    }.disabled((m.retries[connection]?.blockedUntil ?? .distantPast) > m.clock)
                }
                Button(m.paused(connection) ? "Resume Sync" : "Pause Sync") { m.toggleSync(connection) }
                if let account {
                    Button("Refresh Contacts") {
                        Task {
                            do {
                                let credential = try await m.access.read(connection, true)
                                guard m.db.mailbox(for: account)?.id == connection, !m.paused(connection) else {
                                    return
                                }
                                m.photos.refresh(
                                    account: account, credential: credential, transport: m.access.transport)
                            } catch { m.error = error.localizedDescription }
                        }
                    }.disabled(book?.loading == true || m.paused(connection))
                }
                Button("Reconnect…") { selected = Setup(source: source, reconnecting: connection) }
                Button("Disconnect and Remove Data…", role: .destructive) { removing = connection }
            }.fixedSize().frame(width: 92, alignment: .trailing).disabled(
                m.syncing.contains(connection)
                    || (source == .gmail && (m.posting != nil || m.checking != nil))
                    || m.db.items.contains { $0.source == source && m.sending.contains($0.id) }
            )
            .accessibilityLabel("Manage " + (account ?? source.rawValue))
        }.padding(.vertical, 3)
    }

    private var accountDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MCP & cloud triage").font(.headline)
            Text(
                "Apps can use this mailbox through MCP with the permissions you set in Agents. Cloud triage sends excerpts to your provider. On-device sorting works either way."
            )
            Divider()
            Text("Sender photos").font(.headline)
            if !m.restoringGmail
                && m.db.activeMailboxes.contains(where: {
                    !m.keychainRequired.contains($0.id) && m.photos.google[$0.email]?.hasOtherContactsAccess != true
                })
            {
                Text("For photos of unsaved senders, choose Manage → Reconnect and allow Other contacts.")
            }
            Text(
                "For brand logos, Daybreak checks sender domains with Google Public DNS. Certificate hosts can see your IP address and when you view mail."
            )
        }.padding(16).frame(width: 320).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        Form {
            Section {
                ForEach(m.db.mailboxes) { row($0.id) }
                ForEach(Source.services.filter { $0 != .gmail && m.db.services.contains($0) }) { row(.service($0)) }
                Menu {
                    ForEach(Source.services.filter { $0 == .gmail || !m.db.services.contains($0) }) { source in
                        Button(source.rawValue) {
                            openingInbox = source == .gmail && m.db.mailboxes.isEmpty
                            selected = Setup(source: source)
                        }
                    }
                } label: {
                    Label("Add Account", systemImage: "plus")
                }.fixedSize()
            } header: {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text("Accounts")
                        if !m.db.mailboxes.isEmpty {
                            Button("About mailbox access and sender photos", systemImage: "info.circle") {
                                accountInfo = true
                            }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("About mailbox access and sender photos")
                            .popover(isPresented: $accountInfo) { accountDetails }
                        }
                    }
                    Spacer()
                    if !m.db.mailboxes.isEmpty {
                        Text("MCP & cloud triage").frame(width: accessWidth)
                        Color.clear.frame(width: 92, height: 1)
                    }
                }
            }

            if m.db.services.contains(.slack) {
                Section {
                    TextField("Slack search", text: $m.db.preferences.slackSearch, prompt: Text("to:me"))
                        .textFieldStyle(.roundedBorder)
                        .help("Choose which Slack messages appear in your inbox.")
                }
            }
        }.sheet(
            item: $selected,
            onDismiss: {
                if openingInbox && !m.db.mailboxes.isEmpty { dismiss() }
                openingInbox = false
            }
        ) { setup in
            AccountSheet(
                m: m, source: setup.source, reconnecting: setup.reconnecting, slackSearch: m.db.preferences.slackSearch)
        }
        .alert(
            "Disconnect \(removing.map { m.db.mailbox(for: $0)?.email ?? $0.source.rawValue } ?? "account")?",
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
    var reconnecting: Connection?
    @Environment(\.dismiss) var dismiss
    @State var slackSearch: String
    @State private var secret = ""
    @State private var client = ""
    @State private var oauth = true
    @State private var task: Task<Void, Never>?
    @State private var login: GoogleLogin?
    @State private var issue: (any Error)?
    @State private var advanced = false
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
                if let reconnecting, let owner = m.db.mailbox(for: reconnecting) {
                    Text("Reconnect \(owner.email)").font(.title2.weight(.semibold)).lineLimit(1).truncationMode(
                        .middle)
                } else {
                    Text("Connect \(source.rawValue)").font(.title2.weight(.semibold))
                }
                Spacer()
                if !builtIn { Link("Account Setup", destination: URL(string: source.setup)!) }
            }
            if source == .gmail, reconnecting != nil {
                Text("Sign in with the same account to resume syncing where you left off.").foregroundStyle(.secondary)
            } else {
                Text(source.guidance).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if source == .gmail {
                if reconnecting == nil, !m.db.mailboxes.isEmpty {
                    Text(
                        "Mail from this account will appear in the same inbox. MCP access and cloud triage are off by default."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                if google {
                    Text(
                        "Daybreak can read and send Gmail and update read status. You have five seconds to undo a send. Google Contacts provides names, photos and address suggestions. Other contacts adds photos of unsaved senders. Both contact permissions are optional and read-only."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                                    } catch { issue = error }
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
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(issue.localizedDescription).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let url = (issue as? SyncFailure)?.gmailSetupURL {
                            Link("Open Gmail API in Google Cloud", destination: url)
                        }
                    }
                }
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
                                    secret: selectedClient?.secret ?? secret.trimmed)
                            }
                            try Task.checkCancellation()
                            try await m.connect(
                                source, credential: credential, slackQuery: source == .slack ? slackSearch : nil,
                                reconnecting: reconnecting)
                            dismiss()
                        } catch { issue = error }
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
        }
        .formStyle(.grouped)
        .frame(width: 620, height: m.settingsSection == .general ? 450 : 560)
    }
}

struct SettingsSheet<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold()).padding(.horizontal, 20).padding(.top, 18)
            content().formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).padding(.bottom, 16)
        }.frame(width: 580, height: 470)
    }
}

private struct GeneralSettings: View {
    @Bindable var m: Model
    var body: some View {
        Form {
            Section { AppearancePicker(selection: $m.db.preferences.appearance) }
            Section("Inbox") {
                Picker("Check for messages", selection: $m.db.preferences.refreshSchedule) {
                    Text("Automatically").tag(RefreshSchedule.automatic)
                    Text("Manually").tag(RefreshSchedule.minutes(0))
                }
                if m.summaries.available() {
                    Toggle(isOn: $m.automaticSummaries) {
                        Text("Summarize messages automatically")
                        Text("Apple Intelligence runs on this Mac when you open a conversation.")
                    }
                }
                SemanticRow(model: m)
            }
            if m.updates.configured { UpdateSettings(updates: m.updates) }
        }
    }
}

struct SampleSettings: View {
    @Bindable var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var reset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sample Inbox").font(.title2.bold())
            Toggle("Show sample inbox", isOn: $m.db.preferences.showSample)
                .onChange(of: m.db.preferences.showSample) { _, shown in
                    if !shown { m.clearSampleNavigation() }
                }
            Text("Sample replies stay on this Mac. Asking an agent shares the conversation with its command-line tool.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Reset Samples…") { reset = true }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 400)
            .alert("Reset sample threads?", isPresented: $reset) {
                Button("Reset", role: .destructive) {
                    m.clearSampleNavigation()
                    for item in m.db.items where item.sample {
                        m.jobs[item.id]?.cancel()
                        m.summaries.cancel(id: item.id)
                    }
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
    @State var agent: Source
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("New agent conversation").font(.title2.weight(.medium))
                Spacer()
                Picker("", selection: $agent) { ForEach(Source.agents) { Text($0.rawValue).tag($0) } }.frame(width: 140)
            }
            TextField("What can \(agent.rawValue) help with?", text: $text, axis: .vertical)
                .lineLimit(5...12).textFieldStyle(.plain).padding(12).background(
                    Color.shell, in: .rect(cornerRadius: 10)
                )
                .background { InboxKeyMonitor { $0.leaveEditor() } }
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
        }.padding(24).frame(width: 500)
    }
}

struct KeysView: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.title2.weight(.medium))
            Text("Select a conversation or open it. Press Esc to leave a text field before using single keys.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 18) {
                    section(
                        "Organize in Daybreak",
                        [
                            ("Archive or reopen", "E"), ("Undo action or send", "⌘Z  or  Z"),
                            ("Toggle read status", "U"), ("Mark read / unread", "⇧I / ⇧U"),
                            ("Mark or remove Priority", "⇧P"), ("Pin or unpin in Priority", "P"),
                            ("Snooze until 9 AM tomorrow", "L"), ("Pick a snooze date and time", "⇧L"),
                            ("Hide", "H"), ("Move to Inbox", "I"),
                        ])
                    section(
                        "Follow-ups",
                        [
                            ("Your turn", "Y"), ("Waiting on others", "W"), ("Done", "D"),
                        ])
                }
                Divider()
                VStack(spacing: 18) {
                    section(
                        "Write",
                        [
                            ("New message", "C  or  ⌘N"), ("Reply", "R"),
                            ("Reply All or Sender Only…", "A"), ("Forward latest email as text", "F"),
                            ("Full email editor", "V"), ("Team chat", "T"),
                            ("Attach files in editor", "⇧⌘A"), ("Focus Cc in editor", "⇧⌘C"),
                            ("Leave the text field", "Esc"),
                            ("Send", "⌘↵"), ("Send & Archive", "⇧⌘↵"),
                        ])
                    section(
                        "Daybreak",
                        [
                            ("Sync now", "⌘R"), ("New agent conversation", "⇧⌘N"),
                            ("Settings", "⌘,"), ("Keyboard shortcuts", "?  or  ⌘/"),
                        ])
                }
                Divider()
                VStack(spacing: 18) {
                    section(
                        "Navigate",
                        [
                            ("Previous / next", "↑ ↓  or  K J"), ("Open", "O  or  ↵"),
                            ("Clear filters or go back", "Esc"), ("Back / forward", "⌘[ / ⌘]"),
                            ("Search", "/  or  ⌘F"), ("Quick Lookup / actions", "⌘K / Tab"),
                            ("Search Gmail", "⇧⌘F"), ("Next / previous match", "⌘G / ⇧⌘G"),
                            ("Toggle avatar sidebar", "⌃⌘S"),
                        ])
                    section(
                        "Mailboxes",
                        [
                            ("Priority / All", "⌘1 / ⌘2"), ("Archive", "⌘3"),
                            ("Connections", "⌘4"), (Page.workspace.rawValue, "⌘5"),
                            ("Follow-ups", "⌘6"), ("Newsletters / Updates", "⌘7 / ⌘8"), ("Promotions", "⌘9"),
                        ])
                }
            }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            HStack {
                Text("Archive and read changes stay in Daybreak.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 776).padding(24)
    }

    private func section(_ name: String, _ keys: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline).padding(.bottom, 2)
            ForEach(keys, id: \.0) { title, shortcut in
                HStack {
                    Text(title)
                    Spacer()
                    Key(shortcut)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
