import DaybreakCore
import SwiftUI

/// Opening a conversation must never fetch a file on behalf of its sender.
struct DriveLinks: View {
    let m: Model
    let text: String
    @State private var previewID: String?

    var body: some View {
        ForEach(MailTypography.driveLinks(text), id: \.self) { url in
            let kind: DriveFile.Kind =
                url.host() != "docs.google.com" ? .other : (url.path().hasPrefix("/document/") ? .doc : .sheet)
            Button {
                previewID = DriveFile.linkedID(url)
            } label: {
                HStack(spacing: 7) {
                    kind.icon
                    Text("Preview \(kind.rawValue)")
                    if let id = DriveFile.linkedID(url) {
                        Text(verbatim: String(id.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }.controlSize(.small).help(url.absoluteString)
        }
        .sheet(isPresented: Binding(get: { previewID != nil }, set: { if !$0 { previewID = nil } })) {
            if let previewID { DrivePreview(m: m, id: previewID) }
        }
    }
}

struct DriveThreadFile: View {
    let m: Model
    let item: Item
    let file: DriveFile
    @State private var preview = false
    @State private var refreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                file.kind.icon.font(.title)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: file.name).font(.headline).lineLimit(1).help(file.name)
                    Text(verbatim: file.kind.rawValue).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if file.kind == .doc || file.kind == .sheet {
                    Button("Preview") { preview = true }
                }
                if let url = file.url() { CopyDriveLink(url: url) }
            }
            if !m.canReply(item) {
                if item.driveResolved {
                    Label("Resolved in Drive", systemImage: "checkmark.circle")
                } else {
                    Text(
                        file.canComment
                            ? "Reconnect Drive with replies enabled to comment on this file."
                            : "You have view-only access to this file.")
                }
                if !item.draft.isEmpty { Text(verbatim: item.draft).textSelection(.enabled) }
            }
            HStack {
                if let link = item.link { Link("Open Comment in Browser", destination: link) }
                Spacer()
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Refresh Comment", systemImage: "arrow.clockwise") {
                        refreshing = true
                        Task {
                            defer { refreshing = false }
                            do { try await m.refreshComment(item) } catch { m.error = error.localizedDescription }
                        }
                    }.buttonStyle(.link).disabled(m.sending.contains(item.id))
                }
            }.font(.callout)
        }
        .padding(14).background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
        .sheet(isPresented: $preview) { DrivePreview(m: m, id: file.id) }
    }
}

struct InsertDriveLink: View {
    let m: Model
    @Binding var text: String
    @State private var browsing = false

    var body: some View {
        Tool("link", "Insert Google Drive link") { browsing = true }
            .sheet(isPresented: $browsing) {
                DriveBrowser(m: m) { url in
                    text = text.appendingDriveLink(url)
                }
            }
    }
}

extension String {
    func appendingDriveLink(_ url: URL) -> String {
        self + (isEmpty || last?.isNewline == true ? "" : "\n") + url.absoluteString
    }
}
