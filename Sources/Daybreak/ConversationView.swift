import AppKit
import DaybreakCore
import SwiftUI

extension Color {
    static let letterBlue = Color(nsColor: .systemBlue)
    static let discussionInk = Color(nsColor: .systemOrange)
}

struct ConversationView: View {
    @Bindable var m: Model
    let item: Item
    @State private var channel: Audience = .team
    @State private var restoring: Audience?
    @State private var reviewing: MailDraft?
    @State private var showingTeam = false
    @State private var document = false
    @State private var expanded = false
    @State private var issue: String?
    @State private var history: ReaderHistory?
    @State private var showingEarlier = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var writing: Audience?

    var body: some View {
        let conversation = Conversation(item: item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team)
        timeline(conversation)
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { event in
                guard let mode = restoring, let editor = event.object as? NSTextView else { return }
                restoreCaret(in: editor, for: mode)
            }
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    Button(
                        item.bucket == .closed ? "Reopen" : "Archive",
                        systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "archivebox"
                    ) {
                        m.move(item, to: item.bucket == .closed ? .needs : .closed)
                    }.help(item.bucket == .closed ? "Reopen" : "Archive for me  E")
                    Menu {
                        Button(item.saved ? "Remove Bookmark" : "Bookmark") { m.edit(item.id) { $0.saved.toggle() } }
                        Button(item.document == nil ? "New Workspace Document…" : "Edit Workspace Document…") {
                            document = true
                        }
                        if !item.sample {
                            Button(
                                m.db.replyDraft(for: item) == nil ? "Open Full Email Editor…" : "Continue Saved Email…"
                            ) {
                                m.compose(reply: item)
                            }
                            if case .gmail(let thread, _, _, _) = item.destination {
                                Menu("Gmail Read Status") {
                                    Button("Mark Read in Gmail") { m.markMail(item, thread: thread, read: true) }
                                    Button("Mark Unread in Gmail") { m.markMail(item, thread: thread, read: false) }
                                }
                            }
                            if let link = item.link { Link("Open in Gmail", destination: link) }
                        }
                        Divider()
                        Menu("Move") { MoveOptions(m: m, item: item) }
                    } label: {
                        Label("More actions", systemImage: "ellipsis")
                    }.menuIndicator(.hidden).help("More actions")
                        .accessibilityLabel("More actions")

                }
            }
            .sheet(item: $reviewing) { draft in
                AudienceReview(draft: draft, sample: item.sample, sending: m.posting != nil || m.checking != nil) {
                    try confirm(draft)
                    reviewing = nil
                    channel = .team
                    writing = nil
                    issue = nil
                }
            }
            .sheet(isPresented: $document) { DocumentEditor(m: m, item: item) }
            .onAppear { expanded = m.route.page == .followUps }
    }

    private func timeline(_ c: Conversation) -> some View {
        let posts = c.posts
        let searching = m.route.page == .search || !m.route.query.isEmpty
        let window =
            history
            ?? ReaderHistory(
                posts: posts, unread: m.boundary(for: item),
                showAll: searching || m.route.page == .followUps || item.hasConversationDraft)
        let earlier = window.earlier(in: posts)
        let start = showingEarlier ? 0 : earlier
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("beginning")
                    if !item.requests.isEmpty {
                        DisclosureGroup(isExpanded: $expanded) {
                            ThreadRequests(m: m, item: item, requests: item.requests)
                        } label: {
                            Label(summary, systemImage: "checklist").font(.callout.weight(.medium))
                        }.padding(.horizontal, 12).padding(.vertical, 8).background(
                            Color.shell, in: .rect(cornerRadius: 9))
                    }
                    ForEach(posts.enumerated().dropFirst(start), id: \.element.id) { i, post in
                        let newDay = i == start || !Calendar.current.isDate(posts[i - 1].date, inSameDayAs: post.date)
                        if newDay {
                            HStack(spacing: 12) {
                                line
                                Text(day(post.date)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .fixedSize()
                                line
                            }.padding(.top, i == start ? 6 : 24)
                        } else if !c.internalPost(post) && !c.internalPost(posts[i - 1]) {
                            line.padding(.leading, 44).padding(.top, 20)
                        }
                        if m.boundary(for: item) == post.id { UnreadDivider() }
                        if c.internalPost(post) {
                            let person = c.contact(post)
                            let first =
                                i == start || m.boundary(for: item) == post.id || !c.groups(posts[i - 1], with: post)
                            let last =
                                i + 1 == posts.count || m.boundary(for: item) == posts[i + 1].id
                                || !c.groups(post, with: posts[i + 1])
                            ChatBubble(
                                post: post, name: person?.name ?? post.author, agent: person?.kind == .agent,
                                first: first, last: last
                            )
                            .padding(.top, first ? 16 : 3)
                            if let mail = post.mail, !mail.attachments.isEmpty {
                                MailAttachments(m: m, mail: mail, post: post.id).padding(.leading, 40)
                            }
                        } else {
                            EmailMessage(
                                m: m, item: item, post: post,
                                canReply: c.customer(for: .customer(postID: post.id)) != nil,
                                changedAudience: c.audienceChanged(at: i),
                                forward: searching ? nil : c.repeatedForward(at: i, startingAt: start)
                            ) {
                                switchTo(.customer(postID: post.id))
                            }.padding(.top, newDay ? 14 : 19)
                        }
                    }
                    if m.db.replyDraft(for: item) != nil {
                        Button("Continue saved email…") { m.compose(reply: item) }.padding(.top, 16)
                    }
                    Color.clear.frame(height: 25).id("end")
                }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.top, 8).padding(.bottom, 4).frame(
                    maxWidth: .infinity)
            }.modifier(
                ReadingPosition(
                    reader: reader, posts: posts, firstUnread: m.boundary(for: item),
                    startAtEnd: false)
            )
            .onAppear { history = window }
            .safeAreaInset(edge: .top, spacing: 0) {
                if posts.count >= ReaderHistory.threshold {
                    ReaderBar(conversation: c, earlier: earlier, showingEarlier: $showingEarlier)
                }
            }
            .onChange(of: showingEarlier) { _, _ in
                reader.scrollTo("beginning", anchor: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                footer(c)
            }.background(Color.paper)
            .onChange(of: m.focusCompose) { _, _ in
                reader.scrollTo("end", anchor: .bottom)
                switchTo(.team)
            }
            .onChange(of: posts.map(\.id)) { previous, current in
                guard current != previous, item.hasConversationDraft || reviewing != nil else { return }
                reviewing = nil
                issue = "The conversation changed. Check the latest messages before sending."
            }
        }
    }
    private var line: some View { Rectangle().fill(.separator).frame(height: 0.5) }

    private var summary: String {
        let requests = item.requests
        let ready = requests.filter { $0.status == .review }.count
        let waiting = requests.filter { $0.status == .waiting }.count
        return [
            ready > 0 ? "\(ready) ready for review" : nil, waiting > 0 ? "\(waiting) waiting" : nil,
            ready + waiting == 0 ? "View outcomes" : nil,
        ].compactMap { $0 }.joined(separator: "  ·  ")
    }
    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func switchTo(_ next: Audience) {
        issue = nil
        showingTeam = false
        restoring = item.text(for: next).isEmpty ? nil : next
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { channel = next }
        writing = next
    }

    // AppKit selects all on programmatic focus. Collapse only that first selection,
    // before a keystroke can overwrite a restored draft. Keep manual selections intact.
    private func restoreCaret(in editor: NSTextView, for mode: Audience) {
        let saved = item.text(for: mode)
        guard channel == mode, editor.isEditable, editor.window == NSApp.keyWindow,
            !saved.isEmpty, editor.string == saved,
            editor.selectedRange() == NSRange(location: 0, length: saved.utf16.count)
        else { return }
        restoring = nil
        editor.setSelectedRange(NSRange(location: saved.utf16.count, length: 0))
    }

    private func footer(_ c: Conversation) -> some View {
        let mode = channel
        let team = mode == .team
        let compact = team && c.teamRecipients.isEmpty
        let value = Binding<String>(
            get: { m.lookup(item.id)?.text(for: mode) ?? "" },
            set: { newValue in m.edit(item.id) { $0.write(newValue, for: mode) } }
        )
        let pending = m.db.drafts.contains {
            $0.intent?.root == item.id && $0.intent?.audience == mode && $0.attempted != nil
        }
        return VStack(alignment: .leading, spacing: 10) {
            if let owner = c.replyOwner {
                Label("\(owner) will reply to the customer", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !team { emailHeader(c, mode: mode) }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.discussionInk) }
            if pending {
                HStack {
                    Text("Delivery pending").foregroundStyle(Color.dim)
                    Spacer()
                    Button("View delivery") { m.navigate(Route(page: .workspace)) }
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    if compact { teamSelector(c, choosing: !value.wrappedValue.trimmed.isEmpty) }
                    TextField(
                        team ? "Message the team…" : "Write an email from \(c.account)…",
                        text: value, axis: .vertical
                    )
                    .id(mode.key).focused($writing, equals: mode).textFieldStyle(.plain)
                    .font(.system(size: 15)).lineLimit((team ? 1 : 2)...6).lineSpacing(3)
                    .padding(.horizontal, 5).padding(.top, team && !compact ? 4 : 0)
                    .task(id: mode.key) {
                        // Some field editors become first responder with a pre-existing selection.
                        guard restoring == mode else { return }
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        guard restoring == mode else { return }
                        if writing == mode, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                            restoreCaret(in: editor, for: mode)
                        }
                        restoring = nil
                    }
                }
                if !compact {
                    HStack(spacing: 10) {
                        if team {
                            teamSelector(c)
                            if c.replyOwner == nil && !c.teamRecipients.isEmpty && !c.customers.isEmpty
                                && value.wrappedValue.isEmpty
                            {
                                Button("I’ll reply") {
                                    value.wrappedValue = Conversation.ownershipNote
                                    writing = .team
                                }.buttonStyle(.link).help("Draft a team message saying you’ll reply")
                            }
                        } else {
                            copySummary(c, mode: mode)
                        }
                        Spacer(minLength: 0)
                        submitButton(c, mode: mode, empty: value.wrappedValue.trimmed.isEmpty)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: 750, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .overlay {
            if !team {
                RoundedRectangle(cornerRadius: 24).strokeBorder(Color.letterBlue.opacity(0.65), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
        .popover(isPresented: $showingTeam) {
            TeamPicker(m: m, c: c, audience: mode) { showingTeam = false }
        }
        .composerMargins()
    }

    private func teamSelector(_ c: Conversation, choosing: Bool = false) -> some View {
        let names = c.teamRecipients.map { email in c.members.first(where: { $0.email == email })?.name ?? email }
        return Button {
            showingTeam = true
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.caption)
                    Text(choosing ? "Select team" : "Team only")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.font(.callout.weight(.medium)).padding(.horizontal, 10).frame(height: 26)
                    .background(.quaternary, in: .capsule)
                if !names.isEmpty {
                    Text(names.joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(1)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help("Choose the team for this conversation")
            .keyboardShortcut(names.isEmpty && writing == .team ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }

    private func emailHeader(_ c: Conversation, mode: Audience) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "envelope")
                Text("To " + (c.customer(for: mode) ?? "Recipient unavailable"))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button {
                    switchTo(.team)
                } label: {
                    HStack(spacing: 6) {
                        Text("Back to team")
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }.padding(.horizontal, 10).frame(height: 26).background(Color.letterBlue.opacity(0.1), in: .capsule)
                }.buttonStyle(.plain).help("Keep this email draft and return to team chat")
            }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.letterBlue)
            if case .customer(let id) = mode, let target = item.posts.first(where: { $0.id == id }),
                let latest = item.posts.last(where: { c.customer(for: .customer(postID: $0.id)) != nil }),
                id != latest.id
            {
                Text("Replying to an earlier email · " + target.readableText)
                    .font(.callout).foregroundStyle(Color.dim).lineLimit(1)
            }
        }.padding(.leading, 5)
    }

    @ViewBuilder
    private func copySummary(_ c: Conversation, mode: Audience) -> some View {
        if let copies = c.copies(for: mode) {
            Button {
                showingTeam = true
            } label: {
                HStack(spacing: 11) {
                    if copies.cc.isEmpty && copies.bcc.isEmpty { Text("No team copies") }
                    if !copies.cc.isEmpty { copyLabel("Cc", addresses: copies.cc) }
                    if !copies.bcc.isEmpty { copyLabel("Bcc", addresses: copies.bcc) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                }.font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(1)
                    .padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Review the team copied on this email")
        } else {
            Button("Check recipients") { showingTeam = true }.buttonStyle(.plain).foregroundStyle(Color.discussionInk)
        }
    }

    private func copyLabel(_ label: String, addresses: [String]) -> some View {
        HStack(spacing: 5) {
            Text(label).fontWeight(.semibold).foregroundStyle(Color.ink).fixedSize()
            Text(addresses.joined(separator: ", ")).truncationMode(.middle)
        }
    }

    private func submitButton(_ c: Conversation, mode: Audience, empty: Bool) -> some View {
        let team = mode == .team
        let label = team ? (item.sample ? "Post" : "Review post") : "Review email"
        let disabled = empty
        return Button {
            guard let current = m.item, current.id == item.id, mode == channel else { return }
            do {
                // A keyboard shortcut can outlive its original SwiftUI snapshot.
                let live = m.db.conversation(for: current)
                if team && live.teamRecipients.isEmpty {
                    showingTeam = true
                    return
                }
                let draft = try live.draft(for: mode)
                if current.sample && team { try confirm(draft) } else { reviewing = draft }
                issue = nil
            } catch { issue = error.localizedDescription }
        } label: {
            if team && item.sample {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30)).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, disabled ? Color.secondary : .blue)
                    .frame(width: 32, height: 32)
            } else {
                Text(label).font(.body.weight(.medium)).fixedSize()
                    .foregroundStyle(.white).padding(.horizontal, 15).frame(height: 31)
                    .background(disabled ? Color.secondary : Color.letterBlue, in: .capsule)
            }
        }.buttonStyle(.plain).help(label + "  ⌘↵").accessibilityLabel(label)
            .keyboardShortcut(writing == mode ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(disabled)
    }

    private func confirm(_ draft: MailDraft) throws {
        if item.sample {
            guard let index = m.db.items.firstIndex(where: { $0.id == item.id }) else {
                throw Problem("Sample no longer available.")
            }
            try m.db.items[index].simulate(draft)
            m.save()
        } else {
            try m.post(draft, reviewed: draft)
        }
    }
}

extension View {
    /// Keep scrolling text readable as it passes beneath the pinned composer.
    func composerMargins() -> some View {
        self
            .padding(.horizontal, 30).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .background {
                Color.paper.overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.paper.opacity(0), Color.paper], startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 40).offset(y: -40).allowsHitTesting(false)
                }
            }
    }
}
