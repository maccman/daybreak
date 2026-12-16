import DaybreakCore
import SwiftUI

struct InboxNotices: View {
    let m: Model
    var body: some View {
        if m.route.page == .inbox, let mailbox = m.db.mailboxes.first, m.inboxScope == .priority,
            !mailbox.preparing, !m.db.preferences.welcomeDismissed, m.syncWarning == nil, m.route.filters == .init()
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
    }
}

struct Listing: View {
    let m: Model

    var body: some View {
        VStack(spacing: 0) {
            let list = m.rows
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
                    if needsConnection {
                        Button("Connect Accounts") { m.showSettings(.connections) }
                    } else if filtered || m.inboxScope != .all {
                        if m.route.filters.reportsOnly && !m.db.items.contains(where: \.isNotification) {
                            Button("Set Up Agents") { m.showSettings(.skills) }
                        }
                        Button(filtered ? "Clear Filters" : "Show All") {
                            if filtered { m.route.filters = .init() } else { m.chooseScope(.all) }
                        }
                    } else if m.route.page == .followUps && !triageEnabled {
                        Button(m.db.mailboxes.isEmpty ? "Connect Gmail…" : "Set Up AI Triage…") {
                            m.showSettings(m.db.mailboxes.isEmpty ? .connections : .triage)
                        }
                    }
                }
                Spacer()
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private var triageEnabled: Bool {
        !m.db.mailboxes.isEmpty && m.db.preferences.triage != .local
            && m.db.preferences.triageSources?.contains(.gmail) == true
    }

    private var needsConnection: Bool {
        m.db.connections.isEmpty && m.route.page == .inbox && !filtered && !m.db.preferences.showSample
    }
    private var filtered: Bool { m.route.filters != .init() }
    private var emptyTitle: String {
        if filtered { return "No matching conversations" }
        if m.route.page == .inbox && m.syncWarning != nil { return "No conversations on this Mac" }
        if m.route.page == .inbox && m.activeImport?.preparing == true { return "Preparing your inbox…" }
        if needsConnection { return "Connect your first account" }
        if m.inboxScope == .priority { return "All quiet" }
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
        if needsConnection { return "Choose the accounts you want to see in Daybreak." }
        if m.inboxScope != .all { return "Choose All to see the rest of your inbox." }
        return switch m.route.page {
        case .followUps:
            triageEnabled
                ? "Emails that AI flags for your reply or action appear here."
                : "Enable AI triage for Gmail to find emails that still need your reply or action."
        case .search: "Try a different name or phrase."
        case .newsletters: "Newsletters, digests and promotional mail from Gmail appear here."
        case .updates: "Receipts, delivery notices and account updates from Gmail appear here."
        case .workspace: "Bookmark a thread or write a draft to keep it here."
        case .archive: "Conversations you archive in Daybreak appear here."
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
                    set: { account in m.filterMailbox(account) })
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
