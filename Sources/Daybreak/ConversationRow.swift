import DaybreakCore
import SwiftUI

enum ConversationLayout: String, CaseIterable {
    case sender = "Sender first"
    case subject = "Subject first"
    case compact = "Compact"

    static let preference = "conversationLayout"
    static let previews = "showConversationPreviews"
}

struct ConversationLayoutMenu: View {
    @AppStorage(ConversationLayout.preference) private var layout: ConversationLayout = .sender
    @AppStorage(ConversationLayout.previews) private var showPreviews = true

    var body: some View {
        Picker("Layout", selection: $layout) {
            ForEach(ConversationLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.menu)
        Toggle("Show Previews", isOn: $showPreviews)
    }
}

struct ConversationAvatar: View {
    let item: Item
    let size: CGFloat
    @ViewBuilder var body: some View {
        if item.source.agent {
            Mark(source: item.source, size: size * 0.6)
                .frame(width: size, height: size).background(Color.secondary.opacity(0.09), in: .circle)
        } else {
            // A private note at the end of a customer conversation does not change its identity.
            let sender = item.posts.last { !$0.mine && $0.author == item.sender && $0.mail != nil }
            ContactAvatar(
                name: item.sender, email: sender?.mail?.from ?? item.avatarEmail,
                brandDomain: item.brandDomain(for: sender ?? item.posts.last),
                size: size
            )
            .overlay(alignment: .bottomTrailing) {
                if item.source != .gmail {
                    Mark(source: item.source, size: size < 32 ? 10 : 12).padding(2)
                        .background(Color.paper, in: .circle).offset(x: 3, y: 3)
                }
            }
        }
    }

}

struct PriorityButton: View {
    let m: Model
    let item: Item

    var body: some View {
        if let action = m.priorityAction(item) {
            Button(action.rawValue, systemImage: action.symbol) {
                m.correctPriority(item, to: action == .priority)
            }
            .help(action.rawValue + "  ⇧P")
        }
    }
}

struct ConversationRow: View {
    let avatarsOnly: Bool
    let m: Model
    let item: Item
    let last: Post?
    let layout: ConversationLayout
    var previewOnly = false
    let showPreviews: Bool
    var hit: MessageMatch?
    @State private var hovering = false

    private var compact: Bool { layout == .compact }
    private var avatarSize: CGFloat { compact && !avatarsOnly ? 32 : 44 }

    private var date: Date { match?.date ?? last?.date ?? item.date }
    private var excerpt: String {
        guard item.usesTimeline, let last else { return item.preview }
        let body = last.readableText.singleLine
        let conversation = Conversation(item: item, linked: [], team: m.db.team)
        if conversation.internalPost(last), !conversation.internalOnly {
            return "Team · " + (last.mine ? "You" : last.author) + ": " + body
        }
        if last.mine { return "You: " + body }
        return last.author == item.sender ? body : last.author + ": " + body
    }

    var subtitle: String {
        if let hit { return showPreviews ? hit.excerpt : "" }
        if let phrase = m.searchPhrase {
            // The index also covers metadata, drafts and terms spread across posts.
            // Don't present an unrelated message (or a private draft) as the hit.
            if let address = match?.mail?.from { return address }
            if layout == .subject { return sender }
            if let title = phrase.excerpt(in: item.title) { return title }
            if let subject = item.posts.lazy.compactMap(\.subject).compactMap({ phrase.excerpt(in: $0) }).first {
                return subject
            }
            return item.title
        }
        let preview = showPreviews && !previewOnly ? excerpt : ""
        if preview.isEmpty { return layout == .subject ? sender : item.title }
        return layout == .subject ? sender + " · " + preview : preview
    }

    private var hasSuggestion: Bool {
        if item.draftedBy != nil { return true }
        guard item.replyProposal != nil, m.db.replyDraft(for: item) == nil else { return false }
        return Conversation(item: item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team).suggestion
            != nil
    }

    private var selected: Bool {
        guard m.firstMessage == nil && m.newMessage == nil,
            (m.gmailSearch?.openingID ?? m.route.thread ?? m.selection) == item.id
        else { return false }
        guard let hit else { return true }
        return hit.id == (m.route.thread == item.id ? m.readerSearch?.current.id : m.matches(in: item).first?.id)
    }

