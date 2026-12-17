import DaybreakCore
import SwiftUI

enum SidebarMode: String, CaseIterable {
    case automatic = "Automatic"
    case expanded = "Icons and Text"
    case icons = "Icons Only"

    static let preference = "sidebarMode"
}

struct SidebarPicker: View {
    @AppStorage(SidebarMode.preference) private var mode: SidebarMode = .automatic

    var body: some View {
        Picker("Sidebar", selection: $mode) {
            ForEach(SidebarMode.allCases, id: \.self) {
                Text($0 == .icons ? "Avatars Only" : $0 == .expanded ? "Full List" : "Automatic")
            }
        }.help("Automatic uses avatars only in narrow windows")
    }
}

struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct ReaderTitle: View {
    let m: Model

    var body: some View {
        title.padding(.leading, 12)
    }

    @ViewBuilder private var title: some View {
        if let first = m.firstMessage {
            conversation(first.recipients, subject: first.message.subject) { size in
                ContactAvatar(name: first.message.to, email: first.post.avatarEmail, size: size)
            }.help(first.recipients)
        } else if m.newMessage != nil {
            Text("New Message").font(.system(size: 15, weight: .semibold))
        } else if let item = m.item {
            let context = item.mailAccount ?? (item.context.isEmpty ? item.source.rawValue : item.context)
            conversation(item.sender, subject: (item.sample ? "Sample · " : "") + item.title) { size in
                ConversationAvatar(item: item, size: size)
            }.help(item.title + "\n" + context)
        } else {
            Text(m.route.page.rawValue).font(.headline)
        }
    }

    private func conversation(_ name: String, subject: String, @ViewBuilder avatar: (CGFloat) -> some View) -> some View
    {
        HStack(spacing: 9) {
            avatar(34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.system(size: 14, weight: .semibold))
                Text(verbatim: subject).font(.system(size: 12)).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: 315, alignment: .leading)
    }
}

struct Sidebar: View {
    @Bindable var m: Model
    var compact = false
    @AppStorage(ConversationLayout.preference) private var layout: ConversationLayout = .sender
    @AppStorage(ConversationLayout.previews) private var showPreviews = true
    @FocusState private var searching: Bool

