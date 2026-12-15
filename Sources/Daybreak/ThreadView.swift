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
        VStack(spacing: 0) {
            controls
            Color.rule.frame(height: 1)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(item.title).font(.system(size: 23, weight: .medium)).tracking(-0.5).textSelection(
                                .enabled)
                            metadata
                        }.padding(.bottom, 4)
                        if !item.requests.isEmpty { ThreadRequests(m: m, item: item, requests: item.requests) }
                        ForEach(item.posts) { post in
                            postView(post, agent: item.source.agent && !post.mine)
                            if let mail = post.mail {
                                MailDetails(m: m, mail: mail, post: post.id)
                                if mail.record == nil { PrivateTracking(m: m, item: item, post: post) }
                            }
                        }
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
                        if let saved = m.db.replyDraft(for: item) {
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
                        } else if !item.source.agent {
                            composer
                        }
                        if !item.notes.isEmpty {
                            Label("Private agent chat", systemImage: "lock").font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.faint)
                                .padding(.top, 10)
                            ForEach(item.notes) { post in postView(post, agent: !post.mine) }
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
                    }.frame(maxWidth: 690, alignment: .leading).padding(.horizontal, 52).padding(.vertical, 30)
                        .frame(maxWidth: .infinity)
                }
                .onAppear { if item.isNotification && item.posts.count > 1 { reader.scrollTo("end", anchor: .bottom) } }
                .onChange(of: item.posts.count + item.notes.count) { _, _ in reader.scrollTo("end") }
                .onChange(of: focus) { _, new in if new == .reply { reader.scrollTo("reply", anchor: .bottom) } }
            }
            agentBar
        }
        .onChange(of: m.focusCompose) { _, _ in focus = item.source.agent ? .question : .reply }
        .sheet(isPresented: $showDocument) { DocumentEditor(m: m, item: item) }
        .sheet(item: $pending) { frozen in
            VStack(alignment: .leading, spacing: 15) {
                Label("Send via \(frozen.source.rawValue)?", systemImage: "paperplane").font(.title3.weight(.semibold))
                Text("To \(frozen.destinationName)").textSelection(.enabled)
                Text(frozen.title).foregroundStyle(Color.dim).lineLimit(2)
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
                        m.db.rules.append(Rule(item.source, phrase: rulePhrase.trimmed, bucket: ruleBucket))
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
            Text(item.source.rawValue)
            if !item.context.isEmpty { Text(item.context).lineLimit(1) }
            if let category = item.decision?.category {
                Label(category.rawValue, systemImage: "tag").help("Category assigned by OpenAI")
            }
            Text(item.reason).padding(.horizontal, 9).frame(height: 23).overlay { Capsule().strokeBorder(Color.edge) }
            if item.sample { Text("Sample").foregroundStyle(Color.faint) }
            if let link = item.link, link.scheme == "https" {
                Link(destination: link) { Image(systemName: "arrow.up.right.square") }.help("Open original")
            }
        }.font(.system(size: 12.5)).foregroundStyle(Color.dim)
    }

    var controls: some View {
        HStack(spacing: 7) {
            Tool("arrow.left", "Back  Esc") { m.back() }
            Button(m.route.page.rawValue) { m.back() }.buttonStyle(.plain)
            Text("/").foregroundStyle(Color.faint)
            Text(item.title).lineLimit(1).foregroundStyle(Color.dim)
            Spacer()
            Priority(item: item).padding(.trailing, 6)
            Tool("chevron.up", "Previous thread") { m.step(-1) }
            Tool("chevron.down", "Next thread") { m.step(1) }
            Divider().frame(height: 18).padding(.horizontal, 3)
            Tool(item.saved ? "bookmark.fill" : "bookmark", "Save to Workspace  S") {
                m.edit(item.id) { $0.saved.toggle() }
            }
            Menu {
                Button("In an hour") { m.move(item, to: .later, until: .now.addingTimeInterval(3600)) }
                Button("Tomorrow at 9 AM") { m.move(item, to: .later, until: m.tomorrow()) }
                Button("In a week") {
                    m.move(item, to: .later, until: Calendar.current.date(byAdding: .day, value: 7, to: .now))
                }
            } label: {
                Image(systemName: "clock").frame(width: 24)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Later")
            Menu {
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
                Image(systemName: "ellipsis").frame(width: 26, height: 26)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More actions")
            Button {
                m.move(item, to: item.bucket == .closed ? .needs : .closed)
            } label: {
                Label(
                    item.bucket == .closed ? "Reopen" : "Done",
                    systemImage: item.bucket == .closed ? "arrow.uturn.backward" : "checkmark"
                )
                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 30)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.edge) }
            }.buttonStyle(Hover()).help("Done  E")
        }.font(.system(size: 13)).padding(.horizontal, 18).frame(height: 59)
    }

    func postView(_ post: Post, agent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                if agent, let src = Source(rawValue: post.author) {
                    Mark(source: src, size: 21)
                } else {
                    Text(
                        post.author.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
                            .uppercased()
                    )
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(post.mine ? Color.paper : Color.dim)
                    .frame(width: 25, height: 25).background(post.mine ? Color.dim : Color.highlight, in: .circle)
                }
                Text(post.author).fontWeight(.medium)
                Text(
                    post.date.formatted(
                        date: Calendar.current.isDateInToday(post.date) ? .omitted : .abbreviated, time: .shortened)
                )
                .font(.system(size: 12)).foregroundStyle(Color.faint)
                Spacer()
                if agent && item.document == nil {
                    Button("Save as document") {
                        m.edit(item.id) { $0.document = post.text }
                        showDocument = true
                    }
                }
                if agent && !item.source.agent {
                    Button("Use as draft") {
                        m.write(post.text, for: item.id)
                        focus = .reply
                    }.disabled(sending)
                }
                Tool("doc.on.doc", "Copy message") { copy(post.text) }
            }
            if let subject = post.subject, item.posts.count > 1 {
                Text(subject).fontWeight(.semibold).textSelection(.enabled)
            }
            Text(post.messageText).font(.system(size: 14.5)).lineSpacing(5).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 17).padding(.top, 12).padding(.bottom, 18)
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.rule) }
    }
    var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "arrowshape.turn.up.left").foregroundStyle(Color.dim)
                Text(item.source == .gmail ? "Reply to \(item.sender)" : "Reply in thread").fontWeight(.medium)
                    .lineLimit(1)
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
                    get: { m.db.items.first(where: { $0.id == item.id })?.draft ?? "" },
                    set: { m.write($0, for: item.id) }), axis: .vertical
            )
            .textFieldStyle(.plain).lineLimit(3...15).font(.system(size: 14.5)).lineSpacing(5)
            .padding(.horizontal, 18).padding(.bottom, 16).focused($focus, equals: .reply).disabled(sending)
            Color.rule.frame(height: 1)
            HStack(spacing: 11) {
                Menu {
                    if item.document == nil {
                        Button("Prepare work with \(agent.rawValue)") {
                            m.ask(
                                item,
                                instruction:
                                    "Prepare the written deliverable requested in the thread as an editable Markdown document. If the ask is ambiguous, prepare a brief with open questions and a proposed next step. Begin with a heading. Return the document only.",
                                draft: false, document: true)
                        }
                        Divider()
                    }
                    Button("Draft a reply") { m.ask(item, instruction: "Draft a reply.", draft: true) }
                    if !item.draft.isEmpty {
                        Button("Make shorter") { m.ask(item, instruction: "Shorten the existing draft.", draft: true) }
                        Button("Make warmer") {
                            m.ask(item, instruction: "Make the existing draft warmer.", draft: true)
                        }
                        Button("Fix spelling and grammar") {
                            m.ask(item, instruction: "Correct spelling and grammar only.", draft: true)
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
                    if focus == .question {
                        submit()
                        return
                    }
                    guard let current = m.item, current.id == item.id, !current.draft.trimmed.isEmpty else { return }
                    if current.source == .gmail && !current.sample {
                        m.compose(reply: current)
                    } else if current.sample {
                        m.send(current)
                    } else {
                        pending = current
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "paperplane").font(.system(size: 12))
                        Text(sending ? "Sending…" : item.source == .gmail && !item.sample ? "Review" : "Send")
                            .fontWeight(.medium)
                        Text("⌘↵").foregroundStyle(Color.faint)
                    }.padding(.horizontal, 12).frame(height: 30).background(Color.paper, in: .rect(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.edge) }
                }.buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                    .disabled(item.draft.trimmed.isEmpty || busy || sending).help(
                        item.sample ? "Save sample reply locally" : "Review before sending")
            }.font(.system(size: 12.5)).padding(.leading, 16).padding(.trailing, 9).frame(height: 47).background(
                Color.shell.opacity(0.8))
        }.background(Color.paper).clipShape(.rect(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(focus == .reply ? Color.faint : Color.edge) }
            .shadow(color: .black.opacity(0.045), radius: 9, y: 4).id("reply")
    }
    var agentBar: some View {
        HStack(spacing: 10) {
            Mark(source: agent, size: 17)
            TextField("Ask \(agent.rawValue) about this thread…", text: $question, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).font(.system(size: 14)).focused($focus, equals: .question)
                .onKeyPress(.return) {
                    submit()
                    return .handled
                }
            if question.isEmpty && item.source.agent {
                Key("R")
            } else {
                Button {
                    submit()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 23)).foregroundStyle(
                        question.trimmed.isEmpty ? Color.faint : Color.ink)
                }.buttonStyle(.plain).disabled(busy || question.trimmed.isEmpty).help(
                    "Send thread and question to \(agent.rawValue)")
            }
        }.padding(.horizontal, 14).padding(.vertical, 11).background(Color.shell, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.edge) }
            .frame(maxWidth: 690).padding(.horizontal, 52).padding(.vertical, 17)
    }
    private func submit() {
        guard !busy, !question.trimmed.isEmpty else { return }
        m.ask(item, instruction: question, draft: false)
        question = ""
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        m.notify("Copied to clipboard")
    }
}

private struct DocumentEditor: View {
    var m: Model
    let item: Item
    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var discarding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Workspace document", systemImage: "doc.text").font(.title3.weight(.medium))
                Spacer()
                ShareLink(item: content) { Label("Share", systemImage: "square.and.arrow.up") }.disabled(
                    content.trimmed.isEmpty)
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
            .alert("Remove this document from your workspace?", isPresented: $discarding) {
                Button("Remove", role: .destructive) {
                    m.edit(item.id) { $0.document = nil }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
