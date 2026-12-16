import DaybreakCore
import SwiftUI

struct ThreadView: View {
    @Bindable var m: Model
    let item: Item
    @State private var question = ""
    @State private var pending: Item?
    @State private var showRule = false
    @State private var showDocument = false
    @State private var rulePhrase = ""
    @State private var ruleBucket = Bucket.needs
    @FocusState private var focus: Field?
    enum Field { case reply, question }
    private var busy: Bool { m.jobs[item.id] != nil }
    private var agent: Source { Source.agents.contains(item.source) ? item.source : m.db.preferences.agent }
    private var sending: Bool { m.sending.contains(item.id) }

    var body: some View {
        let outgoing = m.outgoing(in: item)
        let unread = m.unreadRange(for: item)
        VStack(spacing: 0) {
            ReaderBar(
                m: m, conversation: Conversation(item: item, linked: [], team: []),
                showingEarlier: .constant(false))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        metadata
                        if case .drive(let file, _, _) = item.destination {
                            DriveThreadFile(m: m, item: item, file: file)
                        }
                        if !item.requests.isEmpty { ThreadRequests(m: m, item: item, requests: item.requests) }
                        ForEach(item.posts) { post in
                            if unread?.first == post.id { UnreadDivider() }
                            postView(post, agent: item.source.agent && !post.mine)
                            if let mail = post.mail {
                                MailAttachments(
                                    m: m, account: item.mailAccount ?? "", mail: mail, post: post.id, details: true)
                                if mail.record == nil { PrivateTracking(m: m, item: item, post: post) }
                            }
                        }
                        AgentNotes(notes: item.notes)
                        if let document = item.document {
                            Button {
                                showDocument = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text").font(.system(size: 20)).foregroundStyle(Color.sun)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(
                                            document.split(separator: "\n").first.map {
                                                String($0).trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                                            } ?? item.title
                                        ).fontWeight(.medium).lineLimit(1)
                                        Text("Workspace document · Markdown").font(.callout).foregroundStyle(
                                            Color.faint)
                                    }
                                    Spacer()
                                    Text("Edit").foregroundStyle(Color.dim)
                                    Image(systemName: "chevron.right").font(.caption)
                                }.padding(15).background(Color.shell, in: .rect(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                        if let outgoing {
                            messageCard(outgoing.post, agent: false, outgoing: outgoing)
                        } else if let saved = m.db.replyDraft(for: item) {
                            HStack {
                                Image(systemName: saved.attempted == nil ? "doc" : "paperplane")
                                Text(saved.text.isEmpty ? "Saved reply" : saved.text).lineLimit(1)
                                Spacer()
                                if saved.attempted == nil {
                                    Button("Continue reply") { m.composing = saved }
                                } else {
                                    Button("View delivery") { m.navigate(Route(page: .workspace)) }
                                }
                            }.padding(15).background(Color.shell, in: .rect(cornerRadius: 12))
                        }
                        if busy {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("\(agent.rawValue) is working…").foregroundStyle(Color.dim)
                                Spacer()
                                Button("Stop") { m.jobs[item.id]?.cancel() }
                            }.padding(.vertical, 8)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.frame(maxWidth: 750, alignment: .leading).padding(.horizontal, 32).padding(.vertical, 20)
                        .frame(maxWidth: .infinity)
                }
                .modifier(
                    ReadingPosition(
                        reader: reader, posts: item.posts, latestUnread: unread?.latest,
                        startAtEnd: item.isNotification && item.posts.count > 1, outgoingID: outgoing?.post.id)
                )
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if item.source.agent && !item.isNotification {
                        agentBar
                    } else if !item.source.agent && m.canReply(item) && m.db.replyDraft(for: item) == nil {
                        composer
                    }
                }
            }
        }
        .toolbar { ToolbarItemGroup(placement: .automatic) { controls } }
        .onChange(of: m.focusCompose, initial: true) { _, request in
            guard request?.thread == item.id else { return }
            m.focusCompose = nil
            if !item.isNotification { focus = item.source.agent ? .question : .reply }
        }
        .sheet(isPresented: $showDocument) { DocumentEditor(m: m, item: item) }
        .sheet(item: $pending) { frozen in
            VStack(alignment: .leading, spacing: 15) {
                Label("Send via \(frozen.source.rawValue)?", systemImage: "paperplane").font(.title3.weight(.semibold))
                if frozen.source == .drive, let account = m.db.driveAccount {
                    Text(verbatim: frozen.destinationName).textSelection(.enabled).lineLimit(2)
                    Text(verbatim: frozen.posts.first?.text ?? "").lineLimit(4).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Reply as \(account.email). People with access to the file may see this comment.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("To \(frozen.destinationName)").textSelection(.enabled)
                    Text(frozen.title).foregroundStyle(Color.dim).lineLimit(2)
                }
                ScrollView {
                    Text(frozen.draft).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).background(Color.shell, in: .rect(cornerRadius: 10)).frame(height: 170)
                if frozen.revision != item.revision {
                    Text("This thread changed. Review the latest message before sending.").foregroundStyle(Color.sun)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { pending = nil }.keyboardShortcut(.cancelAction)
                    Button("Send") {
                        pending = nil
                        m.send(frozen)
                    }.buttonStyle(.borderedProminent)
                        .disabled(frozen.revision != item.revision || frozen.destination != item.destination || sending)
                }
            }.padding(24).frame(width: 480)
        }
        .sheet(isPresented: $showRule) {
            VStack(alignment: .leading, spacing: 15) {
                Text("Teach Daybreak").font(.title2.weight(.medium))
                Text(
                    "Sort future \(item.source.rawValue) threads when the subject or latest message contains this phrase."
                ).foregroundStyle(Color.dim)
                TextField("e.g. launch email", text: $rulePhrase)
                Picker("Move to", selection: $ruleBucket) {
                    ForEach([Bucket.needs, .seeing, .hidden], id: \.self) { Text($0.label).tag($0) }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showRule = false }.keyboardShortcut(.cancelAction)
                    Button("Save Rule") {
                        m.db.rules.append(
                            Rule(
                                item.source, phrase: rulePhrase.trimmed, bucket: ruleBucket,
                                mailAccount: item.mailAccount))
                        showRule = false
                        m.notify("Rule saved for future threads")
                    }.keyboardShortcut(.defaultAction).disabled(rulePhrase.trimmed.isEmpty)
                }
            }.padding(24).frame(width: 410)
        }
    }

    var metadata: some View {
        HStack(spacing: 7) {
            Mark(source: item.source, size: 15)
            if !item.context.isEmpty { Text(item.context).lineLimit(1) }
            if let category = item.decision?.category {
                Label(category.rawValue, systemImage: "tag").help("Category assigned by automatic triage")
            }
            Text(item.reason).fontWeight(.medium)
            if item.source != .drive, let link = item.link, link.scheme == "https" {
                Link(destination: link) { Image(systemName: "arrow.up.right.square") }.help("Open original")
            }
        }.font(.system(size: 12.5)).foregroundStyle(Color.dim)
    }

    @ViewBuilder
    var controls: some View {
        Menu {
            Button("In an hour") { m.move(item, to: .later, until: .now.addingTimeInterval(3600)) }
            Button("Tomorrow at 9 AM") { m.move(item, to: .later, until: m.tomorrow()) }
            Button("In a week") {
                m.move(item, to: .later, until: Calendar.current.date(byAdding: .day, value: 7, to: .now))
            }
        } label: {
            Label("Later", systemImage: "clock")
        }.menuIndicator(.hidden).help("Later")
        Menu {
            Button(item.saved ? "Remove Bookmark" : "Bookmark") { m.edit(item.id) { $0.saved.toggle() } }
            MoveOptions(m: m, item: item)
            Divider()
            if !item.source.agent {
                Button("Create Sorting Rule…") { showRule = true }
            }
            Button(item.document == nil ? "New Workspace Document…" : "Edit Workspace Document…") {
                showDocument = true
            }
            Button("Export Thread & Draft…") { m.export(item) }
            Button("Copy Thread & Draft") { copy(item.markdown) }
            ShareLink(item: item.markdown) { Label("Share Thread & Draft", systemImage: "square.and.arrow.up") }
        } label: {
            Label("More actions", systemImage: "ellipsis")
        }.menuIndicator(.hidden).help("More actions")
        Button {
            m.move(item, to: item.bucket == .closed ? .needs : .closed)
        } label: {
            Label(
                item.bucket == .closed ? "Reopen" : "Archive",
                systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "archivebox"
            )
        }.help("Archive or reopen  E")
    }

    @ViewBuilder
    func postView(_ post: Post, agent: Bool) -> some View {
        if (item.source == .slack || item.source.agent) && !item.isNotification && post.subject == nil {
            ChatBubble(
                post: post, showDate: !Calendar.current.isDateInToday(post.date), name: post.author, agent: agent
            )
            .contextMenu {
                Button("Copy message", systemImage: "doc.on.doc") { copy(post.text) }
                if agent && item.document == nil {
                    Button("Save as document", systemImage: "doc") { saveDocument(post) }
                }
            }
            if agent && item.document == nil {
                Button("Save as document", systemImage: "doc") { saveDocument(post) }
                    .controlSize(.small).padding(.leading, 48)
            }
        } else {
            messageCard(post, agent: agent)
        }
    }

    private func saveDocument(_ post: Post) {
        m.edit(item.id) { $0.document = post.text }
        showDocument = true
    }

    private func messageCard(_ post: Post, agent: Bool, outgoing: OutgoingMessage? = nil) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                if agent, let src = Source(rawValue: post.author) {
                    Mark(source: src, size: 21)
                } else {
                    ContactAvatar(
                        name: post.author, email: post.mail?.from, brandDomain: item.brandDomain(for: post),
                        agent: agent, size: 30)
                }
                Text(post.author).fontWeight(.medium)
                Text(
                    post.date.formatted(
                        date: Calendar.current.isDateInToday(post.date) ? .omitted : .abbreviated, time: .shortened)
                )
                .font(.system(size: 12)).foregroundStyle(Color.faint)
                Spacer()
                if agent && item.document == nil {
                    Button("Save as document") { saveDocument(post) }
                }
                Tool("doc.on.doc", "Copy message") { copy(post.text) }
            }
            if let subject = post.subject, item.posts.count > 1 {
                Text(subject).fontWeight(.semibold).textSelection(.enabled)
            }
            MessageBody(post: post)
            if let outgoing { OutgoingStatus(m: m, outgoing: outgoing) }
        }.padding(.horizontal, 17).padding(.top, 12).padding(.bottom, 18)
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.rule) }
    }
    private var replyTitle: String {
        if item.source == .drive { return "Reply to comment" }
        guard item.source == .gmail else { return "Reply in thread" }
        guard !item.sample, let reply = try? MailDraft(reply: item, from: item.mailAccount ?? "", all: true)
        else { return "Reply to \(item.sender)" }
        return "Reply to " + reply.to + (reply.cc.isEmpty ? "" : " · Cc " + reply.cc)
    }

    var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.dim)
                Text(replyTitle).fontWeight(.medium).lineLimit(1).help(replyTitle)
                if item.source == .gmail && !item.sample {
                    Button("Reply All") { m.compose(reply: item, all: true) }
                    Tool("paperclip", "Compose with attachments") { m.compose(reply: item) }
                }
                Spacer()
                if !item.draft.isEmpty { Tool("doc.on.doc", "Copy draft") { copy(item.draft) } }
            }.frame(height: 40).padding(.horizontal, 16)
            TextField(
                "Write a reply…",
                text: Binding(
                    get: { m.lookup(item.id)?.draft ?? "" },
                    set: { m.write($0, for: item.id) }), axis: .vertical
            )
            .textFieldStyle(.plain).lineLimit(2...7).font(.system(size: 15)).lineSpacing(2)
            .padding(.horizontal, 18).padding(.bottom, 16).focused($focus, equals: .reply).disabled(sending)
            HStack(spacing: 11) {
                Menu {
                    if item.document == nil {
                        Button("Prepare work with \(agent.rawValue)") {
                            m.ask(
                                item,
                                instruction:
                                    "Prepare the written deliverable requested in the thread as an editable Markdown document. If the ask is ambiguous, prepare a brief with open questions and a proposed next step. Begin with a heading. Return the document only.",
                                purpose: .document)
                        }
                        Divider()
                    }
                    Button("Draft a reply") { m.ask(item, instruction: "Draft a reply.", purpose: .draft) }
                    if !item.draft.isEmpty {
                        Button("Make shorter") {
                            m.ask(item, instruction: "Shorten the existing draft.", purpose: .draft)
                        }
                        Button("Make warmer") {
                            m.ask(item, instruction: "Make the existing draft warmer.", purpose: .draft)
                        }
                        Button("Fix spelling and grammar") {
                            m.ask(item, instruction: "Correct spelling and grammar only.", purpose: .draft)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 12))
                        Text(item.draftedBy.map { "Drafted by \($0)" } ?? "Draft with \(agent.rawValue)")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color.dim).fixedSize().disabled(
                    busy || sending
                )
                .help("Send the thread and draft to \(agent.rawValue) for writing help")
                Spacer()
                Button("Discard") { m.write("", for: item.id) }.buttonStyle(.plain).foregroundStyle(Color.dim).disabled(
                    item.draft.isEmpty || sending)
                Button {
                    guard let current = m.item, current.id == item.id, !current.draft.trimmed.isEmpty else { return }
                    if current.source == .gmail || current.sample {
                        m.send(current)
                    } else {
                        pending = current
                    }
                } label: {
                    Label(sending ? "Sending…" : "Send", systemImage: "paperplane.fill")
                }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(
                        item.draft.trimmed.isEmpty || busy || sending
                            || (item.source == .gmail && (m.posting != nil || m.checking != nil))
                    )
                    .help(
                        item.sample
                            ? "Save sample reply locally"
                            : item.source == .gmail ? "Send with Gmail" : "Review before sending")
            }.font(.callout).padding(.horizontal, 16).padding(.bottom, 12)
        }.frame(maxWidth: 750)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .composerMargins()
    }
    var agentBar: some View {
        HStack(spacing: 10) {
            Mark(source: agent, size: 17)
            TextField("Message \(agent.rawValue)…", text: $question, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).font(.system(size: 14)).focused($focus, equals: .question)
                .onKeyPress(.return) {
                    submit()
                    return .handled
                }
            Button {
                submit()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 27)).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, question.trimmed.isEmpty ? Color.secondary : .blue)
            }.buttonStyle(.plain).disabled(busy || question.trimmed.isEmpty)
                .help("Send thread and question to \(agent.rawValue)")
                .accessibilityLabel("Send to \(agent.rawValue)")
        }.padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .frame(maxWidth: 750).composerMargins()
    }
    private func submit() {
        guard !busy, !question.trimmed.isEmpty else { return }
        m.ask(item, instruction: question, purpose: .chat)
        question = ""
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        m.notify("Copied to clipboard")
    }
}