    private var match: Post? { m.route.page == .search && hit == nil ? item.matchingSender(m.route.query) : nil }
    private var sender: String { hit?.author ?? match?.author ?? item.sender }
    @ViewBuilder private var avatar: some View {
        if previewOnly {
            // No contact photo or brand lookup for undownloaded Gmail results.
            ContactAvatar(name: sender, size: avatarSize)
        } else if let hit {
            ContactAvatar(
                name: hit.author, email: m.related[item.id] == nil ? hit.post.mail?.from : nil, agent: hit.agent,
                size: avatarSize)
        } else if let match {
            ContactAvatar(name: sender, email: match.mail?.from, size: avatarSize)
        } else {
            ConversationAvatar(item: item, size: avatarSize)
        }
    }

    var body: some View {
        Button {
            m.open(item.id, match: hit?.id)
        } label: {
            if avatarsOnly {
                avatar.padding(5)
                    .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
                    .overlay(alignment: .topTrailing) {
                        if item.unread { Circle().fill(.blue).frame(width: 10, height: 10) }
                    }
                    .frame(width: 64, height: 57).contentShape(.rect)
                    .help(sender + " · " + item.title)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([sender, hit?.context, item.title].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityValue(item.unread ? "Unread" : "")
            } else {
                HStack(spacing: 0) {
                    Circle().fill(item.unread ? Color.blue : Color.clear)
                        .frame(width: 7, height: 7).accessibilityHidden(!item.unread).accessibilityLabel("Unread")
                        .frame(width: 15)
                    avatar.help(details)
                    if let hit {
                        matchContent(hit).padding(.leading, 10)
                    } else {
                        content.padding(.leading, 10)
                    }
                }.padding(.trailing, 10).frame(minHeight: compact ? 55 : 76)
                    .contentShape(.rect).accessibilityHint(details)
            }
        }
        .buttonStyle(Hover(active: selected && !avatarsOnly))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Open") { m.open(item.id, match: hit?.id) }
            if !previewOnly {
                PriorityButton(m: m, item: item)
                if item.inInbox { Button(item.pinned == true ? "Unpin" : "Pin to Priority") { m.togglePin(item) } }
                FollowUpMenu(m: m, item: item)
                Button(readLabel) { m.toggleRead(item) }
                Button(item.saved ? "Remove Bookmark" : "Save to Workspace") { m.edit(item.id) { $0.saved.toggle() } }
                Divider()
                MoveOptions(m: m, item: item)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovering && !avatarsOnly && !previewOnly && hit == nil {
                actions.padding(.top, compact ? 9 : 8).padding(.trailing, 6)
            }
        }
        .onHover { hovering = $0 }
    }

    private var details: String {
        if previewOnly { return "Open from Gmail and keep in local search" }
        var lines = [item.source.rawValue, "Attention \(item.priority) of 4"]
        if m.db.mailboxes.count > 1, let account = item.mailAccount { lines.append(account) }
        if let decision = item.decision {
            if decision.categorical == true {
                lines.append(decision.category.rawValue)
            } else {
                let confidence = decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))
                lines.append("\(decision.category.rawValue) · \(confidence) confidence")
            }
        }
        if let tags = item.tags { lines.append(tags.joined(separator: ", ")) }
        if !item.reason.isEmpty { lines.append(item.reason) }
        if let reason = m.inboxFocus.assess(item, at: m.clock).reason { lines.append(reason) }
        return lines.joined(separator: "\n")
    }

