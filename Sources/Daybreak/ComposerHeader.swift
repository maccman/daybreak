import DaybreakCore
import SwiftUI

extension Conversation {
    @MainActor func replyName(for mode: Audience, model: Model) -> String {
        switch mode {
        case .followUp, .external:
            return displayedRecipients(for: mode)?.to.map { email in
                model.toName(for: email, account: account, thread: item)
                    ?? item.posts.last(where: { $0.mail?.from == email })?.author ?? email
            }.joined(separator: ", ") ?? "External recipients"
        case .customer(let id):
            guard let email = customer(for: mode) else { return "Recipient unavailable" }
            return model.toName(for: email, account: account, thread: item)
                ?? item.posts.first(where: { $0.id == id })?.author ?? email
        case .team:
            return "Team"
        }
    }

    @MainActor func placeholder(for mode: Audience, model: Model) -> String {
        if mode == .team { return "Message the team…" }
        return "Reply to \(replyName(for: mode, model: model))…"
    }
}

extension View {
    @ViewBuilder func replyFrom(_ account: String?) -> some View {
        if let account {
            let address = Text(verbatim: "From " + account)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    self
                    address
                }
                VStack(alignment: .leading, spacing: 2) {
                    self
                    address.fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            self
        }
    }
}

struct ComposerHeader: View {
    let m: Model
    let c: Conversation
    let mode: Audience
    let reply: Audience?
    let recipients: ConversationRecipients?
    let sending: Bool
    let review: () -> Void
    let select: (Audience) -> Void
    let cleanup: CleanupButton?
    let claim: () -> Void

    private var earlier: Bool {
        if case .customer = mode { return mode != c.latestReply }
        return false
    }
    private var replyLabel: String {
        if case .external = reply { return "External" }
        return replyAll ? "Reply All" : "Reply"
    }
    private var replyAll: Bool {
        guard let reply, let list = c.displayedRecipients(for: reply) else { return false }
        return !list.cc.isEmpty || !list.bcc.isEmpty
    }

    private var caption: String {
        guard let recipients else { return "Check recipients" }
        if mode == .team {
            if recipients.to.isEmpty { return "Select teammates" }
            return recipients.to.map { email in
                c.members.first(where: { $0.email == email })?.name ?? email
            }.joined(separator: ", ")
        }
        return "To " + c.replyName(for: mode, model: m)
    }

    private var details: String {
        guard let recipients else { return "Check the original email in Gmail" }
        var lines = ["From  \(c.account)", "To  " + recipients.to.joined(separator: ", ")]
        if !recipients.cc.isEmpty { lines.append("Cc  " + recipients.cc.joined(separator: ", ")) }
        if !recipients.bcc.isEmpty { lines.append("Bcc  " + recipients.bcc.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let reply, !c.members.isEmpty {
                    Picker("Audience", selection: Binding(get: { mode }, set: { select($0) })) {
                        Text("\(replyLabel)\(draftMark(reply))").tag(reply)
                            .accessibilityLabel(replyLabel)
                        Text("Team\(draftMark(.team))").tag(Audience.team)
                            .accessibilityLabel("Team")
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                } else if mode == .team {
                    Label("Team only", systemImage: "lock.fill").font(.callout.weight(.medium))
                } else {
                    Label(
                        replyLabel,
                        systemImage: replyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left"
                    )
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary).fixedSize()
                }
                Button(action: review) {
                    HStack(spacing: 6) {
                        if mode == .team && reply != nil { Image(systemName: "lock.fill").font(.caption) }
                        Text(caption).lineLimit(1).truncationMode(.middle)
                        if let recipients {
                            if !recipients.cc.isEmpty {
                                Text("· Cc \(recipients.cc.count)").fixedSize()
                            }
                            if !recipients.bcc.isEmpty { Text("· Bcc \(recipients.bcc.count)").fixedSize() }
                        }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }.font(.callout.weight(.medium)).padding(.horizontal, 4).frame(height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Hover()).help(details).accessibilityValue(details)
                .foregroundStyle(mode == .team ? Color.paired(0x157143, 0x72db9e) : Color.letterBlue)
                .disabled(recipients == nil || sending)
                .replyFrom(m.db.mailboxAddress(for: c.item))
                Spacer(minLength: 0)
                if mode == .team, c.replyOwner == nil, !c.teamRecipients.isEmpty, !c.customers.isEmpty,
                    c.item.text(for: .team).isEmpty
                {
                    Button("I’ll reply", action: claim).buttonStyle(.link).help(
                        "Draft a team message saying you’ll reply")
                }
                cleanup
            }
            if let added = recipients?.added, !added.isEmpty {
                HStack {
                    Label("External", systemImage: "envelope").foregroundStyle(Color.discussionInk)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(added, id: \.self) { email in
                                Button {
                                    remove(email)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(verbatim: email)
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(.plain).disabled(sending).help("Remove " + email)
                            }
                        }
                    }.scrollIndicators(.hidden)
                }.font(.callout).padding(.horizontal, 4)
            }
            if let external = c.externalDraft, let latest = c.latestReply {
                let other = reply == external ? latest : external
                Button(other == external ? "Continue external draft" : "Reply to latest" + draftMark(latest)) {
                    select(other)
                }.buttonStyle(.link).font(.callout)
            }
            if earlier, case .customer(let id) = mode {
                HStack {
                    if let origin = c.item.posts.first(where: { $0.id == id }) {
                        Text("Earlier email · " + origin.readableText).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let latest = c.latestReply {
                        Button("Reply to latest") { select(latest) }.buttonStyle(.link).fixedSize()
                    }
                }.font(.callout).padding(.horizontal, 4)
            }
        }
    }

    private func remove(_ email: String) {
        guard let current = m.lookup(c.item.id), current == c.item else { return }
        do {
            let result = try m.db.conversation(for: current).removing(email, from: mode)
            m.edit(current.id) { $0 = result.item }
            if result.mode != mode { select(result.mode) }
        } catch { m.error = error.localizedDescription }
    }

    private func draftMark(_ option: Audience) -> String {
        mode != option && !c.item.text(for: option).trimmed.isEmpty ? " •" : ""
    }
}

struct RecipientPicker: View {
    let m: Model
    let c: Conversation
    let mode: Audience
    let done: () -> Void
    @State private var selected: Set<String>
    @State private var senderOnly: Bool
    @State private var edited = false
    @Environment(\.dismiss) private var dismiss

