import DaybreakCore
import SwiftUI

struct Listing: View {
    @Bindable var m: Model
    @State private var historyAccount: String?
    @AppStorage(ConversationLayout.preference) private var layout: ConversationLayout = .sender
    @AppStorage(ConversationLayout.previews) private var showPreviews = true

    var body: some View {
        let list = m.rows
        let index = m.conversations
        VStack(spacing: 0) {
            if m.route.page == .inbox, let mailbox = m.db.mailboxes.first, m.inboxScope == .priority,
                !mailbox.preparing, !m.db.preferences.welcomeDismissed, m.syncWarning == nil, !filtered
            {
                GmailWelcome(m: m)
            }
            if m.route.page == .inbox, let source = m.syncWarning {
                HStack {
                    Label(m.syncStatus(source), systemImage: "exclamationmark.triangle")
                    Spacer()
                    if m.keychainRequired.contains(source), !m.paused(source) {
                        Button("Allow Access…") { m.refresh(manual: true, only: source) }
                            .disabled(m.syncing.contains(source))
                    } else if m.paused(source) || (m.issues[source] != nil && m.retries[source]?.retryAt == nil) {
                        Button("Connections") { m.showSettings(.connections) }
                    } else {
                        Button("Retry") { m.refresh(manual: true, only: source) }.disabled(
                            m.syncing.contains(source) || (m.retries[source]?.blockedUntil ?? .distantPast) > m.clock)
                    }
                }.font(.callout).padding(.horizontal, 22).padding(.vertical, 6)
            }
            if m.route.page == .inbox && m.reportIssue {
                HStack {
                    Text("Some agent reports couldn’t be imported.")
                    Spacer()
                    Button("Show Files") { NSWorkspace.shared.open(m.store.rejectedReports) }
                    Button("Retry") {
                        do {
                            try m.store.retryRejected()
                            m.reportIssue = false
                            m.importReports()
                        } catch { m.error = error.localizedDescription }
                    }
                    Button("Dismiss") { m.reportIssue = false }
                }.font(.callout).padding(.horizontal, 22).padding(.vertical, 6)
            }
            if m.route.page == .workspace && !m.visibleDrafts.isEmpty { OutboxView(m: m) }
            if m.searching {
                Spacer()
                ProgressView("Searching…").controlSize(.small)
                Spacer()
            } else if list.isEmpty && !(m.route.page == .workspace && !m.visibleDrafts.isEmpty) {
                Spacer()
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: m.route.page == .search ? "magnifyingglass" : "tray")
                } description: {
                    Text(emptyHint)
                } actions: {
                    if filtered || m.inboxScope != .all {
                        if m.route.filters.reportsOnly && !m.db.items.contains(where: \.isNotification) {
                            Button("Set Up Agents") { m.showSettings(.skills) }
                        }
                        Button("Show All") {
                            m.route.filters = .init()
                            if m.route.page == .inbox { m.chooseScope(.all) }
                        }
                    } else if m.route.page == .followUps && !triageEnabled {
                        Button(m.db.mailboxes.isEmpty ? "Connect Gmail…" : "Set Up AI Triage…") {
                            m.showSettings(m.db.mailboxes.isEmpty ? .connections : .triage)
                        }
                    } else if m.db.connections.isEmpty && m.route.page == .inbox {
                        Button("Connect Accounts") { m.showSettings(.connections) }
                    }
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(list) { item in
                                HStack(spacing: 4) {
                                    let last = index.latest(in: item)
                                    ConversationRow(
                                        m: m, item: item, last: last, layout: layout, showPreviews: showPreviews,
                                        input: showsOverview
                                            ? m.previewInput(for: item, last: last) : nil)
                                    if m.route.page == .followUps {
                                        Tool("checkmark.circle", "Remove from Follow-ups without archiving") {
                                            m.dismissFollowUp(item)
                                        }
                                    }
                                }.id(item.id)
                            }
                            if m.priorityRemainder > 0 {
                                Button("Show \(m.priorityRemainder) more in Priority") {
                                    m.route.expandedPriority = true
                                }.buttonStyle(.link).padding()
                            }
                            if m.hasMore {
                                Button("Show More Results") { m.searchLimit += 100 }.padding()
                            }
                        }.padding(.horizontal, 12).padding(.vertical, 4).frame(maxWidth: .infinity)
                    }.onChange(of: m.selection) { _, id in if let id { proxy.scrollTo(id) } }
                        .onChange(of: m.selection.flatMap { id in list.firstIndex { $0.id == id } }) { before, after in
                            if before != nil, after != nil, let id = m.selection { proxy.scrollTo(id) }
                        }
                }
            }
            if m.route.page == .search,
                let mailbox = m.db.mailbox(for: m.route.filters.mailAccount ?? historyAccount) ?? m.db.mailboxes.first
            {
                MailHistoryBar(m: m, mailbox: mailbox, selection: $historyAccount).id(mailbox.id)
            }
        }.toolbar {
            if m.route.page == .inbox, !m.db.mailboxes.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Conversations", selection: Binding(get: { m.inboxScope }, set: { m.chooseScope($0) })) {
                        Text("Priority").tag(InboxScope.priority)
                        Text("All").tag(InboxScope.all)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            ToolbarItemGroup(placement: .automatic) {
                if !m.issues.isEmpty || m.decisions.issue != nil {
                    Button("Check connections or triage", systemImage: "exclamationmark.triangle") {
                        m.showSettings(m.decisions.issue != nil ? .triage : .connections)
                    }
                }
                if !m.syncing.isEmpty { ProgressView().controlSize(.small) }
                if m.syncing.isEmpty {
                    Button("Sync now", systemImage: "arrow.clockwise") { m.refresh(manual: true) }.help("Sync now  ⌘R")
                }
                Menu {
                    if showsOverview && m.priorityRemainder == 0 {
                        let unread = list.count(where: \.unread)
                        Text("\(list.count) \(list.count == 1 ? "conversation" : "conversations") · \(unread) unread")
                        Divider()
                    }
                    ConversationLayoutMenu()
                    Divider()
                    ConversationFilterMenu(m: m)
                    if !m.route.page.isMailSection {
                        Divider()
                        Picker("Sort", selection: $m.newest) {
                            Text("Importance").tag(false)
                            Text("Most recent").tag(true)
                        }
                    }
                    Divider()
                    Button("Following") { m.navigate(Route(page: .seeing)) }
                    Button("Hidden") { m.navigate(Route(page: .hidden)) }
                    if m.db.preferences.triageSources?.contains(.gmail) == true, !m.db.mailboxes.isEmpty {
                        Button("Triage Existing Gmail…") { m.showSettings(.triage) }
                    }
                    Button("Set Up Agents…") { m.showSettings(.skills) }
                    Button("Keyboard Shortcuts") { m.showKeys = true }
                } label: {
                    Label("View options", systemImage: "line.3.horizontal.decrease.circle")
                        .symbolVariant(filtered ? .fill : .none)
                        .foregroundStyle(filtered ? Color.accentColor : .primary)
                        .imageScale(.large)
                }.menuStyle(.button).menuIndicator(.hidden)
                    .help(
                        filtered
                            ? "Filtered by \(m.route.filters.labels.joined(separator: ", ")) · Esc to clear"
                            : "View options"
                    )
                    .accessibilityLabel("View options")
                    .accessibilityValue(m.route.filters.labels.joined(separator: ", "))
            }
        }
        .task(id: m.searchRequest) { await m.runSearch() }
        .onChange(of: m.route.query) { m.searchLimit = 100 }
        .onChange(of: m.route.filters) { m.selection = nil }
        .onChange(of: m.inboxScope) { m.selection = nil }
    }

    private var triageEnabled: Bool {
        !m.db.mailboxes.isEmpty && m.db.preferences.triage != .local
            && m.db.preferences.triageSources?.contains(.gmail) == true
    }

    private var filtered: Bool { m.route.filters != .init() }
    private var showsOverview: Bool {
        m.route.page == .inbox || m.route.page == .followUps || m.route.page.isMailSection
    }

    private var emptyTitle: String {
        if filtered { return "No matching conversations" }
        if m.route.page == .inbox && m.syncWarning != nil { return "No conversations on this Mac" }
        if m.route.page == .inbox && m.activeImport?.preparing == true { return "Preparing your inbox…" }
        if m.inboxScope == .priority { return "No priority mail right now" }
        return switch m.route.page {
        case .followUps:
            triageEnabled
                ? (m.decisions.count > 0 ? "Checking for follow-ups…" : "No emails waiting on you")
                : "Find emails waiting on you"
        case .search: "No results"
        case .newsletters: "No newsletters yet"
        case .updates: "No updates yet"
        case .workspace: "No drafts or saved threads"
        case .inbox: "You’re all caught up"
        default: "Nothing here yet"
        }
    }
    private var emptyHint: String {
        if filtered { return "Change your filters or press Esc to clear them." }
        if m.route.page == .inbox && m.activeImport?.preparing == true {
            return "Recent conversations will appear here as Gmail syncs."
        }
        if m.inboxScope != .all { return "Switch to All to see the rest of your inbox." }
        return switch m.route.page {
        case .followUps:
            triageEnabled
                ? "Emails that AI flags for your reply or action appear here."
                : "Enable AI triage for Gmail to find emails that still need your reply or action."
        case .search: "Try a different name or phrase."
        case .newsletters: "Newsletters, digests and promotional mail from Gmail appear here."
        case .updates: "Receipts, delivery notices and account updates from Gmail appear here."
        case .workspace: "Bookmark a thread or write a draft to keep it here."
        case .hidden: "Automated updates and threads you hide appear here."
        case .later: "Press L on a thread to bring it back tomorrow at 9 AM."
        default: "New threads will appear here."
        }
    }
}

