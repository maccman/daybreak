import AppKit
import DaybreakCore
import SwiftUI
import UniformTypeIdentifiers

extension Source {
    var guidance: String {
        switch self {
        case .gmail:
            "Daybreak starts with the 20 newest Inbox conversations and all starred Inbox conversations. It syncs the last 30 days of Inbox and Sent in the background. For more history, choose Load Earlier Mail in Search."
        case .github:
            "Use a classic personal access token with notifications. Access to private issues and comments requires repo. For public repositories, use public_repo to comment."
        default: "Install and sign in from Terminal, then check the path in Settings."
        }
    }
    var setup: String {
        switch self {
        case .gmail: "https://console.cloud.google.com/apis/credentials"
        case .github: "https://github.com/settings/tokens"
        case .claude: "https://code.claude.com/docs/en/quickstart"
        case .codex: "https://developers.openai.com/codex/cli/"
        case .local: "https://github.com/maccman/daybreak"
        }
    }
    var scope: String {
        switch self {
        case .gmail: "30 days of Inbox and Sent, plus starred Inbox mail"
        case .github: "Issue and pull request notifications"
        default: "Local CLI"
        }
    }
}

struct Connections: View {
    @Bindable var m: Model
    @State private var selected: AccountSetup?
    @State private var removing: Connection?
    @State private var openingInbox = false
    @State private var showingPhotoInfo = false
    @Environment(\.dismiss) private var dismiss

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
            Menu("Manage") {
                if !m.paused(connection) {
                    Button(m.keychainRequired.contains(connection) ? "Allow Access…" : "Sync Now") {
                        m.refresh(manual: true, only: connection)
                    }.disabled((m.retries[connection]?.blockedUntil ?? .distantPast) > m.clock)
                }
                Button(m.paused(connection) ? "Resume Sync" : "Pause Sync") { m.toggleSync(connection) }
                if let account {
                    Button("Refresh Contacts") {
                        m.refreshContacts(account: account, connection: connection)
                    }.disabled(book?.loading == true || m.paused(connection))
                }
                Button("Reconnect…") { selected = AccountSetup(source: source, reconnecting: connection) }
                Button("Disconnect and Remove Data…", role: .destructive) { removing = connection }
            }.fixedSize().frame(width: 92, alignment: .trailing).disabled(
                m.syncing.contains(connection)
                    || (source == .gmail && m.delivery != nil)
                    || m.db.items.contains { $0.source == source && m.sending.contains($0.id) }
            )
            .accessibilityLabel("Manage " + (account ?? source.rawValue))
        }.padding(.vertical, 3)
    }

    private var photoInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                            selected = AccountSetup(source: source)
                        }
                    }
                } label: {
                    Label("Add Account", systemImage: "plus")
                }.fixedSize()
            } header: {
                HStack(spacing: 6) {
                    Text("Accounts")
                    if !m.db.mailboxes.isEmpty {
                        Button("About sender photos", systemImage: "info.circle") {
                            showingPhotoInfo = true
                        }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("About sender photos")
                        .popover(isPresented: $showingPhotoInfo) { photoInfo }
                    }
                }
            }
        }.sheet(
            item: $selected,
            onDismiss: {
                if openingInbox && !m.db.mailboxes.isEmpty { dismiss() }
                openingInbox = false
            }
        ) { setup in
            AccountSheet(m: m, setup: setup)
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

extension Model {
    func refreshContacts(account: String, connection: Connection) {
        Task {
            do {
                let credential = try await self.access.read(connection, true)
                guard self.db.mailbox(for: account)?.id == connection, !self.paused(connection) else {
                    return
                }
                self.photos.refresh(
                    account: account, credential: credential, transport: self.access.transport)
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension DesktopClient {
    @MainActor static func choose() throws -> DesktopClient? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        return try read(Data(contentsOf: file))
    }
}

private struct AccountSheet: View {
    let m: Model
    @Bindable var setup: AccountSetup
    @Environment(\.dismiss) private var dismiss

    private var source: Source { setup.source }
    private var reconnecting: Connection? { setup.reconnecting }
    private var credentialLabel: String { setup.google ? "Client secret" : "Access token" }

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
                if !setup.builtIn { Link("Account Setup", destination: URL(string: source.setup)!) }
            }
            if source == .gmail, reconnecting != nil {
                Text("Sign in with the same account to resume syncing where you left off.").foregroundStyle(.secondary)
            } else {
                Text(source.guidance).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if source == .gmail {
                if reconnecting == nil, !m.db.mailboxes.isEmpty {
                    let preferences = m.db.preferences
                    if preferences.triageSources?.contains(.gmail) == true,
                        let provider = preferences.triage.cloudRecipient
                    {
                        Text(
                            "Mail will appear in the same inbox. For triage, \(provider) will receive excerpts of new incoming mail from this account."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Mail from this account will appear in the same inbox.")
                    }
                }
                if setup.google {
                    Text(
                        "Daybreak can read and send Gmail and update read status. You have five seconds to undo a send. Google Contacts provides names, photos and address suggestions. Other contacts adds photos of unsaved senders. Both contact permissions are optional and read-only."
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if setup.desktop != nil {
                    Button(setup.advanced ? "Use Daybreak sign-in" : "Use a custom client or token…") {
                        setup.toggleAdvanced()
                    }.buttonStyle(.link).disabled(setup.task != nil)
                }
            }
            if !setup.builtIn {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    if source == .gmail {
                        GridRow {
                            Text("Sign in with")
                            Picker("Sign in with", selection: $setup.oauth) {
                                Text("Google OAuth").tag(true)
                                Text("Access token").tag(false)
                            }.pickerStyle(.segmented).labelsHidden()
                        }
                        if setup.google {
                            GridRow {
                                Color.clear.frame(width: 1, height: 1)
                                Button("Import Desktop Client…") {
                                    setup.importClient(DesktopClient.choose)
                                }
                            }
                            GridRow {
                                Text("Client ID")
                                TextField("Desktop client ID", text: $setup.client).labelsHidden()
                            }
                        }
                    }
                    GridRow {
                        Text(credentialLabel).gridColumnAlignment(.trailing)
                        SecureField(
                            credentialLabel, text: $setup.secret,
                            prompt: Text(setup.google ? "Desktop client secret" : credentialLabel)
                        ).labelsHidden()
                    }
                }.disabled(setup.task != nil).textFieldStyle(.roundedBorder)
            }
            if let issue = setup.issue {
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
                if setup.task != nil {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(Color.dim)
                }
                Spacer()
                Button("Cancel") {
                    setup.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(setup.google ? "Sign In with Google" : "Connect") {
                    setup.connect(to: m) { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(!setup.canConnect)
            }
        }.padding(24).frame(width: 480).interactiveDismissDisabled(setup.task != nil)
            .onDisappear { setup.cancel() }
    }
}
