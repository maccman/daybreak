import DaybreakCore
import SwiftUI

struct FollowUpMenu: View {
    let m: Model
    let item: Item

    var body: some View {
        if item.canSetFollowUp {
            Menu("Follow-up") {
                ForEach([FollowUp.Section.yourTurn, .waiting], id: \.self) { section in
                    Button {
                        m.setFollowUp(item, to: section)
                    } label: {
                        if item.conversationFollowUp == section {
                            Label(section.rawValue, systemImage: "checkmark")
                        } else {
                            Text(section.rawValue)
                        }
                    }
                }
                if item.conversationFollowUp != nil {
                    Divider()
                    Button("Done") { m.dismissFollowUp(item) }
                }
            }
        }
    }
}

struct FollowUpsView: View {
    @Bindable var m: Model

    private var enabled: Bool {
        !m.db.mailboxes.isEmpty && m.db.preferences.triage != .local
            && m.db.preferences.triageSources?.contains(.gmail) == true
    }

    private var filtered: Bool { !m.route.followUpQuery.trimmed.isEmpty || m.route.filters != .init() }

    var body: some View {
        let entries = m.followUpEntries
        let groups = Dictionary(grouping: entries, by: \.section)
        VStack(spacing: 0) {
            if entries.isEmpty {
                empty
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach([FollowUp.Section.yourTurn, .waiting, .history], id: \.self) { section in
                                if let group = groups[section] {
                                    HStack(spacing: 7) {
                                        Text(section.rawValue).font(.system(size: 15, weight: .semibold))
                                        Text(String(group.count)).font(.callout).foregroundStyle(Color.faint)
                                    }.padding(.leading, 12).padding(.top, 25).padding(.bottom, 8)
                                    ForEach(group) { entry in
                                        if let item = m.lookup(entry.itemID) {
                                            row(entry, item: item).id(entry.id)
                                        }
                                    }
                                }
                            }
                        }.frame(maxWidth: 790).padding(.horizontal, 24).padding(.bottom, 25).frame(maxWidth: .infinity)
                    }
                    .onChange(of: m.selection, initial: true) {
                        if let selected = entries.first(where: { $0.itemID == m.selection }) {
                            reader.scrollTo(selected.id)
                        }
                    }
                }
            }
            if enabled && !m.db.preferences.reviewSentMail && !m.route.history && !filtered {
                Button("Set up automatic follow-ups for sent mail…") { m.showSettings(.triage) }
                    .buttonStyle(.link).font(.callout).padding(.vertical, 14)
            }
        }.toolbar {
            ToolbarItemGroup(placement: .automatic) {
                TextField("Find a follow-up", text: $m.route.followUpQuery)
                    .textFieldStyle(.roundedBorder).frame(width: 170)
                    .onSubmit { if let item = m.active { m.open(item.id) } }
                Picker("Show", selection: $m.route.history) {
                    Text("Open").tag(false)
                    Text("History").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 145)
            }
        }
        .onChange(of: m.route.history) { m.selection = nil }
        .onChange(of: m.route.followUpQuery) { m.selection = nil }
    }

    @ViewBuilder private var empty: some View {
        if filtered {
            ContentUnavailableView {
                Label("No matching follow-ups", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Filters") {
                    m.route.filters = .init()
                    m.route.followUpQuery = ""
                }
            }
        } else if m.route.history {
            ContentUnavailableView(
                "No outcomes yet", systemImage: "checkmark.circle",
                description: Text("Resolved and cancelled requests appear here."))
        } else if enabled {
            ContentUnavailableView(
                m.decisions.count > 0 ? "Checking for follow-ups…" : "You’re all caught up",
                systemImage: "checkmark.circle",
                description: Text("Use Follow-up in a conversation’s menu to add it here."))
        } else {
            ContentUnavailableView {
                Label("No open follow-ups", systemImage: "checklist")
            } description: {
                Text("Use the Follow-up menu in a conversation or enable Gmail triage to find requests automatically.")
            } actions: {
                Button(m.db.mailboxes.isEmpty ? "Connect Gmail…" : "Set Up AI Triage…") {
                    m.showSettings(m.db.mailboxes.isEmpty ? .connections : .triage)
                }
            }
        }
    }

    private func row(_ entry: FollowUp, item: Item) -> some View {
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
                        Text(verbatim: entry.title).font(.system(size: 14.5, weight: .medium)).lineLimit(2).help(
                            entry.title)
                        HStack(spacing: 5) {
                            if entry.request?.privateOnly == true { Image(systemName: "lock") }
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
                        Text(entry.request?.status.rawValue ?? "").foregroundStyle(Color.dim)
                    } else if let due = entry.request?.ask.due {
                        Text("Due " + due).foregroundStyle(due < Ask.day.string(from: .now) ? Color.sun : Color.dim)
                    }
                    if entry.request == nil {
                        Text(ConversationRow.timestamp(entry.date, now: m.clock)).font(.callout).foregroundStyle(
                            .secondary
                        ).fixedSize()
                    } else {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.faint)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.buttonStyle(Hover(active: m.selection == item.id))
                .contextMenu { FollowUpMenu(m: m, item: item) }
            if entry.request == nil {
                let other: FollowUp.Section = entry.section == .yourTurn ? .waiting : .yourTurn
                Menu {
                    Button("Move to " + other.rawValue) { m.setFollowUp(item, to: other) }
                    Button("Done") { m.dismissFollowUp(item) }
                } label: {
                    Label("Follow-up actions", systemImage: "ellipsis")
                        .labelStyle(.iconOnly).frame(width: 24, height: 28)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Move or dismiss this follow-up")
            }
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