    private var query: Binding<String> {
        Binding(
            get: { m.route.page == .search ? m.route.query : "" },
            set: { value in
                // AppKit commits text again on blur. Don't reopen the results over a selected chat.
                guard value != m.route.query else { return }
                if value.isEmpty, m.route.page == .search {
                    m.closeSearch()
                } else if m.route.page == .search {
                    m.leaveNewMessage()
                    m.route.thread = nil
                    m.route.query = value
                    m.selection = nil
                } else if !value.isEmpty {
                    m.showMailboxPage(.search, query: value)
                }
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !compact {
                mailboxHeader
                searchBar
                if let search = m.gmailSearch {
                    GmailSearchStatus(m: m, search: search, count: search.rows(in: m).count)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                } else if let query = m.gmailQuery() {
                    SearchGmailButton(m: m, query: query)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if m.route.filters != .init() {
                    HStack {
                        Text(m.route.filters.labels.joined(separator: " · "))
                            .font(.callout.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Clear Filters", systemImage: "xmark.circle.fill") {
                            m.route.filters = .init()
                        }.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }.padding(.horizontal, 20).padding(.bottom, 6)
                }
            }
            conversations
            MailActivity(m: m, compact: compact)
        }
        .onChange(of: m.focusSearch) { searching = true }
        .task {
            if !compact && m.route.page == .search && m.route.thread == nil {
                await Task.yield()
                searching = true
            }
        }
        .onChange(of: m.route.thread) { if m.route.thread != nil { searching = false } }
    }

    private var mailboxHeader: some View {
        HStack(spacing: 8) {
            if m.route.page == .search {
                Text("Search").font(.system(size: 19, weight: .bold))
                Spacer()
                Button("Done") {
                    searching = false
                    m.closeSearch()
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
            } else {
                Menu {
                    destination(.inbox, "tray")
                    destination(.archive, "archivebox")
                    destination(.later, "clock")
                    destination(.hidden, "eye.slash")
                    Divider()
                    destination(.followUps, "checklist")
                    destination(.seeing, "eye")
                    destination(.newsletters, "newspaper")
                    destination(.updates, "bell")
                    Divider()
                    destination(.workspace, "bookmark")
                    destination(.people, "person.2")
                } label: {
                    Text(m.route.page.rawValue).font(.system(size: 19, weight: .bold))
                }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                    .help("Mailboxes").accessibilityLabel("Mailboxes, " + m.route.page.rawValue)
                Spacer(minLength: 4)
                if m.route.page == .inbox {
                    InboxScopePicker(selection: Binding(get: { m.inboxScope }, set: { m.chooseScope($0) }))
                } else {
                    Button {
                        m.showMailboxPage(.inbox)
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Back to Inbox", systemImage: "arrow.left").fixedSize()
                            Label("Inbox", systemImage: "arrow.left").fixedSize()
                        }
                    }.buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("Back to Inbox")
                }
            }
        }.frame(height: 30).padding(.leading, 19).padding(.trailing, 15).padding(.top, 3).padding(.bottom, 8)
    }

    private func destination(_ page: Page, _ symbol: String) -> some View {
        Button(page.rawValue, systemImage: symbol) { m.showMailboxPage(page) }
            .disabled(m.route.page == page)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Menu {
                if m.route.page.supportsAccountFilter {
                    ConversationFilterMenu(m: m)
                    Divider()
                    if m.inboxScope == .priority {
                        Picker("Sort", selection: $m.newest) {
                            Text("Importance").tag(false)
                            Text("Most recent").tag(true)
                        }
                    }
                }
                ConversationLayoutMenu()
                Divider()
                Button("Connections…") { m.showSettings(.connections) }
                Button("Sync Now") { m.refresh(manual: true) }
                Button("Keyboard Shortcuts") { m.showKeys = true }
            } label: {
                Image(
                    systemName: m.route.filters == .init()
                        ? "magnifyingglass" : "line.3.horizontal.decrease.circle.fill")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
                .help("View options").accessibilityLabel("View options")
            TextField(
                m.route.filters.mailAccount == nil ? "Search all conversations" : "Search this account", text: query
            )
            .textFieldStyle(.plain).focused($searching)
            .onExitCommand {
                m.closeSearch()
                searching = false
            }
            .onSubmit { if let item = m.active { m.open(item.id) } }
            if !query.wrappedValue.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { m.closeSearch() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Button {
                    m.toggleLookup()
                } label: {
                    Text("⌘K").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 5))
                }.buttonStyle(.plain).help("Quick Lookup  ⌘K").accessibilityLabel("Quick Lookup")
            }
        }.padding(.horizontal, 10).frame(height: 29).background(.primary.opacity(0.055), in: .capsule)
            .padding(.horizontal, 15).padding(.bottom, 8)
    }

    // A thread may have requests in both sections. Show it once, at
    // its first matching follow-up, in the same order as keyboard navigation.
    private var followUpHeadings: [String: String] {
        guard m.route.page == .followUps, !compact else { return [:] }
        var seen = Set<String>()
        var headings = [String: String]()
        var last: FollowUp.Section?
        for entry in m.followUpEntries where seen.insert(entry.itemID).inserted {
            if last != entry.section { headings[entry.itemID] = entry.section.rawValue }
            last = entry.section
        }
        return headings
    }

    private var conversations: some View {
        let list = m.rows
        let localStart = m.gmailSearch.map { $0.rows(in: m).count }
        let headings = followUpHeadings
        let index = m.conversations
        let selected = m.newMessage?.id.uuidString ?? m.gmailSearch?.openingID ?? m.route.thread ?? m.selection
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: compact ? 4 : 1) {
                    if let first = m.firstMessage {
                        HStack {
                            Image(systemName: "paperplane.circle.fill").font(.system(size: 40)).foregroundStyle(.tint)
                            if !compact {
                                VStack(alignment: .leading) {
                                    Text(verbatim: first.recipients).font(.headline)
                                    Text(verbatim: first.message.text).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }.padding(12).background(Color.highlight, in: .rect(cornerRadius: 10))
                    }
                    if let draft = m.draftRow {
                        DraftRow(m: m, draft: draft, compact: compact).id(draft.id.uuidString)
                    }
                    ForEach(list.enumerated(), id: \.element.id) { offset, item in
                        if let heading = headings[item.id] ?? (offset == localStart && !compact ? "On This Mac" : nil) {
                            Text(heading).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 13).padding(.top, 10).padding(.bottom, 4)
                        }
                        let last = index.latest(in: item)
                        ConversationRow(
                            avatarsOnly: compact, m: m, item: item, last: last, layout: layout,
                            previewOnly: m.gmailSearch != nil && m.lookup(item.id) == nil,
                            showPreviews: showPreviews,
                            input: !compact && showPreviews && m.route.page == .inbox
                                ? m.previewInput(for: item, last: last) : nil
                        )
                        .id(item.id)
                    }
                    if m.priorityRemainder > 0 {
                        Button(compact ? "More" : "Show \(m.priorityRemainder) more") {
                            m.route.expandedPriority = true
                        }.buttonStyle(.link).padding(.vertical, 10)
                    }
                    if m.hasMore {
                        Button("More") { m.searchLimit += 100 }.buttonStyle(.link).padding(.vertical, 10)
                    }
                    if list.isEmpty && m.newMessage == nil && !compact {
                        Text(
                            m.searching
                                ? "Searching…" : m.route.page == .search ? "No local matches" : "No conversations"
                        )
                        .foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                }.padding(.horizontal, compact ? 0 : 10).padding(.vertical, compact ? 7 : 0)
            }.scrollIndicators(.hidden)
                .task(id: selected) {
                    await Task.yield()
                    if let selected { proxy.scrollTo(selected) }
                }
        }
    }
}