struct DocumentEditor: View {
    var m: Model
    let item: Item
    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var discarding = false
    @State private var creatingDoc = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Workspace document", systemImage: "doc.text").font(.title3.weight(.medium))
                Spacer()
                ShareLink(item: content) { Label("Share", systemImage: "square.and.arrow.up") }.disabled(
                    content.trimmed.isEmpty)
                if m.db.driveAccount?.canCreate == true {
                    Button("Google Docs…") { creatingDoc = true }.disabled(content.trimmed.isEmpty)
                }
                Button("Export…") { m.export(item, content: content) }.disabled(content.trimmed.isEmpty)
            }
            Text(item.title).foregroundStyle(Color.dim).lineLimit(1)
            TextEditor(text: $content).font(.system(size: 14)).lineSpacing(4)
                .scrollContentBackground(.hidden).padding(14).background(Color.paper, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.edge) }
            HStack {
                if item.document != nil {
                    Button("Remove…", role: .destructive) { discarding = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    m.edit(item.id) { $0.document = content }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(content.trimmed.isEmpty)
            }
        }.padding(22).frame(width: 620, height: 500)
            .onAppear { content = item.document ?? "# \(item.title)\n\n" }
            .sheet(isPresented: $creatingDoc) {
                NewDriveFile(m: m, kind: .doc, title: item.title, content: content)
            }
            .alert("Remove this document from your workspace?", isPresented: $discarding) {
                Button("Remove", role: .destructive) {
                    m.edit(item.id) { $0.document = nil }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
