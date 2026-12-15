import DaybreakCore
import SwiftUI

struct Listing: View {
    @Bindable var m: Model
    var body: some View {
        let list = m.rows
        let index = m.conversations
        VStack(spacing: 0) {
            if m.route.page == .inbox, let mailbox = m.db.mailbox, m.inboxScope == .priority,
                mailbox.welcomeDismissed != true, m.syncWarning == nil, !filtered
            {
                GmailWelcome(m: m, mailbox: mailbox)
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
            if m.route.page == .workspace && !m.db.drafts.isEmpty { OutboxView(m: m) }
            if m.searching {
                Spacer()
                ProgressView("Searching…").controlSize(.small)
                Spacer()
            } else if list.isEmpty && !(m.route.page == .workspace && !m.db.drafts.isEmpty) {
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
                            m.chooseScope(.all)
                        }
                    } else if m.route.page == .followUps && !triageEnabled {
                        Button(m.db.mailbox == nil ? "Connect Gmail…" : "Set Up AI Triage…") {
                            m.showSettings(m.db.mailbox == nil ? .connections : .triage)
                        }
                    } else if m.db.accounts.isEmpty && m.route.page == .inbox {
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
                                    Button {
                                        m.open(item.id)
                                    } label: {
                                        let last = index.latest(in: item)
                                        Row(
                                            item: item, last: last, now: m.clock, summaries: m.summaries,
                                            input: [.inbox, .followUps].contains(m.route.page)
                                                ? m.previewInput(for: item, last: last) : nil)
                                    }.buttonStyle(Hover(active: item.id == m.selection))
                                        .contextMenu {
                                            Button("Open") { m.open(item.id) }
                                            Button(item.unread ? "Mark as Read" : "Mark as Unread") {
                                                m.edit(item.id) { $0.unread.toggle() }
                                            }
                                            Button(item.saved ? "Remove Bookmark" : "Save to Workspace") {
                                                m.edit(item.id) { $0.saved.toggle() }
                                            }
                                            Divider()
                                            MoveOptions(m: m, item: item)
                                        }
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
            if m.route.page == .search, let mailbox = m.db.mailbox {
                MailHistoryBar(m: m, mailbox: mailbox)
            }
            if m.route.page == .inbox || m.route.page == .followUps {
                HStack {
                    Spacer()
                    if let pass = m.decisions.existingMail, pass.running {
                        ProgressView(value: Double(pass.total - pass.remaining), total: Double(pass.total))
                            .progressViewStyle(.circular).controlSize(.small)
                        Button("AI triage · \(pass.remaining) left") { m.showSettings(.triage) }
                            .buttonStyle(.link).font(.callout).help("View progress or stop triage")
                    } else {
                        let unread = list.count(where: \.unread)
                        if m.priorityRemainder > 0 {
                            Text("Showing \(list.count) of \(list.count + m.priorityRemainder) priority conversations")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text(
                                "\(list.count) \(list.count == 1 ? "conversation" : "conversations") · \(unread) unread"
                            )
                            .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }.frame(height: 32).background(.bar)
                    .overlay(alignment: .trailing) {
                        Tool("keyboard", "Keyboard shortcuts") { m.showKeys = true }.padding(.trailing, 12)
                    }
            }
        }.toolbar {
            if m.route.page == .inbox, m.db.mailbox != nil {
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
                    ConversationFilterMenu(m: m)
                    Divider()
                    Picker("Sort", selection: $m.newest) {
                        Text("Importance").tag(false)
                        Text("Most recent").tag(true)
                    }
                    Divider()
                    Button("Following") { m.navigate(Route(page: .seeing)) }
                    Button("Hidden") { m.navigate(Route(page: .hidden)) }
                    if m.db.preferences.triageSources?.contains(.gmail) == true, m.db.accounts.contains(.gmail) {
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
        m.db.mailbox != nil && m.db.preferences.triage != .local
            && m.db.preferences.triageSources?.contains(.gmail) == true
    }

    private var filtered: Bool { m.route.filters != .init() }

    private var emptyTitle: String {
        if filtered { return "No matching conversations" }
        if m.route.page == .inbox && m.syncWarning != nil { return "No conversations on this Mac" }
        if m.route.page == .inbox && m.db.mailbox?.preparing == true { return "Preparing your inbox…" }
        if m.inboxScope == .priority { return "No priority mail right now" }
        return switch m.route.page {
        case .followUps:
            triageEnabled
                ? (m.decisions.count > 0 ? "Checking for follow-ups…" : "No emails waiting on you")
                : "Find emails waiting on you"
        case .search: "No results"
        case .workspace: "No drafts or saved threads"
        case .inbox: "You’re all caught up"
        default: "Nothing here yet"
        }
    }
    private var emptyHint: String {
        if filtered { return "Change your filters or press Esc to clear them." }
        if m.route.page == .inbox && m.db.mailbox?.preparing == true {
            return "Recent conversations will appear here as Gmail syncs."
        }
        if m.inboxScope != .all { return "Switch to All to see the rest of your inbox." }
        return switch m.route.page {
        case .followUps:
            triageEnabled
                ? "Emails that AI flags for your reply or action appear here."
                : "Enable AI triage for Gmail to find emails that still need your reply or action."
        case .search: "Try a different name or phrase."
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
        if m.route.page == .inbox {
            Toggle("Unread only", isOn: $m.route.filters.unreadOnly)
            Toggle("Agent reports only", isOn: $m.route.filters.reportsOnly)
            Divider()
        }
        Picker("Source", selection: $m.route.filters.source) {
            Text("All sources").tag(nil as Source?)
            ForEach(Source.allCases) { src in Text(src.rawValue).tag(Optional(src)) }
        }
        Picker("Category", selection: $m.route.filters.category) {
            Text("All categories").tag(nil as InboxCategory?)
            ForEach(InboxCategory.allCases, id: \.self) { category in
                Text(category.rawValue).tag(Optional(category))
            }
        }
    }
}

struct Row: View {
    @Environment(\.pixelLength) private var pixelLength
    let item: Item
    let last: Post?
    private var date: Date { last?.date ?? item.date }
    private var excerpt: String {
        guard item.usesTimeline, let last else { return item.preview }
        let body = last.readableText.singleLine
        if last.mine { return "You: " + body }
        return last.author == item.sender ? body : last.author + ": " + body
    }
    let now: Date
    let summaries: SummaryQueue
    let input: SummaryInput?
    @State private var job: SummaryQueue.Job?
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(item.unread ? Color.blue : Color.clear)
                .frame(width: 8, height: 8).accessibilityHidden(!item.unread).accessibilityLabel("Unread")
            if item.source.agent {
                Mark(source: item.source, size: 21)
                    .frame(width: 36, height: 36).background(Color.secondary.opacity(0.09), in: .circle)
            } else {
                ContactAvatar(
                    name: item.sender, email: item.avatarEmail, brandDomain: item.brandDomain(for: item.posts.last),
                    size: 36
                )
                .overlay(alignment: .bottomTrailing) {
                    Mark(source: item.source, size: 12).padding(3)
                        .background(Color.paper, in: .circle).offset(x: 3, y: 3)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.sender).font(.body.weight(.semibold)).layoutPriority(1)
                    if item.isNotification && item.posts.count > 1 {
                        Text("\(item.posts.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    } else if !item.context.isEmpty && !item.usesTimeline {
                        Text(item.context).foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer(minLength: 4)
                    if let decision = item.decision {
                        Label(decision.category.rawValue, systemImage: "tag")
                            .font(.caption).foregroundStyle(.secondary)
                            .help(
                                "Triage category · \(decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))) confidence"
                            )
                    }
                    if item.hasConversationDraft || !item.draft.isEmpty {
                        Image(systemName: "pencil").help("Draft").accessibilityLabel("Draft")
                    }
                    if item.saved {
                        Image(systemName: "bookmark.fill").foregroundStyle(.orange).accessibilityLabel("Saved")
                    }
                    Priority(item: item)
                    Text(age).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }.font(.callout)
                HStack(spacing: 6) {
                    Text(item.title).fontWeight(item.unread ? .semibold : .regular).layoutPriority(1)
                    if let input, let job, job.input == input, case .ready(let summary) = job.state {
                        Label {
                            Text(verbatim: summary)
                        } icon: {
                            Image(systemName: "sparkles").font(.caption)
                        }
                        .layoutPriority(1)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("On-device summary. " + summary)
                        .help("Original preview: " + excerpt)
                    } else {
                        Text(excerpt).foregroundStyle(.secondary)
                    }
                }.font(.body)
            }.padding(.leading, 4)
        }.lineLimit(1).padding(.horizontal, 10).padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(alignment: .bottom) {
                Rectangle().fill(.separator).frame(height: pixelLength)
                    .padding(.leading, 78).padding(.trailing, 8)
            }
            .task(id: input) {
                guard let input else {
                    job = nil
                    return
                }
                // Avoid queuing messages that only flash past during a fast scroll.
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled { job = summaries.request(input) }
            }
    }
    var age: String {
        if let date = item.wake { return date.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if now.timeIntervalSince(date) < 604800 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct MoveOptions: View {
    var m: Model
    let item: Item
    var body: some View {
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
                        m.move(item, to: bucket, rule: Rule(item.source, sender: item.correspondent, bucket: bucket))
                    }
                }
            }
        }
    }
}
