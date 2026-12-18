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
    @State private var selection = ComposerSelection()
    @State private var caret = DraftSelection()
    @State private var cleanup = ComposerCleanup()
    @State private var restoring: Audience?
    @State private var insertionOffset: Int?
    @State private var document = false
    @State private var reviewingAgent = false
    @State private var expanded = false
    @State private var issue: String?
    @State private var history: ReaderHistory?
    @State private var showingEarlier = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var writing: Audience?

    private var conversation: Conversation {
        Conversation(item: item, linked: m.conversations.discussions[item.id] ?? [], team: m.db.team)
    }

    var body: some View {
        let conversation = self.conversation
        timeline(conversation)
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { event in
                guard let mode = restoring, let editor = event.object as? NSTextView else { return }
                restoreCaret(in: editor, for: mode)
            }
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    PriorityButton(m: m, item: item)
                    SnoozeMenu(m: m, item: item)
                    Button(
                        item.bucket == .closed ? "Reopen" : "Archive",
                        systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "archivebox"
                    ) {
                        m.move(item, to: item.bucket == .closed ? .needs : .closed)
                    }.help(item.bucket == .closed ? "Reopen  E" : "Archive in Daybreak  E")
                    Menu {
                        Button(item.unread ? "Mark as Read" : "Mark as Unread") { m.toggleRead(item) }
                        if let reason = m.inboxFocus.assess(item, at: m.clock).reason {
                            Text(reason)
                        }
                        if item.inInbox {
                            Button(item.pinned == true ? "Unpin" : "Pin to Priority") { m.togglePin(item) }
                        }
                        if m.jobs[item.id] != nil {
                            Button("Stop drafting") { m.jobs[item.id]?.cancel() }
                        } else if conversation.replyContext != nil, m.db.replyDraft(for: item) == nil,
                            conversation.suggestion == nil
                        {
                            Button("Suggest Reply with \(m.db.preferences.agent.rawValue)…") { reviewingAgent = true }
                        }
                        Button(item.document == nil ? "New Workspace Document…" : "Edit Workspace Document…") {
                            document = true
                        }
                        if !item.sample {
                            if conversation.forwardableEmail != nil {
                                Button("Forward Latest Email as Text…") { m.forwardEmail(item) }
                            }
                            let saved = m.db.replyDraft(for: item)
                            if saved == nil || saved?.id != m.posting {
                                Button(saved == nil ? "Open Full Email Editor…" : "Continue Saved Email…") {
                                    m.compose(reply: item)
                                }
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
            .confirmationDialog(
                "Suggest a reply with \(m.db.preferences.agent.rawValue)?", isPresented: $reviewingAgent,
                titleVisibility: .visible
            ) {
                Button("Suggest Reply") { m.suggestReply(in: conversation) }
            } message: {
                Text(
                    "The agent receives the subject, messages visible to this customer and your writing preferences. If style matching is on, it also receives up to three recent replies to this person from this account. Team discussions and private notes stay out. You review the reply before sending."
                )
            }
            .sheet(isPresented: $document) { DocumentEditor(m: m, item: item) }
            .onAppear {
                if let mode = selection.current(in: conversation), !item.text(for: mode).isEmpty {
                    selection.select(mode)
                }
            }
    }

    private func timeline(_ c: Conversation) -> some View {
        let posts = c.posts
        let searching = m.route.page == .search || !m.route.query.isEmpty
        let window =
            history
            ?? ReaderHistory(
                posts: posts, unread: m.unreadRange(for: item)?.first,
                showAll: searching || item.hasConversationDraft)
        let outgoing = m.outgoing(in: item)
        let entries = c.readerEntries(outgoing: outgoing?.post)
        let earlier = searching ? 0 : window.earlier(in: entries)
        let start = showingEarlier ? 0 : earlier
        return VStack(spacing: 0) {
            ReaderBar(m: m, conversation: c, earlier: earlier, showingEarlier: $showingEarlier)
            messages(
                c, entries: entries, outgoing: outgoing, start: start,
                messageStart: start == 0 ? 0 : window.earlier(in: posts), searching: searching)
        }
        .onAppear { history = window }
    }

    private func messages(
        _ c: Conversation, entries: [ReaderEntry], outgoing: OutgoingMessage?, start: Int, messageStart: Int,
        searching: Bool
    ) -> some View {
        let search = m.readerSearch
        let current = search?.current.id
        let sender = m.searchPhrase.flatMap { item.matchingSender($0.text) }
        let unread = m.unreadRange(for: item)
        let status = outgoing.map { OutgoingStatus(m: m, outgoing: $0) }
        let directNotes = c.directWorkNoteIDs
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
                    ForEach(entries.enumerated().dropFirst(start), id: \.element.id) { i, entry in
                        let post = entry.post
                        let preview = entry.kind == .outgoing
                        let previous = i == start ? nil : entries[i - 1]
                        let team = c.internalPost(post)
                        let direct = directNotes.contains(post.id)
                        let newDay =
                            previous.map { !Calendar.current.isDate($0.post.date, inSameDayAs: post.date) } ?? true
                        if newDay {
                            HStack(spacing: 12) {
                                line
                                Text(day(post.date)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .fixedSize()
                                line
                            }.padding(.top, i == start ? 6 : 24)
                        } else if let previous, entry.kind != .note, previous.kind != .note,
                            !team && !direct && !c.internalPost(previous.post)
                                && !directNotes.contains(previous.post.id)
                        {
                            line.padding(.leading, 44).padding(.top, 20)
                        }
                        if entry.messageIndex != nil && unread?.first == post.id { UnreadDivider() }
                        if entry.kind == .note {
                            AgentNote(note: post, current: current)
                                .padding(.top, newDay || previous?.kind == .note ? 0 : 20)
                        } else if team && !c.internalOnly {
                            TeamMessage(m: m, c: c, post: post, status: preview ? status : nil) {
                                switchTo(.team)
                            }.searchTarget(.post(post.id), current: current)
                                .padding(.top, 12)
                                .transition(preview ? .outgoingMessage : .identity)
                        } else if team {
                            let person = c.contact(post)
                            let first =
                                i == start || unread?.first == post.id || !c.groups(entries[i - 1].post, with: post)
                            let last =
                                i + 1 == entries.count || unread?.first == entries[i + 1].post.id
                                || !c.groups(post, with: entries[i + 1].post)
                            ChatBubble(
                                post: post, name: person?.name ?? post.author, agent: person?.kind == .agent,
                                brandDomain: item.brandDomain(for: post), first: first, last: last,
                                mentions: Mention.sentHandles(in: post, people: c.members),
                                outgoingStatus: preview ? status : nil
                            )
                            .searchTarget(.post(post.id), current: current)
                            .padding(.top, first ? 16 : 3)
                            .transition(preview ? .outgoingMessage : .identity)
                            if let mail = post.mail, !mail.attachments.isEmpty {
                                MailAttachments(m: m, account: item.mailAccount ?? "", mail: mail, post: post.id)
                                    .padding(.leading, 40)
                            }
                        } else {
                            let target = Audience.customer(postID: post.id)
                            EmailMessage(
                                m: m, item: item, post: post,
                                canReply: outgoing?.message.intent?.audience != target
                                    && c.customer(for: target) != nil,
                                changedAudience: entry.messageIndex.map { c.audienceChanged(at: $0) } ?? false,
                                directWorkNote: direct,
                                forward: searching
                                    ? nil
                                    : entry.messageIndex.flatMap {
                                        c.forwardDisclosure(at: $0, startingAt: messageStart)
                                    },
                                mentions: Mention.sentHandles(
                                    in: post, people: item.sample ? Samples.members : m.db.people,
                                    teamCopies: preview ? outgoing?.message.bcc ?? [] : c.teamRecipients),
                                outgoingStatus: preview ? status : nil
                            ) {
                                switchTo(target)
                            }.searchTarget(.post(post.id), current: current)
                                .padding(.top, direct ? 12 : (newDay ? 14 : 19))
                                .transition(preview ? .outgoingMessage : .identity)
                        }
                    }
                    .animation(reduceMotion || outgoing == nil ? nil : .messageArrival, value: outgoing?.post.id)
                    if let draft = m.db.replyDraft(for: item), draft.id != m.posting {
                        Button("Continue saved email…") { m.compose(reply: item) }.padding(.top, 16)
                    }
                    Color.clear.frame(height: entries.last?.kind == .note ? 48 : 29).sendAnchor(.end).id("end")
                }.frame(maxWidth: 750).padding(.horizontal, 32).padding(.top, 8).frame(
                    maxWidth: .infinity
                )
                .modifier(ShortThreadLift(outgoingID: outgoing?.post.id))
            }
            .environment(\.messageSearch, search?.phrase)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .modifier(
                ReadingPosition(
                    reader: reader, entries: entries, searchMatch: current ?? sender.map { .post($0.id) },
                    outgoingID: outgoing?.post.id)
            )
            .onChange(of: showingEarlier) { _, _ in
                reader.scrollTo("beginning", anchor: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                footer(c)
            }.background(Color.paper)
            // A reply sent from the full editor has no inline text to lift.
            .modifier(SendTransition(post: outgoing?.message.intent == nil ? nil : outgoing?.post))
            .onChange(of: m.focusCompose, initial: true) { _, request in
                guard let request, request.thread == item.id, let mode = request.audience else { return }
                m.focusCompose = nil
                reader.scrollTo("end", anchor: .bottom)
                if request.reviewRecipients { reviewRecipients(mode) } else { switchTo(mode) }
            }
            .task(id: writing) {
                guard let writing, writing == c.suggestion?.audience else { return }
                // Allow the multi-line suggestion to lay out before revealing the last team note.
                await Task.yield()
                if !Task.isCancelled { reader.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: writing) { _, focused in
                if let focused, focused == selection.current(in: c) { selection.select(focused) }
            }
            .onChange(of: c.posts.map(\.id)) { previous, current in
                guard current != previous, item.hasConversationDraft, c.posts.last?.mine != true else { return }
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

    // Bind the popover to the requested message even when the previous composer was Team.
    private func reviewRecipients(_ mode: Audience) {
        selection.select(mode)
        m.recipientReview = .init(id: mode)
    }

    private func switchTo(_ next: Audience) {
        cleanup.reset()
        issue = nil
        caret.value = nil
        insertionOffset = nil
        m.recipientReview = nil
        restoring = initialText(for: next).isEmpty ? nil : next
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { selection.select(next) }
        writing = next
    }

    private func initialText(for mode: Audience) -> String {
        if item.replyProposal?.audience == mode, m.db.replyDraft(for: item) == nil,
            let proposal = conversation.suggestion
        {
            return proposal.text
        }
        return m.lookup(item.id)?.text(for: mode) ?? ""
    }

    // AppKit selects all on programmatic focus. Collapse only that first selection,
    // before a keystroke can overwrite a restored draft. Keep manual selections intact.
    private func restoreCaret(in editor: NSTextView, for mode: Audience) {
        let saved = initialText(for: mode)
        guard writing == mode, editor.isEditable, editor.window == NSApp.keyWindow,
            !saved.isEmpty, editor.string == saved,
            editor.selectedRange() == NSRange(location: 0, length: saved.utf16.count)
        else { return }
        restoring = nil
        editor.setSelectedRange(
            NSRange(location: min(insertionOffset ?? saved.utf16.count, saved.utf16.count), length: 0))
        insertionOffset = nil
    }

    @ViewBuilder
    private func footer(_ c: Conversation) -> some View {
        if let mode = selection.current(in: c) {
            composer(c, mode: mode)
        } else if !item.sample {
            Button("Open Full Email Editor…", systemImage: "envelope") { m.compose(reply: item) }
                .buttonStyle(.glass).composerMargins()
        }
    }

    private func composer(_ c: Conversation, mode: Audience) -> some View {
        let team = mode == .team
        let outgoing = m.outgoing(in: item).flatMap { $0.message.intent?.audience == mode ? $0 : nil }
        let recipients = outgoing?.replyRecipients ?? c.displayedRecipients(for: mode)
        let changed = c.recipientsChanged(for: mode)
        let pending =
            outgoing == nil
            && m.db.drafts.contains {
                $0.intent?.root == item.id && $0.intent?.audience == mode && $0.attempted != nil
            }
        let proposal = c.suggestion.flatMap { $0.audience == mode && m.db.replyDraft(for: item) == nil ? $0 : nil }
        let value =
            outgoing.map { m.nextMessage(after: $0) }
            ?? Binding<String>(
                get: {
                    guard let current = m.lookup(item.id) else { return "" }
                    // An asynchronous edit can outlive the suggestion it started from.
                    if let proposal, current.replyProposal == proposal { return proposal.text }
                    return current.text(for: mode)
                },
                set: { newValue in
                    // AppKit can commit an unchanged field when focus moves between audiences.
                    guard m.outgoing(in: item)?.message.intent?.audience != mode,
                        newValue != (proposal?.text ?? m.lookup(item.id)?.text(for: mode))
                    else { return }
                    selection.select(mode)
                    m.edit(item.id) { $0.write(newValue, for: mode, recipients: recipients) }
                }
            )
        return VStack(alignment: .leading, spacing: 8) {
            if let owner = c.replyOwner {
                Label("\(owner) will reply to the customer", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ComposerHeader(
                m: m, c: c, mode: mode, reply: selection.reply(in: c),
                recipients: recipients, sending: outgoing != nil, review: { reviewRecipients(mode) }, select: switchTo,
                cleanup: pending || recipients == nil
                    ? nil
                    : CleanupButton(
                        cleanup: cleanup, preferences: m.db.preferences, text: value, selection: $caret.value)
            ) {
                value.wrappedValue = Conversation.ownershipNote
                writing = .team
            }
            cleanup.issue
            if m.jobs[item.id] != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparing reply…").foregroundStyle(.secondary)
                    Button("Stop") { m.jobs[item.id]?.cancel() }.buttonStyle(.link)
                }
            } else if let proposal {
                HStack {
                    Label("Suggested reply · \(proposal.author)", systemImage: "sparkles")
                    Spacer()
                    Button("Dismiss suggestion", systemImage: "xmark") {
                        m.change(item, \.replyProposal, to: nil, notice: "Suggestion dismissed")
                    }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.font(.callout.weight(.medium)).foregroundStyle(.tint)
            } else if team, let suggestion = c.suggestion, m.db.replyDraft(for: item) == nil {
                Button("Review suggested reply", systemImage: "sparkles") { switchTo(suggestion.audience) }
                    .buttonStyle(.link)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.discussionInk) }
            if pending {
                HStack {
                    Text("Delivery pending").foregroundStyle(Color.dim)
                    Spacer()
                    Button("View delivery") { m.navigate(Route(page: .workspace)) }
                }
            } else if let recipients {
                if changed && outgoing == nil {
                    Button("Recipients changed. Check recipients…") { reviewRecipients(mode) }
                        .buttonStyle(.link).font(.callout)
                } else if writing == mode && outgoing == nil {
                    MentionPicker(
                        m: m, account: c.account, recipients: recipients.to + recipients.cc + recipients.bcc,
                        conversation: c, teamOnly: team, text: value.wrappedValue, selection: caret.value
                    ) { person, text, insertion in
                        do {
                            guard let current = m.lookup(item.id), current == item else {
                                throw Problem("The conversation changed. Check the recipients and try again.")
                            }
                            let live = m.db.conversation(for: current)
                            let result = try live.mentioning(person, in: mode, text: text)
                            m.edit(item.id) { $0 = result.item }
                            issue = nil
                            if result.mode != mode {
                                restoring = result.mode
                                insertionOffset = insertion.utf16Offset(in: text)
                            }
                            selection.select(result.mode)
                            writing = result.mode
                            caret.value = TextSelection(insertionPoint: insertion)
                        } catch { issue = error.localizedDescription }
                    }
                }
                HStack(alignment: .bottom, spacing: 8) {
                    MessageEditor(
                        placeholder: c.placeholder(for: mode, model: m), text: value, selection: $caret
                    )
                    .id(mode.key).focused($writing, equals: mode)
                    .modifier(SendSource())
                    .mentionColors(
                        text: value.wrappedValue, recipients: recipients.to + recipients.cc + recipients.bcc,
                        people: item.sample ? Samples.members : m.db.people, focused: writing == mode
                    )
                    .lineSpacing(3)
                    .padding(.horizontal, 4).padding(.vertical, 6)
                    .task(id: mode.key) {
                        guard restoring == mode else { return }
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        guard restoring == mode else { return }
                        if writing == mode, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                            restoreCaret(in: editor, for: mode)
                        }
                        restoring = nil
                    }
                    submitButton(
                        c, mode: mode, proposal: proposal, empty: value.wrappedValue.trimmed.isEmpty, changed: changed)
                }
            } else {
                HStack {
                    Text("Check the reply address and original message in Gmail.").foregroundStyle(.secondary)
                    if let link = item.link { Link("Open in Gmail", destination: link) }
                }.font(.callout)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .onChange(of: mode) { cleanup.reset() }
        .onChange(of: outgoing?.nextDraftID) { cleanup.reset() }
        .onChange(of: recipients) { cleanup.reset() }
        .frame(maxWidth: 750, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(
                (team ? Color(nsColor: .systemGreen) : Color.letterBlue).opacity(writing == mode ? 0.8 : 0.35),
                lineWidth: 1
            ).allowsHitTesting(false)
        }
        .popover(item: $m.recipientReview) { review in
            RecipientPicker(m: m, c: c, mode: review.id) {
                switchTo(review.id)
            }
        }
        .composerMargins()
    }

    private func submitButton(_ c: Conversation, mode: Audience, proposal: ReplyProposal?, empty: Bool, changed: Bool)
        -> some View
    {
        let team = mode == .team
        let choose = changed || (team && c.teamRecipients.isEmpty)
        let label = choose ? "Recipients" : item.sample ? "Simulate send" : "Send"
        let busy = choose ? m.posting != nil : m.delivery != nil
        let disabled = empty || cleanup.running || busy
        func submit(archive: Bool) {
            guard let current = m.item, current.id == item.id else { return }
            do {
                let live = m.db.conversation(for: current)
                guard mode == selection.current(in: live) else { return }
                if choose || live.recipientsChanged(for: mode) || (team && live.teamRecipients.isEmpty) {
                    reviewRecipients(mode)
                    return
                }
                if let proposal {
                    try m.queueSuggestedReply(proposal, archive: archive)
                } else {
                    try m.queueSend(live.draft(for: mode), archive: archive)
                }
                selection.select(mode)
                caret.value = nil
                restoring = nil
                writing = archive ? nil : mode
                issue = nil
            } catch { issue = error.localizedDescription }
        }
        let help =
            choose
            ? "Choose recipients" : item.sample ? "Save sample locally" : team ? "Send team message" : "Send email"
        return SendButton(active: writing == mode, help: help, action: submit) {
            if choose || item.sample {
                Text(label).font(.body.weight(.medium)).fixedSize()
                    .padding(.horizontal, 13).frame(height: 30)
                    .foregroundStyle(disabled ? Color.secondary : .white)
                    .background(disabled ? Color.secondary.opacity(0.12) : Color.accentColor, in: .capsule)
            } else {
                SendArrow(disabled: disabled)
            }
        }.buttonStyle(.plain)
            .accessibilityLabel(label)
            .disabled(disabled)
    }
}

extension View {
    /// Keep scrolling text readable as it passes beneath the pinned composer.
    func composerMargins() -> some View {
        self
            .padding(.horizontal, 30).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .sendAnchor(.footer)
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
