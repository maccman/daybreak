import DaybreakCore
import SwiftUI

struct DrivePreview: View {
    let m: Model
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var file: DriveFile?
    @State private var documents: [DocumentTab] = []
    @State private var sheets: [SheetTab] = []
    @State private var tab = 0
    @State private var issue: String?
    @State private var reload = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let file {
                    file.kind.icon.font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.name).font(.headline).lineLimit(1).help(file.name)
                        Text(verbatim: file.owner ?? file.kind.rawValue).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text("Google Drive").font(.headline)
                }
                Spacer()
                if let url = file?.url() {
                    CopyDriveLink(url: url)
                    Link("Open in Browser", destination: url)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            Group {
                if let issue {
                    ContentUnavailableView {
                        Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(issue)
                    } actions: {
                        Button("Try Again") { reload += 1 }
                    }
                } else if documents.indices.contains(tab) {
                    document(documents[tab]).id(tab)
                } else if sheets.indices.contains(tab) {
                    SheetGrid(m: m, id: id, tab: sheets[tab]).id(tab)
                } else if let file, file.kind != .doc && file.kind != .sheet {
                    ContentUnavailableView {
                        Label(file.kind.rawValue, systemImage: file.kind.symbol)
                    } description: {
                        Text("Open this file in Drive. Daybreak previews Google Docs and Sheets here.")
                    } actions: {
                        if let url = file.url() { Link("Open in Google Drive", destination: url) }
                    }
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            let titles = documents.isEmpty ? sheets.map(\.title) : documents.map(\.title)
            if titles.count > 1 {
                Divider()
                HStack {
                    Picker("Tab", selection: $tab) {
                        ForEach(titles.indices, id: \.self) { index in
                            Text(verbatim: titles[index]).tag(index)
                        }
                    }.frame(maxWidth: 340)
                    Spacer()
                    Text("\(tab + 1) of \(titles.count)").foregroundStyle(.secondary)
                }.padding(14)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 430, idealHeight: 560)
        .task(id: reload) {
            issue = nil
            do {
                let service = try await m.driveService()
                let current = try await service.driveFile(id)
                file = current
                try Task.checkCancellation()
                switch current.kind {
                case .doc: documents = try await service.documentTabs(id)
                case .sheet: sheets = try await service.sheetTabs(id)
                default: break
                }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
        .onChange(of: m.db.driveAccount) { dismiss() }
    }

    private func document(_ document: DocumentTab) -> some View {
        ScrollView {
            Text(verbatim: document.text.trimmed.isEmpty ? "No text in this tab." : document.text)
                .font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                .frame(maxWidth: 650, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }.background(Color.paper)
    }
}

private struct SheetGrid: View {
    let m: Model
    let id: String
    let tab: SheetTab
    @State private var rows: [[String]]?
    @State private var issue: String?
    @State private var reload = 0

    var body: some View {
        VStack(spacing: 0) {
            if let issue {
                Text(issue).foregroundStyle(.secondary)
                Button("Try Again") { reload += 1 }.padding(.top)
            } else if let rows {
                if rows.isEmpty {
                    ContentUnavailableView("No values in this range", systemImage: "tablecells")
                } else {
                    SheetCells(rows: rows)
                }
                Divider()
                Text(verbatim: "Preview · " + tab.range).font(.caption).foregroundStyle(.secondary).padding(8)
            } else {
                ProgressView()
            }
        }
        .task(id: reload) {
            issue = nil
            do {
                let service = try await m.driveService()
                rows = try await service.sheetRows(id, tab: tab)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}

private struct SheetCells: View {
    let rows: [[String]]

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 1, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(rows.indices, id: \.self) { index in
                        HStack(spacing: 1) {
                            cell(String(index + 1), header: true, number: true)
                            ForEach(0..<columns, id: \.self) { column in
                                cell(column < rows[index].count ? rows[index][column] : "")
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 1) {
                        cell("", header: true, number: true)
                        ForEach(0..<columns, id: \.self) { column in
                            cell(String(UnicodeScalar(65 + column)!), header: true)
                        }
                    }.background(Color.edge)
                }
            }.background(Color.rule)
        }
        .defaultScrollAnchor(.topLeading, for: .alignment)
        .background(Color.paper)
    }

    private func cell(_ text: String, header: Bool = false, number: Bool = false) -> some View {
        Text(verbatim: text).lineLimit(1).textSelection(.enabled)
            .font(header ? .caption.monospacedDigit() : .body).foregroundStyle(header ? Color.dim : Color.ink)
            .padding(.horizontal, 8).frame(width: number ? 50 : 140, height: 29, alignment: header ? .center : .leading)
            .background(header ? Color.shell : Color.paper, in: Rectangle()).help(text)
    }
}

struct NewDriveFile: View {
    let m: Model
    let kind: DriveFile.Kind
    @State var title = ""
    @State var content = ""
    var created: ((DriveFile) -> Void)?
    @State private var previewRows: [[String]]?
    @State private var saving = false
    @State private var issue: String?
    @State private var result: CreatedFile?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                kind.icon.font(.title2)
                Text(kind == .doc ? "New Google Doc" : "New Google Sheet").font(.title2.weight(.semibold))
                Spacer()
                Text(verbatim: m.db.driveAccount?.email ?? "").foregroundStyle(.secondary).lineLimit(1)
            }
            if let result {
                Label("Created in My Drive", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text(verbatim: result.file.name).font(.headline).lineLimit(2)
                if let warning = result.warning {
                    Text(warning).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if let url = result.file.url() {
                        CopyDriveLink(url: url)
                        Link("Open in Browser", destination: url)
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                TextField("File name", text: $title).textFieldStyle(.roundedBorder).disabled(saving)
                HStack {
                    Text(
                        kind == .doc
                            ? "Optional plain text"
                            : "Optional table · Paste tab-separated values, up to 1,000 rows and 26 columns."
                    ).foregroundStyle(.secondary).font(.callout)
                    if kind == .sheet {
                        Spacer()
                        Button(previewRows == nil ? "Preview table" : "Edit table") {
                            if previewRows == nil { previewTable() } else { previewRows = nil }
                        }.disabled(content.isEmpty || saving)
                    }
                }
                Group {
                    if let previewRows {
                        SheetCells(rows: previewRows)
                    } else {
                        TextEditor(text: $content).font(kind == .doc ? .body : .body.monospaced())
                            .padding(8).disabled(saving)
                    }
                }
                .frame(height: kind == .sheet ? 210 : 200).background(Color.paper)
                .clipShape(.rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule) }
                if let issue {
                    Text(issue).foregroundStyle(.orange).textSelection(.enabled).fixedSize(
                        horizontal: false, vertical: true)
                }
                HStack {
                    Text("Creates a file in My Drive without sharing it.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button("Create") {
                        saving = true
                        issue = nil
                        Task {
                            defer { saving = false }
                            do {
                                let service = try await m.driveService(creating: true)
                                let output = try await service.createFile(kind: kind, title: title, content: content)
                                result = output
                                created?(output.file)
                            } catch {
                                issue = error.localizedDescription + " Check Drive before retrying."
                            }
                        }
                    }.keyboardShortcut(.defaultAction).disabled(title.trimmed.isEmpty || saving)
                }
            }
        }.padding(22).frame(width: kind == .sheet ? 680 : 560).interactiveDismissDisabled(saving)
            .onAppear {
                if kind == .sheet && !content.isEmpty { previewTable() }
            }
    }

    private func previewTable() {
        do {
            previewRows = try SheetTab.parseTSV(content)
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }
}