    init(m: Model, c: Conversation, mode: Audience, done: @escaping () -> Void) {
        self.m = m
        self.c = c
        self.mode = mode
        self.done = done
        let choices = c.recipients(for: mode)
        let copies = choices.map { $0.cc + $0.bcc } ?? []
        let emails = mode == .team ? c.teamRecipients : copies
        _selected = State(initialValue: Set(emails).intersection(c.members.map(\.email)))
        _senderOnly = State(initialValue: c.displayedRecipients(for: mode)?.senderOnly == true)
    }

    private var candidate: Conversation {
        guard edited && !senderOnly else { return c }
        var item = c.item
        item.teamTo = selected.sorted()
        return Conversation(item: item, linked: c.linked, team: c.members)
    }

    var body: some View {
        let proposed = candidate.recipients(for: mode, senderOnly: senderOnly)
        let all = candidate.recipients(for: mode)
        VStack(alignment: .leading, spacing: 12) {
            if case .customer = mode, let all, senderOnly || !all.cc.isEmpty || !all.bcc.isEmpty {
                Picker("Reply recipients", selection: $senderOnly) {
                    Text("Reply All").tag(false)
                    Text("Sender Only").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if c.recipientsChanged(for: mode) {
                Text("Recipients changed. Check the new addresses before continuing.").foregroundStyle(
                    Color.discussionInk)
            }
            if let proposed {
                let addresses = Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    row("From", [c.account])
                    row("To", proposed.to)
                    row("Cc", proposed.cc)
                    row("Bcc", proposed.bcc)
                }.textSelection(.enabled)
                ViewThatFits(in: .vertical) {
                    addresses.fixedSize(horizontal: false, vertical: true)
                    ScrollView { addresses.frame(maxWidth: .infinity, alignment: .leading) }
                }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Couldn’t verify this reply. Check the original email in Gmail.")
            }
            if !c.members.isEmpty && !senderOnly && !c.item.sample {
                Divider()
                Text("Conversation team").font(.headline)
                Text(
                    "Selected teammates receive team posts and copies of replies to all. Private addresses stay on Bcc."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(c.members) { person in
                            Toggle(
                                isOn: Binding(
                                    get: { selected.contains(person.email) },
                                    set: { include in
                                        edited = true
                                        if include {
                                            selected.insert(person.email)
                                        } else {
                                            selected.remove(person.email)
                                        }
                                    })
                            ) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name + (person.kind == .agent ? " · Agent" : "")).fontWeight(.medium)
                                    Text(person.email).font(.caption).foregroundStyle(Color.dim)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(200, CGFloat(c.members.count) * 47))
            }
            HStack {
                if !c.item.sample && !c.members.isEmpty {
                    Button("People…") {
                        dismiss()
                        m.navigate(Route(page: .people))
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    guard let proposed else { return }
                    m.edit(c.item.id) { item in
                        if edited && !senderOnly { item.teamTo = selected.sorted() }
                        let keepRecipients = senderOnly || !item.text(for: mode).isEmpty
                        item.setRecipients(keepRecipients ? proposed : nil, for: mode)
                    }
                    done()
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(proposed == nil)
            }
        }.padding(18).frame(width: 360)
    }

    @ViewBuilder
    private func row(_ label: String, _ addresses: [String]) -> some View {
        if !addresses.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary).fixedSize()
                Text(verbatim: addresses.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
