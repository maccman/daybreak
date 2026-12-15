import DaybreakCore
import SwiftUI

struct Listing: View {
    @Bindable var m: Model
    var body: some View {
        let items = m.allRows
        let list = m.filteredRows(items)
        let index = m.conversations
        VStack(spacing: 0) {
            if m.route.page == .inbox { filters(items) }
            if m.route.page == .workspace && !m.db.drafts.isEmpty { OutboxView(m: m) }
            if (m.route.source != nil && m.route.page != .inbox) || m.route.category != nil || m.route.unreadOnly
                || m.route.reportsOnly
            {
                HStack {
                    Text(
                        [
                            m.route.source?.rawValue, m.route.category?.rawValue, m.route.unreadOnly ? "Unread" : nil,
                            m.route.reportsOnly ? "Agent reports" : nil,
                        ]
                        .compactMap { $0 }.joined(separator: " · "))
                    Button("Clear filters") { clearFilters() }
                    Spacer()
                }.padding(.horizontal, 24).padding(.vertical, 8)
            }
            if list.isEmpty && !(m.route.page == .workspace && !m.db.drafts.isEmpty) {
                Spacer()
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: m.route.page == .search ? "magnifyingglass" : "tray")
                } description: {
                    Text(emptyHint)
                } actions: {
                    if m.route.reportsOnly {
                        Button("Set Up Agents") { m.showSettings(.skills) }
                    } else if m.route.source != nil || m.route.category != nil || m.route.unreadOnly
                        || m.route.needsOnly
                    {
                        Button("Show All") { clearFilters() }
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
                                Button {
                                    m.open(item.id)
                                } label: {
                                    Row(
                                        item: item, last: index.latest(in: item), now: m.clock)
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
                                    }.id(item.id)
                            }
                        }.padding(.horizontal, 12).padding(.vertical, 4).frame(maxWidth: .infinity)
                    }.onChange(of: m.selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            if m.route.page == .inbox {
                HStack {
                    Spacer()
                    let unread = list.filter(\.unread).count
                    Text("\(list.count) \(list.count == 1 ? "conversation" : "conversations") · \(unread) unread")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }.frame(height: 32).background(.bar)
                    .overlay(alignment: .trailing) {
                        Tool("keyboard", "Keyboard shortcuts") { m.showKeys = true }.padding(.trailing, 12)
                    }
            }
        }.toolbar {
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
                    if m.route.page == .inbox {
                        Toggle("Unread only", isOn: $m.route.unreadOnly)
                        Toggle("Agent reports only", isOn: $m.route.reportsOnly)
                        Divider()
                    }
                    Picker("Sort", selection: $m.newest) {
                        Text("Priority").tag(false)
                        Text("Most recent").tag(true)
                    }
                    Picker("Source", selection: $m.route.source) {
                        Text("All sources").tag(nil as Source?)
                        ForEach(Source.allCases) { src in Text(src.rawValue).tag(Optional(src)) }
                    }
                    Picker("Category", selection: $m.route.category) {
                        Text("All categories").tag(nil as InboxCategory?)
                        ForEach(InboxCategory.allCases, id: \.self) { category in
                            Text(category.rawValue).tag(Optional(category))
                        }
                    }
                    Divider()
                    Button("Following") { m.navigate(Route(page: .seeing)) }
                    Button("Hidden") { m.navigate(Route(page: .hidden)) }
                    Button("Set Up Agents…") { m.showSettings(.skills) }
                    Button("Keyboard Shortcuts") { m.showKeys = true }
                } label: {
                    Label("View options", systemImage: "line.3.horizontal.decrease")
                }.menuIndicator(.hidden).help("View options and settings")
                    .accessibilityLabel("View options")
            }
        }.onChange(of: m.route.category) { m.selection = nil }.onChange(of: m.route.source) { m.selection = nil }
    }
    private func clearFilters() {
        m.route.source = nil
        m.route.category = nil
        m.route.unreadOnly = false
        m.route.reportsOnly = false
        m.route.needsOnly = false
        m.selection = nil
    }
    private var emptyTitle: String {
        switch m.route.page {
        case .search: "No results"
        case .workspace: "No drafts or saved threads"
        case .inbox where m.route.reportsOnly: "No matching agent reports"
        case .inbox: "You’re all caught up"
        default: "Nothing here yet"
        }
    }
    private var emptyHint: String {
        switch m.route.page {
        case .search: "Try a different name or phrase."
        case .workspace: "Bookmark a thread or write a draft to keep it here."
        case .inbox where m.route.reportsOnly: "Reports from local agents arrive here with your other messages."
        case .hidden: "Automated updates and threads you hide appear here."
        case .later: "Press L on a thread to bring it back tomorrow at 9 AM."
        default: "New threads will appear here."
        }
    }
    private func filters(_ items: [Item]) -> some View {
        HStack(spacing: 12) {
            Picker("Conversations", selection: $m.route.needsOnly) {
                Text("All conversations (\(items.count))").tag(false)
                Text("Needs you (\(items.filter { $0.bucket == .needs }.count))").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: m.route.needsOnly) { m.selection = nil }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                chips(items, counts: true)
                chips(items, counts: false)
                EmptyView()
            }
        }.padding(.horizontal, 22).padding(.vertical, 10)
    }
    func chips(_ items: [Item], counts: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Source.allCases) { src in
                let n = items.filter { $0.source == src }.count
                if n > 0 || m.route.source == src {
                    let active = m.route.source == src
                    Button {
                        m.route.source = active ? nil : src
                    } label: {
                        HStack(spacing: 5) {
                            Mark(source: src, size: 14)
                            if counts { Text("\(n)").monospacedDigit().font(.callout).foregroundStyle(Color.dim) }
                        }.padding(.horizontal, 7).frame(height: 26)
                            .background(active ? Color.accentColor.opacity(0.16) : .clear, in: .capsule)
                    }.buttonStyle(.plain)
                        .help(active ? "Show all sources" : "Show only " + src.rawValue)
                        .accessibilityLabel("\(src.rawValue), \(n)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }.fixedSize()
    }
}

struct Row: View {
    let item: Item
    let last: Post?
    private var date: Date { last?.date ?? item.date }
    private var excerpt: String {
        guard item.usesTimeline, let last else { return item.preview }
        let body = last.messageText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if last.mine { return "You: " + body }
        return last.author == item.sender ? body : last.author + ": " + body
    }
    let now: Date
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(item.unread ? Color.blue : Color.clear)
                .frame(width: 8, height: 8).accessibilityHidden(!item.unread).accessibilityLabel("Unread")
            if item.source.agent {
                Mark(source: item.source, size: 21)
                    .frame(width: 36, height: 36).background(Color.secondary.opacity(0.09), in: .circle)
            } else {
                ContactAvatar(name: item.sender, size: 36)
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
                                "OpenAI category · \(decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))) confidence"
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
                    Text(excerpt).foregroundStyle(.secondary)
                }.font(.body)
            }.padding(.leading, 4)
        }.lineLimit(1).padding(.horizontal, 10).padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(alignment: .bottom) { Divider().padding(.leading, 78).padding(.trailing, 8) }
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
            Button("Move to \(bucket.label)") { m.move(item, to: bucket) }
        }
        Button("Later · Tomorrow at 9 AM") { m.move(item, to: .later, until: m.tomorrow()) }
        if !item.source.agent && !item.sample {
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
