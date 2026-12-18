import AppKit
import DaybreakCore
import SwiftUI

/// Both shortcuts use the same enabled state, recipient checks and confirmation flow.
struct SendButton<Label: View>: View {
    @Environment(\.isEnabled) private var enabled
    var active = true
    let help: String
    let action: (_ archive: Bool) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            action(false)
        } label: {
            label()
        }
        .keyboardShortcut(active ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .help(help + "  ⌘↵\nSend & Archive in Daybreak  ⇧⌘↵")
        .background {
            InboxKeyMonitor { event in
                guard active, enabled, event.sendsAndArchives else { return false }
                action(true)
                return true
            }
        }
    }
}

struct SendArrow: View {
    let disabled: Bool

    var body: some View {
        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
            .frame(width: 30, height: 30)
            .foregroundStyle(disabled ? Color.secondary : .white)
            .background(disabled ? Color.secondary.opacity(0.14) : Color.accentColor, in: .circle)
    }
}

/// A selection reported by the editor is useful for mentions and requests,
/// but feeding it back during a draft refresh can move the caret behind the
/// character just typed. Only send explicit moves to the editor.
struct DraftSelection {
    private var observed: TextSelection?
    private var requested: TextSelection?

    var value: TextSelection? {
        get { observed }
        set {
            observed = newValue
            requested = newValue
        }
    }

    var editor: TextSelection? {
        get { requested }
        set {
            // SwiftUI can echo nil when the placement has been consumed.
            if let newValue { observed = newValue }
            requested = nil
        }
    }
}

/// Use a text editor so Return inserts a newline. Measure the trailing empty line
/// too, then let the editor scroll once the composer reaches its line limit.
struct MessageEditor: View {
    let placeholder: String
    let text: Binding<String>
    var selection: Binding<DraftSelection>?
    var lines = 1...6