struct ConversationFilterMenu: View {
    @Bindable var m: Model

    var body: some View {
        if m.route.filters != .init() {
            Button("Clear Filters", systemImage: "xmark.circle") { m.route.filters = .init() }
            Divider()
        }
        if m.route.page == .inbox || m.route.page.isMailSection {
            Toggle("Unread only", isOn: $m.route.filters.unreadOnly)
            if m.route.page == .inbox { Toggle("Agent reports only", isOn: $m.route.filters.reportsOnly) }
            Divider()
        }
        if !m.route.page.isMailSection {
            Picker(
                "Source",
                selection: Binding(
                    get: { m.route.filters.source },
                    set: { value in
                        m.route.filters.source = value
                        m.route.filters.mailAccount = nil
                    })
            ) {
                Text("All sources").tag(nil as Source?)
                ForEach(Source.allCases) { src in Text(src.rawValue).tag(Optional(src)) }
            }
        }
        if m.db.mailboxes.count > 1 {
            Picker(
                "Gmail account",
                selection: Binding(
                    get: { m.route.filters.mailAccount },
                    set: { value in
                        m.route.filters.mailAccount = value
                        m.route.filters.source = nil
                        if value != nil { m.route.filters.reportsOnly = false }
                    })
            ) {
                Text("All accounts").tag(nil as String?)
                ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(Optional(box.email)) }
            }
        }
        Picker("Category", selection: $m.route.filters.category) {
            Text("All categories").tag(nil as InboxCategory?)
            ForEach(InboxCategory.allCases, id: \.self) { category in
                Text(category.rawValue).tag(Optional(category))
            }
        }
    }
}