    private func matchContent(_ hit: MessageMatch) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: hit.author).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if hit.audience == .team || hit.audience == .privateNote {
                    Image(systemName: "lock.fill").font(.caption2).accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                Text(age).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Text(hit.audience == .message ? item.source.rawValue : hit.context)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            if showPreviews {
                Text(subtitle, highlighting: m.searchPhrase)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 7)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(layout == .subject ? item.title : sender, highlighting: m.searchPhrase)
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                if item.pinned == true { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                if let tags = item.tags, !tags.isEmpty {
                    Image(systemName: "tag").accessibilityLabel(tags.joined(separator: ", "))
                }
                if hasSuggestion {
                    Image(systemName: "sparkles").accessibilityLabel("Suggested reply")
                } else if item.hasConversationDraft || !item.draft.isEmpty {
                    Image(systemName: "pencil").accessibilityLabel("Draft")
                }
                if item.saved {
                    Image(systemName: "bookmark.fill").foregroundStyle(.orange).accessibilityLabel("Saved")
                }
                Spacer(minLength: 0)
                if previewOnly { Image(systemName: "cloud").accessibilityLabel("Gmail") }
                Text(age).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize().opacity(
                    hovering && !previewOnly ? 0 : 1)
            }.font(.caption).lineLimit(1)
            if !item.sample, let account = item.mailAccount, m.db.mailboxes.count > 1,
                m.route.filters.mailAccount == nil
            {
                Text(verbatim: account).lineLimit(1).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
            }
            Text(subtitle, highlighting: m.searchPhrase)
                .font(.system(size: compact ? 12 : 13)).foregroundStyle(.secondary)
                .lineLimit(compact || !showPreviews ? 1 : 2)
                .multilineTextAlignment(.leading)
                .help(item.title)
        }
    }

    private var readLabel: String { item.unread ? "Mark as Read" : "Mark as Unread" }

    private var actions: some View {
        HStack(spacing: 0) {
            if let choice = m.priorityAction(item) {
                action(choice.rawValue, key: "⇧P", icon: choice.symbol) {
                    m.correctPriority(item, to: choice == .priority)
                }
            }
            action(readLabel, key: "U", icon: item.unread ? "envelope.open" : "envelope") { m.toggleRead(item) }
            if item.inInbox || m.route.page.isMailSection || item.bucket == .later {
                SnoozeMenu(m: m, item: item)
                    .menuStyle(.borderlessButton).labelStyle(.iconOnly)
                    .font(.system(size: 12.5, weight: .medium)).frame(width: 29, height: 26)
            }
            if item.inInbox || m.route.page.isMailSection {
                action("Archive", key: "E", icon: "archivebox") { m.move(item, to: .closed) }
            } else {
                action(
                    item.saved ? "Remove Bookmark" : "Save to Workspace", key: "S",
                    icon: item.saved ? "bookmark.fill" : "bookmark"
                ) {
                    m.edit(item.id) { $0.saved.toggle() }
                }
                action("Move to Inbox", key: "I", icon: "tray") {
                    m.move(item, to: item.bucket.isFiltered ? .seeing : .needs)
                }
            }
        }.padding(2).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func action(_ title: String, key: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 12.5, weight: .medium))
                .frame(width: 29, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title + "  " + key).accessibilityLabel(title)
    }

    private var age: String {
        if hit == nil, let date = item.wake {
            return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
        if m.route.page == .search {
            if previewOnly && date.timeIntervalSince1970 == 0 { return "" }
            if !Calendar.current.isDate(date, equalTo: m.clock, toGranularity: .year) {
                return date.formatted(.dateTime.month(.abbreviated).day().year())
            }
        }
        return Self.timestamp(date, now: m.clock)
    }

    static func timestamp(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if now.timeIntervalSince(date) < 604800 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Keep one conversation in the paginated list and in J/K navigation. Within
/// that group every matching message has its own button and scroll identity.
struct SearchResultGroup: View {
    struct Target: Hashable {
        let thread: String
        let match: MessageMatch.ID
    }

    let m: Model
    let item: Item
    let compact: Bool
    let layout: ConversationLayout
    let showPreviews: Bool

    var body: some View {
        let hits = m.matches(in: item)
        if hits.isEmpty {
            ConversationRow(
                avatarsOnly: compact, m: m, item: item, last: m.conversations.latest(in: item), layout: layout,
                showPreviews: showPreviews)
        } else {
            if !compact {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item.title, highlighting: m.searchPhrase).lineLimit(1).help(item.title)
                        if m.related[item.id] != nil {
                            Text("· Related").fixedSize().help("Similar meaning on this Mac")
                        } else {
                            Text(hits.count == 1 ? "· 1 match" : "· \(hits.count) matches").fixedSize()
                        }
                    }.font(.callout.weight(.semibold))
                    if !item.sample, let account = item.mailAccount, m.db.mailboxes.count > 1,
                        m.route.filters.mailAccount == nil
                    {
                        Text(verbatim: account).lineLimit(1).font(.caption).truncationMode(.middle)
                    }
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            }
            ForEach(hits) { hit in
                ConversationRow(
                    avatarsOnly: compact, m: m, item: item, last: hit.post, layout: layout,
                    showPreviews: showPreviews, hit: hit
                ).id(Target(thread: item.id, match: hit.id))
            }
        }
    }
}
