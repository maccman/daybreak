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

struct ConversationRow: View {
    @Environment(\.pixelLength) private var pixelLength
    let m: Model
    let item: Item
    let last: Post?
    let layout: ConversationLayout
    let showPreviews: Bool
    let input: SummaryInput?
    @State private var hovering = false
    @State private var job: SummaryQueue.Job?

    private var compact: Bool { layout == .compact }
    private var avatarSize: CGFloat { compact ? 27 : 35 }
    private var summary: String? {
        guard let input, let job, job.input == input, case .ready(let summary) = job.state else { return nil }
        return summary
    }

    private var date: Date { last?.date ?? item.date }
    private var excerpt: String {
        guard item.usesTimeline, let last else { return item.preview }
        let body = last.readableText.singleLine
        if last.mine { return "You: " + body }
        return last.author == item.sender ? body : last.author + ": " + body
    }

    var body: some View {
        Button {
            m.open(item.id)
        } label: {
            HStack(spacing: 11) {
                Circle().fill(item.unread ? Color.blue : Color.clear)
                    .frame(width: 6.5, height: 6.5).accessibilityHidden(!item.unread).accessibilityLabel("Unread")
                avatar.help(details)
                content.padding(.leading, 3)
            }
            .lineLimit(1).padding(.horizontal, 12).frame(minHeight: compact ? 48 : 71)
            .contentShape(Rectangle())
            .accessibilityHint(details)
        }
        .buttonStyle(Hover(active: item.id == m.selection))
        .contextMenu {
            Button("Open") { m.open(item.id) }
            Button(readLabel) { m.toggleRead(item) }
            Button(item.saved ? "Remove Bookmark" : "Save to Workspace") { m.edit(item.id) { $0.saved.toggle() } }
            Divider()
            MoveOptions(m: m, item: item)
        }
        .overlay(alignment: .topTrailing) {
            if hovering {
                actions.padding(.top, compact ? 9 : 8).padding(.trailing, 6)
            }
        }
        .onHover { hovering = $0 }
        .background(alignment: .bottom) {
            Rectangle().fill(.separator).frame(height: pixelLength)
                .padding(.leading, compact ? 71 : 79).padding(.trailing, 11)
        }
        .task(id: input) {
            guard let input else {
                job = nil
                return
            }
            // Avoid queuing messages that only flash past during a fast scroll.
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { job = m.summaries.request(input) }
        }
    }

    @ViewBuilder private var avatar: some View {
        if item.source.agent {
            Mark(source: item.source, size: avatarSize * 0.6)
                .frame(width: avatarSize, height: avatarSize).background(Color.secondary.opacity(0.09), in: .circle)
        } else {
            ContactAvatar(
                name: item.sender, email: item.avatarEmail, brandDomain: item.brandDomain(for: item.posts.last),
                size: avatarSize
            )
            .overlay(alignment: .bottomTrailing) {
                if item.source != .gmail {
                    Mark(source: item.source, size: compact ? 10 : 12).padding(2)
                        .background(Color.paper, in: .circle).offset(x: 3, y: 3)
                }
            }
        }
    }

    private var details: String {
        var lines = [item.source.rawValue, "Priority \(item.priority) of 4"]
        if m.db.mailboxes.count > 1, let account = item.mailAccount { lines.append(account) }
        if let decision = item.decision {
            if decision.categorical == true {
                lines.append(decision.category.rawValue)
            } else {
                let confidence = decision.categoryConfidence.formatted(.percent.precision(.fractionLength(0)))
                lines.append("\(decision.category.rawValue) · \(confidence) confidence")
            }
        }
        if !item.reason.isEmpty { lines.append(item.reason) }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder private var content: some View {
        if compact {
            HStack(spacing: 12) {
                sender
                    .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in min(194, width * 0.21) }
                preview(subject).frame(maxWidth: .infinity, alignment: .leading)
                stamp
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if layout == .sender { sender } else { subject }
                    Spacer(minLength: 0)
                    stamp
                }
                if layout == .sender { preview(subject) } else { preview(sender) }
            }
        }
    }

    private var sender: Text {
        let name = Text(verbatim: item.sender).fontWeight(item.unread && layout != .subject ? .semibold : .medium)
        let context: String
        if item.isNotification && item.posts.count > 1 {
            context = "\(item.posts.count)"
        } else if !item.sample, let account = item.mailAccount, m.db.mailboxes.count > 1,
            m.route.filters.mailAccount == nil
        {
            context = "· " + account
        } else {
            context = item.usesTimeline ? "" : item.context
        }
        guard !context.isEmpty else { return name }
        return Text("\(name)  \(Text(verbatim: context).font(.callout).foregroundStyle(.secondary))")
    }

    private var subject: Text {
        Text(verbatim: item.title).fontWeight(item.unread ? (layout == .subject ? .semibold : .medium) : .regular)
    }

    @ViewBuilder private func preview(_ heading: Text) -> some View {
        if showPreviews {
            let generated = summary
            let text = generated ?? excerpt
            let snippet = Text(verbatim: text.isEmpty ? "" : "  ·  " + text)
                .italic(generated != nil).foregroundStyle(.secondary)
            if generated != nil {
                Text("\(heading)\(snippet)")
                    .accessibilityLabel(Text("\(heading). On-device summary. \(text)"))
                    .help("On-device summary. Original preview: " + excerpt)
            } else {
                Text("\(heading)\(snippet)")
            }
        } else {
            heading
        }
    }

    private var stamp: some View {
        HStack(spacing: 8) {
            if item.hasConversationDraft || !item.draft.isEmpty {
                Image(systemName: "pencil").help("Draft").accessibilityLabel("Draft")
            }
            if item.saved {
                Image(systemName: "bookmark.fill").foregroundStyle(.orange).accessibilityLabel("Saved")
            }
            Text(age).monospacedDigit().foregroundStyle(.secondary)
                .opacity(hovering ? 0 : 1).frame(minWidth: 88, alignment: .trailing)
        }.font(.callout).fixedSize()
    }

    private var readLabel: String { item.unread ? "Mark as Read" : "Mark as Unread" }

    private var actions: some View {
        HStack(spacing: 0) {
            action(readLabel, icon: item.unread ? "envelope.open" : "envelope") { m.toggleRead(item) }
            if item.inInbox || m.route.page.isMailSection {
                action("Later · Tomorrow at 9 AM", icon: "clock") { m.move(item, to: .later, until: m.tomorrow()) }
                action("Archive", icon: "archivebox") { m.move(item, to: .closed) }
            } else {
                action(
                    item.saved ? "Remove Bookmark" : "Save to Workspace",
                    icon: item.saved ? "bookmark.fill" : "bookmark"
                ) {
                    m.edit(item.id) { $0.saved.toggle() }
                }
                action("Move to Inbox", icon: "tray") { m.move(item, to: item.bucket == .hidden ? .seeing : .needs) }
            }
        }.padding(2).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 12.5, weight: .medium))
                .frame(width: 29, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var age: String {
        let now = m.clock
        if let date = item.wake { return date.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if now.timeIntervalSince(date) < 604800 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
