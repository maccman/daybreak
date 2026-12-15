import DaybreakCore
import SwiftUI

struct Listing: View {
    @Bindable var m: Model
    @FocusState private var searching: Bool
    @State private var hovered: String?
    var body: some View {
        let list = m.rows
        VStack(spacing: 0) {
            Header(m: m) {
                if m.route.page == .notifications {
                    Toggle(isOn: $m.route.unreadOnly) {
                        Label("Unread", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .toggleStyle(.button).help("Show only unread notifications")
                    Button("Set Up Agents") { m.navigate(Route(page: .settings, section: .skills)) }
                }
                if m.route.category != nil || m.allRows.contains(where: { $0.decision != nil }) {
                    Menu {
                        Picker("Category", selection: $m.route.category) {
                            Text("All categories").tag(nil as InboxCategory?)
                            ForEach(InboxCategory.allCases, id: \.self) { category in
                                Text(category.rawValue).tag(Optional(category))
                            }
                        }
                    } label: {
                        Label(m.route.category?.rawValue ?? "Category", systemImage: "tag")
                    }.fixedSize().onChange(of: m.route.category) { m.selection = nil }
                }
                if m.decisions.issue != nil {
                    Tool("exclamationmark.triangle", "OpenAI triage unavailable. Using local sorting.") {
                        m.navigate(Route(page: .settings, section: .triage))
                    }
                }
                if m.syncing.isEmpty {
                    Tool("arrow.clockwise", "Sync now  ⌘R") { m.refresh(manual: true) }
                } else {
                    ProgressView().controlSize(.small).frame(width: 30)
                }
                Menu {
                    Picker("Sort by", selection: $m.newest) {
                        Text("Priority").tag(false)
                        Text("Most recent").tag(true)
                    }.pickerStyle(.inline)
                    Divider()
                    Button("Hidden messages") { m.navigate(Route(page: .hidden)) }
                    Button("Triage Settings…") { m.navigate(Route(page: .settings, section: .triage)) }
                    Button("Keyboard shortcuts") { m.showKeys = true }
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 14)).frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("View options")
                if m.route.page == .chats {
                    Button("New Chat") { m.showNew = true }.padding(.leading, 8)
                }
            }
            if m.route.page == .search {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                    TextField("Search people, subjects, messages and drafts", text: $m.route.query)
                        .textFieldStyle(.plain).font(.system(size: 15)).focused($searching)
                        .onSubmit { if let first = list.first { m.open(first.id) } }
                    if !m.route.query.isEmpty { Tool("xmark.circle.fill", "Clear search") { m.route.query = "" } }
                }.padding(.horizontal, 12).frame(height: 40).background(Color.shell, in: .rect(cornerRadius: 9))
                    .padding(.horizontal, 23).padding(.bottom, 8).task(id: m.focusSearch) {
                        await Task.yield()
                        searching = true
                    }
            }
            if m.route.page == .workspace && !m.db.drafts.isEmpty { OutboxView(m: m) }
            filters
            if list.isEmpty && !(m.route.page == .workspace && !m.db.drafts.isEmpty) {
                Spacer()
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: m.route.page == .search ? "magnifyingglass" : "tray")
                } description: {
                    Text(emptyHint)
                } actions: {
                    if m.route.source != nil || m.route.category != nil {
                        Button("Show All") {
                            m.route.source = nil
                            m.route.category = nil
                        }
                    } else if m.route.page == .chats {
                        Button("New Chat") { m.showNew = true }
                    } else if m.db.accounts.isEmpty && m.route.page == .inbox {
                        Button("Connect Accounts") { m.navigate(Route(page: .connections)) }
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
                                    Row(item: item, now: m.clock, hovered: hovered == item.id)
                                }.buttonStyle(Hover(active: item.id == m.selection))
                                    .onHover {
                                        if $0 { hovered = item.id } else if hovered == item.id { hovered = nil }
                                    }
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
                        }.padding(.horizontal, 12).padding(.top, 5)
                    }.onChange(of: m.selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            HStack(spacing: 6) {
                if !m.issues.isEmpty {
                    Button("Sync issue · Review connections") { m.navigate(Route(page: .connections)) }.foregroundStyle(
                        Color.sun)
                } else if m.route.page == .search {
                    Text(list.count == 1 ? "1 result" : "\(list.count) results")
                } else if !m.db.accounts.isEmpty, let last = m.db.synced.values.max() {
                    Text("Synced \(last.formatted(date:.omitted,time:.shortened))")
                }
                Spacer()
                Key("↑")
                Key("↓")
                Text("Move").padding(.trailing, 9)
                Key("↵")
                Text("Open").padding(.trailing, 9)
                Key("E")
                Text("Done").padding(.trailing, 9)
                Button {
                    m.showKeys = true
                } label: {
                    Image(systemName: "keyboard").font(.system(size: 15))
                }.buttonStyle(.plain).help("Keyboard shortcuts  ⌘/")
            }.font(.system(size: 11.5)).foregroundStyle(Color.faint).padding(.horizontal, 23).frame(height: 46)
        }
    }
    private var emptyTitle: String {
        switch m.route.page {
        case .notifications:
            m.route.unreadOnly
                ? "No unread notifications" : m.route.bucket == .needs ? "No notifications waiting" : "Nothing here yet"
        case .search: "No results"
        case .workspace: "No drafts or saved threads"
        case .chats: "Start an agent chat"
        case .inbox: m.route.bucket == .needs ? "You’re all caught up" : "Nothing here yet"
        default: "Nothing here yet"
        }
    }
    private var emptyHint: String {
        switch m.route.page {
        case .notifications:
            m.route.unreadOnly
                ? "Turn off Unread to see all notifications."
                : "Use Set Up Agents to send local task results to Daybreak."
        case .search: "Try a different name or phrase."
        case .workspace: "Bookmark a thread or write a draft to keep it here."
        case .chats: "Chat with Claude or Codex using your local CLI."
        case .hidden: "Automated updates and threads you hide appear here."
        case .later: "Press L on a thread to bring it back tomorrow at 9 AM."
        default: "New threads will appear here."
        }
    }
    private var filters: some View {
        let items = m.allRows
        return HStack(spacing: 0) {
            if [.inbox, .notifications].contains(m.route.page) {
                ForEach([Bucket.needs, .active, .closed], id: \.self) { bucket in
                    let selected = bucket == m.route.bucket
                    Button {
                        m.navigate(
                            Route(
                                page: m.route.page, bucket: bucket, unreadOnly: m.route.unreadOnly,
                                category: m.route.category))
                    } label: {
                        HStack(spacing: 6) {
                            Text(bucket.label).font(.system(size: 13.5, weight: selected ? .medium : .regular))
                                .foregroundStyle(selected ? Color.ink : Color.dim)
                            let n = m.tabCount(bucket)
                            if n > 0 { Text("\(n)").font(.system(size: 11.5)).foregroundStyle(Color.faint) }
                        }.frame(height: 44).contentShape(Rectangle())
                            .overlay(alignment: .bottom) { if selected { Rectangle().frame(height: 1.6) } }
                    }.buttonStyle(.plain).padding(.trailing, 22)
                }
            } else {
                Text("\(items.count) " + (items.count == 1 ? "thread" : "threads")).foregroundStyle(Color.dim)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                chips(items, counts: true)
                chips(items, counts: false)
                Menu(m.route.source?.rawValue ?? "All sources") {
                    Button("All sources") { m.route.source = nil }
                    ForEach(Source.allCases.filter { m.route.page != .notifications || $0.agent }) { src in
                        Button(src.rawValue) { m.route.source = src }
                    }
                }.fixedSize()
            }.padding(.bottom, 4)
        }.frame(height: 44).background(alignment: .bottom) { Color.rule.frame(height: 1) }.padding(.horizontal, 23)
    }
    func chips(_ items: [Item], counts: Bool) -> some View {
        HStack(spacing: 5) {
            chip(nil, count: 0)
            ForEach(Source.allCases) { src in
                let n = items.filter { $0.source == src }.count
                if n > 0 || m.route.source == src { chip(src, count: counts ? n : 0) }
            }
        }.fixedSize()
    }
    func chip(_ source: Source?, count: Int) -> some View {
        let active = m.route.source == source
        return Button {
            m.route.source = active ? nil : source
            m.selection = nil
        } label: {
            HStack(spacing: 5) {
                if let source { Mark(source: source, size: 13) } else { Text("All").fontWeight(.medium) }
                if count > 0 { Text("\(count)").foregroundStyle(Color.faint).monospacedDigit() }
            }.font(.system(size: 12)).padding(.horizontal, source == nil ? 11 : 9).frame(height: 25)
                .background(active ? Color.shell : Color.paper, in: .capsule)
                .overlay { Capsule().strokeBorder(active ? Color.faint.opacity(0.6) : Color.edge, lineWidth: 0.8) }
                .contentShape(.capsule)
        }.buttonStyle(.plain).help(source?.rawValue ?? "All sources")
    }
}