private struct InboxScopePicker: View {
    @Binding var selection: InboxScope
    @Namespace private var positions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: InboxScope?
    @State private var hovered: InboxScope?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(InboxScope.allCases, id: \.self) { scope in
                tab(scope)
            }
        }
        .background {
            Capsule().fill(.white.opacity(scheme == .light ? 0.42 : 0.09))
                .glassEffect(.regular, in: .capsule)
                .overlay { if contrast == .increased { Capsule().strokeBorder(.primary) } }
                .matchedGeometryEffect(id: selection, in: positions, isSource: false)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: selection)
        .padding(2).background(.primary.opacity(0.07), in: .capsule)
        .fixedSize()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            let leading = (key.key == .leftArrow) == (direction == .leftToRight)
            let scope: InboxScope = leading ? .priority : .all
            focused = scope
            if selection != scope { selection = scope }
            return .handled
        }
        .accessibilityRepresentation {
            Picker("Inbox view", selection: $selection) {
                ForEach(InboxScope.allCases, id: \.self) { scope in Text(scope.rawValue).tag(scope) }
            }.pickerStyle(.segmented)
        }
    }

    private func tab(_ scope: InboxScope) -> some View {
        let selected = selection == scope
        let tint: Color = scope == .priority ? .orange : .accentColor
        return Button {
            if !selected { selection = scope }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: scope == .priority ? "sun.horizon" : "tray.full")
                    .symbolVariant(selected ? .fill : .none)
                    .foregroundStyle(selected ? tint : .primary)
                    .frame(width: 16)
                Text(scope.rawValue)
            }
            .font(.system(size: 13, weight: .semibold))
            .opacity(selected || hovered == scope || contrast == .increased ? 1 : 0.7)
            .padding(.horizontal, 12).frame(height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focused, equals: scope)
        .background(.primary.opacity(hovered == scope && !selected ? 0.05 : 0), in: .capsule)
        .onHover { hovered = $0 ? scope : nil }
        .matchedGeometryEffect(id: scope, in: positions)
        .help(scope == .priority ? "Priority  ⌘1" : "All  ⌘2")
    }
}

private struct DraftRow: View {
    let m: Model
    let draft: MailDraft
    let compact: Bool
    var body: some View {
        let active = m.newMessage?.id == draft.id
        let title = draft.to.trimmed.isEmpty ? "New Message" : draft.to
        Button {
            m.composing = draft
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil").font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(Color.accentColor.gradient, in: .circle)
                    .padding(compact ? 5 : 0)
                    .overlay { if active && compact { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                if !compact {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: title).font(.system(size: 14, weight: .semibold))
                        if !draft.text.isEmpty { Text(verbatim: "Draft · " + draft.text).foregroundStyle(.secondary) }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
            }.padding(.horizontal, compact ? 0 : 15).frame(minHeight: compact ? 57 : 76).contentShape(.rect)
        }.buttonStyle(Hover(active: !compact && active))
            .help("Draft · " + title).accessibilityLabel("Draft · " + title)
            .contextMenu {
                Button("New Message") { m.compose() }
                Button("Manage Drafts…") { m.showMailboxPage(.workspace) }
            }
    }
}
