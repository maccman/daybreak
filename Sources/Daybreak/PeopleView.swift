import AppKit
import DaybreakCore
import SwiftUI

struct PeopleView: View {
    let m: Model
    @State private var selected: Identity?
    @State private var query = ""
    @State private var importing: [Identity]?
    @State private var removing: Identity?
    var body: some View {
        VStack(spacing: 0) {
            Header(m: m) {
                Menu {
                    Button("Import Directory…") { load() }
                    Button("Export Directory…") { export() }.disabled(m.db.people.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.fixedSize()
                Button("Add Person") { selected = Identity() }.buttonStyle(.borderedProminent)
            }
            Divider()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                TextField("Search names, handles and email addresses", text: $query).textFieldStyle(.plain)
            }.padding(18)
            Divider()
            if m.db.people.isEmpty {
                ContentUnavailableView {
                    Label("Everyone you work with", systemImage: "person.2")
                } description: {
                    Text("Add people, agents and group addresses. Type @ in a new message to find them.")
                } actions: {
                    Button("Import Directory…") { load() }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(
                            m.db.people.filter { person in
                                query.isEmpty
                                    || [person.name, person.email, "@" + person.handle, person.kind.rawValue].joined(
                                        separator: " "
                                    ).localizedCaseInsensitiveContains(query)
                            }
                        ) { person in
                            HStack(spacing: 12) {
                                Image(
                                    systemName: person.kind == .agent
                                        ? "cpu"
                                        : person.kind == .group
                                            ? "person.2" : person.kind == .role ? "briefcase" : "person"
                                )
                                .frame(width: 34, height: 34).background(Color.shell, in: .circle)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(person.name).fontWeight(.medium)
                                    Text("@" + person.handle).foregroundStyle(Color.dim)
                                }.frame(minWidth: 150, alignment: .leading)
                                Text(person.kind.rawValue).font(.caption).padding(5).background(
                                    Color.shell, in: .capsule)
                                Text(person.email).textSelection(.enabled).foregroundStyle(Color.dim)
                                Spacer()
                                Button("Message") { m.compose(address: person.email) }
                                Menu {
                                    Button("Edit…") { selected = person }
                                    Button("Remove…", role: .destructive) { removing = person }
                                } label: {
                                    Image(systemName: "ellipsis")
                                }.fixedSize()
                            }.padding(.horizontal, 22).padding(.vertical, 12)
                            Divider()
                        }
                    }
                }
            }
        }
        .sheet(item: $selected) { person in ContactEditor(m: m, person: person, old: person.handle) }
        .alert(
            "Import \(importing?.count ?? 0) contacts?",
            isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }), presenting: importing
        ) { people in
            Button("Add Contacts") {
                do {
                    m.db.directory = try Identity.validated(m.db.people + people)
                    m.save()
                } catch { m.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("These contacts will be added on this Mac. Only import directories you trust.")
        }
        .alert(
            "Remove this contact?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { person in
            Button("Remove", role: .destructive) {
                m.db.directory?.removeAll { $0.handle == person.handle }
                m.save()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
    func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let people = try Identity.validated(JSONDecoder().decode([Identity].self, from: Data(contentsOf: url)))
            _ = try Identity.validated(m.db.people + people)
            importing = people
        } catch { m.error = error.localizedDescription }
    }
    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Daybreak People.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(m.db.people).write(to: url, options: .atomic)
        } catch { m.error = error.localizedDescription }
    }
}

struct ContactEditor: View {
    let m: Model
    @State var person: Identity
    let old: String
    @Environment(\.dismiss) var dismiss
    @State var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(old.isEmpty ? "New contact" : "Edit contact").font(.title2.weight(.medium))
            TextField("Display name", text: $person.name)
            TextField("@handle", text: $person.handle)
            TextField("Email address", text: $person.email)
            Picker("Type", selection: $person.kind) {
                ForEach(Identity.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text("A label helps you recognize a recipient. Delivery uses their email address.").font(.callout)
                .foregroundStyle(Color.dim)
            if let issue { Text(issue).foregroundStyle(Color.sun) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        m.db.directory = try Identity.validated(m.db.people.filter { $0.handle != old } + [person])
                        m.save()
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).frame(width: 410).padding(24)
    }
}
