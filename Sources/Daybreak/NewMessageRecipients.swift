import DaybreakCore
import SwiftUI

extension Model {
    func savedName(for email: String, account: String) -> String? {
        db.people.first { $0.email == email }?.name ?? photos.google[account]?.names[email]
    }

    func toName(for email: String, account: String, thread: Item?) -> String? {
        if let saved = savedName(for: email, account: account) {
            return Address.contactName(saved, for: email)
        }
        guard let thread, thread.mailAccount == account, !thread.sample else { return nil }
        return thread.authenticatedName(for: email)
    }

    func conversationName(for item: Item) -> String {
        item.conversationName { savedName(for: $0, account: item.mailAccount ?? "") }
    }

    func recentRecipients(from account: String) -> [String] {
        recentContacts(from: account).map(\.email)
    }

    func recentContacts(from account: String) -> [PhotoContact] {
        let items = recentIDs.compactMap(visibleItem) + Array(rows.prefix(40))
        return items.filter { $0.sample ? account.isEmpty : $0.mailAccount == account }.flatMap { item in
            item.posts.suffix(8).reversed().compactMap { post -> PhotoContact? in
                guard let mail = post.mail, mail.uncertainAudience != true else { return nil }
                if post.mine {
                    guard mail.to.count == 1, let email = mail.to.first else { return nil }
                    return PhotoContact(email: email, name: email)
                }
                return PhotoContact(email: mail.from, name: post.author.singleLine)
            }
        }
    }
}

struct NewMessageRecipients: View {
    typealias Field = ComposeView.Field
    let m: Model
    let from: String
    let history: RecipientHistory
    @Binding var to: String
    @Binding var cc: String
    @Binding var showCc: Bool
    @Binding var edit: Field?
    var focus: FocusState<Field?>.Binding
    let next: Field
    @State private var highlighted: String?
    @State private var recent: [String] = []
    @State private var histories: [Connection: RecipientHistory] = [:]

    private var otherMailboxes: [Mailbox] {
        guard m.db.mailbox(for: from) != nil else { return [] }
        return m.db.mailboxes.filter { $0.email != from }
    }

    private var samples: [PhotoContact] {
        guard m.db.preferences.showSample, m.db.mailboxes.isEmpty else { return [] }
        return Samples.members.map { PhotoContact(email: $0.email, name: $0.name) }
    }

    private func name(_ email: String) -> String {
        m.savedName(for: email, account: from)
            ?? samples.first { $0.email == email }?.name ?? history.names[email] ?? email
    }

    // A suggestion button can take keyboard focus while the user is still editing Cc.
    private var editing: Field {
        switch focus.wrappedValue {
        case .to: .to
        case .cc: .cc
        default: edit ?? .to
        }
    }

    private var includesCc: Bool { showCc || !cc.isEmpty || editing == .cc }

    private var addresses: DraftAddresses { DraftAddresses(to: to, cc: cc, people: m.db.people) }

    private func finishAddress() {
        let addresses = self.addresses
        guard let targets = addresses.to, !targets.isEmpty else {
            focus.wrappedValue = .to
            return
        }
        guard addresses.cc != nil else {
            focus.wrappedValue = .cc
            return
        }
        focus.wrappedValue = next
    }

