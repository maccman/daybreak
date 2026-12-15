import DaybreakCore
import SwiftUI

struct RecoverySettings: View {
    @Bindable var m: Model
    @State private var backups: [URL] = []
    @State private var selected: URL?
    @State private var clearing = false
    @State private var issue: String?
    var body: some View {
        Section {
            Toggle(
                "Daily local backups",
                isOn: Binding(
                    get: { m.db.preferences.automaticBackups != false },
                    set: { m.db.preferences.automaticBackups = $0 }))
            HStack {
                if let file = backups.first {
                    Text(InboxWriter.date(file), style: .relative).foregroundStyle(.secondary)
                } else {
                    Text("No backups yet").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Back Up Now") { perform { try m.writer.backup(m.db) } }.disabled(!m.writable)
                Menu("Restore") {
                    ForEach(backups, id: \.self) { file in
                        Button(InboxWriter.date(file).formatted(date: .abbreviated, time: .standard)) {
                            selected = file
                        }
                    }
                }.disabled(backups.isEmpty || !m.canRestore)
                Button("Delete…") { clearing = true }.disabled(backups.isEmpty)
            }
            if let issue { Text(issue).foregroundStyle(.secondary) }
        } header: {
            Text("Recovery")
        } footer: {
            Text(
                "Keeps the last seven snapshots on this Mac, including mail, private notes and draft attachments. Credentials stay in Keychain. Backups remain after disconnecting an account."
            )
        }.onAppear { perform {} }
            .alert(
                "Restore the local inbox?",
                isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected
            ) { file in
                Button("Restore", role: .destructive) { perform { try m.restore(file) } }
                Button("Cancel", role: .cancel) {}
            } message: { file in
                Text(
                    "Daybreak will back up your current inbox, then replace it with the snapshot from \(InboxWriter.date(file).formatted()). Sync and automatic AI processing will pause. Check Sent before resending a restored draft."
                )
            }.alert("Delete all local backups?", isPresented: $clearing) {
                Button("Delete Backups", role: .destructive) { perform { try m.writer.clearBackups() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This keeps the current inbox. Deleted snapshots cannot be recovered.")
            }
    }
    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            backups = try m.writer.backups()
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
