import DaybreakCore
import SwiftUI

struct TrackedRequestsView: View {
    @Bindable var m: Model
    @State private var query = ""
    @State private var exportSheet = false

    var body: some View {
        let entries = m.overview.trackedEntries.filter { entry in
            guard (entry.section == .history) == m.route.history else { return false }
            guard !query.isEmpty else { return true }
            let text = [entry.title, entry.detail, entry.person, m.lookup(entry.itemID)?.title ?? ""].joined(
                separator: " ")
            return text.localizedCaseInsensitiveContains(query)
        }
        let groups = Dictionary(grouping: entries, by: \.section)
        let exportable = entries.filter { !$0.request.privateOnly && m.lookup($0.itemID)?.sample == false }
        VStack(spacing: 0) {
            if entries.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? (m.route.history ? "No outcomes yet" : "You’re all caught up") : "No results",
                    systemImage: "checkmark.circle",
                    description: Text(
                        m.route.history
                            ? "Completed requests stay with the original conversation."
                            : "Track an email privately or add a request to a new message."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach([TrackedEntry.Section.yourTurn, .waiting, .history], id: \.self) { section in
                            if let group = groups[section] {
                                HStack(spacing: 7) {
                                    Text(section.rawValue).font(.system(size: 15, weight: .semibold))
                                    Text(String(group.count)).font(.callout).foregroundStyle(Color.faint)
                                }.padding(.leading, 12).padding(.top, 25).padding(.bottom, 8)
                                ForEach(group) { entry in
                                    if let item = m.lookup(entry.itemID) {
                                        trackedRow(entry, item: item)
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth: 790).padding(.horizontal, 24).padding(.bottom, 25).frame(maxWidth: .infinity)
                }
            }
        }.toolbar {
            ToolbarItemGroup(placement: .automatic) {

                TextField("Find a request", text: $query).textFieldStyle(.roundedBorder).frame(width: 170)
                Picker("Show", selection: $m.route.history) {
                    Text("Open").tag(false)
                    Text("History").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 145)
                if m.db.driveAccount?.canCreate == true {
                    Button("Export to Google Sheets…", systemImage: "tablecells") { exportSheet = true }
                        .disabled(exportable.isEmpty)
                        .help(
                            "Export filtered requests to Google Sheets. Private and sample requests stay on this Mac.")
                }
            }
        }
        .sheet(isPresented: $exportSheet) {
            NewDriveFile(
                m: m, kind: .sheet, title: m.route.history ? "Request history" : "Open requests",
                content: TrackedEntry.spreadsheet(exportable) ?? "")
        }
    }

    private func trackedRow(_ entry: TrackedEntry, item: Item) -> some View {
        let icon =
            switch entry.section {
            case .yourTurn: "arrowshape.turn.up.left"
            case .waiting: "clock"
            case .history: "checkmark"
            }
        let color: Color =
            switch entry.section {
            case .yourTurn: .discussionInk
            default: .dim
            }
        let contact = (item.sample ? Samples.members : m.db.people).first { $0.email == entry.person }
        return HStack(spacing: 6) {
            Button {
                m.open(item.id)
            } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(color)
                        .frame(width: 34, height: 34).background(color.opacity(0.09), in: .circle)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.title).font(.system(size: 14.5, weight: .medium))
                        HStack(spacing: 5) {
                            if entry.request.privateOnly { Image(systemName: "lock") }
                            Text(contact?.name ?? entry.person).help(entry.person)
                            if contact?.kind == .agent { Text("· Agent") }
                            if item.title != entry.title { Text("· " + item.title) }
                            if item.sample { Text("· Sample") }
                        }.font(.callout).foregroundStyle(Color.faint).lineLimit(1)
                        if !entry.detail.isEmpty {
                            Text(entry.detail).foregroundStyle(Color.dim).lineLimit(2)
                        }
                    }
                    Spacer()
                    if entry.section == .history {
                        Text(entry.request.status.rawValue).foregroundStyle(Color.dim)
                    } else if let due = entry.request.ask.due {
                        Text("Due " + due).foregroundStyle(due < Ask.day.string(from: .now) ? Color.sun : Color.dim)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.faint)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.buttonStyle(Hover())
        }.background(alignment: .bottom) { Divider().padding(.leading, 60) }
    }
}

struct SampleResolution: View {
    let m: Model
    let itemID: String
    let request: TrackedRequest
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Button("Resolve…") { editing = true }
            .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Record a decision").font(.headline)
                    Text(request.ask.title)
                    TextField("What did you decide?", text: $text, axis: .vertical).lineLimit(2...5)
                    Text("Sample only. This stays on your Mac.").font(.callout).foregroundStyle(Color.dim)
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }
                        Button("Resolve") {
                            m.edit(itemID) { item in
                                do { try item.resolveSample(request, text: text) } catch {
                                    m.error = error.localizedDescription
                                }
                            }
                            editing = false
                        }.buttonStyle(.borderedProminent).disabled(text.trimmed.isEmpty)
                    }
                }.padding(18).frame(width: 350)
            }
    }
}
