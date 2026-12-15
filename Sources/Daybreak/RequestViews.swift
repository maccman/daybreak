import DaybreakCore
import SwiftUI

extension Model {
    func act(_ action: RequestAction, on request: TrackedRequest, in item: Item) {
        do {
            guard let account = db.mailbox?.email else {
                throw Problem("Connect the Gmail account that owns this request.")
            }
            let draft = try MailDraft(action: action, request: request, item: item, from: account)
            if let existing = db.drafts.first(where: {
                $0.requestRecord?.update == draft.record.update && $0.thread == draft.thread
            }) {
                guard existing.attempted == nil else { throw Problem("Check the pending delivery in Drafts & saved.") }
                composing = existing
            } else {
                composing = draft
            }
        } catch { self.error = error.localizedDescription }
    }

    var openRequests: Int {
        db.items.filter { $0.source == .gmail && (db.preferences.showSample || !$0.sample) }.reduce(0) { total, item in
            total + item.requests.filter { $0.open && $0.outgoing }.count
        }
    }
}

struct AskField: View {
    @Binding var ask: Ask
    let addresses: [String]
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                if addresses.isEmpty { Text("Add a To recipient first") }
                ForEach(addresses, id: \.self) { value in
                    Button(value) { ask.owner = value }
                }
            } label: {
                Text(ask.owner.isEmpty ? "Assign to" : ask.owner)
                    .lineLimit(1).truncationMode(.middle)
            }.frame(width: 162).help(ask.owner)
            TextField("What do you need?", text: $ask.title).textFieldStyle(.roundedBorder)
            if ask.due != nil {
                DatePicker(
                    "Due",
                    selection: Binding(
                        get: { Ask.day.date(from: ask.due ?? "") ?? Date() },
                        set: { ask.due = Ask.day.string(from: $0) }), displayedComponents: .date
                )
                .labelsHidden().fixedSize()
                Button {
                    ask.due = nil
                } label: {
                    Image(systemName: "calendar.badge.minus")
                }.help("Clear due date")
            } else {
                Button {
                    ask.due = Ask.day.string(from: .now)
                } label: {
                    Label("Due", systemImage: "calendar.badge.plus")
                }
            }
            Button(action: remove) { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Remove request")
        }.frame(height: 30)
    }
}

struct ThreadRequests: View {
    let m: Model
    let item: Item
    let requests: [TrackedRequest]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Requests").font(.headline)
            ForEach(requests) { request in
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    Image(
                        systemName: request.open
                            ? request.status == .review ? "circle.inset.filled" : "circle" : "checkmark.circle"
                    )
                    .foregroundStyle(request.status == .review ? Color.sun : Color.dim)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(request.ask.title).fontWeight(.medium).textSelection(.enabled)
                        if request.privateOnly {
                            Label("Only on this Mac", systemImage: "lock").font(.caption).foregroundStyle(Color.dim)
                        }
                        Text(request.ask.owner + (request.ask.due.map { "  ·  Due " + $0 } ?? ""))
                            .font(.callout).foregroundStyle(Color.dim)
                        if let outcome = request.outcome {
                            Text(outcome).textSelection(.enabled)
                        } else if request.open, let response = request.response {
                            Text(response.messageText).lineLimit(2).foregroundStyle(Color.dim)
                        }
                        if request.outgoing && request.open {
                            ForEach(request.candidates) { post in
                                Button("Link reply · " + String(post.text.prefix(42))) {
                                    m.edit(item.id) { current in
                                        var links = current.linkedResponses ?? [:]
                                        links[post.id] = request.id
                                        current.linkedResponses = links
                                    }
                                    m.notify("Linked this reply on your Mac")
                                }.help("Confirm that this reply answers the selected request")
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 7) {
                        Text(request.status.rawValue).font(.callout).foregroundStyle(
                            request.status == .review ? Color.sun : Color.dim)
                        if request.open && !item.sample {
                            if request.privateOnly {
                                Button("Stop tracking") {
                                    m.edit(item.id) { $0.stopTracking(request.id) }
                                    m.notify("Stopped tracking on this Mac")
                                }
                            } else if request.outgoing {
                                HStack {
                                    Button("Resolve…") { m.act(.resolve, on: request, in: item) }
                                    Menu {
                                        Button("Follow up…") { m.act(.followUp, on: request, in: item) }
                                        Button("Cancel request…") { m.act(.cancel, on: request, in: item) }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                    }.fixedSize()
                                }
                            } else if request.ask.owner == m.db.mailbox?.email {
                                Button("Answer…") { m.act(.answer, on: request, in: item) }
                            }
                        }
                    }
                }
            }
        }.padding(16).background(Color.shell, in: .rect(cornerRadius: 12))
    }
}

