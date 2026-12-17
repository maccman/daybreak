import AppKit
import Contacts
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
        let linked = m.db.connections.contains(connection)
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
                HStack(spacing: 6) {
                    Text(source.rawValue).fontWeight(.medium)
                    if let account {
                        Text(verbatim: account).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(
                            account)
                    }
                }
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
                    Text(m.lastSync(connection).map { "Synced \($0.formatted())" } ?? source.scope)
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
            Group {
                if linked {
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
                    }.fixedSize()
                } else {
                    Button("Connect…") {
                        openingInbox = source == .gmail
                        selected = Setup(source: source)
                    }
                }
            }.disabled(
                m.syncing.contains(connection)
                    || (source == .gmail && (m.posting != nil || m.checking != nil))
                    || m.db.items.contains { $0.source == source && m.sending.contains($0.id) }
            )
            .accessibilityLabel((linked ? "Manage " : "Connect ") + (account ?? source.rawValue))
        }.padding(.vertical, 3)
    }

    var body: some View {
        Form {
            Section {
                ForEach(Source.services) { source in
                    if source == .gmail, !m.db.mailboxes.isEmpty {
                        ForEach(m.db.mailboxes) { mailbox in row(mailbox.id) }
                        Button("Add Gmail Account…", systemImage: "plus") { selected = Setup(source: .gmail) }
                    } else {
                        row(.service(source))
                    }
                }
                if !m.db.connections.isEmpty {
                    LabeledContent("Connected accounts") {
                        Text("\(m.db.connections.count)").foregroundStyle(.secondary)
                        Button("Sync Now", systemImage: "arrow.clockwise") { m.refresh(manual: true) }
                            .disabled(m.db.connections.allSatisfy { m.syncing.contains($0) || m.paused($0) })
                    }
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Daybreak stores credentials in Keychain.")
            }

            if !m.db.mailboxes.isEmpty {
                Section {
                    ForEach(m.db.mailboxes) { box in
                        Toggle(box.email, isOn: externalAutomation(for: box.id))
                    }
                } header: {
                    Text("External AI automation for Gmail")
                } footer: {
                    Text(
                        "Allow cloud or CLI triage, automatic drafts and agents on new mail when enabled in Settings. These can send message text to a provider. On-device sorting works either way."
                    )
                }
            }

            Section {
                Toggle("Use photos from Apple Contacts", isOn: $m.useMacPhotos)
                if !m.restoringGmail
                    && m.db.activeMailboxes.contains(where: {
                        !m.keychainRequired.contains($0.id) && m.photos.google[$0.email]?.hasOtherContactsAccess != true
                    })
                {
                    Text("For photos of unsaved senders, choose Gmail → Manage → Reconnect and allow Other contacts.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Contact photos")
            } footer: {
                if m.useMacPhotos && m.photos.localAccess != .authorized {
                    Text("Allow Daybreak to access Contacts in System Settings → Privacy & Security → Contacts.")
                } else {
                    Text("Daybreak matches photos by email address on this Mac. Custom photos in People take priority.")
                }
            }

            if !m.db.mailboxes.isEmpty {
                Section {
                    Toggle("Show BIMI brand logos", isOn: $m.useBrandLogos)
                } footer: {
                    Text(
                        "When a photo is missing, Daybreak can look up authenticated sender domains with Google Public DNS. Brand certificate hosts can see your IP address and when you view mail."
                    )
                }
            }

            if m.db.services.contains(.slack) {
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
                        "Choose another Google account. Its mail will appear in the same inbox. Cloud triage and automatic drafts are off for this account until you allow them in Connections."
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
                Picker("Check for messages", selection: $m.db.preferences.refreshSchedule) {
                    Text("Automatically").tag(RefreshSchedule.automatic)
                    Text("Manually").tag(RefreshSchedule.minutes(0))
                    Text("Every minute").tag(RefreshSchedule.minutes(1))
                    ForEach([5, 10, 30, 60], id: \.self) {
                        Text("Every \($0) minutes").tag(RefreshSchedule.minutes($0))
                    }
                }
                if m.db.preferences.refreshSchedule == .automatic {
                    Text(
                        "Daybreak checks Gmail every 10 seconds while active and every minute in the background. Other services refresh every 10 minutes."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                Picker(
                    "Conversations before Show More",
                    selection: Binding(
                        get: { m.priorityPageSize }, set: { m.db.preferences.inboxLimit = $0 })
                ) {
                    ForEach([6, 12, 24], id: \.self) { size in Text("\(size)").tag(size) }
                }
                Picker(
                    "Agent reports",
                    selection: Binding(
                        get: { m.db.preferences.agentVisibility ?? .decisions },
                        set: { m.db.preferences.agentVisibility = $0 })
                ) {
                    ForEach(AgentVisibility.allCases, id: \.self) { choice in
                        Text(choice == .stream ? "Keep out of Priority" : choice.rawValue).tag(choice)
                    }
                }
                Toggle(
                    "Include recent emails from teammates",
                    isOn: Binding(
                        get: { m.db.preferences.includeRecentTeam != false },
                        set: { m.db.preferences.includeRecentTeam = $0 }))
                Text(
                    "Include direct mail from teammates in People for three days. Pinned conversations stay at the top of Priority. All shows active conversations in time order."
                )
                .font(.callout).foregroundStyle(.secondary)
                Toggle("Summarize messages automatically", isOn: $m.automaticSummaries)
                Text(
                    m.summaries.available()
                        ? "Apple Intelligence summarizes conversations on this Mac when you open them."
                        : "Apple Intelligence is unavailable on this Mac."
                )
                .font(.callout).foregroundStyle(.secondary)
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
                            ("Toggle bookmark", "S"),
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
                            ("Connections", "⌘4"), ("Drafts & saved", "⌘5"),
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