    var body: some View {
        let addresses = self.addresses
        Group {
            if edit == nil, focus.wrappedValue != .to, focus.wrappedValue != .cc,
                let targets = addresses.to, !targets.isEmpty, let copies = addresses.cc
            {
                addressed(to: targets, cc: copies)
            } else {
                picker
                    // The field has to be mounted before SwiftUI can give it focus.
                    .task(id: edit) {
                        if let edit { focus.wrappedValue = edit }
                    }
                    .onChange(of: focus.wrappedValue) { _, field in
                        switch field {
                        case .to, .cc: edit = field
                        case .subject, .body:
                            edit = nil
                            showCc = false
                        case nil: break
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: from) {
            highlighted = nil
            recent = m.recentRecipients(from: from)
        }
        .task(id: otherMailboxes) {
            // Load independently so the selected mailbox never waits on the others.
            let db = m.db
            var snapshots: [Connection: RecipientHistory] = [:]
            for box in otherMailboxes {
                snapshots[box.id] = await db.recipientHistory(for: box)
                if Task.isCancelled { return }
            }
            histories = snapshots
        }
    }

    private var picker: some View {
        let field = editing == .cc ? $cc : $to
        let search = RecipientSearch(
            field.wrappedValue, people: m.db.people, contacts: (m.photos.google[from]?.contacts ?? []) + samples,
            history: history, otherField: editing == .cc ? to : cc,
            otherHistories: otherMailboxes.compactMap { histories[$0.id] })
        let suggestions = search.query.isEmpty ? search.recent(recent) : []
        let showAgents = editing == .to && to.isEmpty && cc.isEmpty
        let others = search.matches.filter { person in !suggestions.contains { $0.id == person.id } }
        return VStack(spacing: 8) {
            address("To", text: $to, field: .to, search: search)
            if includesCc { address("Cc", text: $cc, field: .cc, search: search) }
            if search.matches.isEmpty && !showAgents {
                emptySearch(search)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if !suggestions.isEmpty {
                                heading("Recent")
                                HStack(alignment: .top, spacing: 6) {
                                    ForEach(suggestions) { person in
                                        Button {
                                            field.wrappedValue = search.completing(person)
                                            finishAddress()
                                        } label: {
                                            VStack(spacing: 8) {
                                                ContactAvatar(
                                                    name: person.name, email: person.email,
                                                    agent: person.kind == .agent, size: 52)
                                                Text(verbatim: person.name).lineLimit(1).font(.body.weight(.medium))
                                                if suggestions.contains(where: {
                                                    $0.id != person.id && $0.name == person.name
                                                }) {
                                                    Text(verbatim: person.email).font(.caption).foregroundStyle(
                                                        .secondary
                                                    )
                                                    .lineLimit(1).truncationMode(.middle)
                                                }
                                            }.frame(maxWidth: 118).padding(.vertical, 9)
                                        }.buttonStyle(Hover(active: highlighted == person.id)).help(person.email)
                                            .id(person.id)
                                    }
                                    if suggestions.count < 4 { Spacer(minLength: 0) }
                                }
                            }
                            if showAgents {
                                heading("Agents")
                                ForEach(Source.agents) { source in
                                    Button {
                                        m.newAgent = source
                                    } label: {
                                        HStack(spacing: 12) {
                                            Mark(source: source, size: 24).frame(width: 36, height: 36)
                                                .background(Color.secondary.opacity(0.08), in: .circle)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(source.rawValue).font(.system(size: 14, weight: .medium))
                                                Text("New agent conversation").font(.callout).foregroundStyle(
                                                    .secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                        }.padding(.horizontal, 10).frame(height: 52)
                                    }.buttonStyle(Hover())
                                }
                            }
                            if !others.isEmpty { heading(search.query.isEmpty ? "Contacts" : "Matches") }
                            ForEach(others) { person in
                                Button {
                                    field.wrappedValue = search.completing(person)
                                    finishAddress()
                                } label: {
                                    contact(person.name, person.email, kind: person.kind) {
                                        if let handle = person.handle {
                                            Text(handle).foregroundStyle(.secondary).lineLimit(1)
                                        } else if let account = person.otherAccount {
                                            Text("In \(account)").font(.callout).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle).help(account)
                                        }
                                    }
                                }.buttonStyle(Hover(active: highlighted == person.id))
                            }
                        }
                    }
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .id(search.query)
                }
            }
        }
        .padding(.top, 6)
        .onChange(of: field.wrappedValue) { highlighted = nil }
        .onChange(of: editing) { highlighted = nil }
        .onDisappear { highlighted = nil }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10).padding(.top, 16).padding(.bottom, 6)
    }

    private func address(_ title: String, text: Binding<String>, field: Field, search: RecipientSearch) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary).fontWeight(.medium)
            TextField("Name, email or @handle", text: text)
                .textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel(title)
                .focused(focus, equals: field)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    let preferred = search.query.isEmpty ? search.recent(recent) : []
                    let matches =
                        preferred + search.matches.filter { person in !preferred.contains { $0.id == person.id } }
                    guard !matches.isEmpty else { return .ignored }
                    let index = matches.firstIndex { $0.id == highlighted } ?? -1
                    let offset = key.key == .upArrow ? -1 : 1
                    highlighted = matches[min(matches.count - 1, max(0, index + offset))].id
                    return .handled
                }
                .onSubmit {
                    guard let completed = search.submitting(highlighted: highlighted) else {
                        highlighted = search.matches.first?.id
                        return
                    }
                    text.wrappedValue = completed
                    finishAddress()
                }
            if let last = text.wrappedValue.last, !last.isWhitespace, last != ",", last != ";",
                let resolved = try? Address.resolve(text.wrappedValue, people: m.db.people), !resolved.isEmpty
            {
                Button("Add another recipient", systemImage: "plus.circle") {
                    text.wrappedValue += ", "
                    focus.wrappedValue = field
                }.labelStyle(.iconOnly).buttonStyle(.link).help("Add another recipient")
            }
            if !includesCc && field == .to {
                Button("Cc") {
                    showCc = true
                    edit = .cc
                }.buttonStyle(.link).help("Add Cc")
            }
        }
        .padding(.horizontal, 14).frame(height: 38)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func emptySearch(_ search: RecipientSearch) -> some View {
        let query = search.query
        return VStack(spacing: 8) {
            if let valid = search.typedAddress {
                Button(action: finishAddress) {
                    contact(valid, valid) { Image(systemName: "return").foregroundStyle(.secondary) }
                }.buttonStyle(Hover())
                Spacer()
            } else {
                Image(
                    systemName: query.isEmpty
                        ? "bubble.left.and.bubble.right.fill" : "person.crop.circle.badge.questionmark"
                )
                .font(.system(size: 38)).symbolRenderingMode(.hierarchical).foregroundStyle(Color.accentColor)
                Text(query.isEmpty ? "Start a conversation" : "No matching contacts").font(.headline)
                Text(
                    query.isEmpty
                        ? "Enter an email address or add contacts in People."
                        : "Enter a full email address to message someone new."
                )
                .foregroundStyle(.secondary)
            }
        }.frame(maxHeight: .infinity)
    }

    private func addressed(to: [String], cc: [String]) -> some View {
        let all = to + cc.filter { !to.contains($0) }
        return VStack(spacing: 0) {
            chips("To", addresses: to, field: .to)
            if !cc.isEmpty { chips("Cc", addresses: cc, field: .cc) }
            Spacer(minLength: 12)
            Button {
                edit = .to
            } label: {
                VStack(spacing: 8) {
                    HStack(spacing: -14) {
                        ForEach(all.prefix(4), id: \.self) { email in
                            let agent = m.db.people.first { $0.email == email }?.kind == .agent
                            ContactAvatar(name: name(email), email: email, agent: agent, size: all.count == 1 ? 80 : 62)
                                .padding(2).background(Color.paper, in: .circle)
                        }
                    }
                    Text(verbatim: all.map(name).joined(separator: ", "))
                        .font(.title2.weight(.semibold)).lineLimit(2)
                    if all.count > 1 || name(to[0]) != to[0] {
                        Text(verbatim: all.joined(separator: "  ·  ")).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.multilineTextAlignment(.center).truncationMode(.middle).contentShape(.rect)
            }.buttonStyle(.plain).help("Edit recipients")
            Spacer(minLength: 12)
        }
    }

    private func chips(_ label: String, addresses: [String], field: Field) -> some View {
        let text = field == .cc ? $cc : $to
        return HStack(spacing: 10) {
            Text(label).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(addresses, id: \.self) { email in
                        HStack(spacing: 6) {
                            Button {
                                edit = field
                            } label: {
                                HStack(spacing: 6) {
                                    ContactAvatar(name: name(email), email: email, size: 22)
                                    Text(verbatim: name(email)).fontWeight(.medium)
                                }
                            }
                            Button("Remove " + email, systemImage: "xmark") {
                                text.wrappedValue = addresses.filter { $0 != email }.joined(separator: ", ")
                                if to.isEmpty { edit = .to }
                            }.labelStyle(.iconOnly).font(.system(size: 10, weight: .semibold))
                        }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                            .padding(.leading, 4).padding(.trailing, 9).frame(height: 30)
                            .background(Color.accentColor.opacity(0.1), in: .capsule).help(email)
                    }
                }
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            Button("Add recipient", systemImage: "plus.circle") {
                text.wrappedValue = addresses.joined(separator: ", ") + ", "
                edit = field
            }.labelStyle(.iconOnly).buttonStyle(.link).font(.system(size: 20))
        }.padding(.horizontal, 4).frame(height: 54).overlay(alignment: .bottom) { Divider() }
    }

    private func contact<Accessory: View>(
        _ name: String, _ email: String, kind: Identity.Kind? = nil, @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 12) {
            ContactAvatar(name: name, email: email, agent: kind == .agent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(name).font(.system(size: 14, weight: .medium))
                    if let kind, kind != .human { Text(kind.rawValue).font(.caption).foregroundStyle(.secondary) }
                }
                if name != email {
                    Text(verbatim: email).font(.callout).foregroundStyle(.secondary)
                }
            }.lineLimit(1).truncationMode(.middle)
            Spacer()
            accessory()
        }.padding(.horizontal, 10).frame(height: 52)
    }
}