struct Row: View {
    let item: Item
    let now: Date
    let hovered: Bool
    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(item.unread ? Color.sun : Color.clear).frame(width: 5.5, height: 5.5).frame(width: 18)
            Mark(source: item.source, size: 15)
                .frame(width: 26, height: 26).background(Color.paper, in: .rect(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.rule) }
            HStack(spacing: 6) {
                Text(item.sender).fontWeight(item.unread ? .medium : .regular).layoutPriority(1)
                if item.isNotification && item.posts.count > 1 {
                    Text("\(item.posts.count)").font(.caption).foregroundStyle(Color.dim).monospacedDigit()
                        .padding(.horizontal, 5).padding(.vertical, 2).background(Color.shell, in: .capsule)
                } else if !item.context.isEmpty {
                    Text(item.context).foregroundStyle(Color.faint).font(.system(size: 12.5))
                }
            }.frame(width: 154, alignment: .leading).padding(.leading, 12)
            HStack(spacing: 10) {
                Text(item.title).fontWeight(item.unread ? .medium : .regular).underline(hovered, color: Color.dim)
                    .layoutPriority(1)
                Text(item.preview).font(.system(size: 13)).foregroundStyle(Color.faint).frame(
                    maxWidth: .infinity, alignment: .leading)
            }.padding(.leading, 10).clipped()
            if let decision = item.decision {
                Text(decision.category.rawValue).font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.dim).fixedSize().padding(.horizontal, 7).frame(height: 21)
                    .background(Color.shell, in: .rect(cornerRadius: 5)).padding(.leading, 8)
                    .help(
                        "OpenAI category · \(decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))) confidence"
                    )
            }
            if item.saved {
                Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Color.sun).padding(.leading, 5)
            }
            Priority(item: item).padding(.leading, 12)
            Text(age).font(.system(size: 12)).foregroundStyle(Color.dim)
                .frame(width: item.wake == nil ? 58 : 110, alignment: .trailing).padding(.trailing, 13)
        }.font(.system(size: 13.5)).lineLimit(1).frame(height: 50)
            .background(alignment: .bottom) { Color.rule.opacity(0.8).frame(height: 0.7).padding(.horizontal, 11) }
    }
    var age: String {
        if let date = item.wake { return date.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
        let minutes = Int(now.timeIntervalSince(item.date) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 1440 { return "\(minutes/60) hr" }
        if minutes < 10080 { return "\(minutes/1440) d" }
        return item.date.formatted(.dateTime.month(.abbreviated).day())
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
