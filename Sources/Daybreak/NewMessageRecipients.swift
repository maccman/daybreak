import DaybreakCore
import SwiftUI

struct NewMessageRecipients: View {
    typealias Field = ComposeView.Field
    let m: Model
    @Binding var to: String
    @Binding var cc: String
    @Binding var showCc: Bool
    @Binding var edit: Field?
    var focus: FocusState<Field?>.Binding
    let next: Field
    @State private var highlighted: String?

    private var editing: Field { focus.wrappedValue == .cc ? .cc : .to }

    private func finishAddress() {
        guard let targets = try? Address.resolve(to, people: m.db.people), !targets.isEmpty else {
            focus.wrappedValue = .to
            return
        }
        guard (try? Address.resolve(cc, people: m.db.people)) != nil else {
            focus.wrappedValue = .cc
            return
        }
        focus.wrappedValue = next
    }

    var body: some View {
        Group {
            if edit == nil, focus.wrappedValue != .to, focus.wrappedValue != .cc,
                let targets = try? Address.resolve(to, people: m.db.people), !targets.isEmpty,
                let copies = try? Address.resolve(cc, people: m.db.people)
            {
                addressed(to: targets, cc: copies)
            } else {
                picker
                    // The field has to be mounted before SwiftUI can give it focus.
                    .task(id: edit) {
                        if let edit { focus.wrappedValue = edit }
                    }
                    .onChange(of: focus.wrappedValue) { _, field in
                        if field == .subject || field == .body {
                            edit = nil
                            showCc = false
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var picker: some View {
        let field = editing == .cc ? $cc : $to
        let search = RecipientSearch(field.wrappedValue, people: m.db.people, contacts: m.photos.contacts)
        let includesCc = showCc || !cc.isEmpty
        return VStack(spacing: 8) {
            address("To", text: $to, field: .to, search: search)
            if includesCc { address("Cc", text: $cc, field: .cc, search: search) }
            if search.matches.isEmpty {
                emptySearch(search.query)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(search.matches) { person in
                                Button {
                                    field.wrappedValue = search.completing(person)
                                    finishAddress()
                                } label: {
                                    contact(person.name, person.email, kind: person.kind) {
                                        if let handle = person.handle {
                                            Text(handle).foregroundStyle(.secondary).lineLimit(1)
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
        .onChange(of: field.wrappedValue) { highlighted = nil }
        .onChange(of: editing) { highlighted = nil }
    }

    private func address(_ title: String, text: Binding<String>, field: Field, search: RecipientSearch) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary).fontWeight(.medium)
            TextField("Name, email or @handle", text: text)
                .textFieldStyle(.plain).font(.system(size: 14)).accessibilityLabel(title)
                .focused(focus, equals: field)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    let matches = search.matches
                    guard !matches.isEmpty else { return .ignored }
                    let index = matches.firstIndex { $0.id == highlighted } ?? -1
                    let offset = key.key == .upArrow ? -1 : 1
                    highlighted = matches[min(matches.count - 1, max(0, index + offset))].id
                    return .handled
                }
                .onSubmit {
                    if let match = search.matches.first(where: { $0.id == highlighted }) {
                        text.wrappedValue = search.completing(match)
                    } else if !search.query.isEmpty
                        && (try? Address.resolve(text.wrappedValue, people: m.db.people)) == nil
                    {
                        guard search.matches.count == 1, let match = search.matches.first else {
                            highlighted = search.matches.first?.id
                            return
                        }
                        text.wrappedValue = search.completing(match)
                    }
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
            if !showCc && cc.isEmpty && field == .to {
                Button("Cc") {
                    showCc = true
                    edit = .cc
                }.buttonStyle(.link).help("Add Cc")
            }
        }
        .padding(.horizontal, 14).frame(height: 38)
        .background(.quaternary.opacity(0.6), in: .capsule)
    }

    private func emptySearch(_ query: String) -> some View {
        let valid = (try? Address.resolve(query, people: m.db.people))?.first
        return VStack(spacing: 8) {
            if let valid {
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

    @ViewBuilder
    private func addressed(to: [String], cc: [String]) -> some View {
        if to.count == 1 && cc.isEmpty {
            let email = to[0]
            let person = m.db.people.first { $0.email == email }
            let name = person?.name ?? m.photos.name(email) ?? email
            Button {
                edit = .to
            } label: {
                VStack(spacing: 6) {
                    ContactAvatar(name: name, email: email, agent: person?.kind == .agent, size: 72)
                        .padding(.bottom, 6)
                    HStack(spacing: 6) {
                        Text(name).font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }
                    if name != email {
                        Text(verbatim: email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help("Edit recipients · " + email).accessibilityHint("Edit recipients")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    recipients(to, title: "To", field: .to)
                    recipients(cc, title: "Cc", field: .cc)
                }
            }
        }
    }

    private func recipients(_ addresses: [String], title: String, field: Field) -> some View {
        ForEach(addresses, id: \.self) { email in
            let person = m.db.people.first { $0.email == email }
            Button {
                edit = field
            } label: {
                contact(person?.name ?? m.photos.name(email) ?? email, email, kind: person?.kind) {
                    Text(title).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(Hover()).help("Edit recipients · " + email)
        }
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