struct MoveOptions: View {
    var m: Model
    let item: Item
    var body: some View {
        if m.route.page.isMailSection && item.bucket == .seeing {
            Button("Move to Inbox") { m.move(item, to: .seeing) }
        }
        ForEach(Bucket.allCases.filter { $0 != item.bucket && $0 != .later }, id: \.self) { bucket in
            Button(item.bucket == .hidden && bucket == .seeing ? "Move to Inbox" : "Move to \(bucket.label)") {
                m.move(item, to: bucket)
            }
        }
        Button("Later · Tomorrow at 9 AM") { m.move(item, to: .later, until: m.tomorrow()) }
        if item.isNotification && item.reportStatus != nil {
            Toggle(
                "Only alert on changes",
                isOn: Binding(
                    get: { item.changesOnly != false }, set: { enabled in m.edit(item.id) { $0.changesOnly = enabled } }
                ))
        }
        if (!item.source.agent || item.isNotification) && !item.sample {
            Menu("Always sort \(item.correspondent) into") {
                ForEach([Bucket.needs, .seeing, .hidden], id: \.self) { bucket in
                    Button(bucket.label) {
                        m.move(
                            item, to: bucket,
                            rule: Rule(
                                item.source, sender: item.correspondent, bucket: bucket, mailAccount: item.mailAccount))
                    }
                }
            }
        }
    }
}
