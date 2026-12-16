import DaybreakCore
import SwiftUI

extension Model {
    func canReply(_ item: Item) -> Bool {
        item.source != .drive || item.sample || db.driveAccount?.canReply(to: item) == true
    }

    func driveService(creating: Bool = false) async throws -> Service {
        guard let account = db.driveAccount, db.services.contains(.drive), !creating || account.canCreate else {
            throw Problem("Reconnect Google Drive in Connections and check the requested permissions.")
        }
        let service = try await access.service(for: .service(.drive))
        try Task.checkCancellation()
        guard db.driveAccount == account else { throw Problem("Drive account changed. Try again.") }
        return service
    }
}

extension DriveFile.Kind {
    var symbol: String {
        switch self {
        case .doc: "doc.text.fill"
        case .sheet: "tablecells.fill"
        case .folder: "folder.fill"
        case .other: "doc.fill"
        }
    }

    var icon: some View {
        Image(systemName: symbol)
            .foregroundStyle(self == .sheet ? Color.green : self == .other ? Color.secondary : Color.blue)
            .accessibilityLabel(rawValue)
    }
}

struct DriveBrowser: View {
    let m: Model
    var insert: ((URL) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var connecting = false
    @State private var preview: DriveFile?
    @State private var newFile: DriveFile?
    @State private var creating: DriveFile.Kind?
    @State private var query = DriveQuery()
    @State private var folders: [DriveFile] = []
    @State private var files: [DriveFile] = []
    @State private var next: String?
    @State private var selection: String?
    @State private var issue: String?
    @State private var loading = true
    @State private var reload = 0
    @FocusState private var searchFocused: Bool

    private var selected: DriveFile? { files.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Mark(source: .drive, size: 22)
                Text("Google Drive").font(.title2.weight(.semibold))
                if let account = m.db.driveAccount {
                    Text(verbatim: account.email).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Tool("arrow.clockwise", "Refresh files") {
                        query.page = nil
                        reload += 1
                    }
                    Menu {
                        Button("Google Doc…", systemImage: "doc.text") { creating = .doc }
                        Button("Google Sheet…", systemImage: "tablecells") { creating = .sheet }
                    } label: {
                        Label("New", systemImage: "plus")
                    }.fixedSize().disabled(!account.canCreate)
                        .help(account.canCreate ? "Create in My Drive" : "Reconnect to allow file creation")
                } else {
                    Spacer()
                }
                Button(insert == nil ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(18)
            if m.db.driveAccount != nil {
                controls
                Divider()
                results
                    .task(id: query) { await load(query) }
                    .id(reload)
                Divider()
                actions
                    .sheet(item: $preview) { file in
                        DrivePreview(m: m, id: file.id)
                    }
                    .sheet(isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })) {
                        if let creating {
                            NewDriveFile(m: m, kind: creating) { file in
                                folders.removeAll()
                                newFile = file
                                query = DriveQuery()
                                reload += 1
                            }
                        }
                    }

            } else {
                Divider()
                ContentUnavailableView {
                    Label("Connect Google Drive", systemImage: "externaldrive")
                } description: {
                    Text(
                        "Find files, preview Google Docs and Sheets, and follow comments in your inbox. Drive connects separately from Gmail."
                    )
                    .frame(maxWidth: 340)
                } actions: {
                    Button("Connect Google Drive…") { connecting = true }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .sheet(isPresented: $connecting) {
                    AccountSheet(m: m, source: .drive, slackSearch: "")
                }
            }
        }
        .onChange(of: m.db.driveAccount?.permissionID) { old, _ in
            if old != nil { dismiss() }
        }
        .frame(minWidth: 660, idealWidth: 730, minHeight: 440, idealHeight: 520)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if let folder = folders.last {
                Button("Back", systemImage: "chevron.backward") {
                    folders.removeLast()
                    query = DriveQuery()
                    query.parent = folders.last?.id
                }.labelStyle(.iconOnly)
                Text(verbatim: folder.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: 160)
            } else {
                Picker("Location", selection: $query.scope) {
                    ForEach(DriveQuery.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
            Picker("File type", selection: $query.kind) {
                Text("All files").tag(DriveFile.Kind?.none)
                ForEach([DriveFile.Kind.doc, .sheet, .folder], id: \.self) { kind in
                    Text(kind.rawValue).tag(Optional(kind))
                }
            }.labelsHidden().fixedSize()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Drive by name", text: $query.text).textFieldStyle(.plain).focused($searchFocused)
                if !query.text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query.text = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 9).frame(height: 28).background(.quaternary, in: .rect(cornerRadius: 8))
        }.padding(.horizontal, 18).padding(.bottom, 14)
            .onAppear { searchFocused = true }
            .onChange(of: query.text) { query.page = nil }
            .onChange(of: query.scope) { query.page = nil }
            .onChange(of: query.kind) { query.page = nil }
    }

    private var results: some View {
        List(selection: $selection) {
            ForEach(files) { file in
                HStack(spacing: 12) {
                    file.kind.icon.font(.title2).frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: file.name).fontWeight(.medium).lineLimit(1).help(file.name)
                        Text(verbatim: [file.kind.rawValue, file.owner].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if file.starred {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("Starred")
                    }
                    if let date = file.modified {
                        Text(date, format: .relative(presentation: .named))
                            .foregroundStyle(.secondary).font(.callout).help(date.formatted())
                    }
                    if file.kind == .folder { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                }.padding(.vertical, 5).contentShape(.rect).tag(file.id)
            }
            if let next, !loading {
                Button("Load More") { query.page = next }.buttonStyle(.link)
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { ids in
            if let file = files.first(where: { ids.contains($0.id) }) {
                Button(file.kind == .folder ? "Browse Folder" : "Preview") { open(file) }
                if let url = file.url() {
                    Link("Open in Google Drive", destination: url)
                    CopyDriveLink(url: url)
                }
            }
        } primaryAction: { ids in
            if let file = files.first(where: { ids.contains($0.id) }) { open(file) }
        }
        .overlay {
            if loading {
                ProgressView().controlSize(.small)
            } else if let issue {
                ContentUnavailableView {
                    Label("Couldn’t load files", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Try Again") { reload += 1 }
                }.background(.regularMaterial)
            } else if files.isEmpty && next == nil {
                ContentUnavailableView(
                    "No files found", systemImage: "folder", description: Text("Try another name or file type."))
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if insert != nil {
                Text("Links keep existing permissions.").foregroundStyle(.secondary).font(.callout)
            } else {
                Text("\(files.count) files").foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            if let file = selected, let url = file.url() {
                CopyDriveLink(url: url)
                Link("Open in Browser", destination: url)
                Button(file.kind == .folder ? "Browse Folder" : "Preview") { open(file) }
                if let insert {
                    Button("Insert Link") {
                        insert(url)
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.frame(height: 30).padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func open(_ file: DriveFile) {
        if file.kind == .folder {
            folders.append(file)
            query = DriveQuery()
            query.parent = file.id
        } else {
            preview = file
        }
    }

    private func load(_ request: DriveQuery) async {
        loading = true
        issue = nil
        if request.page == nil {
            files = []
            selection = nil
            next = nil
            if let newFile, request == DriveQuery() {
                files = [newFile]
                selection = newFile.id
            }
            newFile = nil
        }
        do {
            if !request.text.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            let service = try await m.driveService()
            let page = try await service.driveFiles(request)
            guard !Task.isCancelled, request == query else { return }
            var seen = Set(files.map(\.id))
            files += page.files.filter { seen.insert($0.id).inserted }
            next = page.next
        } catch {
            guard !Task.isCancelled, request == query else { return }
            issue = error.localizedDescription
        }
        loading = false
    }
}

struct CopyDriveLink: View {
    let url: URL
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            copied = true
        }
        .onChange(of: url) { copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