    var body: some View {
        let editor = selection.map { TextEditor(text: text, selection: $0.editor) } ?? TextEditor(text: text)
        Text(verbatim: text.wrappedValue + "\u{200B}")
            .lineLimit(lines).hidden().accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                editor.scrollContentBackground(.hidden)
                    .padding(.horizontal, -5).accessibilityLabel(placeholder)
                if text.wrappedValue.isEmpty {
                    Text(verbatim: placeholder).lineLimit(1).foregroundStyle(Color.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .font(.system(size: 15))
    }
}

struct ComposeView: View {
    let m: Model
    @State var draft: MailDraft
    @State var warning: String?
    @State private var suggestions: RequestSuggestions?
    @State private var showCc = false
    @State private var showSubject = false
    @State private var editRecipients: Field?
    @State private var selection = DraftSelection()
    @State private var cleanup = ComposerCleanup()
    @State private var histories: [Connection: RecipientHistory] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var mailbox: Mailbox? { m.db.mailbox(for: draft.from) }
    private var recipientMailboxes: [Mailbox] {
        guard let mailbox else { return [] }
        return draft.thread == nil ? m.db.mailboxes : [mailbox]
    }
    private var history: RecipientHistory {
        mailbox.flatMap { histories[$0.id] } ?? RecipientHistory()
    }
    private var otherHistories: [RecipientHistory] {
        // Resolve against live connections so a disconnect takes effect immediately.
        recipientMailboxes.compactMap { $0.email == draft.from ? nil : histories[$0.id] }
    }
    private var recipients: [String] { (try? Address.resolve(draft.to, people: m.db.people)) ?? [] }
    private var messageRecipients: [String] {
        recipients + ((try? Address.resolve(draft.cc, people: m.db.people)) ?? [])
    }

    private func addRequest() {
        var title = ""
        if let selection = selection.value, case .selection(let range) = selection.indices {
            title = String(draft.text[range]).singleLine
        }
        let owner =
            recipients.first(where: { candidate in !draft.record.asks.contains { $0.owner == candidate } })
            ?? recipients.first ?? ""
        draft.record.asks.append(Ask(owner: owner, title: title))
    }
    @Environment(\.dismiss) private var dismiss
    @FocusState var focus: Field?
    enum Field { case to, cc, subject, body }
    var body: some View {
        Group {
            if draft.thread == nil {
                newMessage
            } else {
                fullReply
            }
        }
        .interactiveDismissDisabled()
        .background {
            // Commands inside a collapsed SwiftUI Menu don't receive key equivalents.
            InboxKeyMonitor { event in
                guard m.quickLookup == nil, m.composing?.id == draft.id else { return false }
                if event.leaveEditor() {
                    focus = nil
                    return true
                }
                guard !event.isARepeat, event.shortcutModifiers == [.command, .shift]
                else { return false }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": attach()
                case "c" where draft.record.update == nil: focusCc()
                default: return false
                }
                return true
            }
        }
        .task(id: recipientMailboxes) {
            let db = m.db
            var snapshots: [Connection: RecipientHistory] = [:]
            for box in recipientMailboxes {
                snapshots[box.id] = await db.recipientHistory(for: box)
                if Task.isCancelled { return }
            }
            histories = snapshots
        }
        .sheet(item: $suggestions) { snapshot in
            SuggestionView(snapshot: snapshot) { proposed in
                guard snapshot.matches(draft, people: m.db.people) else {
                    warning = "The recipients or message changed. Review your draft and try again."
                    return
                }
                for ask in proposed
                where !draft.record.asks.contains(where: {
                    $0.owner == ask.owner && $0.title == ask.title && $0.due == ask.due
                }) {
                    draft.record.asks.append(ask)
                }
            }
        }
        .task {
            if draft.from.isEmpty && draft.thread == nil { draft.from = m.db.mailboxes.first?.email ?? "" }
            showSubject = !draft.subject.isEmpty
            await Task.yield()
            focus = draft.to.isEmpty ? .to : .body
            if focus == .body && !draft.text.isEmpty {
                await Task.yield()
                selection.value = TextSelection(insertionPoint: draft.text.endIndex)
            }
        }
        .onChange(of: m.firstMessage?.nextDraftID) { cleanup.reset() }
        .onChange(of: [draft.from, draft.to, draft.cc]) { cleanup.reset() }
        .onChange(of: draft) { _, value in
            guard m.firstMessage?.message.id != value.id else { return }
            m.db.keep(value)
            if m.newMessage?.id == value.id { m.composing = value }
            warning = nil
        }
    }

    private var newMessage: some View {
        let first = m.firstMessage
        return VStack(spacing: 12) {
            if let first {
                ScrollView {
                    ChatBubble(
                        post: first.post, name: "You", agent: false,
                        mentions: Mention.sentHandles(in: first.post, people: m.db.people),
                        outgoingStatus: OutgoingStatus(m: m, outgoing: first)
                    )
                    .frame(maxWidth: 750).padding(18).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .transition(.outgoingMessage)
            } else {
                addressing
            }
            cleanup.issue
            messageBar(first).fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion || first == nil ? nil : .messageArrival, value: first?.post.id)
        .padding(.horizontal, 24).padding(.bottom, 20)
    }

    private var addressing: some View {
        VStack(spacing: 12) {
            NewMessageRecipients(
                m: m, from: draft.from, history: history, otherHistories: otherHistories,
                to: $draft.to, cc: $draft.cc, showCc: $showCc,
                edit: $editRecipients,
                focus: $focus,
                next: .body
            )
            .frame(minHeight: 135)
            if !draft.record.asks.isEmpty || !draft.files.isEmpty { VStack(spacing: 0) { draftExtras } }
            issue
            if m.db.mailboxes.isEmpty {
                HStack {
                    Text("Saved on this Mac").foregroundStyle(.secondary)
                    Spacer()
                    connectGmail.buttonStyle(.link)
                }.font(.callout)
            } else if !showSubject && !draft.text.trimmed.isEmpty {
                Button {
                    showSubject = true
                    focus = .subject
                } label: {
                    Text(verbatim: "Subject · " + draft.conversationSubject).lineLimit(1)
                        .font(.callout).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Set a different email subject")
            }
            mentions
        }
        .transition(.identity)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if m.db.mailboxes.count > 1 {
                    Picker("From", selection: $draft.from) {
                        ForEach(m.db.mailboxes) { box in Text(verbatim: box.email).tag(box.email) }
                    }.labelsHidden().pickerStyle(.menu).controlSize(.small).frame(maxWidth: 240).help(draft.from)
                } else if let from = m.db.mailboxes.first?.email {
                    Text(verbatim: from).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).frame(maxWidth: 180)
                }
            }.sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button(draft.isEmpty ? "Cancel" : "Save & Close", action: saveAndClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    @ViewBuilder private var mentions: some View {
        if focus == .body, draft.record.update == nil {
            let thread = m.db.threadID(for: draft).flatMap(m.lookup)
            MentionPicker(
                m: m, account: draft.from, recipients: messageRecipients,
                conversation: thread.map { m.db.conversation(for: $0) },
                text: draft.text, selection: selection.value
            ) { person, text, caret in
                do {
                    try draft.addMention(person, people: m.db.people)
                    draft.text = text
                    selection.value = TextSelection(insertionPoint: caret)
                    focus = .body
                } catch { warning = error.localizedDescription }
            }
        }
    }

    private func messageBar(_ first: OutgoingMessage?) -> some View {
        let text = first.map { m.nextMessage(after: $0) } ?? $draft.text
        let disabled =
            sending || cleanup.running || recipients.isEmpty || text.wrappedValue.trimmed.isEmpty
            || editRecipients != nil
        return HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Button("Attach Files…", systemImage: "paperclip", action: attach)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                if draft.subject.isEmpty {
                    Button(showSubject ? "Hide Subject" : "Add Subject", systemImage: "textformat") {
                        showSubject.toggle()
                        focus = showSubject ? .subject : .body
                    }
                }
                moreActions
            } label: {
                Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                    .frame(width: 36, height: 36).contentShape(.circle)
            }.menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle).padding(.bottom, 5)
                .accessibilityLabel("Message options").help("Add a subject, Cc, attachments or requests")
                .disabled(first != nil)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if first == nil && (showSubject || !draft.subject.isEmpty) {
                        TextField(
                            draft.text.trimmed.isEmpty ? "Subject" : draft.conversationSubject, text: $draft.subject
                        )
                        .accessibilityLabel("Subject").font(.callout.weight(.medium)).focused($focus, equals: .subject)
                        .onSubmit { focus = .body }
                        Divider()
                    }
                    MessageEditor(
                        placeholder: "Message", text: text, selection: $selection,
                        lines: first != nil || draft.record.asks.isEmpty ? 1...6 : 1...3
                    )
                    .mentionColors(
                        text: text.wrappedValue, recipients: messageRecipients,
                        people: draft.from.isEmpty ? Samples.members : m.db.people, focused: focus == .body
                    )
                    .focused($focus, equals: .body).lineSpacing(3)
                }.textFieldStyle(.plain).padding(.vertical, 4)
                CleanupButton(cleanup: cleanup, preferences: m.db.preferences, text: text, selection: $selection.value)
                    .padding(.bottom, 2)
                SendButton(help: "Send with Gmail", action: send) {
                    SendArrow(disabled: disabled)
                }
                .buttonStyle(.plain).disabled(disabled)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22).strokeBorder(
                    focus == .body || focus == .subject ? Color.accentColor.opacity(0.6) : Color.rule
                ).allowsHitTesting(false)
            }
        }
    }

    private var fullReply: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reply").font(.title3.weight(.semibold))
                Spacer()
                Image(systemName: "envelope")
                Text(draft.from).foregroundStyle(Color.dim)
            }.padding(.bottom, 16)
            pendingSend.padding(.bottom, 10)
            Divider()
            Group {
                addressRow("To", text: $draft.to, field: .to)
                if showCc || !draft.cc.isEmpty { addressRow("Cc", text: $draft.cc, field: .cc) }
            }.disabled(draft.record.update != nil)
            HStack {
                Text("Subject").foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                TextField("Subject", text: $draft.subject).textFieldStyle(.plain).font(.body.weight(.medium))
                    .focused($focus, equals: .subject).disabled(true)
                    .onSubmit { focus = .body }
            }.frame(height: 38)
            Divider()
            if let change = draft.record.update {
                Text(change.action.label + " · " + change.ask.title).font(.callout.weight(.medium)).foregroundStyle(
                    Color.sun
                ).padding(.top, 10)
            }
            TextEditor(text: $draft.text, selection: $selection.editor)
                .mentionColors(
                    text: draft.text, recipients: messageRecipients,
                    people: draft.from.isEmpty ? Samples.members : m.db.people, focused: focus == .body
                )
                .focused($focus, equals: .body).scrollContentBackground(.hidden)
                .font(.system(size: 15)).lineSpacing(4).padding(.vertical, 12)
                .frame(minHeight: 88)
            mentions
            draftExtras
            if let id = m.db.threadID(for: draft), let current = m.lookup(id),
                current.revision != draft.revision
            {
                HStack {
                    Text("A newer message arrived. Review the conversation first.").foregroundStyle(Color.sun)
                    Button("View thread") {
                        m.db.keep(draft)
                        dismiss()
                        m.open(current.id)
                    }
                    Button("Use latest reply") {
                        do {
                            let fresh = try MailDraft(reply: current, from: draft.from, all: false)
                            if draft.record.update == nil {
                                draft.parent = fresh.parent
                                draft.references = fresh.references
                            }
                            draft.revision = fresh.revision
                            draft.subject = fresh.subject
                        } catch { warning = error.localizedDescription }
                    }
                }
            }
            issue
            cleanup.issue
            Divider()
            HStack {
                let blank = draft.isBlankReply(to: m.db.threadID(for: draft).flatMap(m.lookup))
                Button(blank ? "Cancel" : "Save & Close", action: saveAndClose).keyboardShortcut(.cancelAction)
                Button("Attach", systemImage: "paperclip", action: attach)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                if draft.record.update == nil {
                    Menu {
                        moreActions
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }.fixedSize()
                }
                CleanupButton(
                    cleanup: cleanup, preferences: m.db.preferences, text: $draft.text, selection: $selection.value)
                Spacer()
                if m.db.mailboxes.isEmpty { connectGmail }
                SendButton(help: "Send with Gmail", action: send) { Text("Send") }
                    .buttonStyle(.borderedProminent).disabled(sending || cleanup.running)
            }.padding(.top, 15)
        }.padding(22).frame(width: 740, height: 536).background(Color.paper)
    }

    @ViewBuilder private var pendingSend: some View {
        if let pending = m.pendingSend, pending.message.id != draft.id {
            UndoSendBar(pending: pending) {
                m.db.keep(draft)
                m.composing = nil
                m.undoSend(pending.id)
            }
        }
    }

    @ViewBuilder private var draftExtras: some View {
        if !draft.record.asks.isEmpty {
            Divider()
            Text("Everyone on this email can read all requests.").font(.callout).foregroundStyle(.secondary)
                .padding(.top, 6)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach($draft.record.asks) { $ask in
                        let id = ask.id
                        AskField(ask: $ask, addresses: recipients) {
                            draft.record.asks.removeAll { $0.id == id }
                        }
                    }
                }
            }.frame(height: min(draft.thread == nil ? 68 : 112, CGFloat(draft.record.asks.count) * 36)).padding(
                .vertical, 8)
        }
        if !draft.files.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(draft.files) { file in
                        Button {
                            draft.files.removeAll { $0.id == file.id }
                        } label: {
                            Label(file.name, systemImage: "xmark.circle")
                        }.help("Remove attachment")
                    }
                }
            }.padding(.bottom, 10)
        }
    }

    @ViewBuilder private var issue: some View {
        if let warning {
            ScrollView {
                Text(warning).font(.callout).foregroundStyle(Color.sun).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 48).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func focusCc() {
        showCc = true
        if draft.thread == nil { editRecipients = .cc } else { focus = .cc }
    }

    @ViewBuilder private var moreActions: some View {
        if draft.cc.isEmpty {
            Button(showCc ? "Hide Cc" : "Add Cc") {
                if showCc {
                    showCc = false
                    if editRecipients == .cc { editRecipients = .to }
                } else {
                    focusCc()
                }
            }.keyboardShortcut("c", modifiers: [.command, .shift])
        }
        Button {
            addRequest()
        } label: {
            Label("Add request", systemImage: "plus.circle")
        }
        .help("Select message text first to use it as the request")
        .disabled(draft.record.asks.count >= 12)
        Button {
            do {
                suggestions = try RequestSuggestions(
                    draft: draft, people: m.db.people, preferences: m.db.preferences)
            } catch { warning = error.localizedDescription }
        } label: {
            Label("Suggest requests…", systemImage: "sparkles")
        }.disabled(draft.record.asks.count >= 12)
    }

    private var connectGmail: some View {
        Button("Connect Gmail") {
            m.db.keep(draft)
            m.save()
            closeEditor()
            m.showSettings(.connections)
        }
    }

    private func saveAndClose() {
        m.db.keep(draft)
        m.save()
        closeEditor()
    }

    private func closeEditor() {
        if draft.thread == nil { m.leaveNewMessage() } else { dismiss() }
    }

    private var sending: Bool { m.delivery != nil }

    private func send(archive: Bool) {
        do {
            var sending = draft
            if draft.thread == nil { sending.subject = draft.conversationSubject }
            try m.queueSend(sending, archive: archive)
            if draft.thread == nil {
                m.previewSendID = draft.id
                selection.value = nil
                focus = archive ? nil : .body
            }
            m.composing = nil
        } catch { warning = error.localizedDescription }
    }

    private func addressPreview(_ text: String, field: Field) -> String? {
        guard let addresses = try? Address.resolve(text, people: m.db.people) else { return nil }
        let thread = m.db.threadID(for: draft).flatMap(m.lookup)
        let labels = addresses.map { email in
            guard field == .to, let name = m.toName(for: email, account: draft.from, thread: thread) else {
                return email
            }
            return "\(name) <\(email)>"
        }
        guard labels != addresses || text.contains(/(?:^|[,;\s])@/) else { return nil }
        return labels.joined(separator: ", ")
    }

    private func addressRow(_ title: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                TextField(field == .to ? "Email address or @handle" : "Optional", text: text)
                    .textFieldStyle(.plain).focused($focus, equals: field)
                    .onSubmit { focus = .subject }
                Menu {
                    if m.db.people.isEmpty { Text("Add contacts in People") }
                    ForEach(m.db.people) { person in
                        Button("@\(person.handle) · \(person.email)") {
                            let current = text.wrappedValue.trimmed
                            text.wrappedValue =
                                current + (current.isEmpty || current.hasSuffix(",") ? "" : ", ") + person.email
                        }
                    }
                } label: {
                    Image(systemName: "person.crop.circle.badge.plus")
                }.fixedSize()
            }.frame(height: 38)
            if let emails = addressPreview(text.wrappedValue, field: field) {
                Text(verbatim: emails).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).padding(.leading, 64)
                    .padding(.bottom, 8).help(emails)
            }
            if focus == field, let last = text.wrappedValue.last, !last.isWhitespace, last != ",", last != ";" {
                let search = RecipientSearch(
                    text.wrappedValue, people: m.db.people, contacts: m.photos.google[draft.from]?.contacts ?? [],
                    history: history, otherField: field == .to ? draft.cc : draft.to)
                if search.query.count > 1 || search.query.hasPrefix("@") {
                    ForEach(search.matches.prefix(4)) { person in
                        Button {
                            text.wrappedValue = search.completing(person) + ", "
                        } label: {
                            HStack {
                                if let handle = person.handle, let kind = person.kind {
                                    Text(handle).fontWeight(.medium)
                                    Text(person.name).foregroundStyle(Color.dim)
                                    Text(kind.rawValue).font(.caption).foregroundStyle(Color.faint)
                                } else {
                                    ContactAvatar(name: person.name, email: person.email, size: 22)
                                    Text(person.name)
                                }
                                Spacer()
                                if person.name != person.email { Text(person.email).foregroundStyle(.secondary) }
                            }.lineLimit(1).truncationMode(.middle).padding(.horizontal, 9).frame(height: 29)
                        }.buttonStyle(Hover()).padding(.leading, 56)
                    }
                }
            }
            Divider()
        }
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        do {
            var total = draft.files.reduce(0, { $0 + $1.data.count })
            let files = try panel.urls.map { url in
                let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard attrs.isRegularFile == true, let size = attrs.fileSize, size <= 18_000_000 - total else {
                    throw Problem("Choose regular files totaling at most 18 MB.")
                }
                total += size
                return MailFile(name: url.lastPathComponent, data: try Data(contentsOf: url))
            }
            draft.files += files
        } catch { warning = error.localizedDescription }
    }
}
