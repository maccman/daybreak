import AppKit
import DaybreakCore
import SwiftUI

struct ComposeView: View {
    let m: Model
    @State var draft: MailDraft
    @State var warning: String?
    @State private var review: MailDraft?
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
                addressRow("To", text: $draft.to, field: .to)
                addressRow("Cc", text: $draft.cc, field: .cc)
                HStack {
                    Text("Subject").foregroundStyle(Color.dim).frame(width: 56, alignment: .leading)
                    TextField("Subject", text: $draft.subject).textFieldStyle(.plain).font(.body.weight(.medium))
                        .focused($focus, equals: .subject).disabled(draft.thread != nil)
                        .onSubmit { focus = .body }
                }.frame(height: 38)
                Divider()
                TextEditor(text: $draft.text)
                    .focused($focus, equals: .body).scrollContentBackground(.hidden)
                    .font(.system(size: 15)).lineSpacing(4).padding(.vertical, 12)
                    .frame(minHeight: 88)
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
                            draft.parent = fresh.parent
                            draft.references = fresh.references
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
                    Spacer()
                    if !m.db.accounts.contains(.gmail) {
                        Button("Connect Gmail") {
                            m.db.keep(draft)
                            m.save()
                            dismiss()
                            m.navigate(Route(page: .connections))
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
        }.padding(22).frame(width: 680, height: 524).background(Color.paper)
            .interactiveDismissDisabled()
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
                Text(draft.text).frame(maxWidth: .infinity, alignment: .leading).lineSpacing(3)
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