struct RequestBoard: View {
    let m: Model
    @State private var query = ""
    private struct Entry: Identifiable {
        var item: Item
        var request: TrackedRequest
        var id: String { item.id + request.id.uuidString }
    }
    var body: some View {
        let outcomes = m.route.page == .decisions
        let entries = m.allRows.flatMap { item in
            item.requests.map { Entry(item: item, request: $0) }
        }.filter { entry in
            let req = entry.request
            let text = [entry.item.title, req.ask.title, req.ask.owner, req.requester, req.outcome ?? ""].joined(
                separator: " ")
            return (outcomes ? req.status == .resolved : req.open && req.outgoing)
                && (query.isEmpty || text.localizedCaseInsensitiveContains(query))
        }.sorted { ($0.request.event?.date ?? $0.item.date) > ($1.request.event?.date ?? $1.item.date) }
        VStack(spacing: 0) {
            Header(m: m) { Button("New Message") { m.compose() } }
            Divider()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                TextField(outcomes ? "Find a decision, person or topic" : "Find a request or owner", text: $query)
                    .textFieldStyle(.plain)
            }.padding(18)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? outcomes ? "No decisions yet" : "Nothing outstanding" : "No results",
                    systemImage: outcomes ? "checkmark.seal" : "clock",
                    description: Text(
                        outcomes
                            ? "Published resolutions appear here with their original conversations."
                            : "Add a request to a message to track its answer."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(outcomes ? [TrackedRequest.Status.resolved] : [.review, .waiting], id: \.self) {
                            section in
                            let rows = entries.filter { $0.request.status == section }
                            if !rows.isEmpty {
                                Text("\(section.rawValue)  ·  \(rows.count)").foregroundStyle(Color.dim).font(
                                    .callout.weight(.medium)
                                ).padding(.top, 21).padding(.bottom, 8)
                                ForEach(rows) { entry in
                                    let request = entry.request
                                    Button {
                                        m.open(entry.item.id)
                                    } label: {
                                        HStack(spacing: 14) {
                                            Image(
                                                systemName: outcomes
                                                    ? "checkmark.seal" : section == .review ? "envelope.open" : "clock"
                                            )
                                            .foregroundStyle(section == .review ? Color.sun : Color.dim)
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text((entry.item.sample ? "Sample · " : "") + request.ask.title)
                                                    .fontWeight(.medium)
                                                Text(
                                                    (request.privateOnly ? "Private  ·  " : "") + request.ask.owner
                                                        + "  ·  " + entry.item.title
                                                ).foregroundStyle(
                                                    Color.dim
                                                ).lineLimit(1)
                                                if let outcome = request.outcome {
                                                    Text(outcome).lineLimit(3).textSelection(.disabled)
                                                }
                                            }
                                            Spacer()
                                            if outcomes, let event = request.event {
                                                Text(event.date.formatted(date: .abbreviated, time: .omitted))
                                                    .foregroundStyle(Color.dim)
                                            } else if let due = request.ask.due {
                                                Text("Due " + due).foregroundStyle(
                                                    due < Ask.day.string(from: .now) ? Color.sun : Color.dim)
                                            }
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(
                                                Color.faint)
                                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(Hover())
                                    Divider()
                                }
                            }
                        }
                    }.padding(.horizontal, 23)
                }
            }
        }.onChange(of: m.route.page) { query = "" }
    }
}
