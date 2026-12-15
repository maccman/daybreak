import AppKit
import DaybreakCore
import SwiftUI

struct ComposeView: View {
    let m: Model
    @State var draft: MailDraft
    @State var warning: String?
    @State private var review: MailDraft?
    @State private var suggestions: RequestSuggestions?
    @State private var showCc = false
    @State private var selection: TextSelection?
    private var recipients: [String] { (try? Address.resolve(draft.to, people: m.db.people)) ?? [] }
    private func addRequest() {
        var title = ""
        if let selection, case .selection(let range) = selection.indices {
            title = String(draft.text[range]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(review == nil ? (draft.thread == nil ? "New message" : "Reply") : "Review message")
                    .font(.title3.weight(.semibold))
                Spacer()
                Image(systemName: "envelope")
                Text(m.db.mailbox?.email ?? "Local draft").foregroundStyle(Color.dim)
            }.padding(.bottom, 16)
            Divider()
            if let review {
                MailReview(draft: review)
            } else {
                Group {
                    addressRow("To", text: $draft.to, field: .to)
                    if showCc || !draft.cc.isEmpty { addressRow("Cc", text: $draft.cc, field: .cc) }
                }.disabled(draft.record.update != nil)
                HStack {
                    Text("Subject").foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                    TextField("Subject", text: $draft.subject).textFieldStyle(.plain).font(.body.weight(.medium))
                        .focused($focus, equals: .subject).disabled(draft.thread != nil)
                        .onSubmit { focus = .body }
                }.frame(height: 38)
                Divider()
                if let change = draft.record.update {
                    Text(change.action.label + " · " + change.ask.title).font(.callout.weight(.medium)).foregroundStyle(
                        Color.sun
                    ).padding(.top, 10)
                }
                TextEditor(text: $draft.text, selection: $selection)
                    .focused($focus, equals: .body).scrollContentBackground(.hidden)
                    .font(.system(size: 15)).lineSpacing(4).padding(.vertical, 12)
                    .frame(minHeight: 88)
                if !draft.record.asks.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach($draft.record.asks) { $ask in
                                let id = ask.id
                                AskField(ask: $ask, addresses: recipients) {
                                    draft.record.asks.removeAll { $0.id == id }
                                }
                            }
                        }
                    }.frame(height: min(112, CGFloat(draft.record.asks.count) * 36)).padding(.vertical, 8)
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
            if let thread = draft.thread, let current = m.db.items.first(where: { $0.id == "gmail:" + thread }),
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
                            review = nil
                        } catch { warning = error.localizedDescription }
                    }
                }
            }
            if let warning {
                Text(warning).foregroundStyle(Color.sun).font(.callout).padding(.vertical, 8).textSelection(.enabled)
            }
            Divider()
            HStack {
                if let review {
                    Button("Back") {
                        self.review = nil
                        warning = nil
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Send with Gmail") {
                        do {
                            try m.post(draft, reviewed: review)
                            dismiss()
                        } catch { warning = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        .disabled(m.posting != nil || m.checking != nil)
                } else {
                    Button("Save & Close") {
                        m.db.keep(draft)
                        m.save()
                        dismiss()
                    }.keyboardShortcut(.cancelAction)
                    Button {
                        attach()
                    } label: {
                        Label("Attach", systemImage: "paperclip")
                    }
                    if draft.record.update == nil {
                        Menu {
                            if draft.cc.isEmpty {
                                Button(showCc ? "Hide Cc" : "Add Cc") {
                                    showCc.toggle()
                                    if showCc { focus = .cc }
                                }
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
                        } label: {
                            Label("More", systemImage: "ellipsis.circle")
                        }.fixedSize()
                    }
                    Spacer()
                    if !m.db.accounts.contains(.gmail) {
                        Button("Connect Gmail") {
                            m.db.keep(draft)
                            m.save()
                            dismiss()
                            m.showSettings(.connections)
                        }
                    }
                    Button("Review") {
                        do {
                            review = try m.prepare(draft)
                            warning = nil
                        } catch { warning = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                }
            }.padding(.top, 15)
        }.padding(22).frame(width: 740, height: 536).background(Color.paper)
            .interactiveDismissDisabled()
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
            .onAppear { focus = draft.to.isEmpty ? .to : (draft.subject.isEmpty ? .subject : .body) }
            .onChange(of: draft) { _, value in
                m.db.keep(value)
                warning = nil
            }
    }

    private func addressRow(_ title: String, text: Binding<String>, field: Field) -> some View {
        let needle = text.wrappedValue.split(whereSeparator: { $0 == "," || $0 == " " }).last.map(String.init) ?? ""
        let matches = m.db.people.filter { ("@" + $0.handle).hasPrefix(needle.lowercased()) }
        return VStack(alignment: .leading, spacing: 0) {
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
            if focus == field && needle.count > 1 && !needle.hasPrefix("@") && text.wrappedValue.hasSuffix(needle) {
                let results = m.photos.contacts.lazy.filter {
                    $0.name.localizedCaseInsensitiveContains(needle)
                        || $0.email.localizedCaseInsensitiveContains(needle)
                }
                ForEach(Array(results.prefix(4))) { person in
                    Button {
                        text.wrappedValue = String(text.wrappedValue.dropLast(needle.count)) + person.email + ", "
                    } label: {
                        HStack {
                            ContactAvatar(name: person.name, email: person.email, size: 22)
                            Text(person.name)
                            Spacer()
                            Text(person.email).foregroundStyle(.secondary)
                        }.padding(.horizontal, 9).frame(height: 29)
                    }.buttonStyle(Hover()).padding(.leading, 56)
                }
            }
            if focus == field && needle.hasPrefix("@") && text.wrappedValue.hasSuffix(needle) {
                ForEach(matches.prefix(4)) { person in
                    Button {
                        text.wrappedValue = String(text.wrappedValue.dropLast(needle.count)) + person.email + ", "
                    } label: {
                        HStack {
                            Text("@" + person.handle).fontWeight(.medium)
                            Text(person.name).foregroundStyle(Color.dim)
                            Text(person.kind.rawValue).font(.caption).foregroundStyle(Color.faint)
                            Spacer()
                            Text(person.email).foregroundStyle(Color.dim)
                        }.padding(.horizontal, 9).frame(height: 29)
                    }.buttonStyle(Hover()).padding(.leading, 56)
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

struct MailReview: View {
    let draft: MailDraft
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(draft.subject).font(.title2.weight(.medium))
                LabeledContent("To", value: draft.to)
                if !draft.cc.isEmpty { LabeledContent("Cc", value: draft.cc) }
                Divider()
                Text(draft.body).frame(maxWidth: .infinity, alignment: .leading).lineSpacing(3)
                ForEach(draft.files) { file in
                    Label(
                        file.name + " · "
                            + ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file),
                        systemImage: "paperclip")
                }
            }.padding(.vertical, 18).textSelection(.enabled)
        }
    }
}
